import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import RekordCore

struct RecordingResult: Sendable {
    let videoURL: URL
    let duration: TimeInterval
    let logicalSize: CGSize
    let pixelSize: CGSize
    let displayScaleFactor: CGFloat
}

enum ScreenCaptureError: LocalizedError {
    case displayNotFound
    case writerSetupFailed(String)
    case noFramesCaptured

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "Display target tidak ditemukan untuk perekaman."
        case .writerSetupFailed(let detail):
            return "Gagal menyiapkan perekam video: \(detail)"
        case .noFramesCaptured:
            return "Tidak ada frame yang berhasil direkam. Pastikan izin Screen Recording aktif."
        }
    }
}

/// Deep module driving ScreenCaptureKit -> AVAssetWriter (hardware H.264)
/// with Pause/Resume PTS retiming and live pan (`updateRegion`).
final class ScreenCaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let sampleQueue = DispatchQueue(label: "com.rekord.capture.samples", qos: .userInteractive)
    private let stateLock = NSLock()

    private var stream: SCStream?
    private var assetWriter: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var pixelBufferAdaptor: AVAssetWriterInputPixelBufferAdaptor?

    private var timeline = RecordingTimeline()
    private var sessionStarted = false
    private var writtenFrames = 0
    private var outputURL: URL?
    private var logicalSize: CGSize = .zero
    private var pixelSize: CGSize = .zero
    private var displaySizePoints: CGSize = .zero
    private var scaleFactor: CGFloat = 2.0
    private var activeCaptureFPS: Int = 30
    private var activeShowCursor: Bool = true
    private var pendingSourceRect: CGRect?
    private var isUpdatingRegion = false

    var onDurationUpdate: (@Sendable (TimeInterval) -> Void)?
    var onStreamError: (@Sendable (Error) -> Void)?

    private static func makeStreamConfiguration(
        sourceRect: CGRect,
        pixelWidth: Int,
        pixelHeight: Int,
        captureFPS: Int,
        showCursor: Bool
    ) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.sourceRect = sourceRect
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(15, min(60, captureFPS))))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = showCursor
        config.queueDepth = 6
        config.capturesAudio = false
        return config
    }

    func start(
        displayID: CGDirectDisplayID,
        appKitLocalRect: CGRect,
        displaySizePoints: CGSize,
        scaleFactor: CGFloat,
        captureFPS: Int = 30,
        showCursor: Bool = true,
        excludedWindowNumbers: Set<CGWindowID>
    ) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw ScreenCaptureError.displayNotFound
        }

        let excludedWindows = content.windows.filter { excludedWindowNumbers.contains($0.windowID) }
        let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)

        let sourceRect = CaptureGeometry.screenCaptureSourceRect(
            appKitLocalRect: appKitLocalRect,
            displaySizePoints: displaySizePoints
        )
        let dims = CaptureGeometry.capturePixelSize(logicalSize: sourceRect.size, scaleFactor: scaleFactor)

        let config = Self.makeStreamConfiguration(
            sourceRect: sourceRect,
            pixelWidth: dims.width,
            pixelHeight: dims.height,
            captureFPS: captureFPS,
            showCursor: showCursor
        )

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("Rekord_Raw_\(UUID().uuidString).mov")
        try? FileManager.default.removeItem(at: tempURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: tempURL, fileType: .mov)
        } catch {
            throw ScreenCaptureError.writerSetupFailed(error.localizedDescription)
        }

        let bitrate = max(4_000_000, dims.width * dims.height * 6)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: dims.width,
            AVVideoHeightKey: dims.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoMaxKeyFrameIntervalKey: captureFPS,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ]

        let input = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        input.expectsMediaDataInRealTime = true

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: dims.width,
                kCVPixelBufferHeightKey as String: dims.height
            ]
        )

        guard writer.canAdd(input) else {
            throw ScreenCaptureError.writerSetupFailed("Tidak bisa menambahkan AVAssetWriterInput.")
        }
        writer.add(input)

        guard writer.startWriting() else {
            throw ScreenCaptureError.writerSetupFailed(writer.error?.localizedDescription ?? "Unknown writer error")
        }

        stateLock.withLock {
            self.assetWriter = writer
            self.videoInput = input
            self.pixelBufferAdaptor = adaptor
            self.outputURL = tempURL
            self.logicalSize = sourceRect.size
            self.pixelSize = CGSize(width: dims.width, height: dims.height)
            self.displaySizePoints = displaySizePoints
            self.scaleFactor = scaleFactor
            self.activeCaptureFPS = captureFPS
            self.activeShowCursor = showCursor
            self.pendingSourceRect = nil
            self.isUpdatingRegion = false
            self.timeline.reset()
            self.sessionStarted = false
            self.writtenFrames = 0
        }

        let newStream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try newStream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            try await newStream.startCapture()
        } catch {
            abort()
            throw error
        }

        stateLock.withLock {
            self.stream = newStream
        }
    }

    func pause() {
        stateLock.withLock {
            timeline.pause()
        }
    }

    func resume() {
        stateLock.withLock {
            timeline.resume()
        }
    }

    /// Updates capture origin live during recording while keeping width & height fixed.
    /// Rapid drag updates are coalesced and applied sequentially with fresh configurations.
    func updateRegion(appKitLocalRect: CGRect) {
        let shouldStartDrain: Bool = stateLock.withLock {
            guard stream != nil else { return false }
            let lockedRect = CGRect(origin: appKitLocalRect.origin, size: logicalSize)
            pendingSourceRect = CaptureGeometry.screenCaptureSourceRect(
                appKitLocalRect: lockedRect,
                displaySizePoints: displaySizePoints
            )
            if isUpdatingRegion {
                return false
            }
            isUpdatingRegion = true
            return true
        }

        guard shouldStartDrain else { return }

        Task { [weak self] in
            await self?.drainPendingRegionUpdates()
        }
    }

    private func drainPendingRegionUpdates() async {
        while true {
            let nextWork: (SCStream, SCStreamConfiguration)? = stateLock.withLock {
                guard let activeStream = stream, let nextRect = pendingSourceRect else {
                    isUpdatingRegion = false
                    return nil
                }
                pendingSourceRect = nil
                let config = Self.makeStreamConfiguration(
                    sourceRect: nextRect,
                    pixelWidth: Int(pixelSize.width),
                    pixelHeight: Int(pixelSize.height),
                    captureFPS: activeCaptureFPS,
                    showCursor: activeShowCursor
                )
                return (activeStream, config)
            }

            guard let (activeStream, config) = nextWork else { return }
            try? await activeStream.updateConfiguration(config)
        }
    }

    /// Immediately cancels any active stream, aborts the AVAssetWriter, and deletes the temp `.mov` file.
    /// Safe to call even when idle (no-op).
    func abort() {
        let resources: (SCStream?, AVAssetWriter?, URL?) = stateLock.withLock {
            let snapshot = (stream, assetWriter, outputURL)
            stream = nil
            assetWriter = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            outputURL = nil
            pendingSourceRect = nil
            isUpdatingRegion = false
            sessionStarted = false
            writtenFrames = 0
            timeline.reset()
            return snapshot
        }

        let (activeStream, writer, tempURL) = resources
        guard activeStream != nil || writer != nil || tempURL != nil else { return }

        Task {
            if let activeStream {
                try? await activeStream.stopCapture()
            }

            // Ensure any in-flight sample buffer callbacks have finished before cancelling the writer.
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                sampleQueue.async {
                    continuation.resume()
                }
            }

            if let writer, writer.status == .writing {
                writer.cancelWriting()
            }
            if let tempURL {
                try? FileManager.default.removeItem(at: tempURL)
            }
        }
    }

    func stop() async throws -> RecordingResult {
        let activeStream: SCStream? = stateLock.withLock {
            let s = stream
            stream = nil
            pendingSourceRect = nil
            isUpdatingRegion = false
            return s
        }

        if let activeStream {
            try? await activeStream.stopCapture()
        }

        // Wait for any in-flight sample buffers on sampleQueue to finish
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sampleQueue.async {
                continuation.resume()
            }
        }

        let finalState: (AVAssetWriter?, AVAssetWriterInput?, Int, TimeInterval, URL?, CGSize, CGSize, CGFloat) = stateLock.withLock {
            let result = (assetWriter, videoInput, writtenFrames, timeline.recordedDurationSeconds, outputURL, logicalSize, pixelSize, scaleFactor)
            assetWriter = nil
            videoInput = nil
            pixelBufferAdaptor = nil
            outputURL = nil
            return result
        }
        let (writer, input, frames, duration, url, lSize, pSize, scale) = finalState

        guard let writer, let input, let url else {
            throw ScreenCaptureError.noFramesCaptured
        }

        guard frames > 0 else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw ScreenCaptureError.noFramesCaptured
        }

        input.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting {
                continuation.resume()
            }
        }

        return RecordingResult(
            videoURL: url,
            duration: max(0.25, duration),
            logicalSize: lSize,
            pixelSize: pSize,
            displayScaleFactor: scale
        )
    }

    // MARK: - SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }

        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let statusRaw = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: statusRaw),
              status == .complete
        else { return }

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let rawPTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)

        stateLock.lock()
        guard let writer = assetWriter,
              let input = videoInput,
              let adaptor = pixelBufferAdaptor,
              writer.status == .writing
        else {
            stateLock.unlock()
            return
        }

        guard let adjustedPTS = timeline.processFramePTS(rawPTS) else {
            stateLock.unlock()
            return
        }

        if !sessionStarted {
            writer.startSession(atSourceTime: adjustedPTS)
            sessionStarted = true
        }

        var updatedDuration: TimeInterval?
        if input.isReadyForMoreMediaData {
            if adaptor.append(pixelBuffer, withPresentationTime: adjustedPTS) {
                writtenFrames += 1
                updatedDuration = timeline.recordedDurationSeconds
            }
        }
        stateLock.unlock()

        if let dur = updatedDuration {
            onDurationUpdate?(dur)
        }
    }

    // MARK: - SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }
}
