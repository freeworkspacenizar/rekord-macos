import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit
import RekordCore

enum ScreenshotSourceKind: Equatable, Sendable {
    case area
    case fullScreen
    case window(withShadow: Bool)
    case scrolling

    var badgeLabel: String {
        switch self {
        case .area: return "Area"
        case .fullScreen: return "Full Screen"
        case .window(let withShadow): return withShadow ? "Window + Shadow" : "Window"
        case .scrolling: return "Scrolling"
        }
    }
}

struct ScreenshotCaptureResult: @unchecked Sendable {
    let cgImage: CGImage
    let logicalSize: CGSize
    let pixelSize: CGSize
    let displayScaleFactor: CGFloat
    let hasAlphaTransparency: Bool
    let sourceKind: ScreenshotSourceKind
    let capturedAt: Date

    init(
        cgImage: CGImage,
        logicalSize: CGSize,
        pixelSize: CGSize,
        displayScaleFactor: CGFloat,
        hasAlphaTransparency: Bool,
        sourceKind: ScreenshotSourceKind,
        capturedAt: Date = Date()
    ) {
        self.cgImage = cgImage
        self.logicalSize = logicalSize
        self.pixelSize = pixelSize
        self.displayScaleFactor = displayScaleFactor
        self.hasAlphaTransparency = hasAlphaTransparency
        self.sourceKind = sourceKind
        self.capturedAt = capturedAt
    }
}

enum ScreenshotCaptureError: LocalizedError {
    case displayNotFound
    case captureFailed(String)

    var errorDescription: String? {
        switch self {
        case .displayNotFound:
            return "Display target tidak ditemukan untuk mengambil screenshot."
        case .captureFailed(let detail):
            return "Gagal mengambil screenshot: \(detail)"
        }
    }
}

/// Deep module driving native macOS 14+ ScreenCaptureKit `SCScreenshotManager`
/// for Area, Full Screen, and transparent Window Capture with optional native macOS drop-shadow.
final class ScreenshotCaptureEngine: Sendable {
    func captureDisplayRegion(
        displayID: CGDirectDisplayID,
        appKitLocalRect: CGRect,
        displaySizePoints: CGSize,
        scaleFactor: CGFloat,
        showCursor: Bool,
        isFullScreen: Bool,
        excludedWindowNumbers: Set<CGWindowID>
    ) async throws -> ScreenshotCaptureResult {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scDisplay = content.displays.first(where: { $0.displayID == displayID }) ?? content.displays.first else {
            throw ScreenshotCaptureError.displayNotFound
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
        config.showsCursor = showCursor
        config.capturesAudio = false
        config.scalesToFit = false

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw ScreenshotCaptureError.captureFailed(error.localizedDescription)
        }

        return ScreenshotCaptureResult(
            cgImage: cgImage,
            logicalSize: sourceRect.size,
            pixelSize: CGSize(width: cgImage.width, height: cgImage.height),
            displayScaleFactor: safeScale,
            hasAlphaTransparency: false,
            sourceKind: isFullScreen ? .fullScreen : .area
        )
    }

    func captureWindow(
        windowID: CGWindowID,
        includeShadow: Bool,
        showCursor: Bool,
        fallbackDisplayID: CGDirectDisplayID,
        fallbackAppKitLocalRect: CGRect,
        displaySizePoints: CGSize,
        scaleFactor: CGFloat,
        excludedWindowNumbers: Set<CGWindowID>
    ) async throws -> ScreenshotCaptureResult {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let scWindow = content.windows.first(where: { $0.windowID == windowID }) else {
            // Window closed or disappeared before capture: cleanly fall back to display region capture.
            return try await captureDisplayRegion(
                displayID: fallbackDisplayID,
                appKitLocalRect: fallbackAppKitLocalRect,
                displaySizePoints: displaySizePoints,
                scaleFactor: scaleFactor,
                showCursor: showCursor,
                isFullScreen: false,
                excludedWindowNumbers: excludedWindowNumbers
            )
        }

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let filterScale = CGFloat(filter.pointPixelScale)
        let effectiveScale = filterScale > 0 ? filterScale : max(1.0, scaleFactor)

        let config = SCStreamConfiguration()
        config.ignoreShadowsSingleWindow = !includeShadow
        config.shouldBeOpaque = false
        config.showsCursor = showCursor
        config.capturesAudio = false
        config.captureResolution = .best
        config.scalesToFit = false

        // Only pin explicit width/height when shadow framing is disabled;
        // when includeShadow == true, leave default sizing so ScreenCaptureKit allocates
        // full native Retina pixels including macOS drop-shadow margins without downscaling.
        if !includeShadow {
            let contentSize = filter.contentRect.size.width > 0 && filter.contentRect.size.height > 0
                ? filter.contentRect.size
                : scWindow.frame.size
            config.width = max(1, Int(round(contentSize.width * effectiveScale)))
            config.height = max(1, Int(round(contentSize.height * effectiveScale)))
        }

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw ScreenshotCaptureError.captureFailed(error.localizedDescription)
        }

        let resolvedLogical = CGSize(
            width: CGFloat(cgImage.width) / effectiveScale,
            height: CGFloat(cgImage.height) / effectiveScale
        )

        return ScreenshotCaptureResult(
            cgImage: cgImage,
            logicalSize: resolvedLogical,
            pixelSize: CGSize(width: cgImage.width, height: cgImage.height),
            displayScaleFactor: effectiveScale,
            hasAlphaTransparency: true,
            sourceKind: .window(withShadow: includeShadow)
        )
    }
}
