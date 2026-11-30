import CoreGraphics
import CoreImage
import CoreText
import Foundation

public struct AnnotationRenderOutput: @unchecked Sendable {
    public let cgImage: CGImage
    public let logicalSize: CGSize
    public let pixelSize: CGSize
    public let hasAlphaTransparency: Bool
    /// Normalized `0...1` rect (top-left origin) locating the cropped screenshot inside the padded output canvas.
    public let imageFrameInCanvas: CGRect

    public init(
        cgImage: CGImage,
        logicalSize: CGSize,
        pixelSize: CGSize,
        hasAlphaTransparency: Bool,
        imageFrameInCanvas: CGRect
    ) {
        self.cgImage = cgImage
        self.logicalSize = logicalSize
        self.pixelSize = pixelSize
        self.hasAlphaTransparency = hasAlphaTransparency
        self.imageFrameInCanvas = imageFrameInCanvas
    }
}

/// Deterministic 4-stage CoreGraphics + CoreImage composite renderer shared by Preview, 5-format Export, and Clipboard:
/// 1. Crop `baseImage` by `document.cropRect`
/// 2. Apply all `Blur / Pixelate` regions using CoreImage with `clampedToExtent()` (no edge bleed)
/// 3. Apply `Background Padding`, rounded corner mask, and drop-shadow
/// 4. Render vector items (`Rectangle`, `Arrow`, `Numbered Step`, `Text`) in z-order
public enum AnnotationRenderer {
    private static let sharedCIContext = CIContext(options: [.useSoftwareRenderer: false])

    public static func computeCanvasLayout(
        croppedLogicalSize: CGSize,
        background: AnnotationBackgroundConfig
    ) -> (canvasLogicalSize: CGSize, imageRectInCanvasPoints: CGRect) {
        let pad = background.padding.points
        let w = max(1, croppedLogicalSize.width)
        let h = max(1, croppedLogicalSize.height)
        let canvasW = w + pad * 2
        let canvasH = h + pad * 2
        let imageRect = CGRect(x: pad, y: pad, width: w, height: h)
        return (CGSize(width: canvasW, height: canvasH), imageRect)
    }

    public static func render(
        baseImage: CGImage,
        logicalSize: CGSize,
        displayScaleFactor: CGFloat,
        document: AnnotationDocument,
        baseHasAlpha: Bool = false
    ) -> AnnotationRenderOutput {
        let safeLogical = CGSize(
            width: max(1, logicalSize.width),
            height: max(1, logicalSize.height)
        )

        // Fast path when no annotations, crop, or background padding are active.
        if !document.hasAnnotations {
            return AnnotationRenderOutput(
                cgImage: baseImage,
                logicalSize: safeLogical,
                pixelSize: CGSize(width: baseImage.width, height: baseImage.height),
                hasAlphaTransparency: baseHasAlpha,
                imageFrameInCanvas: CGRect(x: 0, y: 0, width: 1, height: 1)
            )
        }

        // Stage 1: Non-destructive Crop
        let croppedImage: CGImage
        let croppedLogicalSize: CGSize
        if let normCrop = document.cropRect {
            let clamped = AnnotationDocument.clampNormalizedRect(normCrop)
            let pxX = max(0, min(baseImage.width - 1, Int(round(clamped.minX * CGFloat(baseImage.width)))))
            let pxY = max(0, min(baseImage.height - 1, Int(round(clamped.minY * CGFloat(baseImage.height)))))
            let pxW = max(1, min(baseImage.width - pxX, Int(round(clamped.width * CGFloat(baseImage.width)))))
            let pxH = max(1, min(baseImage.height - pxY, Int(round(clamped.height * CGFloat(baseImage.height)))))
            let cropPxRect = CGRect(x: pxX, y: pxY, width: pxW, height: pxH)
            croppedImage = baseImage.cropping(to: cropPxRect) ?? baseImage
            croppedLogicalSize = CGSize(
                width: max(1, safeLogical.width * CGFloat(croppedImage.width) / CGFloat(max(1, baseImage.width))),
                height: max(1, safeLogical.height * CGFloat(croppedImage.height) / CGFloat(max(1, baseImage.height)))
            )
        } else {
            croppedImage = baseImage
            croppedLogicalSize = safeLogical
        }

        // Effective pixel-to-point ratio for the cropped screenshot
        let scaleX = CGFloat(croppedImage.width) / max(1, croppedLogicalSize.width)
        let scaleY = CGFloat(croppedImage.height) / max(1, croppedLogicalSize.height)
        let effectiveScale = max(1.0, (scaleX + scaleY) * 0.5)

        // Stage 2: Apply Blur / Pixelate regions directly onto cropped pixels
        let blurItems = document.items.filter {
            if case .blur = $0.kind { return true }
            return false
        }
        let processedScreenshot = blurItems.isEmpty
            ? croppedImage
            : applyBlurRegions(to: croppedImage, blurItems: blurItems, scaleFactor: effectiveScale)

        // Stage 3: Canvas Layout, Background Padding, Rounded Corners, & Drop-Shadow
        let bg = document.background
        let layout = computeCanvasLayout(croppedLogicalSize: croppedLogicalSize, background: bg)
        let canvasPxW = max(1, Int(round(layout.canvasLogicalSize.width * scaleX)))
        let canvasPxH = max(1, Int(round(layout.canvasLogicalSize.height * scaleY)))

        let imgRectPx = CGRect(
            x: round(layout.imageRectInCanvasPoints.minX * scaleX),
            y: round(layout.imageRectInCanvasPoints.minY * scaleY),
            width: CGFloat(processedScreenshot.width),
            height: CGFloat(processedScreenshot.height)
        )
        // Flip top-left imageRect into CoreGraphics bottom-left coordinate space
        let cgImgRect = CGRect(
            x: imgRectPx.minX,
            y: CGFloat(canvasPxH) - imgRectPx.maxY,
            width: imgRectPx.width,
            height: imgRectPx.height
        )

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let targetCS: CGColorSpace
        if let srcCS = processedScreenshot.colorSpace, srcCS.model == .rgb, srcCS.supportsOutput {
            targetCS = srcCS
        } else {
            targetCS = sRGB
        }

        let ctx = CGContext(
            data: nil,
            width: canvasPxW,
            height: canvasPxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: targetCS,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil,
            width: canvasPxW,
            height: canvasPxH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )

        guard let ctx else {
            return AnnotationRenderOutput(
                cgImage: processedScreenshot,
                logicalSize: croppedLogicalSize,
                pixelSize: CGSize(width: processedScreenshot.width, height: processedScreenshot.height),
                hasAlphaTransparency: baseHasAlpha,
                imageFrameInCanvas: CGRect(x: 0, y: 0, width: 1, height: 1)
            )
        }

        ctx.interpolationQuality = .high
        let fullCanvasRect = CGRect(x: 0, y: 0, width: canvasPxW, height: canvasPxH)
        ctx.clear(fullCanvasRect)

        // 3a. Backdrop fill (solid or diagonal linear gradient)
        if bg.padding != .none, let colors = bg.backdrop.gradientColors {
            if colors.start == colors.end {
                ctx.setFillColor(colors.start.cgColor)
                ctx.fill(fullCanvasRect)
            } else if let gradient = CGGradient(
                colorsSpace: sRGB,
                colors: [colors.start.cgColor, colors.end.cgColor] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    gradient,
                    start: CGPoint(x: 0, y: CGFloat(canvasPxH)),
                    end: CGPoint(x: CGFloat(canvasPxW), y: 0),
                    options: []
                )
            }
        }

        // 3b. Screenshot with optional rounded corners & alpha-preserving transparency-layer drop-shadow
        let cornerRadiusPx = bg.isActive
            ? min(bg.cornerRadius * effectiveScale, min(cgImgRect.width, cgImgRect.height) * 0.5)
            : 0
        let roundedPath = CGPath(
            roundedRect: cgImgRect,
            cornerWidth: cornerRadiusPx,
            cornerHeight: cornerRadiusPx,
            transform: nil
        )
        let shouldDrawShadow = bg.isActive && bg.shadowEnabled && bg.padding != .none

        ctx.saveGState()
        if shouldDrawShadow {
            ctx.setShadow(
                offset: CGSize(width: 0, height: -10 * effectiveScale),
                blur: 28 * effectiveScale,
                color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42)
            )
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        }
        if cornerRadiusPx > 0 {
            ctx.addPath(roundedPath)
            ctx.clip()
        }
        ctx.draw(processedScreenshot, in: cgImgRect)
        if shouldDrawShadow {
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()

        // Stage 4: Vector Annotations in exact z-order clipped cleanly to the screenshot bounds
        ctx.saveGState()
        ctx.clip(to: cgImgRect)
        for item in document.items {
            switch item.kind {
            case .blur:
                continue // already composited directly onto pixels in Stage 2
            case .rectangle(let normRect, let radius, let filled):
                drawRectangle(
                    in: ctx,
                    normRect: normRect,
                    cornerRadiusPt: radius,
                    filled: filled,
                    color: item.color,
                    strokePt: item.strokeSize.pointWidth,
                    imageRect: cgImgRect,
                    scale: effectiveScale
                )
            case .arrow(let normStart, let normEnd):
                drawArrow(
                    in: ctx,
                    normStart: normStart,
                    normEnd: normEnd,
                    color: item.color,
                    strokePt: item.strokeSize.pointWidth,
                    imageRect: cgImgRect,
                    scale: effectiveScale
                )
            case .numberedStep(let normCenter, let number):
                drawNumberedStep(
                    in: ctx,
                    normCenter: normCenter,
                    number: number,
                    color: item.color,
                    radiusPt: item.strokeSize.stepBadgeRadius,
                    imageRect: cgImgRect,
                    scale: effectiveScale
                )
            case .text(let normOrigin, let text, let fontSizePt, let hasPill):
                drawText(
                    in: ctx,
                    normOrigin: normOrigin,
                    text: text,
                    fontSizePt: fontSizePt,
                    hasPillBackground: hasPill,
                    color: item.color,
                    imageRect: cgImgRect,
                    scale: effectiveScale
                )
            }
        }
        ctx.restoreGState()

        let finalImage = ctx.makeImage() ?? processedScreenshot
        let outputHasAlpha: Bool = {
            if bg.padding != .none && bg.backdrop.isOpaque {
                return false
            }
            return baseHasAlpha || bg.isActive
        }()

        let normImageFrame = CGRect(
            x: layout.imageRectInCanvasPoints.minX / max(1, layout.canvasLogicalSize.width),
            y: layout.imageRectInCanvasPoints.minY / max(1, layout.canvasLogicalSize.height),
            width: layout.imageRectInCanvasPoints.width / max(1, layout.canvasLogicalSize.width),
            height: layout.imageRectInCanvasPoints.height / max(1, layout.canvasLogicalSize.height)
        )

        return AnnotationRenderOutput(
            cgImage: finalImage,
            logicalSize: layout.canvasLogicalSize,
            pixelSize: CGSize(width: finalImage.width, height: finalImage.height),
            hasAlphaTransparency: outputHasAlpha,
            imageFrameInCanvas: normImageFrame
        )
    }

    // MARK: - Stage 2: CoreImage Blur / Pixelate

    private static func applyBlurRegions(
        to source: CGImage,
        blurItems: [AnnotationItem],
        scaleFactor: CGFloat
    ) -> CGImage {
        let w = source.width
        let h = source.height
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let targetCS: CGColorSpace
        if let srcCS = source.colorSpace, srcCS.model == .rgb, srcCS.supportsOutput {
            targetCS = srcCS
        } else {
            targetCS = sRGB
        }

        let workingCtx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: targetCS, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let workingCtx else { return source }

        let fullRect = CGRect(x: 0, y: 0, width: w, height: h)
        workingCtx.draw(source, in: fullRect)

        let ciBase = CIImage(cgImage: source)
        let clampedCI = ciBase.clampedToExtent()

        for item in blurItems {
            guard case .blur(let normRect, let style, let intensity) = item.kind else { continue }
            let std = normRect.standardized
            let pxX = std.minX * CGFloat(w)
            let pxW = std.width * CGFloat(w)
            let pxH = std.height * CGFloat(h)
            // Convert top-left normalized Y into CIImage / CGContext bottom-left Y
            let cgY = CGFloat(h) - (std.maxY * CGFloat(h))
            let regionRect = CGRect(x: floor(pxX), y: floor(cgY), width: ceil(pxW), height: ceil(pxH))
                .intersection(fullRect)
            guard !regionRect.isNull && regionRect.width >= 1 && regionRect.height >= 1 else { continue }

            let strength = max(0.25, min(2.0, intensity))
            let filtered: CIImage
            switch style {
            case .pixelate:
                let blockScale = max(6.0, 12.0 * scaleFactor * strength)
                filtered = clampedCI.applyingFilter("CIPixellate", parameters: [
                    kCIInputScaleKey: blockScale,
                    kCIInputCenterKey: CIVector(x: regionRect.midX, y: regionRect.midY)
                ]).cropped(to: regionRect)
            case .gaussian:
                let radius = max(6.0, 14.0 * scaleFactor * strength)
                filtered = clampedCI.applyingFilter("CIGaussianBlur", parameters: [
                    kCIInputRadiusKey: radius
                ]).cropped(to: regionRect)
            }

            if let patchCG = sharedCIContext.createCGImage(filtered, from: regionRect, format: .RGBA8, colorSpace: targetCS) {
                workingCtx.saveGState()
                workingCtx.setBlendMode(.copy)
                workingCtx.draw(patchCG, in: regionRect)
                workingCtx.restoreGState()
            }
        }

        return workingCtx.makeImage() ?? source
    }

    // MARK: - Stage 4: Vector Primitives

    private static func mapNormalizedPoint(_ pt: CGPoint, in imageRect: CGRect) -> CGPoint {
        CGPoint(
            x: imageRect.minX + pt.x * imageRect.width,
            y: imageRect.maxY - pt.y * imageRect.height
        )
    }

    private static func mapNormalizedRect(_ norm: CGRect, in imageRect: CGRect) -> CGRect {
        let x = imageRect.minX + norm.minX * imageRect.width
        let w = norm.width * imageRect.width
        let h = norm.height * imageRect.height
        let y = imageRect.maxY - norm.maxY * imageRect.height
        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func drawRectangle(
        in ctx: CGContext,
        normRect: CGRect,
        cornerRadiusPt: CGFloat,
        filled: Bool,
        color: AnnotationColor,
        strokePt: CGFloat,
        imageRect: CGRect,
        scale: CGFloat
    ) {
        let rect = mapNormalizedRect(normRect, in: imageRect)
        guard rect.width >= 1 && rect.height >= 1 else { return }

        let radius = min(cornerRadiusPt * scale, min(rect.width, rect.height) * 0.5)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

        ctx.saveGState()
        if filled {
            let fillColor = AnnotationColor(red: color.red, green: color.green, blue: color.blue, alpha: 0.20)
            ctx.addPath(path)
            ctx.setFillColor(fillColor.cgColor)
            ctx.fillPath()
        }
        ctx.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 3 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
        ctx.addPath(path)
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(strokePt * scale)
        ctx.strokePath()
        ctx.restoreGState()
    }

    private static func drawArrow(
        in ctx: CGContext,
        normStart: CGPoint,
        normEnd: CGPoint,
        color: AnnotationColor,
        strokePt: CGFloat,
        imageRect: CGRect,
        scale: CGFloat
    ) {
        let start = mapNormalizedPoint(normStart, in: imageRect)
        let end = mapNormalizedPoint(normEnd, in: imageRect)
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = hypot(dx, dy)
        guard length >= 2 else { return }

        let lineWidth = strokePt * scale
        let headLength = min(length * 0.45, max(14 * scale, lineWidth * 3.8))
        let headWidth = headLength * 0.72
        let angle = atan2(dy, dx)

        let shaftEnd = CGPoint(
            x: end.x - cos(angle) * (headLength * 0.72),
            y: end.y - sin(angle) * (headLength * 0.72)
        )

        let leftWing = CGPoint(
            x: end.x - cos(angle) * headLength + sin(angle) * (headWidth / 2),
            y: end.y - sin(angle) * headLength - cos(angle) * (headWidth / 2)
        )
        let rightWing = CGPoint(
            x: end.x - cos(angle) * headLength - sin(angle) * (headWidth / 2),
            y: end.y - sin(angle) * headLength + cos(angle) * (headWidth / 2)
        )

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -1.5 * scale), blur: 4 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38))

        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.setLineCap(.round)
        ctx.move(to: start)
        ctx.addLine(to: shaftEnd)
        ctx.strokePath()

        let headPath = CGMutablePath()
        headPath.move(to: end)
        headPath.addLine(to: leftWing)
        headPath.addLine(to: rightWing)
        headPath.closeSubpath()
        ctx.addPath(headPath)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()

        ctx.restoreGState()
    }

    private static func drawNumberedStep(
        in ctx: CGContext,
        normCenter: CGPoint,
        number: Int,
        color: AnnotationColor,
        radiusPt: CGFloat,
        imageRect: CGRect,
        scale: CGFloat
    ) {
        let center = mapNormalizedPoint(normCenter, in: imageRect)
        let r = radiusPt * scale
        let circleRect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)

        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2 * scale), blur: 5 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.42))
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: circleRect)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92))
        ctx.setLineWidth(2.0 * scale)
        ctx.strokeEllipse(in: circleRect)

        let textColor = color.prefersDarkForeground
            ? CGColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1)
            : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, r * 1.12, nil)
        let attr = NSAttributedString(string: "\(number)", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): textColor
        ])
        let line = CTLineCreateWithAttributedString(attr)
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        let textX = center.x - bounds.width / 2 - bounds.minX
        let textY = center.y - bounds.height / 2 - bounds.minY
        ctx.textPosition = CGPoint(x: textX, y: textY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func drawText(
        in ctx: CGContext,
        normOrigin: CGPoint,
        text: String,
        fontSizePt: CGFloat,
        hasPillBackground: Bool,
        color: AnnotationColor,
        imageRect: CGRect,
        scale: CGFloat
    ) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let anchor = mapNormalizedPoint(normOrigin, in: imageRect)
        let fontPx = max(10, fontSizePt * scale)
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontPx, nil)

        let fgColor: CGColor = hasPillBackground
            ? (color.prefersDarkForeground ? CGColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            : color.cgColor

        let attr = NSAttributedString(string: trimmed, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): fgColor
        ])
        let line = CTLineCreateWithAttributedString(attr)
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        let textHeight = ascent + descent

        let padH: CGFloat = hasPillBackground ? 10 * scale : 0
        let padV: CGFloat = hasPillBackground ? 6 * scale : 0
        let pillW = textWidth + padH * 2
        let pillH = textHeight + padV * 2
        // Anchor is top-left of the text box
        let boxRect = CGRect(x: anchor.x, y: anchor.y - pillH, width: pillW, height: pillH)

        ctx.saveGState()
        if hasPillBackground {
            let corner = min(8 * scale, pillH / 2)
            let pillPath = CGPath(roundedRect: boxRect, cornerWidth: corner, cornerHeight: corner, transform: nil)
            ctx.setShadow(offset: CGSize(width: 0, height: -2 * scale), blur: 6 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.35))
            ctx.addPath(pillPath)
            ctx.setFillColor(color.cgColor)
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
        } else {
            ctx.setShadow(offset: CGSize(width: 0, height: -1 * scale), blur: 3 * scale, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.65))
        }

        ctx.textPosition = CGPoint(x: boxRect.minX + padH, y: boxRect.minY + padV + descent)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
