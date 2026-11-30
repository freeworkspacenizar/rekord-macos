import Foundation
import CoreGraphics
import CoreMedia
import ImageIO
import RekordCore

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) throws {
    if !condition() {
        throw TestFailure(description: "\(file):\(line): \(message)")
    }
}

private func runTest(_ name: String, body: () async throws -> Void) async -> Bool {
    do {
        try await body()
        print("  PASS  \(name)")
        return true
    } catch {
        print("  FAIL  \(name) -> \(error)")
        return false
    }
}

@main
struct RekordTestRunner {
    static func main() async {
        print("Running RekordCore test suite...")
        var passed = 0
        var failed = 0

        let cases: [(String, () async throws -> Void)] = [
            ("Even pixel dimension aligns odd values down", {
                try expect(CaptureGeometry.evenPixelDimension(801.9) == 800, "801.9 -> 800")
                try expect(CaptureGeometry.evenPixelDimension(800.0) == 800, "800.0 -> 800")
                try expect(CaptureGeometry.evenPixelDimension(1.0) == 2, "1.0 -> 2")
            }),
            ("ScreenCaptureKit sourceRect flips Y-axis from AppKit origin", {
                let appKitRect = CGRect(x: 50, y: 100, width: 400, height: 300)
                let scRect = CaptureGeometry.screenCaptureSourceRect(
                    appKitLocalRect: appKitRect,
                    displaySizePoints: CGSize(width: 1440, height: 1000)
                )
                try expect(scRect == CGRect(x: 50, y: 600, width: 400, height: 300), "got \(scRect)")
            }),
            ("Apply 16:9 aspect ratio clamps inside bounds", {
                let bounds = CGRect(x: 0, y: 0, width: 1280, height: 800)
                let initial = CGRect(x: 200, y: 200, width: 640, height: 640)
                let result = CaptureGeometry.applyAspectRatio(.ratio16x9, to: initial, within: bounds)
                try expect(abs((result.width / result.height) - (16.0 / 9.0)) < 0.02, "ratio mismatch \(result)")
                try expect(bounds.contains(result), "outside bounds \(result)")
            }),
            ("Resize works for both free and aspect-locked modes", {
                let bounds = CGRect(x: 0, y: 0, width: 1440, height: 900)
                let initial = CGRect(x: 200, y: 200, width: 400, height: 400)

                let freeResized = CaptureGeometry.resize(
                    rect: initial,
                    handle: .bottomRight,
                    delta: CGSize(width: 100, height: -50),
                    aspectRatio: .free,
                    within: bounds
                )
                try expect(abs(freeResized.width - 500) <= 1, "free width \(freeResized)")
                try expect(abs(freeResized.height - 450) <= 1, "free height \(freeResized)")

                let squareResized = CaptureGeometry.resize(
                    rect: initial,
                    handle: .topRight,
                    delta: CGSize(width: 100, height: 20),
                    aspectRatio: .ratio1x1,
                    within: bounds
                )
                try expect(abs(squareResized.width - squareResized.height) <= 1, "square \(squareResized)")
            }),
            ("Pan locks dimensions and clamps inside display edge", {
                let bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
                let initial = CGRect(x: 700, y: 500, width: 250, height: 200)
                let panned = CaptureGeometry.pan(rect: initial, by: CGSize(width: 300, height: 300), within: bounds)
                try expect(panned.size == initial.size, "size changed")
                try expect(panned.maxX == 1000 && panned.maxY == 800, "not clamped \(panned)")
            }),
            ("RecordingTimeline removes paused gaps contiguously", {
                var timeline = RecordingTimeline()
                let t0 = CMTime(seconds: 10.0, preferredTimescale: 600)
                let t1 = CMTime(seconds: 11.0, preferredTimescale: 600)
                let tPause1 = CMTime(seconds: 11.5, preferredTimescale: 600)
                let tPause2 = CMTime(seconds: 14.0, preferredTimescale: 600)
                let tResume = CMTime(seconds: 15.0, preferredTimescale: 600)
                let tAfter = CMTime(seconds: 16.0, preferredTimescale: 600)

                try expect(abs(CMTimeGetSeconds(timeline.processFramePTS(t0)!) - 0.0) < 0.001, "t0")
                try expect(abs(CMTimeGetSeconds(timeline.processFramePTS(t1)!) - 1.0) < 0.001, "t1")

                timeline.pause()
                try expect(timeline.processFramePTS(tPause1) == nil, "pause1 nil")
                try expect(timeline.processFramePTS(tPause2) == nil, "pause2 nil")

                timeline.resume()
                try expect(abs(CMTimeGetSeconds(timeline.processFramePTS(tResume)!) - 1.5) < 0.001, "resume")
                try expect(abs(CMTimeGetSeconds(timeline.processFramePTS(tAfter)!) - 2.5) < 0.001, "after")
                try expect(abs(timeline.recordedDurationSeconds - 2.5) < 0.001, "recordedDuration")
            }),
            ("Duration formatting produces MM:SS and MM:SS.d", {
                try expect(RecordingTimeline.formatDuration(65.4) == "01:05", "MM:SS")
                try expect(RecordingTimeline.formatDuration(65.4, includeTenths: true) == "01:05.4", "MM:SS.d")
            }),
            ("GIF CLI arguments include 2-pass palettegen/paletteuse and trim", {
                let input = URL(fileURLWithPath: "/tmp/in.mov")
                let output = URL(fileURLWithPath: "/tmp/out.gif")
                let trim = TrimRange(start: 1.5, end: 4.5, totalDuration: 8.0)
                let options = ExportOptions(
                    fps: 20,
                    scaleMode: .logical1x,
                    logicalWidth: 641,
                    nativePixelWidth: 1282,
                    quality: .balanced,
                    loopForever: true,
                    trimRange: trim,
                    totalDuration: 8.0
                )

                let args = ExportEngine.buildGifArguments(inputURL: input, outputURL: output, options: options)
                try expect(args.contains("-ss") && args.contains("1.500"), "trim start")
                try expect(args.contains("-t") && args.contains("3.000"), "trim dur")
                try expect(args.contains("-loop") && args.contains("0"), "loop forever")

                guard let filterIdx = args.firstIndex(of: "-filter_complex") else {
                    throw TestFailure(description: "missing -filter_complex")
                }
                let filter = args[filterIdx + 1]
                try expect(filter.contains("fps=20,scale=640:-2:flags=lanczos"), "scale \(filter)")
                try expect(filter.contains("palettegen=max_colors=256:stats_mode=diff"), "palettegen")
                try expect(filter.contains("paletteuse=dither=sierra2_4a:diff_mode=rectangle"), "paletteuse")
            }),
            ("Progress line parser computes 0..1 fraction", {
                let p = ExportEngine.parseProgressFraction(line: "out_time_us=2500000", expectedDuration: 5.0)
                try expect(p != nil && abs(p! - 0.5) < 0.001, "progress 0.5")
                try expect(ExportEngine.parseProgressFraction(line: "progress=end", expectedDuration: 5.0) == 1.0, "progress end")
                try expect(ExportEngine.parseProgressFraction(line: "frame=12", expectedDuration: 5.0) == nil, "ignore frame")
            }),
            ("WebP CLI arguments include libwebp_anim and quality preset", {
                let input = URL(fileURLWithPath: "/tmp/in.mov")
                let output = URL(fileURLWithPath: "/tmp/out.webp")
                let options = ExportOptions(
                    format: .webp,
                    fps: 15,
                    scaleMode: .logical1x,
                    logicalWidth: 640,
                    nativePixelWidth: 1280,
                    quality: .balanced,
                    loopForever: true,
                    totalDuration: 3.0
                )
                let args = ExportEngine.buildWebPArguments(inputURL: input, outputURL: output, options: options)
                try expect(args.contains("libwebp_anim"), "missing libwebp_anim")
                try expect(args.contains("-q:v") && args.contains("75"), "missing q=75")
                try expect(args.contains("-loop") && args.contains("0"), "missing loop 0")
            }),
            ("End-to-end GIF and WebP conversion using compiled minimal FFmpeg binary", {
                let workspaceRoot = URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .deletingLastPathComponent()
                let ffmpegURL = workspaceRoot.appendingPathComponent("vendor/ffmpeg/ffmpeg")
                try expect(FileManager.default.isExecutableFile(atPath: ffmpegURL.path), "missing \(ffmpegURL.path)")

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordTests-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let sampleVideo = tempDir.appendingPathComponent("sample.mp4")
                let outputGif = tempDir.appendingPathComponent("output.gif")
                let outputWebP = tempDir.appendingPathComponent("output.webp")

                let gen = Process()
                gen.executableURL = ffmpegURL
                gen.standardInput = FileHandle.nullDevice
                gen.arguments = [
                    "-nostdin", "-y", "-hide_banner", "-loglevel", "error",
                    "-f", "lavfi", "-i", "testsrc2=size=640x360:rate=30:duration=1.5",
                    "-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p",
                    sampleVideo.path
                ]
                try gen.run()
                gen.waitUntilExit()
                try expect(gen.terminationStatus == 0, "sample mp4 generation failed")

                let engine = ExportEngine(ffmpegBinaryURL: ffmpegURL)
                let trim = TrimRange(start: 0.2, end: 1.2, totalDuration: 1.5)

                final class ProgressTracker: @unchecked Sendable {
                    private let lock = NSLock()
                    var maxProgress: Double = 0
                    func record(_ p: Double) {
                        lock.lock()
                        maxProgress = max(maxProgress, p)
                        lock.unlock()
                    }
                }
                let gifTracker = ProgressTracker()
                let gifOpts = ExportOptions(
                    format: .gif,
                    fps: 15,
                    scaleMode: .logical1x,
                    logicalWidth: 320,
                    nativePixelWidth: 640,
                    quality: .balanced,
                    loopForever: true,
                    trimRange: trim,
                    totalDuration: 1.5
                )
                let gifURL = try await engine.exportAnimation(inputURL: sampleVideo, outputURL: outputGif, options: gifOpts) { p in
                    gifTracker.record(p)
                }
                let gifData = try Data(contentsOf: gifURL)
                try expect(gifData.count > 500, "gif too small: \(gifData.count)")
                try expect(String(data: gifData.prefix(6), encoding: .ascii) == "GIF89a", "invalid gif header")
                try expect(gifTracker.maxProgress >= 0.99, "gif progress incomplete")

                let webpTracker = ProgressTracker()
                let webpOpts = ExportOptions(
                    format: .webp,
                    fps: 15,
                    scaleMode: .logical1x,
                    logicalWidth: 320,
                    nativePixelWidth: 640,
                    quality: .balanced,
                    loopForever: true,
                    trimRange: trim,
                    totalDuration: 1.5
                )
                let webpURL = try await engine.exportAnimation(inputURL: sampleVideo, outputURL: outputWebP, options: webpOpts) { p in
                    webpTracker.record(p)
                }
                let webpData = try Data(contentsOf: webpURL)
                try expect(webpData.count > 500, "webp too small: \(webpData.count)")
                try expect(String(data: webpData.prefix(4), encoding: .ascii) == "RIFF", "invalid webp RIFF header")
                try expect(String(data: webpData.subdata(in: 8..<12), encoding: .ascii) == "WEBP", "invalid webp WEBP tag")
                try expect(webpData.count < gifData.count, "expected webp (\(webpData.count)) smaller than gif (\(gifData.count))")
                try expect(webpTracker.maxProgress >= 0.99, "webp progress incomplete")
            }),
            ("Settings persist and generate unique collision-free filenames", {
                let suiteName = "com.rekord.tests.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suiteName) else {
                    throw TestFailure(description: "failed to create UserDefaults suite")
                }
                defer { defaults.removePersistentDomain(forName: suiteName) }

                let tempOut = FileManager.default.temporaryDirectory.appendingPathComponent("RekordOut-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: tempOut) }

                let settings = AppSettings(defaults: defaults)
                settings.quickExportEnabled = true
                settings.defaultFPS = 24
                settings.countdownSeconds = 3
                settings.outputDirectoryPath = tempOut.path

                let reloaded = AppSettings(defaults: defaults)
                try expect(reloaded.quickExportEnabled == true, "quickExportEnabled")
                try expect(reloaded.defaultFPS == 24, "defaultFPS")
                try expect(reloaded.countdownSeconds == 3, "countdownSeconds")

                let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
                let first = try reloaded.makeOutputFileURL(kind: .video, fileExtension: "gif", date: fixedDate)
                try Data("x".utf8).write(to: first)
                let second = try reloaded.makeOutputFileURL(kind: .video, fileExtension: "gif", date: fixedDate)
                try expect(first.lastPathComponent.hasPrefix("Rekord_Video_"), "video prefix \(first.lastPathComponent)")
                try expect(first.lastPathComponent != second.lastPathComponent, "collision")
                try expect(second.lastPathComponent.hasSuffix("_2.gif"), "suffix _2")

                let shot1 = try reloaded.makeOutputFileURL(kind: .screenshot, fileExtension: "png", date: fixedDate)
                try Data("x".utf8).write(to: shot1)
                let shot2 = try reloaded.makeOutputFileURL(kind: .screenshot, fileExtension: "png", date: fixedDate)
                try expect(shot1.lastPathComponent.hasPrefix("Rekord_Shot_"), "shot prefix \(shot1.lastPathComponent)")
                try expect(shot2.lastPathComponent.hasSuffix("_2.png"), "shot suffix _2")
            }),
            ("Output directory defaults to Documents/Rekord, migrates legacy Movies/Rekord once, and preserves custom folders", {
                try expect(AppSettings.defaultOutputDirectoryURL.path.hasSuffix("/Documents/Rekord"), "default path \(AppSettings.defaultOutputDirectoryURL.path)")
                try expect(AppSettings.legacyDefaultOutputDirectoryURL.path.hasSuffix("/Movies/Rekord"), "legacy path \(AppSettings.legacyDefaultOutputDirectoryURL.path)")

                // 1. Legacy Movies/Rekord migrates once to Documents/Rekord
                let legacySuite = "com.rekord.tests.legacy.\(UUID().uuidString)"
                guard let legacyDefaults = UserDefaults(suiteName: legacySuite) else {
                    throw TestFailure(description: "failed to create legacy suite")
                }
                defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
                legacyDefaults.set(AppSettings.legacyDefaultOutputDirectoryURL.path, forKey: "outputDirectoryPath")

                let migrated = AppSettings(defaults: legacyDefaults)
                try expect(migrated.outputDirectoryPath == AppSettings.defaultOutputDirectoryURL.path, "expected migration to Documents/Rekord, got \(migrated.outputDirectoryPath)")

                // 2. Custom directory is preserved untouched
                let customSuite = "com.rekord.tests.custom.\(UUID().uuidString)"
                guard let customDefaults = UserDefaults(suiteName: customSuite) else {
                    throw TestFailure(description: "failed to create custom suite")
                }
                defer { customDefaults.removePersistentDomain(forName: customSuite) }
                let customPath = "/tmp/MyCustomRekordFolder"
                customDefaults.set(customPath, forKey: "outputDirectoryPath")

                let preserved = AppSettings(defaults: customDefaults)
                try expect(preserved.outputDirectoryPath == customPath, "expected custom path preserved, got \(preserved.outputDirectoryPath)")
            }),
            ("Screenshot settings have expected defaults and persist across reloads", {
                let suiteName = "com.rekord.tests.shot.\(UUID().uuidString)"
                guard let defaults = UserDefaults(suiteName: suiteName) else {
                    throw TestFailure(description: "failed to create screenshot settings suite")
                }
                defer { defaults.removePersistentDomain(forName: suiteName) }

                let settings = AppSettings(defaults: defaults)
                try expect(settings.quickExportScreenshotEnabled == false, "default quickExportScreenshotEnabled")
                try expect(settings.defaultScreenshotFormat == .png, "default screenshot format")
                try expect(settings.defaultScreenshotScaleMode == .native2x, "default screenshot scale")
                try expect(settings.defaultScreenshotCustomWidth == 1440, "default screenshot custom width")
                try expect(settings.defaultScreenshotQuality == 82, "default screenshot quality")
                try expect(settings.defaultScreenshotLosslessWebP == false, "default lossless webp")
                try expect(settings.defaultPDFPageSize == .autoFit, "default PDF page size")
                try expect(settings.windowCaptureIncludeShadow == true, "default window shadow")
                try expect(settings.playScreenshotSound == true, "default shutter sound")

                try expect(ScreenshotFormat.avif.maxQuality == 99, "avif maxQuality")
                try expect(ScreenshotFormat.jpg.maxQuality == 100, "jpg maxQuality")
                try expect(ScreenshotFormat.webp.supportsLosslessToggle == true, "webp lossless toggle")
                try expect(ScreenshotFormat.avif.supportsLosslessToggle == false, "avif lossless toggle")

                settings.quickExportScreenshotEnabled = true
                settings.defaultScreenshotFormat = .avif
                settings.defaultScreenshotScaleMode = .custom
                settings.defaultScreenshotCustomWidth = 1920
                settings.defaultScreenshotQuality = 90
                settings.defaultScreenshotLosslessWebP = true
                settings.defaultPDFPageSize = .a4
                settings.windowCaptureIncludeShadow = false
                settings.playScreenshotSound = false

                let reloaded = AppSettings(defaults: defaults)
                try expect(reloaded.quickExportScreenshotEnabled == true, "reload quickExportScreenshotEnabled")
                try expect(reloaded.defaultScreenshotFormat == .avif, "reload format")
                try expect(reloaded.defaultScreenshotScaleMode == .custom, "reload scale")
                try expect(reloaded.defaultScreenshotCustomWidth == 1920, "reload custom width")
                try expect(reloaded.defaultScreenshotQuality == 90, "reload quality")
                try expect(reloaded.defaultScreenshotLosslessWebP == true, "reload lossless webp")
                try expect(reloaded.defaultPDFPageSize == .a4, "reload pdf page size")
                try expect(reloaded.windowCaptureIncludeShadow == false, "reload window shadow")
                try expect(reloaded.playScreenshotSound == false, "reload shutter sound")
            }),
            ("ScreenshotExportEngine exports PNG and flattens alpha cleanly to JPG with odd dimensions", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                let w = 321, h = 203
                guard let ctx = CGContext(
                    data: nil, width: w, height: h,
                    bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else {
                    throw TestFailure(description: "failed to create test CGContext")
                }
                ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1.0)
                ctx.fill(CGRect(x: 40, y: 30, width: 240, height: 140))
                guard let testImage = ctx.makeImage() else {
                    throw TestFailure(description: "failed to make test CGImage")
                }

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordShotTests-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let engine = ScreenshotExportEngine()

                // PNG lossless preserving exact odd dimensions
                let pngURL = tempDir.appendingPathComponent("shot.png")
                let pngOpts = ScreenshotExportOptions(
                    format: .png, scaleMode: .native2x, logicalWidth: 160, nativePixelWidth: w
                )
                let pngRes = try await engine.export(
                    image: testImage, logicalSize: CGSize(width: 160.5, height: 101.5),
                    displayScaleFactor: 2.0, outputURL: pngURL, options: pngOpts
                )
                let pngData = try Data(contentsOf: pngRes.url)
                try expect(pngData.prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]), "invalid PNG signature")
                try expect(Int(pngRes.outputPixelSize.width) == w && Int(pngRes.outputPixelSize.height) == h, "PNG odd dims \(pngRes.outputPixelSize)")

                // JPG flattening transparent border to white + preserving odd dimensions
                let jpgURL = tempDir.appendingPathComponent("shot.jpg")
                let jpgOpts = ScreenshotExportOptions(
                    format: .jpg, scaleMode: .native2x, logicalWidth: 160, nativePixelWidth: w, quality: 88
                )
                let jpgRes = try await engine.export(
                    image: testImage, logicalSize: CGSize(width: 160.5, height: 101.5),
                    displayScaleFactor: 2.0, outputURL: jpgURL, options: jpgOpts
                )
                let jpgData = try Data(contentsOf: jpgRes.url)
                try expect(jpgData.prefix(2) == Data([0xFF, 0xD8]), "invalid JPEG signature")
                guard let src = CGImageSourceCreateWithURL(jpgRes.url as CFURL, nil),
                      let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                    throw TestFailure(description: "failed to decode exported JPG")
                }
                try expect(decoded.width == w && decoded.height == h, "JPG odd dims \(decoded.width)x\(decoded.height)")

                // Sample corner pixel (0,0) — must be flattened near-white, not black
                var pixel = [UInt8](repeating: 0, count: 4)
                guard let sampleCtx = CGContext(
                    data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "sample ctx") }
                sampleCtx.draw(decoded, in: CGRect(x: 0, y: -(h - 1), width: w, height: h))
                try expect(pixel[0] > 240 && pixel[1] > 240 && pixel[2] > 240, "expected white corner, got RGB(\(pixel[0]),\(pixel[1]),\(pixel[2]))")
            }),
            ("ScreenshotExportEngine exports AVIF across quality boundaries (1, 82, 100 clamped to 99)", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                guard let ctx = CGContext(
                    data: nil, width: 160, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "ctx") }
                ctx.setFillColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 0.9)
                ctx.fill(CGRect(x: 10, y: 10, width: 140, height: 80))
                let img = ctx.makeImage()!

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordAvifTests-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let engine = ScreenshotExportEngine()
                for q in [1, 82, 100] {
                    let outURL = tempDir.appendingPathComponent("shot_q\(q).avif")
                    let opts = ScreenshotExportOptions(
                        format: .avif, scaleMode: .native2x, logicalWidth: 80, nativePixelWidth: 160, quality: q
                    )
                    let res = try await engine.export(
                        image: img, logicalSize: CGSize(width: 80, height: 50),
                        displayScaleFactor: 2.0, outputURL: outURL, options: opts
                    )
                    let data = try Data(contentsOf: res.url)
                    try expect(data.count > 100, "AVIF q=\(q) too small: \(data.count)")
                    try expect(String(data: data.subdata(in: 4..<8), encoding: .ascii) == "ftyp", "AVIF q=\(q) missing ftyp box")
                    guard let src = CGImageSourceCreateWithURL(res.url as CFURL, nil),
                          let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                        throw TestFailure(description: "AVIF q=\(q) failed decode")
                    }
                    try expect(decoded.width == 160 && decoded.height == 100, "AVIF q=\(q) dims")
                }
            }),
            ("ScreenshotExportEngine exports WebP lossy/lossless and guards >16383 px height", {
                let workspaceRoot = URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent()
                let ffmpegURL = workspaceRoot.appendingPathComponent("vendor/ffmpeg/ffmpeg")
                let engine = ScreenshotExportEngine(ffmpegBinaryURL: ffmpegURL)

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordWebPTests-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                guard let ctx = CGContext(
                    data: nil, width: 200, height: 120, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "ctx") }
                ctx.setFillColor(red: 0.2, green: 0.75, blue: 0.4, alpha: 0.85)
                ctx.fill(CGRect(x: 16, y: 16, width: 168, height: 88))
                let normalImg = ctx.makeImage()!

                for lossless in [false, true] {
                    let outURL = tempDir.appendingPathComponent("shot_\(lossless ? "lossless" : "lossy").webp")
                    let opts = ScreenshotExportOptions(
                        format: .webp, scaleMode: .native2x, logicalWidth: 100, nativePixelWidth: 200,
                        quality: 82, losslessWebP: lossless
                    )
                    let res = try await engine.export(
                        image: normalImg, logicalSize: CGSize(width: 100, height: 60),
                        displayScaleFactor: 2.0, outputURL: outURL, options: opts
                    )
                    let data = try Data(contentsOf: res.url)
                    try expect(String(data: data.prefix(4), encoding: .ascii) == "RIFF", "WebP RIFF header")
                    try expect(String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WEBP", "WebP tag")
                    try expect(res.warningMessage == nil, "unexpected warning for normal WebP")
                }

                // Tall image > 16383 px must auto-downscale and emit warning
                guard let tallCtx = CGContext(
                    data: nil, width: 200, height: 17000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "tall ctx") }
                tallCtx.setFillColor(red: 0.3, green: 0.3, blue: 0.7, alpha: 1.0)
                tallCtx.fill(CGRect(x: 0, y: 0, width: 200, height: 17000))
                let tallImg = tallCtx.makeImage()!

                let tallURL = tempDir.appendingPathComponent("tall.webp")
                let tallOpts = ScreenshotExportOptions(
                    format: .webp, scaleMode: .native2x, logicalWidth: 100, nativePixelWidth: 200, quality: 75
                )
                let tallRes = try await engine.export(
                    image: tallImg, logicalSize: CGSize(width: 100, height: 8500),
                    displayScaleFactor: 2.0, outputURL: tallURL, options: tallOpts
                )
                let tallData = try Data(contentsOf: tallRes.url)
                try expect(String(data: tallData.prefix(4), encoding: .ascii) == "RIFF", "tall WebP RIFF")
                try expect(Int(tallRes.outputPixelSize.height) == ScreenshotExportEngine.webpMaxDimension, "expected height 16383, got \(tallRes.outputPixelSize.height)")
                try expect(tallRes.warningMessage != nil && !tallRes.warningMessage!.isEmpty, "expected WebP downscale warning")
            }),
            ("ScreenshotExportEngine exports PDF in Auto (1-page) and A4/Letter (multi-page slicing)", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                guard let ctx = CGContext(
                    data: nil, width: 800, height: 4000, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "pdf ctx") }
                ctx.setFillColor(red: 0.1, green: 0.2, blue: 0.35, alpha: 1.0)
                ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 4000))
                let tallImg = ctx.makeImage()!

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordPDFTests-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let engine = ScreenshotExportEngine()

                // Auto Fit: 1 page exact logical size
                let autoURL = tempDir.appendingPathComponent("auto.pdf")
                let autoOpts = ScreenshotExportOptions(
                    format: .pdf, scaleMode: .logical1x, logicalWidth: 800, nativePixelWidth: 800, pdfPageSize: .autoFit
                )
                _ = try await engine.export(
                    image: tallImg, logicalSize: CGSize(width: 800, height: 4000),
                    displayScaleFactor: 1.0, outputURL: autoURL, options: autoOpts
                )
                guard let autoDoc = CGPDFDocument(autoURL as CFURL), let page1 = autoDoc.page(at: 1) else {
                    throw TestFailure(description: "failed to open auto.pdf")
                }
                let autoBox = page1.getBoxRect(.mediaBox)
                try expect(autoDoc.numberOfPages == 1, "auto PDF pages=\(autoDoc.numberOfPages)")
                try expect(abs(autoBox.width - 800) < 1 && abs(autoBox.height - 4000) < 1, "auto mediaBox \(autoBox)")

                // A4: multi-page slicing
                let a4URL = tempDir.appendingPathComponent("a4.pdf")
                let a4Opts = ScreenshotExportOptions(
                    format: .pdf, scaleMode: .logical1x, logicalWidth: 800, nativePixelWidth: 800, pdfPageSize: .a4
                )
                _ = try await engine.export(
                    image: tallImg, logicalSize: CGSize(width: 800, height: 4000),
                    displayScaleFactor: 1.0, outputURL: a4URL, options: a4Opts
                )
                guard let a4Doc = CGPDFDocument(a4URL as CFURL), let a4Page1 = a4Doc.page(at: 1) else {
                    throw TestFailure(description: "failed to open a4.pdf")
                }
                let a4Box = a4Page1.getBoxRect(.mediaBox)
                try expect(a4Doc.numberOfPages >= 4, "expected >=4 A4 pages, got \(a4Doc.numberOfPages)")
                try expect(abs(a4Box.width - 595.28) < 1 && abs(a4Box.height - 841.89) < 1, "A4 mediaBox \(a4Box)")

                // Letter: multi-page slicing
                let letterURL = tempDir.appendingPathComponent("letter.pdf")
                let letterOpts = ScreenshotExportOptions(
                    format: .pdf, scaleMode: .logical1x, logicalWidth: 800, nativePixelWidth: 800, pdfPageSize: .letter
                )
                _ = try await engine.export(
                    image: tallImg, logicalSize: CGSize(width: 800, height: 4000),
                    displayScaleFactor: 1.0, outputURL: letterURL, options: letterOpts
                )
                guard let letterDoc = CGPDFDocument(letterURL as CFURL), let letterPage1 = letterDoc.page(at: 1) else {
                    throw TestFailure(description: "failed to open letter.pdf")
                }
                let letterBox = letterPage1.getBoxRect(.mediaBox)
                try expect(letterDoc.numberOfPages >= 4, "expected >=4 Letter pages, got \(letterDoc.numberOfPages)")
                try expect(abs(letterBox.width - 612) < 1 && abs(letterBox.height - 792) < 1, "Letter mediaBox \(letterBox)")
            }),
            ("ScreenshotExportOptions clamps extreme customWidth to safe ceiling (<= 16384)", {
                let opts = ScreenshotExportOptions(
                    format: .png, scaleMode: .custom, customWidth: 144_000, logicalWidth: 800, nativePixelWidth: 1600
                )
                try expect(opts.customWidth <= ScreenshotExportOptions.maxCustomWidth, "customWidth \(opts.customWidth) exceeded max \(ScreenshotExportOptions.maxCustomWidth)")
                let resolved = opts.resolvedTargetSize(sourcePixelWidth: 1600, sourcePixelHeight: 1000)
                try expect(resolved.width <= ScreenshotExportOptions.maxCustomWidth, "resolved width \(resolved.width)")
                try expect(resolved.height <= ScreenshotExportOptions.maxCustomDimension, "resolved height \(resolved.height)")
            }),
            ("ScreenshotExportEngine handles extendedSRGB color space images cleanly when scaling and exporting JPG", {
                guard let extCS = CGColorSpace(name: CGColorSpace.extendedSRGB) else {
                    throw TestFailure(description: "extendedSRGB unavailable")
                }
                guard let floatCtx = CGContext(
                    data: nil, width: 120, height: 80,
                    bitsPerComponent: 32, bytesPerRow: 0, space: extCS,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                ) else {
                    throw TestFailure(description: "failed to create 32-bit float extendedSRGB CGContext")
                }
                floatCtx.setFillColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1.0)
                floatCtx.fill(CGRect(x: 0, y: 0, width: 120, height: 80))
                guard let hdrImg = floatCtx.makeImage() else {
                    throw TestFailure(description: "failed to make extendedSRGB CGImage")
                }

                let scaled = ScreenshotExportEngine.scaleImage(hdrImg, targetWidth: 60, targetHeight: 40, opaqueBackground: .white)
                try expect(scaled != nil && scaled!.width == 60 && scaled!.height == 40, "expected extendedSRGB scaleImage fallback to succeed")

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordExtSRGB-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let engine = ScreenshotExportEngine()
                let jpgURL = tempDir.appendingPathComponent("ext.jpg")
                let res = try await engine.export(
                    image: hdrImg, logicalSize: CGSize(width: 60, height: 40),
                    displayScaleFactor: 2.0, outputURL: jpgURL,
                    options: ScreenshotExportOptions(format: .jpg, scaleMode: .logical1x, logicalWidth: 60, nativePixelWidth: 120, quality: 85)
                )
                try expect(res.fileSize > 100, "expected valid JPG from extendedSRGB source")
            }),
            ("AnnotationDocument supports Undo/Redo branching, crop clamping, resetAll, and hit-testing", {
                var doc = AnnotationDocument()
                try expect(!doc.canUndo && !doc.canRedo && !doc.hasAnnotations, "fresh doc state")
                doc.undo() // safe no-op
                doc.redo() // safe no-op

                // A: add Arrow
                let arrow = AnnotationItem(
                    kind: .arrow(start: CGPoint(x: 0.1, y: 0.2), end: CGPoint(x: 0.5, y: 0.2)),
                    color: .red,
                    strokeSize: .medium
                )
                doc.addItem(arrow)
                try expect(doc.items.count == 1 && doc.canUndo && !doc.canRedo, "after arrow")

                // B: add Numbered Step
                let step1 = doc.addNumberedStep(at: CGPoint(x: 0.8, y: 0.8), color: .blue, strokeSize: .medium)
                try expect(doc.items.count == 2 && doc.nextStepNumber == 2, "after step 1")
                if case .numberedStep(_, let num) = step1.kind {
                    try expect(num == 1, "step number should be 1")
                } else {
                    throw TestFailure(description: "expected numberedStep")
                }

                // Undo B -> restores nextStepNumber == 1 and enables redo
                doc.undo()
                try expect(doc.items.count == 1 && doc.nextStepNumber == 1 && doc.canRedo, "after undo B")

                // C: add Rectangle -> discards stale redo branch B
                let rectItem = AnnotationItem(
                    kind: .rectangle(rect: CGRect(x: 0.2, y: 0.4, width: 0.3, height: 0.3), cornerRadius: 8, filled: false),
                    color: .green,
                    strokeSize: .medium
                )
                doc.addItem(rectItem)
                try expect(doc.items.count == 2 && !doc.canRedo, "branching clears redo")

                // Hit-testing: arrow shaft, rect border, empty space
                let hitArrow = doc.hitTest(normalizedPoint: CGPoint(x: 0.3, y: 0.2), imageLogicalSize: CGSize(width: 800, height: 600))
                try expect(hitArrow == arrow.id, "expected arrow hit, got \(String(describing: hitArrow))")

                let hitRect = doc.hitTest(normalizedPoint: CGPoint(x: 0.2, y: 0.55), imageLogicalSize: CGSize(width: 800, height: 600))
                try expect(hitRect == rectItem.id, "expected rect border hit, got \(String(describing: hitRect))")

                let hitMiss = doc.hitTest(normalizedPoint: CGPoint(x: 0.95, y: 0.05), imageLogicalSize: CGSize(width: 800, height: 600))
                try expect(hitMiss == nil, "expected miss")

                // Crop clamping: out-of-bounds & tiny rect clamps safely inside 0...1 with min 0.05
                doc.setCropRect(CGRect(x: -0.2, y: 0.99, width: 0.01, height: 0.5))
                guard let clamped = doc.cropRect else { throw TestFailure(description: "expected cropRect") }
                try expect(clamped.minX >= 0 && clamped.minY >= 0 && clamped.maxX <= 1.0001 && clamped.maxY <= 1.0001, "crop inside 0..1: \(clamped)")
                try expect(clamped.width >= 0.05 - 0.0001 && clamped.height >= 0.05 - 0.0001, "crop min size: \(clamped)")

                // Reset all is undoable
                doc.resetAll()
                try expect(!doc.hasAnnotations && doc.items.isEmpty && doc.cropRect == nil && doc.nextStepNumber == 1, "after resetAll")
                doc.undo()
                try expect(doc.items.count == 2 && doc.cropRect != nil, "undo resetAll restores state")
            }),
            ("AnnotationRenderer crops accurately, blurs/pixelates without edge bleed, and composites padded exports", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                let w = 400, h = 200
                guard let ctx = CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "base ctx") }

                // Alternating 2px black & white vertical stripes to verify blur destroys contrast
                for x in stride(from: 0, to: w, by: 2) {
                    let isWhite = (x / 2) % 2 == 0
                    ctx.setFillColor(red: isWhite ? 1 : 0, green: isWhite ? 1 : 0, blue: isWhite ? 1 : 0, alpha: 1.0)
                    ctx.fill(CGRect(x: x, y: 0, width: 2, height: h))
                }
                let baseImage = ctx.makeImage()!

                func sampleRGBA(_ img: CGImage, x: Int, yFromTop: Int) -> (UInt8, UInt8, UInt8, UInt8) {
                    var px = [UInt8](repeating: 0, count: 4)
                    let sCtx = CGContext(
                        data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    let cgY = img.height - 1 - yFromTop
                    sCtx.draw(img, in: CGRect(x: -x, y: -cgY, width: img.width, height: img.height))
                    return (px[0], px[1], px[2], px[3])
                }

                // 1. Empty document preserves exact dimensions
                let emptyOut = AnnotationRenderer.render(
                    baseImage: baseImage, logicalSize: CGSize(width: 200, height: 100),
                    displayScaleFactor: 2.0, document: AnnotationDocument(), baseHasAlpha: false
                )
                try expect(emptyOut.cgImage.width == 400 && emptyOut.cgImage.height == 200, "empty dims")

                // 2. Crop 50% -> 200 x 100 px
                var cropDoc = AnnotationDocument()
                cropDoc.setCropRect(CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
                let cropOut = AnnotationRenderer.render(
                    baseImage: baseImage, logicalSize: CGSize(width: 200, height: 100),
                    displayScaleFactor: 2.0, document: cropDoc, baseHasAlpha: false
                )
                try expect(cropOut.cgImage.width == 200 && cropOut.cgImage.height == 100, "crop dims \(cropOut.cgImage.width)x\(cropOut.cgImage.height)")

                // 3. Blur/Pixelate obscures stripes AND preserves alpha == 255 at border (no edge bleed)
                var blurDoc = AnnotationDocument()
                blurDoc.addItem(AnnotationItem(kind: .blur(rect: CGRect(x: 0.05, y: 0.1, width: 0.4, height: 0.8), style: .pixelate, intensity: 1.0)))
                blurDoc.addItem(AnnotationItem(kind: .blur(rect: CGRect(x: 0.6, y: 0.1, width: 0.4, height: 0.8), style: .gaussian, intensity: 1.0)))
                let blurOut = AnnotationRenderer.render(
                    baseImage: baseImage, logicalSize: CGSize(width: 200, height: 100),
                    displayScaleFactor: 2.0, document: blurDoc, baseHasAlpha: false
                )
                // Inside Gaussian blur region, alternating 0/255 stripes average out near mid-gray (60..200)
                let midBlurred = sampleRGBA(blurOut.cgImage, x: 320, yFromTop: 100)
                try expect(midBlurred.0 > 60 && midBlurred.0 < 200, "expected gaussian blur mid-gray, got \(midBlurred)")
                // Right edge pixel touching blur border must stay opaque (clampedToExtent prevents alpha bleed)
                let rightEdge = sampleRGBA(blurOut.cgImage, x: 399, yFromTop: 100)
                try expect(rightEdge.3 == 255, "expected opaque right edge after blur, got alpha \(rightEdge.3)")

                // 4. Background Padding + Vector alignment + JPG/PNG/PDF export
                var padDoc = AnnotationDocument()
                padDoc.setBackground(AnnotationBackgroundConfig(
                    padding: .medium, cornerRadius: 12, shadowEnabled: true, backdrop: .gradientOcean
                ))
                padDoc.addNumberedStep(at: CGPoint(x: 0.5, y: 0.5), color: .red, strokeSize: .large)
                padDoc.addItem(AnnotationItem(
                    kind: .arrow(start: CGPoint(x: 0.1, y: 0.1), end: CGPoint(x: 0.4, y: 0.4)),
                    color: .yellow, strokeSize: .medium
                ))
                padDoc.addItem(AnnotationItem(
                    kind: .text(origin: CGPoint(x: 0.1, y: 0.7), text: "Step 1", fontSize: 18, hasPillBackground: true),
                    color: .blue, strokeSize: .medium
                ))
                let padOut = AnnotationRenderer.render(
                    baseImage: baseImage, logicalSize: CGSize(width: 200, height: 100),
                    displayScaleFactor: 2.0, document: padDoc, baseHasAlpha: false
                )
                // 200 + 48*2 = 296 pt * 2x = 592 px; 100 + 48*2 = 196 pt * 2x = 392 px
                try expect(padOut.cgImage.width == 592 && padOut.cgImage.height == 392, "padded dims \(padOut.cgImage.width)x\(padOut.cgImage.height)")
                let cornerPx = sampleRGBA(padOut.cgImage, x: 4, yFromTop: 4)
                try expect(cornerPx.2 > 150 && cornerPx.0 < 100, "expected blue ocean gradient at corner, got \(cornerPx)")

                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordAnnotExport-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let exporter = ScreenshotExportEngine()
                let jpgRes = try await exporter.export(
                    image: padOut.cgImage, logicalSize: padOut.logicalSize, displayScaleFactor: 2.0,
                    outputURL: tempDir.appendingPathComponent("annot.jpg"),
                    options: ScreenshotExportOptions(format: .jpg, scaleMode: .native2x, logicalWidth: Int(padOut.logicalSize.width), nativePixelWidth: padOut.cgImage.width, quality: 90)
                )
                guard let jpgSrc = CGImageSourceCreateWithURL(jpgRes.url as CFURL, nil),
                      let decodedJpg = CGImageSourceCreateImageAtIndex(jpgSrc, 0, nil) else {
                    throw TestFailure(description: "decode annotated jpg")
                }
                let jpgCorner = sampleRGBA(decodedJpg, x: 4, yFromTop: 4)
                try expect(jpgCorner.2 > 150 && jpgCorner.0 < 100, "JPEG should preserve gradient backdrop, got \(jpgCorner)")

                let pdfRes = try await exporter.export(
                    image: padOut.cgImage, logicalSize: padOut.logicalSize, displayScaleFactor: 2.0,
                    outputURL: tempDir.appendingPathComponent("annot.pdf"),
                    options: ScreenshotExportOptions(format: .pdf, scaleMode: .native2x, logicalWidth: Int(padOut.logicalSize.width), nativePixelWidth: padOut.cgImage.width, pdfPageSize: .autoFit)
                )
                try expect(pdfRes.fileSize > 500, "annotated PDF size")
            }),
            ("AnnotationRenderer transparency-layer shadow preserves backdrop behind transparent Window Capture + transparent padding flattens to white in JPG", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                // Simulate transparent Window Capture: transparent outer 40px ring, solid blue inner window
                let w = 200, h = 200
                guard let ctx = CGContext(
                    data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { throw TestFailure(description: "win ctx") }
                ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
                ctx.fill(CGRect(x: 40, y: 40, width: 120, height: 120))
                let winImg = ctx.makeImage()!

                func sampleRGBA(_ img: CGImage, x: Int, yFromTop: Int) -> (UInt8, UInt8, UInt8, UInt8) {
                    var px = [UInt8](repeating: 0, count: 4)
                    let sCtx = CGContext(
                        data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    let cgY = img.height - 1 - yFromTop
                    sCtx.draw(img, in: CGRect(x: -x, y: -cgY, width: img.width, height: img.height))
                    return (px[0], px[1], px[2], px[3])
                }

                // 1. Solid White backdrop + shadowEnabled must NOT paint solid black behind transparent window margin
                var whiteBgDoc = AnnotationDocument()
                whiteBgDoc.setBackground(AnnotationBackgroundConfig(
                    padding: .small, cornerRadius: 12, shadowEnabled: true, backdrop: .solidWhite
                ))
                let whiteOut = AnnotationRenderer.render(
                    baseImage: winImg, logicalSize: CGSize(width: 100, height: 100),
                    displayScaleFactor: 2.0, document: whiteBgDoc, baseHasAlpha: true
                )
                // Padding = 24 pt * 2x = 48 px; pixel (76, 54) is 28px from left & 6px from top of imageRect
                // — strictly inside the 24px roundedRect yet inside the 40px transparent window margin.
                let marginPx = sampleRGBA(whiteOut.cgImage, x: 76, yFromTop: 54)
                try expect(marginPx.0 > 200 && marginPx.1 > 200 && marginPx.2 > 200, "expected white backdrop showing through transparent window margin, got \(marginPx)")

                // 2. Transparent padding exported to JPG must flatten cleanly to solid white
                var transPadDoc = AnnotationDocument()
                transPadDoc.setBackground(AnnotationBackgroundConfig(
                    padding: .small, cornerRadius: 12, shadowEnabled: false, backdrop: .transparent
                ))
                let transOut = AnnotationRenderer.render(
                    baseImage: winImg, logicalSize: CGSize(width: 100, height: 100),
                    displayScaleFactor: 2.0, document: transPadDoc, baseHasAlpha: true
                )
                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordTransPad-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }
                let jpgRes = try await ScreenshotExportEngine().export(
                    image: transOut.cgImage, logicalSize: transOut.logicalSize, displayScaleFactor: 2.0,
                    outputURL: tempDir.appendingPathComponent("trans_pad.jpg"),
                    options: ScreenshotExportOptions(format: .jpg, scaleMode: .native2x, logicalWidth: Int(transOut.logicalSize.width), nativePixelWidth: transOut.cgImage.width, quality: 90)
                )
                guard let jpgSrc = CGImageSourceCreateWithURL(jpgRes.url as CFURL, nil),
                      let decoded = CGImageSourceCreateImageAtIndex(jpgSrc, 0, nil) else {
                    throw TestFailure(description: "decode trans_pad.jpg")
                }
                let outerCorner = sampleRGBA(decoded, x: 4, yFromTop: 4)
                try expect(outerCorner.0 > 240 && outerCorner.1 > 240 && outerCorner.2 > 240, "transparent padding should flatten to white in JPG, got \(outerCorner)")
            }),
            ("AnnotationDocument remaps existing annotations when Crop is applied or reset so Blur/Arrows stay anchored", {
                var doc = AnnotationDocument()
                let blur = AnnotationItem(
                    kind: .blur(rect: CGRect(x: 0.5, y: 0.5, width: 0.2, height: 0.2), style: .pixelate, intensity: 1.0)
                )
                let arrow = AnnotationItem(
                    kind: .arrow(start: CGPoint(x: 0.5, y: 0.5), end: CGPoint(x: 0.7, y: 0.7)),
                    color: .red, strokeSize: .medium
                )
                doc.addItem(blur)
                doc.addItem(arrow)

                // Crop to [0.4..0.8, 0.4..0.8] (size 0.4 x 0.4):
                // Base [0.5..0.7] maps to [(0.5-0.4)/0.4 = 0.25 .. (0.7-0.4)/0.4 = 0.75] -> width 0.5
                doc.setCropRect(CGRect(x: 0.4, y: 0.4, width: 0.4, height: 0.4))
                if case .blur(let remappedRect, _, _) = doc.items[0].kind {
                    try expect(abs(remappedRect.minX - 0.25) < 0.001 && abs(remappedRect.minY - 0.25) < 0.001, "remapped blur origin \(remappedRect)")
                    try expect(abs(remappedRect.width - 0.5) < 0.001 && abs(remappedRect.height - 0.5) < 0.001, "remapped blur size \(remappedRect)")
                } else {
                    throw TestFailure(description: "expected blur item")
                }

                // Reset crop back to full image -> remaps back to original [0.5..0.7]
                doc.setCropRect(nil)
                if case .blur(let restoredRect, _, _) = doc.items[0].kind {
                    try expect(abs(restoredRect.minX - 0.5) < 0.001 && abs(restoredRect.width - 0.2) < 0.001, "restored blur \(restoredRect)")
                } else {
                    throw TestFailure(description: "expected blur item")
                }
                if case .arrow(let s, let e) = doc.items[1].kind {
                    try expect(abs(s.x - 0.5) < 0.001 && abs(e.x - 0.7) < 0.001, "restored arrow \(s)->\(e)")
                } else {
                    throw TestFailure(description: "expected arrow item")
                }
            }),
            ("ImageStitcher stitches scrolled frames, deduplicates sticky header/footer, ignores duplicates/upward scroll, and enforces height cap", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                let vw = 300, vh = 400
                let headerH = 60, footerH = 40

                // Renders a synthetic scrollable page with unique non-repeating horizontal bands
                // behind a fixed dark-blue sticky header (60px) and fixed dark-green sticky footer (40px).
                func renderViewport(scrollY: Int) -> CGImage {
                    let ctx = CGContext(
                        data: nil, width: vw, height: vh, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    // Light gray background
                    ctx.setFillColor(red: 0.94, green: 0.94, blue: 0.95, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: vw, height: vh))

                    // Draw unique horizontal content rows keyed by absolute pageY (top-down)
                    for screenY in 0..<vh {
                        let pageY = scrollY + screenY
                        let band = pageY / 18
                        let cgY = vh - 1 - screenY
                        // Distinct deterministic RGB & bar width per band so vertical alignment is unambiguous
                        let r = CGFloat(((band * 53 + 29) % 180) + 40) / 255.0
                        let g = CGFloat(((band * 97 + 61) % 180) + 40) / 255.0
                        let b = CGFloat(((band * 131 + 17) % 180) + 40) / 255.0
                        let barW = 60 + ((band * 37) % 200)
                        ctx.setFillColor(red: r, green: g, blue: b, alpha: 1.0)
                        ctx.fill(CGRect(x: 20, y: cgY, width: barW, height: 1))
                        if pageY % 18 == 0 {
                            ctx.setFillColor(red: 0.2, green: 0.2, blue: 0.22, alpha: 1.0)
                            ctx.fill(CGRect(x: 10, y: cgY, width: vw - 20, height: 2))
                        }
                    }

                    // Sticky Header at top (screenY 0..<60 -> CG y (vh-60)..<vh): distinct navy (15, 25, 90)
                    ctx.setFillColor(red: 15.0 / 255.0, green: 25.0 / 255.0, blue: 90.0 / 255.0, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: vh - headerH, width: vw, height: headerH))

                    // Sticky Footer at bottom (screenY (vh-40)..<vh -> CG y 0..<40): distinct dark green (15, 95, 35)
                    ctx.setFillColor(red: 15.0 / 255.0, green: 95.0 / 255.0, blue: 35.0 / 255.0, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: vw, height: footerH))

                    return ctx.makeImage()!
                }

                func sampleRGBA(_ img: CGImage, x: Int, yFromTop: Int) -> (UInt8, UInt8, UInt8, UInt8) {
                    var px = [UInt8](repeating: 0, count: 4)
                    let sCtx = CGContext(
                        data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    let cgY = img.height - 1 - yFromTop
                    sCtx.draw(img, in: CGRect(x: -x, y: -cgY, width: img.width, height: img.height))
                    return (px[0], px[1], px[2], px[3])
                }

                // 1. Verify default cap constant == 25_000
                try expect(ImageStitcher.maxStitchedHeight == 25_000, "maxStitchedHeight")

                // 2. Stitch 5 scrolled frames (dy = 90 each -> expected height = 400 + 4*90 = 760)
                let stitcher = ImageStitcher()
                for step in 0..<5 {
                    let frame = renderViewport(scrollY: step * 90)
                    stitcher.appendFrame(frame)
                }

                // Identical frame & upward scroll must be ignored
                let countBeforeNoise = stitcher.progress.acceptedFrameCount
                let heightBeforeNoise = stitcher.progress.pixelHeight
                stitcher.appendFrame(renderViewport(scrollY: 360)) // duplicate
                stitcher.appendFrame(renderViewport(scrollY: 270)) // upward scroll
                try expect(stitcher.progress.acceptedFrameCount == countBeforeNoise, "duplicate/upward frame accepted")
                try expect(stitcher.progress.pixelHeight == heightBeforeNoise, "height mutated by noise")

                guard let stitched = stitcher.finalize() else {
                    throw TestFailure(description: "finalize returned nil")
                }
                try expect(stitched.width == vw, "stitched width \(stitched.width)")
                try expect(abs(stitched.height - 760) <= 4, "expected height ~760, got \(stitched.height)")

                // Header must exist at top (y=20), NOT repeated in middle (y=400), and footer at bottom (y=height-20)
                let topPx = sampleRGBA(stitched, x: 150, yFromTop: 20)
                try expect(topPx.0 < 30 && topPx.2 > 75, "expected navy header at top, got \(topPx)")
                let midPx = sampleRGBA(stitched, x: 5, yFromTop: 400)
                try expect(midPx.0 > 200 && midPx.1 > 200 && midPx.2 > 200, "expected scrolling page bg (no repeated navy header) at y=400, got \(midPx)")
                let botPx = sampleRGBA(stitched, x: 150, yFromTop: stitched.height - 20)
                try expect(botPx.1 > 80 && botPx.0 < 30, "expected green footer at bottom, got \(botPx)")

                // 3. Cap enforcement & freeze (maxHeight = 1000)
                let capped = ImageStitcher(maxHeight: 1000)
                for step in 0..<12 {
                    capped.appendFrame(renderViewport(scrollY: step * 90))
                }
                try expect(capped.progress.isLimitReached == true, "expected limitReached == true")
                try expect(capped.progress.pixelHeight <= 1000, "capped height \(capped.progress.pixelHeight)")
                let cappedHeightBefore = capped.progress.pixelHeight
                capped.appendFrame(renderViewport(scrollY: 12 * 90))
                try expect(capped.progress.pixelHeight == cappedHeightBefore, "frozen height changed after cap")
                guard let cappedImg = capped.finalize() else {
                    throw TestFailure(description: "capped finalize nil")
                }
                try expect(cappedImg.height == 1000, "expected exact 1000px capped height, got \(cappedImg.height)")

                // 4. End-to-end export of tall stitched image to multi-page A4 PDF
                let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("RekordStitchPDF-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tempDir) }

                let pdfURL = tempDir.appendingPathComponent("stitched_a4.pdf")
                _ = try await ScreenshotExportEngine().export(
                    image: cappedImg,
                    logicalSize: CGSize(width: cappedImg.width, height: cappedImg.height),
                    displayScaleFactor: 1.0,
                    outputURL: pdfURL,
                    options: ScreenshotExportOptions(
                        format: .pdf, scaleMode: .logical1x,
                        logicalWidth: cappedImg.width, nativePixelWidth: cappedImg.width,
                        pdfPageSize: .a4
                    )
                )
                guard let pdfDoc = CGPDFDocument(pdfURL as CFURL) else {
                    throw TestFailure(description: "failed to open stitched_a4.pdf")
                }
                try expect(pdfDoc.numberOfPages >= 2, "expected >= 2 A4 pages for tall stitched image, got \(pdfDoc.numberOfPages)")
            }),
            ("ImageStitcher stitches realistic white-background article text pages, fast 65% scroll steps, and materializes compact strips without retaining full frames", {
                let cs = CGColorSpace(name: CGColorSpace.sRGB)!
                let vw = 400, vh = 400
                let headerH = 50, footerH = 30

                // Realistic white-background article page with dark text-like paragraphs, whitespace gaps, and sticky header/footer
                func renderArticleViewport(scrollY: Int) -> CGImage {
                    let ctx = CGContext(
                        data: nil, width: vw, height: vh, bitsPerComponent: 8, bytesPerRow: 0,
                        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                    )!
                    ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: vw, height: vh))

                    // Draw paragraphs with realistic repeating whitespace gaps and line heights
                    for lineIdx in 0..<120 {
                        let pageY = lineIdx * 24 + 60
                        let screenY = pageY - scrollY
                        guard screenY >= -20 && screenY < vh + 20 else { continue }
                        // Every 5th line is a blank paragraph gap (creates realistic uniform whitespace regions!)
                        if lineIdx % 5 == 4 { continue }
                        let cgY = vh - 1 - screenY
                        let lineW = 140 + ((lineIdx * 43 + 19) % 190)
                        ctx.setFillColor(red: 0.14, green: 0.15, blue: 0.18, alpha: 1.0)
                        ctx.fill(CGRect(x: 24, y: cgY, width: lineW, height: 7))
                        // Distinct short accent pill every 7 lines
                        if lineIdx % 7 == 0 {
                            ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1.0)
                            ctx.fill(CGRect(x: 24 + lineW + 8, y: cgY, width: 22, height: 7))
                        }
                    }

                    // Simulated right-edge moving scrollbar thumb (must not break sticky detection!)
                    let thumbY = max(footerH + 6, min(vh - headerH - 46, vh - headerH - 46 - (scrollY / 6)))
                    ctx.setFillColor(red: 0.65, green: 0.65, blue: 0.68, alpha: 1.0)
                    ctx.fill(CGRect(x: vw - 8, y: thumbY, width: 5, height: 40))

                    // Sticky Header & Footer
                    ctx.setFillColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: vh - headerH, width: vw, height: headerH))
                    ctx.setFillColor(red: 0.85, green: 0.85, blue: 0.87, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: vh - headerH, width: vw, height: 2))

                    ctx.setFillColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1.0)
                    ctx.fill(CGRect(x: 0, y: 0, width: vw, height: footerH))
                    return ctx.makeImage()!
                }

                // 1. Article page with repeating prose & whitespace gaps (dy = 96 px per step x 4 steps)
                let articleStitcher = ImageStitcher()
                for step in 0..<5 {
                    articleStitcher.appendFrame(renderArticleViewport(scrollY: step * 96))
                }
                try expect(articleStitcher.progress.acceptedFrameCount == 5, "expected all 5 article frames accepted, got \(articleStitcher.progress.acceptedFrameCount)")
                guard let articleOut = articleStitcher.finalize() else {
                    throw TestFailure(description: "article finalize nil")
                }
                let expectedArticleH = vh + 4 * 96
                try expect(abs(articleOut.height - expectedArticleH) <= 6, "expected article height ~\(expectedArticleH), got \(articleOut.height)")

                // Verify upward scroll on article page is still rejected
                let upStitcher = ImageStitcher()
                upStitcher.appendFrame(renderArticleViewport(scrollY: 192))
                upStitcher.appendFrame(renderArticleViewport(scrollY: 96)) // scrolled UP
                try expect(upStitcher.progress.acceptedFrameCount == 1, "upward article scroll should be rejected, got \(upStitcher.progress.acceptedFrameCount)")

                // 2. Fast scroll step: dy = 210 px (~65% of 320px scrolling viewport)
                let fastStitcher = ImageStitcher()
                fastStitcher.appendFrame(renderArticleViewport(scrollY: 0))
                fastStitcher.appendFrame(renderArticleViewport(scrollY: 210))
                fastStitcher.appendFrame(renderArticleViewport(scrollY: 420))
                try expect(fastStitcher.progress.acceptedFrameCount == 3, "expected fast 65% scroll steps accepted, got \(fastStitcher.progress.acceptedFrameCount)")
                guard let fastOut = fastStitcher.finalize() else {
                    throw TestFailure(description: "fast finalize nil")
                }
                try expect(abs(fastOut.height - (vh + 420)) <= 6, "expected fast stitched height ~\(vh + 420), got \(fastOut.height)")

                // 3. Verify materialized strips do NOT retain full-frame bitmaps
                let memStitcher = ImageStitcher()
                memStitcher.appendFrame(renderArticleViewport(scrollY: 0))
                memStitcher.appendFrame(renderArticleViewport(scrollY: 60))
                let fullFrameBytes = vw * vh * 4
                let stripBackingBytes = memStitcher.debugTotalRetainedStripBytes
                // Base (~370px) + 60px strip should be ~430 rows, far less than 2 full frames (800 rows)!
                try expect(stripBackingBytes < Int(Double(fullFrameBytes) * 1.4), "strips retained full parent bitmaps: \(stripBackingBytes) vs fullFrame \(fullFrameBytes)")
            })
        ]

        for (name, body) in cases {
            if await runTest(name, body: body) {
                passed += 1
            } else {
                failed += 1
            }
        }

        print("Results: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
