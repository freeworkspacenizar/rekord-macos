import Foundation

/// Deep module persisting Rekord preferences and generating deterministic output file paths.
public final class AppSettings: ObservableObject {
    private enum Keys {
        static let quickExportEnabled = "quickExportEnabled"
        static let quickExportScreenshotEnabled = "quickExportScreenshotEnabled"
        static let outputDirectoryPath = "outputDirectoryPath"
        static let hasMigratedDefaultOutputDirectoryToDocuments = "hasMigratedDefaultOutputDirectoryToDocuments"
        static let autoCopyToClipboard = "autoCopyToClipboard"
        static let defaultFormat = "defaultFormat"
        static let defaultFPS = "defaultFPS"
        static let defaultScaleMode = "defaultScaleMode"
        static let defaultCustomWidth = "defaultCustomWidth"
        static let defaultQuality = "defaultQuality"
        static let defaultLoopForever = "defaultLoopForever"
        static let countdownSeconds = "countdownSeconds"
        static let showCursor = "showCursor"
        static let highlightClicks = "highlightClicks"
        static let allowPanDuringRecording = "allowPanDuringRecording"
        static let hasPromptedInitialAccessibility = "hasPromptedInitialAccessibility"

        static let defaultScreenshotFormat = "defaultScreenshotFormat"
        static let defaultScreenshotScaleMode = "defaultScreenshotScaleMode"
        static let defaultScreenshotCustomWidth = "defaultScreenshotCustomWidth"
        static let defaultScreenshotQuality = "defaultScreenshotQuality"
        static let defaultScreenshotLosslessWebP = "defaultScreenshotLosslessWebP"
        static let defaultPDFPageSize = "defaultPDFPageSize"
        static let windowCaptureIncludeShadow = "windowCaptureIncludeShadow"
        static let playScreenshotSound = "playScreenshotSound"
    }

    private let defaults: UserDefaults

    @Published public var quickExportEnabled: Bool {
        didSet { defaults.set(quickExportEnabled, forKey: Keys.quickExportEnabled) }
    }

    @Published public var quickExportScreenshotEnabled: Bool {
        didSet { defaults.set(quickExportScreenshotEnabled, forKey: Keys.quickExportScreenshotEnabled) }
    }

    @Published public var outputDirectoryPath: String {
        didSet { defaults.set(outputDirectoryPath, forKey: Keys.outputDirectoryPath) }
    }

    @Published public var autoCopyToClipboard: Bool {
        didSet { defaults.set(autoCopyToClipboard, forKey: Keys.autoCopyToClipboard) }
    }

    @Published public var defaultFormat: ExportFormat {
        didSet { defaults.set(defaultFormat.rawValue, forKey: Keys.defaultFormat) }
    }

    @Published public var defaultFPS: Int {
        didSet { defaults.set(defaultFPS, forKey: Keys.defaultFPS) }
    }

    @Published public var defaultScaleMode: ExportScaleMode {
        didSet { defaults.set(defaultScaleMode.rawValue, forKey: Keys.defaultScaleMode) }
    }

    @Published public var defaultCustomWidth: Int {
        didSet { defaults.set(defaultCustomWidth, forKey: Keys.defaultCustomWidth) }
    }

    @Published public var defaultQuality: ExportQualityPreset {
        didSet { defaults.set(defaultQuality.rawValue, forKey: Keys.defaultQuality) }
    }

    @Published public var defaultLoopForever: Bool {
        didSet { defaults.set(defaultLoopForever, forKey: Keys.defaultLoopForever) }
    }

    /// 0 = Off, 3 = 3-second countdown
    @Published public var countdownSeconds: Int {
        didSet { defaults.set(countdownSeconds, forKey: Keys.countdownSeconds) }
    }

    @Published public var showCursor: Bool {
        didSet { defaults.set(showCursor, forKey: Keys.showCursor) }
    }

    @Published public var highlightClicks: Bool {
        didSet { defaults.set(highlightClicks, forKey: Keys.highlightClicks) }
    }

    @Published public var allowPanDuringRecording: Bool {
        didSet { defaults.set(allowPanDuringRecording, forKey: Keys.allowPanDuringRecording) }
    }

    @Published public var defaultScreenshotFormat: ScreenshotFormat {
        didSet { defaults.set(defaultScreenshotFormat.rawValue, forKey: Keys.defaultScreenshotFormat) }
    }

    @Published public var defaultScreenshotScaleMode: ExportScaleMode {
        didSet { defaults.set(defaultScreenshotScaleMode.rawValue, forKey: Keys.defaultScreenshotScaleMode) }
    }

    @Published public var defaultScreenshotCustomWidth: Int {
        didSet { defaults.set(defaultScreenshotCustomWidth, forKey: Keys.defaultScreenshotCustomWidth) }
    }

    @Published public var defaultScreenshotQuality: Int {
        didSet { defaults.set(defaultScreenshotQuality, forKey: Keys.defaultScreenshotQuality) }
    }

    @Published public var defaultScreenshotLosslessWebP: Bool {
        didSet { defaults.set(defaultScreenshotLosslessWebP, forKey: Keys.defaultScreenshotLosslessWebP) }
    }

    @Published public var defaultPDFPageSize: PDFPageSizePreset {
        didSet { defaults.set(defaultPDFPageSize.rawValue, forKey: Keys.defaultPDFPageSize) }
    }

    @Published public var windowCaptureIncludeShadow: Bool {
        didSet { defaults.set(windowCaptureIncludeShadow, forKey: Keys.windowCaptureIncludeShadow) }
    }

    @Published public var playScreenshotSound: Bool {
        didSet { defaults.set(playScreenshotSound, forKey: Keys.playScreenshotSound) }
    }

    public var hasPromptedInitialAccessibility: Bool {
        get { defaults.bool(forKey: Keys.hasPromptedInitialAccessibility) }
        set { defaults.set(newValue, forKey: Keys.hasPromptedInitialAccessibility) }
    }

    public static var legacyDefaultOutputDirectoryURL: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent("Rekord", isDirectory: true)
    }

    public static var defaultOutputDirectoryURL: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents")
        return documents.appendingPathComponent("Rekord", isDirectory: true)
    }

    public var outputDirectoryURL: URL {
        URL(fileURLWithPath: outputDirectoryPath, isDirectory: true)
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.quickExportEnabled = defaults.object(forKey: Keys.quickExportEnabled) as? Bool ?? false
        self.quickExportScreenshotEnabled = defaults.object(forKey: Keys.quickExportScreenshotEnabled) as? Bool ?? false

        let resolvedOutputPath: String
        let storedPath = defaults.string(forKey: Keys.outputDirectoryPath)
        let migratedAlready = defaults.bool(forKey: Keys.hasMigratedDefaultOutputDirectoryToDocuments)
        if !migratedAlready {
            if storedPath == nil || storedPath == Self.legacyDefaultOutputDirectoryURL.path {
                resolvedOutputPath = Self.defaultOutputDirectoryURL.path
                defaults.set(resolvedOutputPath, forKey: Keys.outputDirectoryPath)
            } else {
                resolvedOutputPath = storedPath!
            }
            defaults.set(true, forKey: Keys.hasMigratedDefaultOutputDirectoryToDocuments)
        } else {
            resolvedOutputPath = storedPath ?? Self.defaultOutputDirectoryURL.path
        }
        self.outputDirectoryPath = resolvedOutputPath

        self.autoCopyToClipboard = defaults.object(forKey: Keys.autoCopyToClipboard) as? Bool ?? true

        if let rawFormat = defaults.string(forKey: Keys.defaultFormat),
           let parsedFormat = ExportFormat(rawValue: rawFormat) {
            self.defaultFormat = parsedFormat
        } else {
            self.defaultFormat = .webp
        }

        self.defaultFPS = defaults.object(forKey: Keys.defaultFPS) as? Int ?? 15

        if let rawScale = defaults.string(forKey: Keys.defaultScaleMode),
           let parsedScale = ExportScaleMode(rawValue: rawScale) {
            self.defaultScaleMode = parsedScale
        } else {
            self.defaultScaleMode = .logical1x
        }

        self.defaultCustomWidth = defaults.object(forKey: Keys.defaultCustomWidth) as? Int ?? 800

        if let rawQuality = defaults.string(forKey: Keys.defaultQuality),
           let parsedQuality = ExportQualityPreset(rawValue: rawQuality) {
            self.defaultQuality = parsedQuality
        } else {
            self.defaultQuality = .balanced
        }

        self.defaultLoopForever = defaults.object(forKey: Keys.defaultLoopForever) as? Bool ?? true
        self.countdownSeconds = defaults.object(forKey: Keys.countdownSeconds) as? Int ?? 0
        self.showCursor = defaults.object(forKey: Keys.showCursor) as? Bool ?? true
        self.highlightClicks = defaults.object(forKey: Keys.highlightClicks) as? Bool ?? true
        self.allowPanDuringRecording = defaults.object(forKey: Keys.allowPanDuringRecording) as? Bool ?? true

        if let rawShotFmt = defaults.string(forKey: Keys.defaultScreenshotFormat),
           let parsedShotFmt = ScreenshotFormat(rawValue: rawShotFmt) {
            self.defaultScreenshotFormat = parsedShotFmt
        } else {
            self.defaultScreenshotFormat = .png
        }

        if let rawShotScale = defaults.string(forKey: Keys.defaultScreenshotScaleMode),
           let parsedShotScale = ExportScaleMode(rawValue: rawShotScale) {
            self.defaultScreenshotScaleMode = parsedShotScale
        } else {
            self.defaultScreenshotScaleMode = .native2x
        }

        self.defaultScreenshotCustomWidth = defaults.object(forKey: Keys.defaultScreenshotCustomWidth) as? Int ?? 1440
        let rawShotQuality = defaults.object(forKey: Keys.defaultScreenshotQuality) as? Int ?? 82
        self.defaultScreenshotQuality = min(100, max(1, rawShotQuality))
        self.defaultScreenshotLosslessWebP = defaults.object(forKey: Keys.defaultScreenshotLosslessWebP) as? Bool ?? false

        if let rawPDF = defaults.string(forKey: Keys.defaultPDFPageSize),
           let parsedPDF = PDFPageSizePreset(rawValue: rawPDF) {
            self.defaultPDFPageSize = parsedPDF
        } else {
            self.defaultPDFPageSize = .autoFit
        }

        self.windowCaptureIncludeShadow = defaults.object(forKey: Keys.windowCaptureIncludeShadow) as? Bool ?? true
        self.playScreenshotSound = defaults.object(forKey: Keys.playScreenshotSound) as? Bool ?? true
    }

    /// Ensures the output folder exists and returns a timestamped unique file URL.
    public func makeOutputFileURL(
        kind: OutputMediaKind = .video,
        fileExtension: String,
        date: Date = Date()
    ) throws -> URL {
        let dir = outputDirectoryURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "\(kind.filenamePrefix)_\(formatter.string(from: date))"
        var candidate = dir.appendingPathComponent("\(base).\(fileExtension)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)_\(suffix).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }
}
