import CoreGraphics
import Foundation
import ImageIO

public struct RGBColor: Equatable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat

    public static let white = RGBColor(red: 1.0, green: 1.0, blue: 1.0)

    public init(red: CGFloat, green: CGFloat, blue: CGFloat) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}

public struct ScreenshotExportOptions: Equatable, Sendable {
    public static let maxCustomWidth: Int = 16384
    public static let maxCustomDimension: Int = 25000

    public var format: ScreenshotFormat
    public var scaleMode: ExportScaleMode
    public var customWidth: Int
    public var logicalWidth: Int
    public var nativePixelWidth: Int
    public var quality: Int
    public var losslessWebP: Bool
    public var pdfPageSize: PDFPageSizePreset
    public var jpegBackgroundColor: RGBColor

    public init(
        format: ScreenshotFormat = .png,
        scaleMode: ExportScaleMode = .native2x,
        customWidth: Int = 1440,
        logicalWidth: Int = 800,
        nativePixelWidth: Int = 1600,
        quality: Int = 82,
        losslessWebP: Bool = false,
        pdfPageSize: PDFPageSizePreset = .autoFit,
        jpegBackgroundColor: RGBColor = .white
    ) {
        self.format = format
        self.scaleMode = scaleMode
        self.customWidth = min(Self.maxCustomWidth, max(1, customWidth))
        self.logicalWidth = max(1, logicalWidth)
        self.nativePixelWidth = max(1, nativePixelWidth)
        self.quality = min(100, max(1, quality))
        self.losslessWebP = losslessWebP
        self.pdfPageSize = pdfPageSize
        self.jpegBackgroundColor = jpegBackgroundColor
    }

    /// Resolves exact target pixel dimensions (screenshots do not require even dimensions).
    public func resolvedTargetSize(sourcePixelWidth: Int, sourcePixelHeight: Int) -> (width: Int, height: Int) {
        let safeW = max(1, sourcePixelWidth)
        let safeH = max(1, sourcePixelHeight)
        let rawWidth: Int
        switch scaleMode {
        case .logical1x:
            rawWidth = min(max(1, logicalWidth), safeW)
        case .native2x:
            rawWidth = safeW
        case .custom:
            rawWidth = min(Self.maxCustomWidth, max(1, customWidth))
        }
        var targetW = max(1, rawWidth)
        var targetH: Int
        if targetW == safeW {
            targetH = safeH
        } else {
            targetH = max(1, Int(round(Double(targetW) * Double(safeH) / Double(safeW))))
        }
        if scaleMode == .custom && targetH > Self.maxCustomDimension {
            let ratio = Double(Self.maxCustomDimension) / Double(targetH)
            targetH = Self.maxCustomDimension
            targetW = max(1, Int(round(Double(targetW) * ratio)))
        }
        return (targetW, targetH)
    }
}

public struct ScreenshotExportResult: Equatable, Sendable {
    public let url: URL
    public let fileSize: Int64
    public let outputPixelSize: CGSize
    public let warningMessage: String?

    public init(url: URL, fileSize: Int64, outputPixelSize: CGSize, warningMessage: String? = nil) {
        self.url = url
        self.fileSize = fileSize
        self.outputPixelSize = outputPixelSize
        self.warningMessage = warningMessage
    }
}

public enum ScreenshotExportError: LocalizedError, Sendable {
    case invalidImage
    case imageEncodingFailed(String)
    case pdfCreationFailed
    case ffmpegFailed(exitCode: Int32, stderr: String)

    public var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "Gambar tangkapan tidak valid atau kosong."
        case .imageEncodingFailed(let detail):
            return "Gagal mengenkode gambar: \(detail)"
        case .pdfCreationFailed:
            return "Gagal membuat dokumen PDF."
        case .ffmpegFailed(let code, let stderr):
            let tail = stderr.split(separator: "\n").suffix(4).joined(separator: "\n")
            return "FFmpeg WebP gagal (kode \(code)): \(tail)"
        }
    }
}

/// Deep module encoding screenshots to 5 formats with zero external dependencies:
/// - PNG, JPG, AVIF via native Apple ImageIO
/// - PDF (Auto Fit-to-Image, A4, Letter multi-page) via native CoreGraphics CGPDFContext
/// - Static WebP (lossy & lossless, with 16,383 px guard) via bundled vendor/ffmpeg/ffmpeg (`libwebp`)
public final class ScreenshotExportEngine: @unchecked Sendable {
    public static let webpMaxDimension: Int = 16383

    private let explicitFFmpegURL: URL?

    public init(ffmpegBinaryURL: URL? = nil) {
        self.explicitFFmpegURL = ffmpegBinaryURL
    }

    public static func buildWebPArguments(
        inputPNGURL: URL,
        outputURL: URL,
        quality: Int,
        lossless: Bool
    ) -> [String] {
        let clampedQ = min(100, max(1, quality))
        var args: [String] = [
            "-nostdin",
            "-y",
            "-hide_banner",
            "-loglevel", "error",
            "-i", inputPNGURL.path,
            "-c:v", "libwebp",
            "-lossless", lossless ? "1" : "0"
        ]
        if !lossless {
            args += ["-q:v", "\(clampedQ)"]
        }
        args += [
            "-compression_level", "4",
            "-frames:v", "1",
            outputURL.path
        ]
        return args
    }

    /// Resizes `image` to `(targetWidth, targetHeight)` and optionally flattens transparency onto an opaque fill.
    public static func scaleImage(
        _ image: CGImage,
        targetWidth: Int,
        targetHeight: Int,
        opaqueBackground: RGBColor?
    ) -> CGImage? {
        let w = max(1, targetWidth)
        let h = max(1, targetHeight)

        if opaqueBackground == nil && image.width == w && image.height == h {
            return image
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let preferredColorSpace: CGColorSpace
        if let srcCS = image.colorSpace, srcCS.model == .rgb, srcCS.supportsOutput {
            preferredColorSpace = srcCS
        } else {
            preferredColorSpace = sRGB
        }
        let bitmapInfo: UInt32 = (opaqueBackground != nil)
            ? CGImageAlphaInfo.noneSkipLast.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue

        // Wide/extended color spaces (e.g. extendedSRGB) report supportsOutput == true
        // yet reject 8-bit integer CGContext creation; fall back cleanly to 8-bit sRGB.
        let context = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredColorSpace,
            bitmapInfo: bitmapInfo
        ) ?? CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: bitmapInfo
        )

        guard let ctx = context else {
            return nil
        }

        ctx.interpolationQuality = .high
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        if let bg = opaqueBackground {
            ctx.setFillColor(red: bg.red, green: bg.green, blue: bg.blue, alpha: 1.0)
            ctx.fill(rect)
        } else {
            ctx.clear(rect)
        }
        ctx.draw(image, in: rect)
        return ctx.makeImage()
    }

    /// Encodes a `CGImage` into in-memory Data for native ImageIO formats (`PNG`, `JPG`, `AVIF`).
    public func encodeImageData(
        _ image: CGImage,
        format: ScreenshotFormat,
        quality: Int = 82,
        opaqueBackground: RGBColor = .white
    ) throws -> Data {
        let targetImage: CGImage
        let uti: String
        var props: [CFString: Any] = [:]

        switch format {
        case .png:
            targetImage = image
            uti = "public.png"
        case .jpg:
            guard let flattened = Self.scaleImage(
                image,
                targetWidth: image.width,
                targetHeight: image.height,
                opaqueBackground: opaqueBackground
            ) else {
                throw ScreenshotExportError.invalidImage
            }
            targetImage = flattened
            uti = "public.jpeg"
            props[kCGImageDestinationLossyCompressionQuality] = min(1.0, max(0.01, Double(quality) / 100.0))
        case .avif:
            targetImage = image
            uti = "public.avif"
            // Apple ImageIO public.avif rejects quality == 1.0; clamp strictly to 0.01...0.99.
            props[kCGImageDestinationLossyCompressionQuality] = min(0.99, max(0.01, Double(quality) / 100.0))
        case .webp, .pdf:
            throw ScreenshotExportError.imageEncodingFailed("Format \(format.rawValue) tidak menggunakan encodeImageData langsung.")
        }

        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, uti as CFString, 1, nil) else {
            throw ScreenshotExportError.imageEncodingFailed("CGImageDestination tidak mendukung \(uti).")
        }
        CGImageDestinationAddImage(dest, targetImage, props.isEmpty ? nil : props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ScreenshotExportError.imageEncodingFailed("Finalisasi \(format.rawValue) gagal.")
        }
        return data as Data
    }

    /// Exports `image` to `outputURL` according to `options`.
    public func export(
        image: CGImage,
        logicalSize: CGSize,
        displayScaleFactor: CGFloat,
        outputURL: URL,
        options: ScreenshotExportOptions
    ) async throws -> ScreenshotExportResult {
        guard image.width > 0 && image.height > 0 else {
            throw ScreenshotExportError.invalidImage
        }

        var (targetW, targetH) = options.resolvedTargetSize(
            sourcePixelWidth: image.width,
            sourcePixelHeight: image.height
        )
        var warningMessage: String? = nil

        if options.format == .webp && max(targetW, targetH) > Self.webpMaxDimension {
            if targetW >= targetH {
                let ratio = Double(Self.webpMaxDimension) / Double(targetW)
                targetW = Self.webpMaxDimension
                targetH = max(1, Int(round(Double(targetH) * ratio)))
            } else {
                let ratio = Double(Self.webpMaxDimension) / Double(targetH)
                targetH = Self.webpMaxDimension
                targetW = max(1, Int(round(Double(targetW) * ratio)))
            }
            warningMessage = "WebP dibatasi maks. 16.383 px — gambar diskalakan otomatis ke \(targetW)×\(targetH) px. Gunakan PNG atau PDF untuk resolusi penuh."
        }

        let opaqueBg: RGBColor? = (options.format == .jpg) ? options.jpegBackgroundColor : nil
        guard let preparedImage = Self.scaleImage(
            image,
            targetWidth: targetW,
            targetHeight: targetH,
            opaqueBackground: opaqueBg
        ) else {
            throw ScreenshotExportError.invalidImage
        }

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        switch options.format {
        case .png, .jpg, .avif:
            let encoded = try encodeImageData(
                preparedImage,
                format: options.format,
                quality: options.quality,
                opaqueBackground: options.jpegBackgroundColor
            )
            try encoded.write(to: outputURL, options: .atomic)

        case .webp:
            try await exportWebP(
                image: preparedImage,
                outputURL: outputURL,
                quality: options.quality,
                lossless: options.losslessWebP
            )

        case .pdf:
            let effectiveScale = max(1.0, displayScaleFactor)
            let targetLogicalSize: CGSize
            switch options.scaleMode {
            case .logical1x:
                targetLogicalSize = CGSize(width: CGFloat(targetW), height: CGFloat(targetH))
            case .native2x:
                let baseW = logicalSize.width > 0 ? logicalSize.width : CGFloat(targetW) / effectiveScale
                let baseH = logicalSize.height > 0 ? logicalSize.height : CGFloat(targetH) / effectiveScale
                targetLogicalSize = CGSize(width: baseW, height: baseH)
            case .custom:
                targetLogicalSize = CGSize(width: CGFloat(targetW) / effectiveScale, height: CGFloat(targetH) / effectiveScale)
            }
            try exportPDF(
                image: preparedImage,
                logicalSize: targetLogicalSize,
                outputURL: outputURL,
                pageSizePreset: options.pdfPageSize
            )
        }

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: outputURL.path)[.size] as? Int64) ?? 0
        return ScreenshotExportResult(
            url: outputURL,
            fileSize: fileSize,
            outputPixelSize: CGSize(width: targetW, height: targetH),
            warningMessage: warningMessage
        )
    }

    // MARK: - Private Encoders

    private func exportWebP(
        image: CGImage,
        outputURL: URL,
        quality: Int,
        lossless: Bool
    ) async throws {
        let ffmpegURL = try ExportEngine(ffmpegBinaryURL: explicitFFmpegURL).resolveFFmpegURL()
        let tempPNG = FileManager.default.temporaryDirectory
            .appendingPathComponent("Rekord_WebPIn_\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: tempPNG) }

        let pngData = try encodeImageData(image, format: .png)
        try pngData.write(to: tempPNG, options: .atomic)

        let args = Self.buildWebPArguments(
            inputPNGURL: tempPNG,
            outputURL: outputURL,
            quality: quality,
            lossless: lossless
        )

        try await runFFmpeg(binaryURL: ffmpegURL, arguments: args)
    }

    private func exportPDF(
        image: CGImage,
        logicalSize: CGSize,
        outputURL: URL,
        pageSizePreset: PDFPageSizePreset
    ) throws {
        let safeLogicalW = max(1.0, logicalSize.width)
        let safeLogicalH = max(1.0, logicalSize.height)

        guard let standardPageSize = pageSizePreset.pageSizePoints else {
            // Auto Fit-to-Image: single page matching logical point dimensions with full-res raster embedded.
            var mediaBox = CGRect(origin: .zero, size: CGSize(width: safeLogicalW, height: safeLogicalH))
            guard let pdfCtx = CGContext(outputURL as CFURL, mediaBox: &mediaBox, nil) else {
                throw ScreenshotExportError.pdfCreationFailed
            }
            pdfCtx.beginPDFPage(nil)
            pdfCtx.interpolationQuality = .high
            pdfCtx.draw(image, in: mediaBox)
            pdfCtx.endPDFPage()
            pdfCtx.closePDF()
            return
        }

        // Standard A4 / Letter with 36 pt (0.5 inch) margin and automatic vertical multi-page slicing.
        let margin: CGFloat = 36.0
        var pageBox = CGRect(origin: .zero, size: standardPageSize)
        let printableWidth = max(1.0, standardPageSize.width - margin * 2)
        let printableHeight = max(1.0, standardPageSize.height - margin * 2)

        guard let pdfCtx = CGContext(outputURL as CFURL, mediaBox: &pageBox, nil) else {
            throw ScreenshotExportError.pdfCreationFailed
        }

        let imgW = CGFloat(image.width)
        let imgH = CGFloat(image.height)
        let ptPerPixel = printableWidth / imgW
        let totalHeightPt = imgH * ptPerPixel

        if totalHeightPt <= printableHeight + 0.5 {
            // Fits cleanly on 1 page — scale down only if needed, center horizontally, top-aligned vertically.
            let fitScale = min(printableWidth / imgW, printableHeight / imgH)
            let drawW = imgW * fitScale
            let drawH = imgH * fitScale
            let drawX = margin + (printableWidth - drawW) / 2.0
            let drawY = standardPageSize.height - margin - drawH

            pdfCtx.beginPDFPage(nil)
            pdfCtx.interpolationQuality = .high
            pdfCtx.draw(image, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
            pdfCtx.endPDFPage()
            pdfCtx.closePDF()
            return
        }

        // Multi-page vertical slicing from top (y=0 in CGImage coordinates) downward.
        let slicePixelHeight = max(1, Int(floor(printableHeight / ptPerPixel)))
        var currentTopY = 0
        while currentTopY < image.height {
            let remaining = image.height - currentTopY
            let chunkH = min(slicePixelHeight, remaining)
            guard chunkH > 0 else { break }

            let cropRect = CGRect(x: 0, y: currentTopY, width: image.width, height: chunkH)
            guard let slice = image.cropping(to: cropRect) else { break }

            let drawH = CGFloat(chunkH) * ptPerPixel
            let drawY = standardPageSize.height - margin - drawH

            pdfCtx.beginPDFPage(nil)
            pdfCtx.interpolationQuality = .high
            pdfCtx.draw(slice, in: CGRect(x: margin, y: drawY, width: printableWidth, height: drawH))
            pdfCtx.endPDFPage()

            currentTopY += chunkH
        }

        pdfCtx.closePDF()
    }

    private final class StderrBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()

        func append(_ chunk: Data) {
            lock.lock()
            data.append(chunk)
            lock.unlock()
        }

        func finish(remaining: Data) -> String {
            lock.lock()
            data.append(remaining)
            let text = String(data: data, encoding: .utf8) ?? ""
            lock.unlock()
            return text
        }
    }

    private func runFFmpeg(binaryURL: URL, arguments: [String]) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = binaryURL
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice

            let stderrPipe = Pipe()
            process.standardError = stderrPipe

            let stderrBuffer = StderrBuffer()
            stderrPipe.fileHandleForReading.readabilityHandler = { handle in
                let chunk = handle.availableData
                guard !chunk.isEmpty else { return }
                stderrBuffer.append(chunk)
            }

            process.terminationHandler = { proc in
                stderrPipe.fileHandleForReading.readabilityHandler = nil
                let rest = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stderrText = stderrBuffer.finish(remaining: rest)

                if proc.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: ScreenshotExportError.ffmpegFailed(exitCode: proc.terminationStatus, stderr: stderrText))
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }
}
