import Foundation

public enum ExportFormat: String, CaseIterable, Identifiable, Codable, Sendable {
    case webp = "WebP"
    case gif = "GIF"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .webp: return "webp"
        case .gif: return "gif"
        }
    }

    public var badgeText: String {
        switch self {
        case .webp: return "5–10× smaller size"
        case .gif: return "Universal compatibility"
        }
    }
}

public enum ExportQualityPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case compact = "Compact"
    case balanced = "Balanced"
    case high = "High"

    public var id: String { rawValue }

    public var subtitle: String {
        subtitle(for: .webp)
    }

    public func subtitle(for format: ExportFormat) -> String {
        switch format {
        case .webp:
            switch self {
            case .compact: return "Lossy q=55 • Smallest file"
            case .balanced: return "Lossy q=75 • Crisp & ultra-light"
            case .high: return "Lossy q=90 • Full 24-bit color"
            }
        case .gif:
            switch self {
            case .compact: return "128 colors • Smaller file"
            case .balanced: return "256 colors • Crisp & efficient"
            case .high: return "256 colors • Best gradients"
            }
        }
    }

    public var webpQuality: Int {
        switch self {
        case .compact: return 55
        case .balanced: return 75
        case .high: return 90
        }
    }

    public var maxColors: Int {
        switch self {
        case .compact: return 128
        case .balanced: return 256
        case .high: return 256
        }
    }

    public var statsMode: String {
        switch self {
        case .compact: return "diff"
        case .balanced: return "diff"
        case .high: return "full"
        }
    }

    public var ditherMode: String {
        switch self {
        case .compact: return "bayer:bayer_scale=3"
        case .balanced: return "sierra2_4a"
        case .high: return "floyd_steinberg"
        }
    }
}

public enum ExportScaleMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case logical1x = "1x"
    case native2x = "2x"
    case custom = "Custom"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .logical1x: return "1x (Logical)"
        case .native2x: return "2x (Retina)"
        case .custom: return "Custom Width"
        }
    }
}

public struct ExportOptions: Equatable, Sendable {
    public var format: ExportFormat
    public var fps: Int
    public var scaleMode: ExportScaleMode
    public var customWidth: Int
    public var logicalWidth: Int
    public var nativePixelWidth: Int
    public var quality: ExportQualityPreset
    public var loopForever: Bool
    public var trimRange: TrimRange?
    public var totalDuration: TimeInterval

    public init(
        format: ExportFormat = .webp,
        fps: Int = 15,
        scaleMode: ExportScaleMode = .logical1x,
        customWidth: Int = 800,
        logicalWidth: Int = 800,
        nativePixelWidth: Int = 1600,
        quality: ExportQualityPreset = .balanced,
        loopForever: Bool = true,
        trimRange: TrimRange? = nil,
        totalDuration: TimeInterval = 0
    ) {
        self.format = format
        self.fps = max(1, min(60, fps))
        self.scaleMode = scaleMode
        self.customWidth = max(120, customWidth)
        self.logicalWidth = max(120, logicalWidth)
        self.nativePixelWidth = max(120, nativePixelWidth)
        self.quality = quality
        self.loopForever = loopForever
        self.trimRange = trimRange
        self.totalDuration = max(0, totalDuration)
    }

    /// Effective output pixel width for animated export (always even, never upscaled above native pixels unless custom).
    public var resolvedTargetWidth: Int {
        let raw: Int
        switch scaleMode {
        case .logical1x:
            raw = min(logicalWidth, nativePixelWidth)
        case .native2x:
            raw = nativePixelWidth
        case .custom:
            raw = customWidth
        }
        let clamped = max(64, raw)
        return clamped % 2 == 0 ? clamped : clamped - 1
    }

    public var effectiveDuration: TimeInterval {
        if let trim = trimRange {
            return trim.duration
        }
        return totalDuration
    }
}

public enum ExportError: LocalizedError, Sendable {
    case ffmpegNotFound([String])
    case processFailed(exitCode: Int32, stderr: String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .ffmpegNotFound(let paths):
            return "Bundled ffmpeg binary not found. Searched:\n" + paths.joined(separator: "\n")
        case .processFailed(let code, let stderr):
            let tail = stderr.split(separator: "\n").suffix(6).joined(separator: "\n")
            return "FFmpeg exited with code \(code): \(tail)"
        case .cancelled:
            return "Conversion cancelled."
        }
    }
}

/// Deep module responsible for FFmpeg discovery, Animated WebP / 2-pass GIF conversion,
/// trimmed MP4 export, and real-time progress reporting.
public final class ExportEngine: @unchecked Sendable {
    private let explicitBinaryURL: URL?
    private let lock = NSLock()
    private var runningProcess: Process?

    public init(ffmpegBinaryURL: URL? = nil) {
        self.explicitBinaryURL = ffmpegBinaryURL
    }

    /// Resolves the bundled `ffmpeg` executable, with development fallback to `vendor/ffmpeg/ffmpeg`.
    public func resolveFFmpegURL(bundle: Bundle = .main, workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) throws -> URL {
        var candidates: [URL] = []
        if let explicitBinaryURL {
            candidates.append(explicitBinaryURL)
        }
        if let bundled = bundle.url(forResource: "ffmpeg", withExtension: nil) {
            candidates.append(bundled)
        }
        // Check bundled Contents/Resources/ffmpeg and local vendor/ffmpeg/ffmpeg
        let execDir = bundle.bundleURL
        candidates.append(execDir.appendingPathComponent("Contents/Resources/ffmpeg"))
        candidates.append(workingDirectory.appendingPathComponent("vendor/ffmpeg/ffmpeg"))
        candidates.append(workingDirectory.deletingLastPathComponent().appendingPathComponent("vendor/ffmpeg/ffmpeg"))

        let fm = FileManager.default
        for url in candidates {
            if fm.isExecutableFile(atPath: url.path) {
                return url
            }
        }
        throw ExportError.ffmpegNotFound(candidates.map(\.path))
    }

    /// Pure function generating the FFmpeg CLI arguments for high-quality 2-pass single-graph GIF encoding.
    public static func buildGifArguments(inputURL: URL, outputURL: URL, options: ExportOptions) -> [String] {
        var args: [String] = [
            "-nostdin",
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-progress", "pipe:1",
            "-nostats"
        ]

        if let trim = options.trimRange, !trim.isFullRange(totalDuration: options.totalDuration) {
            args += ["-ss", String(format: "%.3f", trim.start)]
            args += ["-t", String(format: "%.3f", trim.duration)]
        }

        args += ["-i", inputURL.path]

        let targetWidth = options.resolvedTargetWidth
        let baseChain = "fps=\(options.fps),scale=\(targetWidth):-2:flags=lanczos"
        let paletteGen = "palettegen=max_colors=\(options.quality.maxColors):stats_mode=\(options.quality.statsMode)"
        let paletteUse = "paletteuse=dither=\(options.quality.ditherMode):diff_mode=rectangle"
        let filterComplex = "\(baseChain),split[s0][s1];[s0]\(paletteGen)[p];[s1][p]\(paletteUse)"

        args += [
            "-filter_complex", filterComplex,
            "-loop", options.loopForever ? "0" : "-1",
            outputURL.path
        ]
        return args
    }

    /// Pure function generating FFmpeg CLI arguments for Animated WebP encoding (5-10x smaller than GIF).
    public static func buildWebPArguments(inputURL: URL, outputURL: URL, options: ExportOptions) -> [String] {
        var args: [String] = [
            "-nostdin",
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-progress", "pipe:1",
            "-nostats"
        ]

        if let trim = options.trimRange, !trim.isFullRange(totalDuration: options.totalDuration) {
            args += ["-ss", String(format: "%.3f", trim.start)]
            args += ["-t", String(format: "%.3f", trim.duration)]
        }

        args += ["-i", inputURL.path]

        let targetWidth = options.resolvedTargetWidth
        let filter = "fps=\(options.fps),scale=\(targetWidth):-2:flags=lanczos"

        args += [
            "-vf", filter,
            "-c:v", "libwebp_anim",
            "-lossless", "0",
            "-q:v", "\(options.quality.webpQuality)",
            "-compression_level", "4",
            "-preset", "default",
            "-loop", options.loopForever ? "0" : "1",
            "-an",
            outputURL.path
        ]
        return args
    }

    /// Pure function generating FFmpeg CLI arguments for trimmed MP4 export (stream copy when full range, VideoToolbox when trimmed).
    public static func buildMP4Arguments(inputURL: URL, outputURL: URL, trimRange: TrimRange?, totalDuration: TimeInterval) -> [String] {
        var args: [String] = [
            "-nostdin",
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-progress", "pipe:1",
            "-nostats"
        ]

        let needsTrim = trimRange.map { !$0.isFullRange(totalDuration: totalDuration) } ?? false
        if needsTrim, let trim = trimRange {
            args += ["-ss", String(format: "%.3f", trim.start)]
            args += ["-t", String(format: "%.3f", trim.duration)]
            args += ["-i", inputURL.path]
            args += [
                "-c:v", "h264_videotoolbox",
                "-q:v", "65",
                "-pix_fmt", "yuv420p",
                "-movflags", "+faststart",
                outputURL.path
            ]
        } else {
            args += [
                "-i", inputURL.path,
                "-c", "copy",
                "-movflags", "+faststart",
                outputURL.path
            ]
        }
        return args
    }

    /// Parses an FFmpeg `-progress pipe:1` line (e.g., `out_time_us=1500000`) into a 0.0...1.0 fraction.
    public static func parseProgressFraction(line: String, expectedDuration: TimeInterval) -> Double? {
        guard expectedDuration > 0 else { return nil }
        if line.hasPrefix("out_time_us=") {
            let valueStr = line.dropFirst("out_time_us=".count).trimmingCharacters(in: .whitespacesAndNewlines)
            if let micros = Double(valueStr), micros >= 0 {
                return min(0.99, max(0.0, (micros / 1_000_000.0) / expectedDuration))
            }
        } else if line.hasPrefix("progress=end") {
            return 1.0
        }
        return nil
    }

    public func exportAnimation(
        inputURL: URL,
        outputURL: URL,
        options: ExportOptions,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let binaryURL = try resolveFFmpegURL()
        let args = switch options.format {
        case .webp:
            Self.buildWebPArguments(inputURL: inputURL, outputURL: outputURL, options: options)
        case .gif:
            Self.buildGifArguments(inputURL: inputURL, outputURL: outputURL, options: options)
        }
        try await runFFmpeg(
            binaryURL: binaryURL,
            arguments: args,
            expectedDuration: options.effectiveDuration,
            onProgress: onProgress
        )
        return outputURL
    }

    public func exportMP4(
        inputURL: URL,
        outputURL: URL,
        trimRange: TrimRange?,
        totalDuration: TimeInterval,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> URL {
        let binaryURL = try resolveFFmpegURL()
        let args = Self.buildMP4Arguments(
            inputURL: inputURL,
            outputURL: outputURL,
            trimRange: trimRange,
            totalDuration: totalDuration
        )
        let duration = trimRange?.duration ?? totalDuration
        try await runFFmpeg(
            binaryURL: binaryURL,
            arguments: args,
            expectedDuration: duration,
            onProgress: onProgress
        )
        return outputURL
    }

    public func cancel() {
        lock.lock()
        let proc = runningProcess
        lock.unlock()
        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    private final class PipeState: @unchecked Sendable {
        private let lock = NSLock()
        private var stderrData = Data()
        private var stdoutPartial = ""

        func appendStdout(_ chunk: String) -> [String] {
            lock.lock()
            defer { lock.unlock() }
            stdoutPartial += chunk
            let lines = stdoutPartial.components(separatedBy: .newlines)
            stdoutPartial = lines.last ?? ""
            return Array(lines.dropLast())
        }

        func appendStderr(_ data: Data) {
            lock.lock()
            defer { lock.unlock() }
            stderrData.append(data)
        }

        func finishStderr(remaining: Data) -> String {
            lock.lock()
            defer { lock.unlock() }
            stderrData.append(remaining)
            return String(data: stderrData, encoding: .utf8) ?? ""
        }
    }

    private func runFFmpeg(
        binaryURL: URL,
        arguments: [String],
        expectedDuration: TimeInterval,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = binaryURL
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe

            let pipeState = PipeState()

            stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                let completeLines = pipeState.appendStdout(chunk)
                for line in completeLines {
                    if let progress = Self.parseProgressFraction(line: line, expectedDuration: expectedDuration) {
                        onProgress?(progress)
                    }
                }
            }

            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                pipeState.appendStderr(data)
            }

            process.terminationHandler = { [weak self] proc in
                stdoutPipe.fileHandleForReading.readabilityHandler = nil
                stderrPipe.fileHandleForReading.readabilityHandler = nil

                let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrText = pipeState.finishStderr(remaining: remainingErr)

                self?.lock.lock()
                if self?.runningProcess === proc {
                    self?.runningProcess = nil
                }
                self?.lock.unlock()

                if proc.terminationReason == .uncaughtSignal {
                    continuation.resume(throwing: ExportError.cancelled)
                } else if proc.terminationStatus == 0 {
                    onProgress?(1.0)
                    continuation.resume()
                } else {
                    continuation.resume(throwing: ExportError.processFailed(exitCode: proc.terminationStatus, stderr: stderrText))
                }
            }

            self.lock.lock()
            self.runningProcess = process
            self.lock.unlock()

            do {
                try process.run()
            } catch {
                self.lock.lock()
                self.runningProcess = nil
                self.lock.unlock()
                continuation.resume(throwing: error)
            }
        }
    }
}
