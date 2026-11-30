import Foundation

/// Deep module persisting Rekord preferences and generating deterministic output file paths.
public final class AppSettings: ObservableObject {
    private enum Keys {
        static let quickExportEnabled = "quickExportEnabled"
        static let outputDirectoryPath = "outputDirectoryPath"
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
    }

    private let defaults: UserDefaults

    @Published public var quickExportEnabled: Bool {
        didSet { defaults.set(quickExportEnabled, forKey: Keys.quickExportEnabled) }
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

    public var hasPromptedInitialAccessibility: Bool {
        get { defaults.bool(forKey: Keys.hasPromptedInitialAccessibility) }
        set { defaults.set(newValue, forKey: Keys.hasPromptedInitialAccessibility) }
    }

    public static var defaultOutputDirectoryURL: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies")
        return movies.appendingPathComponent("Rekord", isDirectory: true)
    }

    public var outputDirectoryURL: URL {
        URL(fileURLWithPath: outputDirectoryPath, isDirectory: true)
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        self.quickExportEnabled = defaults.object(forKey: Keys.quickExportEnabled) as? Bool ?? false
        self.outputDirectoryPath = defaults.string(forKey: Keys.outputDirectoryPath) ?? Self.defaultOutputDirectoryURL.path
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
    }

    /// Ensures the output folder exists and returns a timestamped unique file URL.
    public func makeOutputFileURL(fileExtension: String, date: Date = Date()) throws -> URL {
        let dir = outputDirectoryURL
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "Rekord_\(formatter.string(from: date))"
        var candidate = dir.appendingPathComponent("\(base).\(fileExtension)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(base)_\(suffix).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }
}
