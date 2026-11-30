import CoreGraphics
import Foundation

public struct StitchProgress: Equatable, Sendable {
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let acceptedFrameCount: Int
    public let isLimitReached: Bool

    public init(pixelWidth: Int, pixelHeight: Int, acceptedFrameCount: Int, isLimitReached: Bool) {
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.acceptedFrameCount = acceptedFrameCount
        self.isLimitReached = isLimitReached
    }

    public static let empty = StitchProgress(pixelWidth: 0, pixelHeight: 0, acceptedFrameCount: 0, isLimitReached: false)
}

/// Pure, memory-efficient vertical image stitcher for Manual Scroll Live-Stitch screenshots.
/// Uses middle-band grayscale template matching to detect downward vertical displacement (`dy > 0`),
/// deduplicates static sticky headers & footers, ignores duplicate/upward frames, and enforces a safe height cap.
public final class ImageStitcher: @unchecked Sendable {
    public static let maxStitchedHeight: Int = 25_000

    private struct GrayFingerprint {
        let width: Int
        let height: Int
        let vStep: Int
        let pixels: [UInt8]
    }

    private let lock = NSLock()
    private let maxHeight: Int

    private var frameWidth: Int = 0
    private var frameHeight: Int = 0
    private var prevFingerprint: GrayFingerprint?
    private var strips: [CGImage] = []
    private var hasStartedScrolling: Bool = false
    private var lockedScrollBottomPx: Int = 0
    private var accumulatedBodyHeight: Int = 0
    private var lastFooterFrame: CGImage?
    private var acceptedFrameCount: Int = 0
    private var isLimitReached: Bool = false

    public init(maxHeight: Int = ImageStitcher.maxStitchedHeight) {
        self.maxHeight = max(64, maxHeight)
    }

    public var progress: StitchProgress {
        lock.withLock {
            currentProgressLocked()
        }
    }

    public func reset() {
        lock.withLock {
            frameWidth = 0
            frameHeight = 0
            prevFingerprint = nil
            strips.removeAll()
            hasStartedScrolling = false
            lockedScrollBottomPx = 0
            accumulatedBodyHeight = 0
            lastFooterFrame = nil
            acceptedFrameCount = 0
            isLimitReached = false
        }
    }

    @discardableResult
    public func appendFrame(_ frame: CGImage) -> StitchProgress {
        guard frame.width > 0 && frame.height > 0 else {
            return progress
        }

        guard let currFP = Self.makeFingerprint(for: frame) else {
            return progress
        }

        return lock.withLock {
            if isLimitReached {
                return currentProgressLocked()
            }

            // First frame establishes dimensions and base strip.
            if acceptedFrameCount == 0 {
                frameWidth = frame.width
                frameHeight = frame.height
                prevFingerprint = currFP
                let initialCap = min(frame.height, maxHeight)
                let baseStrip: CGImage
                if initialCap < frame.height,
                   let cropped = frame.cropping(to: CGRect(x: 0, y: 0, width: frame.width, height: initialCap)) {
                    baseStrip = cropped
                    isLimitReached = true
                } else {
                    baseStrip = frame
                }
                strips = [baseStrip]
                accumulatedBodyHeight = baseStrip.height
                lastFooterFrame = frame
                acceptedFrameCount = 1
                if accumulatedBodyHeight >= maxHeight {
                    isLimitReached = true
                }
                return currentProgressLocked()
            }

            // Reject frames with mismatched dimensions.
            guard frame.width == frameWidth,
                  frame.height == frameHeight,
                  let prevFP = prevFingerprint,
                  prevFP.width == currFP.width,
                  prevFP.height == currFP.height
            else {
                return currentProgressLocked()
            }

            // 1. Skip unchanged frames quickly via middle-band MAD.
            let midStart = currFP.height * 35 / 100
            let midEnd = currFP.height * 75 / 100
            let zeroMidMAD = Self.bandMAD(a: prevFP, b: currFP, rowStartA: midStart, rowStartB: midStart, rowCount: max(1, midEnd - midStart))
            if zeroMidMAD < 1.2 {
                return currentProgressLocked()
            }

            // 2. Detect static sticky header & footer rows between prev and curr.
            let maxStickyTop = currFP.height * 35 / 100
            let maxStickyBottom = currFP.height * 25 / 100
            var stickyTop = 0
            while stickyTop < maxStickyTop && Self.rowMAD(a: prevFP, rowA: stickyTop, b: currFP, rowB: stickyTop) < 3.0 {
                stickyTop += 1
            }
            var stickyBottom = 0
            while stickyBottom < maxStickyBottom {
                let r = currFP.height - 1 - stickyBottom
                if Self.rowMAD(a: prevFP, rowA: r, b: currFP, rowB: r) < 3.0 {
                    stickyBottom += 1
                } else {
                    break
                }
            }

            let scrollTop = stickyTop
            let scrollBottom = currFP.height - stickyBottom
            let scrollH = scrollBottom - scrollTop
            guard scrollH >= 32 else {
                return currentProgressLocked()
            }

            // 3. Bidirectional template matching in scrolling viewport to verify downward displacement `dy > 0`
            // and reject upward scrolls or ambiguous repetitive textures.
            let templateH = min(80, max(20, scrollH / 4))
            let templateStart = scrollTop + max(4, (scrollH - templateH) * 65 / 100)
            guard templateStart + templateH <= scrollBottom else {
                return currentProgressLocked()
            }
            let minShift = max(2, 4 / max(1, currFP.vStep))
            let maxDownShift = min(templateStart - scrollTop, scrollH - 16)
            guard maxDownShift >= minShift else {
                return currentProgressLocked()
            }

            let zeroTemplateMAD = Self.bandMAD(
                a: prevFP, b: currFP,
                rowStartA: templateStart, rowStartB: templateStart,
                rowCount: templateH
            )
            // If template region itself didn't move meaningfully, skip.
            if zeroTemplateMAD < 2.0 {
                return currentProgressLocked()
            }

            var bestDownDy = 0
            var bestDownMAD = Double.greatestFiniteMagnitude
            for dy in minShift...maxDownShift {
                let candidateRowB = templateStart - dy
                let mad = Self.bandMAD(
                    a: prevFP, b: currFP,
                    rowStartA: templateStart, rowStartB: candidateRowB,
                    rowCount: templateH
                )
                if mad < bestDownMAD {
                    bestDownMAD = mad
                    bestDownDy = dy
                }
            }

            // Also check upward scroll correlation (using an upper-middle template moving downward in curr)
            // so upward scroll is cleanly rejected instead of falsely matching a coincidental downward offset.
            let upTemplateStart = scrollTop + max(4, (scrollH - templateH) * 35 / 100)
            let maxUpShift = min(scrollBottom - (upTemplateStart + templateH), scrollH - 16)
            var bestUpMAD = Double.greatestFiniteMagnitude
            if maxUpShift >= minShift {
                for dy in minShift...maxUpShift {
                    let mad = Self.bandMAD(
                        a: prevFP, b: currFP,
                        rowStartA: upTemplateStart, rowStartB: upTemplateStart + dy,
                        rowCount: templateH
                    )
                    if mad < bestUpMAD {
                        bestUpMAD = mad
                    }
                }
            }

            // Require high confidence, clear improvement over zero shift, and strictly stronger downward than upward match.
            guard bestDownDy >= minShift,
                  bestDownMAD < 12.0,
                  bestDownMAD < zeroTemplateMAD * 0.65,
                  bestDownMAD < bestUpMAD * 0.80
            else {
                return currentProgressLocked()
            }

            let dyPx = bestDownDy * currFP.vStep
            let detectedBottomPx = min(frameHeight, scrollBottom * currFP.vStep)

            if !hasStartedScrolling {
                lockedScrollBottomPx = max(32, detectedBottomPx)
                let footerH = frameHeight - lockedScrollBottomPx
                if footerH > 0, let first = strips.first,
                   let trimmedFirst = first.cropping(to: CGRect(x: 0, y: 0, width: frameWidth, height: lockedScrollBottomPx)) {
                    strips[0] = trimmedFirst
                    accumulatedBodyHeight = trimmedFirst.height
                }
                hasStartedScrolling = true
            }

            let effectiveBottom = lockedScrollBottomPx
            let footerH = max(0, frameHeight - effectiveBottom)
            let maxBodyHeight = max(1, maxHeight - footerH)
            let remainingBody = maxBodyHeight - accumulatedBodyHeight
            guard remainingBody > 0 else {
                isLimitReached = true
                return currentProgressLocked()
            }

            let clampedDy = min(dyPx, effectiveBottom)
            let stripH = min(clampedDy, remainingBody)
            guard stripH > 0 else {
                isLimitReached = true
                return currentProgressLocked()
            }

            let cropOriginY = max(0, effectiveBottom - clampedDy)
            guard let newStrip = frame.cropping(to: CGRect(x: 0, y: cropOriginY, width: frameWidth, height: stripH)) else {
                return currentProgressLocked()
            }

            strips.append(newStrip)
            accumulatedBodyHeight += newStrip.height
            lastFooterFrame = frame
            prevFingerprint = currFP
            acceptedFrameCount += 1

            if accumulatedBodyHeight >= maxBodyHeight {
                isLimitReached = true
            }

            return currentProgressLocked()
        }
    }

    public func finalize() -> CGImage? {
        lock.withLock {
            guard !strips.isEmpty else { return nil }
            if !hasStartedScrolling || strips.count == 1 {
                return strips[0]
            }

            let footerH = max(0, frameHeight - lockedScrollBottomPx)
            let totalHeight = min(maxHeight, accumulatedBodyHeight + footerH)
            guard frameWidth > 0 && totalHeight > 0 else { return strips.first }

            let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
            let preferredCS: CGColorSpace
            if let srcCS = strips[0].colorSpace, srcCS.model == .rgb, srcCS.supportsOutput {
                preferredCS = srcCS
            } else {
                preferredCS = sRGB
            }

            let ctx = CGContext(
                data: nil,
                width: frameWidth,
                height: totalHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: preferredCS,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) ?? CGContext(
                data: nil,
                width: frameWidth,
                height: totalHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )

            guard let ctx else { return strips.first }

            var yFromTop = 0
            for strip in strips {
                let drawH = min(strip.height, totalHeight - yFromTop)
                guard drawH > 0 else { break }
                let cgY = totalHeight - yFromTop - drawH
                if drawH == strip.height {
                    ctx.draw(strip, in: CGRect(x: 0, y: cgY, width: frameWidth, height: drawH))
                } else if let partial = strip.cropping(to: CGRect(x: 0, y: 0, width: frameWidth, height: drawH)) {
                    ctx.draw(partial, in: CGRect(x: 0, y: cgY, width: frameWidth, height: drawH))
                }
                yFromTop += drawH
            }

            // Append sticky footer once from the last accepted frame
            let remainingForFooter = totalHeight - yFromTop
            if remainingForFooter > 0,
               let footerSource = lastFooterFrame,
               let footerStrip = footerSource.cropping(to: CGRect(x: 0, y: lockedScrollBottomPx, width: frameWidth, height: min(footerH, remainingForFooter))) {
                let cgY = totalHeight - yFromTop - footerStrip.height
                ctx.draw(footerStrip, in: CGRect(x: 0, y: cgY, width: frameWidth, height: footerStrip.height))
            }

            return ctx.makeImage()
        }
    }

    // MARK: - Private Helpers

    private func currentProgressLocked() -> StitchProgress {
        let footerH = hasStartedScrolling ? max(0, frameHeight - lockedScrollBottomPx) : 0
        let totalH = min(maxHeight, accumulatedBodyHeight + footerH)
        return StitchProgress(
            pixelWidth: frameWidth,
            pixelHeight: totalH,
            acceptedFrameCount: acceptedFrameCount,
            isLimitReached: isLimitReached
        )
    }

    private static func makeFingerprint(for image: CGImage) -> GrayFingerprint? {
        let vStep = image.height > 900 ? 2 : 1
        let fpW = min(128, max(16, image.width))
        let fpH = max(16, image.height / vStep)

        var buffer = [UInt8](repeating: 0, count: fpW * fpH)
        let grayCS = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &buffer,
            width: fpW,
            height: fpH,
            bitsPerComponent: 8,
            bytesPerRow: fpW,
            space: grayCS,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: fpW, height: fpH))
        return GrayFingerprint(width: fpW, height: fpH, vStep: vStep, pixels: buffer)
    }

    private static func rowMAD(a: GrayFingerprint, rowA: Int, b: GrayFingerprint, rowB: Int) -> Double {
        let w = a.width
        let offsetA = rowA * w
        let offsetB = rowB * w
        var sum = 0
        for x in 0..<w {
            sum += abs(Int(a.pixels[offsetA + x]) - Int(b.pixels[offsetB + x]))
        }
        return Double(sum) / Double(w)
    }

    private static func bandMAD(
        a: GrayFingerprint,
        b: GrayFingerprint,
        rowStartA: Int,
        rowStartB: Int,
        rowCount: Int
    ) -> Double {
        let w = a.width
        let rStep = rowCount > 40 ? 2 : 1
        var sum = 0
        var samples = 0
        var r = 0
        while r < rowCount {
            let offA = (rowStartA + r) * w
            let offB = (rowStartB + r) * w
            var x = 0
            while x < w {
                sum += abs(Int(a.pixels[offA + x]) - Int(b.pixels[offB + x]))
                samples += 1
                x += 2
            }
            r += rStep
        }
        guard samples > 0 else { return 255.0 }
        return Double(sum) / Double(samples)
    }
}
