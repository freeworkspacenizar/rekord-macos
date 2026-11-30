import CoreGraphics
import Foundation

public enum ScreenshotFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case png = "PNG"
    case jpg = "JPG"
    case webp = "WebP"
    case avif = "AVIF"
    case pdf = "PDF"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .png: return "png"
        case .jpg: return "jpg"
        case .webp: return "webp"
        case .avif: return "avif"
        case .pdf: return "pdf"
        }
    }

    public var supportsQualitySlider: Bool {
        switch self {
        case .jpg, .webp, .avif: return true
        case .png, .pdf: return false
        }
    }

    public var maxQuality: Int {
        switch self {
        case .avif: return 99
        case .jpg, .webp: return 100
        case .png, .pdf: return 100
        }
    }

    public var supportsLosslessToggle: Bool {
        self == .webp
    }

    public var supportsTransparency: Bool {
        switch self {
        case .png, .webp, .avif, .pdf: return true
        case .jpg: return false
        }
    }
}

public enum PDFPageSizePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case autoFit = "Auto"
    case a4 = "A4"
    case letter = "Letter"

    public var id: String { rawValue }

    /// Standard portrait page dimensions in PDF points (72 pt = 1 inch), or nil for exact fit-to-image.
    public var pageSizePoints: CGSize? {
        switch self {
        case .autoFit: return nil
        case .a4: return CGSize(width: 595.28, height: 841.89)
        case .letter: return CGSize(width: 612.0, height: 792.0)
        }
    }

    public var displayLabel: String {
        switch self {
        case .autoFit: return "Auto (Pas Gambar)"
        case .a4: return "A4 (Multi-Halaman)"
        case .letter: return "Letter (Multi-Halaman)"
        }
    }
}

public enum OutputMediaKind: String, Sendable {
    case video
    case screenshot

    public var filenamePrefix: String {
        switch self {
        case .video: return "Rekord_Video"
        case .screenshot: return "Rekord_Shot"
        }
    }
}

public enum ExportMediaFormat: Equatable, Sendable {
    case video(ExportFormat)
    case mp4
    case screenshot(ScreenshotFormat)

    public var displayLabel: String {
        switch self {
        case .video(let fmt): return fmt.rawValue
        case .mp4: return "MP4"
        case .screenshot(let fmt): return fmt.rawValue
        }
    }

    public var isImageScreenshot: Bool {
        if case .screenshot = self { return true }
        return false
    }
}

public enum ScreenshotQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case compact = "Compact"
    case balanced = "Balanced"
    case high = "High"

    public var id: String { rawValue }

    public var qualityValue: Int {
        switch self {
        case .compact: return 60
        case .balanced: return 82
        case .high: return 92
        }
    }
}
