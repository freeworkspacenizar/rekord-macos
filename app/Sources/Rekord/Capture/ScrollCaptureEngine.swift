import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import RekordCore

enum ScrollCaptureError: LocalizedError {
    case displayNotFound
    case noFramesCaptured

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "Display target tidak ditemukan untuk Scrolling Screenshot."
        case .noFramesCaptured:
            return "Tidak ada frame yang berhasil ditangkap untuk Scrolling Screenshot."
        }
    }
}

/// Deep module driving ScreenCaptureKit `SCStream` (~8 fps) into `ImageStitcher`
/// for Manual Scroll Live-Stitch screenshots (zero Accessibility permissions required).
/// Guarded by a monotonic `sessionGeneration` so start/abort/finalize races can never leak a stream or wipe a newer session.
final class ScrollCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let sampleQueue = DispatchQueue(label: "com.rekord.scrollcapture.samples", qos: .userInitiated)
    private let stateLock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stitcher = ImageStitcher()

    private var sessionGeneration: UInt64 = 0
    private var stream: SCStream?
    private var isStopping = false
    private var pausedAtLimit = false
    private var scaleFactor: CGFloat = 2.0

    var onProgressUpdate: (@Sendable (StitchProgress) -> Void)?
    var onStreamError: (@Sendable (Error) -> Void)?

    func start(
        displayID: CGDirectDisplayID,
        appKitLocalRect: CGRect,
        displaySizePoints: CGSize,
        scaleFactor: CGFloat,
        showCursor: Bool,
        excludedWindowNumbers: Set<CGWindowID>
    ) async throws {
        let myGen: UInt64 = stateLock.withLock {
            sessionGeneration &+= 1
            stitcher.reset()
            isStopping = false
            pausedAtLimit = false
            self.scaleFactor = max(1.0, scaleFactor)
            return sessionGeneration
        }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard isGenerationActive(myGen), !Task.isCancelled else { return }

        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw ScrollCaptureError.displayNotFound
        }

        let excludedWindows = content.windows.filter { excludedWindowNumbers.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

        let sourceRect = CaptureGeometry.screenCaptureSourceRect(
            appKitLocalRect: appKitLocalRect,
            displaySizePoints: displaySizePoints
        )
        let safeScale = max(1.0, scaleFactor)
        let pixelW = max(1, Int(round(sourceRect.width * safeScale)))
        let pixelH = max(1, Int(round(sourceRect.height * safeScale)))

        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = pixelW
        config.height = pixelH
        config.minimumFrameInterval = CMTime(value: 1, timescale: 8) // 8 fps sampling for smooth manual scroll
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = showCursor
        config.queueDepth = 4
        config.capturesAudio = false

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await newStream.startCapture()
        } catch {
            if isGenerationActive(myGen) {
                abort()
            }
            throw error
        }

        // Check generation again after async `startCapture()` — if aborted/cancelled mid-startup, stop the orphan stream immediately.
        let installed: Bool = stateLock.withLock {
            guard sessionGeneration == myGen, !isStopping, !Task.isCancelled else {
                return false
            }
            self.stream = newStream
            return true
        }
        if !installed {
            try? await newStream.stopCapture()
        }
    }

    func stopAndFinalize() async throws -> ScreenshotCaptureResult {
        let (activeStream, scale): (SCStream?, CGFloat) = stateLock.withLock {
            isStopping = true
            let s = stream
            stream = nil
            return (s, scaleFactor)
        }

        if let activeStream {
            try? await activeStream.stopCapture()
        }

        // Drain any in-flight sample buffers on sampleQueue before finalizing strips.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sampleQueue.async {
                continuation.resume()
            }
        }

        guard let stitched = stitcher.finalize() else {
            stitcher.reset()
            throw ScrollCaptureError.noFramesCaptured
        }
        stitcher.reset()

        let logical = CGSize(
            width: CGFloat(stitched.width) / max(1.0, scale),
            height: CGFloat(stitched.height) / max(1.0, scale)
        )
        return ScreenshotCaptureResult(
            cgImage: stitched,
            logicalSize: logical,
            pixelSize: CGSize(width: stitched.width, height: stitched.height),
            displayScaleFactor: scale,
            hasAlphaTransparency: false,
            sourceKind: .scrolling
        )
    }

    func abort() {
        let (activeStream, abortedGen): (SCStream?, UInt64) = stateLock.withLock {
            sessionGeneration &+= 1
            isStopping = true
            let s = stream
            stream = nil
            return (s, sessionGeneration)
        }

        Task { [weak self] in
            if let activeStream {
                try? await activeStream.stopCapture()
            }
            guard let self else { return }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                self.sampleQueue.async {
                    continuation.resume()
                }
            }
            // Only reset stitcher if no newer session has started since this abort.
            self.stateLock.withLock {
                if self.sessionGeneration == abortedGen {
                    self.stitcher.reset()
                }
            }
        }
    }

    private func isGenerationActive(_ gen: UInt64) -> Bool {
        stateLock.withLock { sessionGeneration == gen && !isStopping }
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }

        let shouldProcess: Bool = stateLock.withLock {
            !isStopping && !pausedAtLimit && (self.stream === stream || self.stream == nil)
        }
        guard shouldProcess else { return }

        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete
        else { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = CGRect(
            x: 0,
            y: 0,
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        guard let cgImage = ciContext.createCGImage(ciImage, from: extent) else { return }

        let progress = stitcher.appendFrame(cgImage)
        onProgressUpdate?(progress)

        if progress.isLimitReached {
            // Freeze appending and pause sampling stream while keeping accumulated strips intact for Done/Cancel.
            let streamToPause: SCStream? = stateLock.withLock {
                guard !pausedAtLimit else { return nil }
                pausedAtLimit = true
                let s = self.stream
                self.stream = nil
                return s
            }
            if let streamToPause {
                Task {
                    try? await streamToPause.stopCapture()
                }
            }
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let shouldForward: Bool = stateLock.withLock {
            !isStopping && !pausedAtLimit && self.stream === stream
        }
        if shouldForward {
            onStreamError?(error)
        }
    }
}
