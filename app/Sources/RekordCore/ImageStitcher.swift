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
/// Uses full-overlap validated grayscale template matching to detect downward vertical displacement (`dy > 0`, up to ~80% viewport),
/// deduplicates static sticky headers & footers (robust to scrollbars/cursors), materializes compact strip bitmaps
/// so full-viewport frames are never retained, ignores duplicate/upward frames, and enforces a safe 25,000 px height cap.
public final class ImageStitcher: @unchecked Sendable {
    public static let maxStitchedHeight: Int = 25_000

    private struct GrayFingerprint {
        let width: Int
        let height: Int
        let vStep: Int
        let activeColumns: Int // Excludes rightmost scrollbar columns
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
    private var lastFooterStrip: CGImage?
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

    /// Total backing bitmap bytes retained across materialized strips + footer (used to verify no parent-frame retention).
    public var debugTotalRetainedStripBytes: Int {
        lock.withLock {
            var total = 0
            for strip in strips {
                if let cfData = strip.dataProvider?.data {
                    total += CFDataGetLength(cfData)
                } else {
                    total += strip.bytesPerRow * strip.height
                }
            }
            if let footer = lastFooterStrip {
                if let cfData = footer.dataProvider?.data {
                    total += CFDataGetLength(cfData)
                } else {
                    total += footer.bytesPerRow * footer.height
                }
            }
            return total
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
            lastFooterStrip = nil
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

            // First frame establishes dimensions and materialized base strip.
            if acceptedFrameCount == 0 {
                frameWidth = frame.width
                frameHeight = frame.height
                prevFingerprint = currFP
                let initialCap = min(frame.height, maxHeight)
                guard let baseStrip = Self.materializeStrip(
                    from: frame,
                    yFromTop: 0,
                    height: initialCap
                ) else {
                    return currentProgressLocked()
                }
                strips = [baseStrip]
                accumulatedBodyHeight = baseStrip.height
                lastFooterStrip = nil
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
            let midStart = currFP.height * 30 / 100
            let midEnd = currFP.height * 75 / 100
            let zeroMidMAD = Self.bandMAD(
                a: prevFP, b: currFP,
                rowStartA: midStart, rowStartB: midStart,
                rowCount: max(1, midEnd - midStart)
            )
            if zeroMidMAD < 1.0 {
                return currentProgressLocked()
            }

            // 2. Detect static sticky header & footer rows (tolerant to scrollbars & mouse cursor outliers).
            let maxStickyTop = currFP.height * 35 / 100
            let maxStickyBottom = currFP.height * 25 / 100
            var stickyTop = 0
            while stickyTop < maxStickyTop && Self.isStaticRow(a: prevFP, b: currFP, row: stickyTop) {
                stickyTop += 1
            }
            var stickyBottom = 0
            while stickyBottom < maxStickyBottom {
                let r = currFP.height - 1 - stickyBottom
                if Self.isStaticRow(a: prevFP, b: currFP, row: r) {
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

            // 3. High-range downward template matching (supports fast trackpad scrolls up to ~80% of scrollH)
            // validated symmetrically across the FULL overlapping viewport to handle white/prose pages cleanly.
            let minShift = max(2, 4 / max(1, currFP.vStep))
            let templateH = min(64, max(18, scrollH / 6))

            // Primary template anchored near the bottom of the scrolling viewport for maximum shift range (~83% of scrollH);
            // fall back upward to 60% if the bottom strip is uniform whitespace.
            let primaryStart = max(scrollTop + 4, scrollBottom - templateH - 2)
            let fallbackStart = scrollTop + max(4, (scrollH - templateH) * 60 / 100)
            let primaryZeroMAD = Self.bandMAD(a: prevFP, b: currFP, rowStartA: primaryStart, rowStartB: primaryStart, rowCount: templateH)
            let templateStart: Int
            if primaryZeroMAD >= 1.8 {
                templateStart = primaryStart
            } else {
                let fallbackZeroMAD = Self.bandMAD(a: prevFP, b: currFP, rowStartA: fallbackStart, rowStartB: fallbackStart, rowCount: templateH)
                guard fallbackZeroMAD >= 1.8 else {
                    return currentProgressLocked()
                }
                templateStart = fallbackStart
            }

            let maxDownShift = min(templateStart - scrollTop, scrollH - 16)
            guard maxDownShift >= minShift else {
                return currentProgressLocked()
            }

            // Find top 3 downward candidates via template strip, then score over full overlap viewport.
            var candidates: [(dy: Int, mad: Double)] = []
            for dy in minShift...maxDownShift {
                let mad = Self.bandMAD(
                    a: prevFP, b: currFP,
                    rowStartA: templateStart, rowStartB: templateStart - dy,
                    rowCount: templateH
                )
                if mad < 14.0 {
                    candidates.append((dy, mad))
                }
            }
            guard !candidates.isEmpty else {
                return currentProgressLocked()
            }
            candidates.sort { $0.mad < $1.mad }

            var bestDownDy = 0
            var bestFullDownMAD = Double.greatestFiniteMagnitude
            for cand in candidates.prefix(5) {
                let overlapH = scrollH - cand.dy
                guard overlapH >= 16 else { continue }
                let fullMAD = Self.bandMAD(
                    a: prevFP, b: currFP,
                    rowStartA: scrollTop + cand.dy,
                    rowStartB: scrollTop,
                    rowCount: overlapH
                )
                if fullMAD < bestFullDownMAD {
                    bestFullDownMAD = fullMAD
                    bestDownDy = cand.dy
                }
            }

            let zeroFullMAD = Self.bandMAD(
                a: prevFP, b: currFP,
                rowStartA: scrollTop, rowStartB: scrollTop,
                rowCount: scrollH
            )

            // Symmetrically verify best upward candidate over FULL overlap viewport so upward scrolls
            // are always rejected without ever letting `0.0 < 0.0` reject a true downward match.
            let upTemplateStart = scrollTop + max(4, (scrollH - templateH) * 18 / 100)
            let maxUpShift = min(scrollBottom - (upTemplateStart + templateH), scrollH - 16)
            var bestFullUpMAD = Double.greatestFiniteMagnitude
            if maxUpShift >= minShift {
                var upBestDy = 0
                var upBestTplMAD = Double.greatestFiniteMagnitude
                for dy in minShift...maxUpShift {
                    let mad = Self.bandMAD(
                        a: prevFP, b: currFP,
                        rowStartA: upTemplateStart, rowStartB: upTemplateStart + dy,
                        rowCount: templateH
                    )
                    if mad < upBestTplMAD {
                        upBestTplMAD = mad
                        upBestDy = dy
                    }
                }
                if upBestDy >= minShift && upBestTplMAD < 14.0 {
                    let upOverlapH = scrollH - upBestDy
                    if upOverlapH >= 16 {
                        bestFullUpMAD = Self.bandMAD(
                            a: prevFP, b: currFP,
                            rowStartA: scrollTop,
                            rowStartB: scrollTop + upBestDy,
                            rowCount: upOverlapH
                        )
                    }
                }
            }

            // Accept downward shift only when full-overlap match is confident, beats zero-shift,
            // and is not beaten by a genuinely stronger upward shift.
            guard bestDownDy >= minShift,
                  bestFullDownMAD < 10.0,
                  bestFullDownMAD < zeroFullMAD * 0.72
            else {
                return currentProgressLocked()
            }

            if bestFullUpMAD + 0.5 < bestFullDownMAD {
                return currentProgressLocked()
            }
            if bestFullDownMAD > 1.5 && bestFullUpMAD <= bestFullDownMAD * 1.15 {
                return currentProgressLocked()
            }

            let dyPx = bestDownDy * currFP.vStep
            // Avoid manufacturing a fake 1px footer when `vStep > 1` and `stickyBottom == 0`
            let detectedBottomPx = (stickyBottom == 0)
                ? frameHeight
                : min(frameHeight, scrollBottom * currFP.vStep)

            let effectiveBottom = hasStartedScrolling ? lockedScrollBottomPx : max(32, detectedBottomPx)
            let footerH = max(0, frameHeight - effectiveBottom)
            let maxBodyHeight = max(1, maxHeight - footerH)

            let tentativeBodyHeight = hasStartedScrolling
                ? accumulatedBodyHeight
                : min(accumulatedBodyHeight, effectiveBottom)
            let remainingBody = maxBodyHeight - tentativeBodyHeight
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
            guard let newStrip = Self.materializeStrip(
                from: frame,
                yFromTop: cropOriginY,
                height: stripH
            ) else {
                return currentProgressLocked()
            }

            // Transition first frame cleanly only AFTER newStrip materialization succeeds.
            if !hasStartedScrolling {
                lockedScrollBottomPx = effectiveBottom
                if footerH > 0, let first = strips.first, first.height > effectiveBottom,
                   let trimmedFirst = Self.materializeStrip(from: first, yFromTop: 0, height: effectiveBottom) {
                    strips[0] = trimmedFirst
                    accumulatedBodyHeight = trimmedFirst.height
                }
                hasStartedScrolling = true
            }

            strips.append(newStrip)
            accumulatedBodyHeight += newStrip.height
            if footerH > 0 {
                lastFooterStrip = Self.materializeStrip(
                    from: frame,
                    yFromTop: effectiveBottom,
                    height: footerH
                )
            } else {
                lastFooterStrip = nil
            }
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

            let footerH = lastFooterStrip?.height ?? 0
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

            // Append materialized sticky footer once at the bottom
            let remainingForFooter = totalHeight - yFromTop
            if remainingForFooter > 0, let footerStrip = lastFooterStrip {
                let drawH = min(footerStrip.height, remainingForFooter)
                let cgY = totalHeight - yFromTop - drawH
                if drawH == footerStrip.height {
                    ctx.draw(footerStrip, in: CGRect(x: 0, y: cgY, width: frameWidth, height: drawH))
                } else if let partial = footerStrip.cropping(to: CGRect(x: 0, y: 0, width: frameWidth, height: drawH)) {
                    ctx.draw(partial, in: CGRect(x: 0, y: cgY, width: frameWidth, height: drawH))
                }
            }

            return ctx.makeImage()
        }
    }

    // MARK: - Private Helpers

    private func currentProgressLocked() -> StitchProgress {
        let footerH = hasStartedScrolling ? (lastFooterStrip?.height ?? 0) : 0
        let totalH = min(maxHeight, accumulatedBodyHeight + footerH)
        return StitchProgress(
            pixelWidth: frameWidth,
            pixelHeight: totalH,
            acceptedFrameCount: acceptedFrameCount,
            isLimitReached: isLimitReached
        )
    }

    /// Copies only the requested `(0, yFromTop, width, height)` rows into a fresh compact bitmap
    /// so the parent full-viewport `CGImage` is released immediately.
    private static func materializeStrip(from source: CGImage, yFromTop: Int, height: Int) -> CGImage? {
        let w = source.width
        let h = max(0, min(height, source.height - yFromTop))
        guard w > 0 && h > 0 else { return nil }
        guard let subView = source.cropping(to: CGRect(x: 0, y: yFromTop, width: w, height: h)) else {
            return nil
        }

        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let preferredCS: CGColorSpace
        if let srcCS = source.colorSpace, srcCS.model == .rgb, srcCS.supportsOutput {
            preferredCS = srcCS
        } else {
            preferredCS = sRGB
        }

        let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: preferredCS,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) ?? CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )
        guard let ctx else { return nil }
        ctx.draw(subView, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()
    }

    private static func makeFingerprint(for image: CGImage) -> GrayFingerprint? {
        // Keep exact 1px vertical resolution up to 1400px (covers standard Retina windows without ±1px quantization).
        let vStep = image.height > 1400 ? 2 : 1
        let fpW = min(128, max(16, image.width))
        let fpH = max(16, image.height / vStep)
        // Trim rightmost ~6% of columns so macOS overlay scrollbars don't corrupt static-row or template matching.
        let scrollbarTrim = fpW >= 48 ? max(2, fpW / 16) : 0
        let activeCols = max(12, fpW - scrollbarTrim)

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
        return GrayFingerprint(width: fpW, height: fpH, vStep: vStep, activeColumns: activeCols, pixels: buffer)
    }

    /// Tolerates up to 8% outlier columns (e.g. a mouse cursor sitting over a sticky navbar/footer)
    /// while requiring >= 92% of active columns to match tightly.
    private static func isStaticRow(a: GrayFingerprint, b: GrayFingerprint, row: Int) -> Bool {
        let cols = a.activeColumns
        let off = row * a.width
        var changedCount = 0
        let maxOutliers = max(1, cols * 8 / 100)
        for x in 0..<cols {
            if abs(Int(a.pixels[off + x]) - Int(b.pixels[off + x])) > 4 {
                changedCount += 1
                if changedCount > maxOutliers {
                    return false
                }
            }
        }
        return true
    }

    private static func bandMAD(
        a: GrayFingerprint,
        b: GrayFingerprint,
        rowStartA: Int,
        rowStartB: Int,
        rowCount: Int
    ) -> Double {
        let w = a.width
        let cols = a.activeColumns
        let rStep = rowCount > 60 ? 2 : 1
        var sum = 0
        var samples = 0
        var r = 0
        while r < rowCount {
            let offA = (rowStartA + r) * w
            let offB = (rowStartB + r) * w
            var x = 0
            while x < cols {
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
