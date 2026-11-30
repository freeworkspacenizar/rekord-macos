import Foundation
import CoreGraphics

public enum AspectRatioPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case free = "Free"
    case ratio16x9 = "16:9"
    case ratio4x3 = "4:3"
    case ratio1x1 = "1:1"

    public var id: String { rawValue }

    /// Width / height ratio, or nil for unrestricted freeform resizing.
    public var ratio: CGFloat? {
        switch self {
        case .free: return nil
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1.0
        }
    }
}

public enum ResizeHandle: CaseIterable, Equatable, Sendable {
    case topLeft, top, topRight
    case right
    case bottomRight, bottom, bottomLeft
    case left
}

/// Deep module encapsulating dynamic capture region geometry, aspect-ratio clamping,
/// even-pixel encoder alignment, and AppKit <-> ScreenCaptureKit coordinate transforms.
public enum CaptureGeometry {
    public static let minimumDimension: CGFloat = 120

    /// Aligns a dimension down to the nearest even integer (minimum 2) for H.264/HEVC VideoToolbox compatibility.
    public static func evenPixelDimension(_ value: CGFloat) -> Int {
        let floored = max(2, Int(floor(value)))
        return floored % 2 == 0 ? floored : max(2, floored - 1)
    }

    /// Clamps a rectangle inside `bounds` while respecting `minSize`, without altering size if it fits.
    public static func clampRect(_ rect: CGRect, within bounds: CGRect, minSize: CGFloat = minimumDimension) -> CGRect {
        let maxW = max(minSize, bounds.width)
        let maxH = max(minSize, bounds.height)
        let w = min(max(rect.width, minSize), maxW)
        let h = min(max(rect.height, minSize), maxH)

        let minX = bounds.minX
        let maxX = bounds.maxX - w
        let minY = bounds.minY
        let maxY = bounds.maxY - h

        let x = min(max(rect.origin.x, minX), max(minX, maxX))
        let y = min(max(rect.origin.y, minY), max(minY, maxY))
        return CGRect(x: round(x), y: round(y), width: round(w), height: round(h))
    }

    /// Applies an aspect ratio preset around the center of `rect`, clamped to `bounds`.
    public static func applyAspectRatio(_ preset: AspectRatioPreset, to rect: CGRect, within bounds: CGRect) -> CGRect {
        guard let targetRatio = preset.ratio else {
            return clampRect(rect, within: bounds)
        }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        var newWidth = max(rect.width, minimumDimension)
        var newHeight = newWidth / targetRatio

        if newHeight < minimumDimension {
            newHeight = minimumDimension
            newWidth = newHeight * targetRatio
        }

        if newWidth > bounds.width {
            newWidth = bounds.width
            newHeight = newWidth / targetRatio
        }
        if newHeight > bounds.height {
            newHeight = bounds.height
            newWidth = newHeight * targetRatio
        }

        let candidate = CGRect(
            x: center.x - newWidth / 2.0,
            y: center.y - newHeight / 2.0,
            width: newWidth,
            height: newHeight
        )
        return clampRect(candidate, within: bounds)
    }

    /// Computes a resized rectangle in AppKit coordinates (origin at bottom-left) for a dragged handle.
    public static func resize(
        rect: CGRect,
        handle: ResizeHandle,
        delta: CGSize,
        aspectRatio: AspectRatioPreset,
        within bounds: CGRect
    ) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY

        switch handle {
        case .left:
            minX += delta.width
        case .right:
            maxX += delta.width
        case .top:
            maxY += delta.height
        case .bottom:
            minY += delta.height
        case .topLeft:
            minX += delta.width
            maxY += delta.height
        case .topRight:
            maxX += delta.width
            maxY += delta.height
        case .bottomLeft:
            minX += delta.width
            minY += delta.height
        case .bottomRight:
            maxX += delta.width
            minY += delta.height
        }

        // Enforce minimum dimensions while anchoring the opposite edge.
        if maxX - minX < minimumDimension {
            if handle == .left || handle == .topLeft || handle == .bottomLeft {
                minX = maxX - minimumDimension
            } else {
                maxX = minX + minimumDimension
            }
        }
        if maxY - minY < minimumDimension {
            if handle == .bottom || handle == .bottomLeft || handle == .bottomRight {
                minY = maxY - minimumDimension
            } else {
                maxY = minY + minimumDimension
            }
        }

        // Clamp raw edges to display bounds.
        minX = max(bounds.minX, minX)
        maxX = min(bounds.maxX, maxX)
        minY = max(bounds.minY, minY)
        maxY = min(bounds.maxY, maxY)

        if let ratio = aspectRatio.ratio {
            let width = max(minimumDimension, maxX - minX)
            let height = max(minimumDimension, maxY - minY)

            switch handle {
            case .top, .bottom:
                let targetW = min(bounds.width, max(minimumDimension, height * ratio))
                let midX = (minX + maxX) / 2.0
                minX = midX - targetW / 2.0
                maxX = midX + targetW / 2.0
                if minX < bounds.minX {
                    minX = bounds.minX
                    maxX = minX + targetW
                } else if maxX > bounds.maxX {
                    maxX = bounds.maxX
                    minX = maxX - targetW
                }
            case .left, .right:
                let targetH = min(bounds.height, max(minimumDimension, width / ratio))
                let midY = (minY + maxY) / 2.0
                minY = midY - targetH / 2.0
                maxY = midY + targetH / 2.0
                if minY < bounds.minY {
                    minY = bounds.minY
                    maxY = minY + targetH
                } else if maxY > bounds.maxY {
                    maxY = bounds.maxY
                    minY = maxY - targetH
                }
            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                let adjustedH = width / ratio
                if handle == .topLeft || handle == .topRight {
                    maxY = minY + adjustedH
                    if maxY > bounds.maxY {
                        maxY = bounds.maxY
                        let clampedW = (maxY - minY) * ratio
                        if handle == .topLeft {
                            minX = maxX - clampedW
                        } else {
                            maxX = minX + clampedW
                        }
                    }
                } else {
                    minY = maxY - adjustedH
                    if minY < bounds.minY {
                        minY = bounds.minY
                        let clampedW = (maxY - minY) * ratio
                        if handle == .bottomLeft {
                            minX = maxX - clampedW
                        } else {
                            maxX = minX + clampedW
                        }
                    }
                }
            }
        }

        let result = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return clampRect(result, within: bounds)
    }

    /// Moves a rectangle by `delta` while locking its width and height (used for live panning during recording).
    public static func pan(rect: CGRect, by delta: CGSize, within bounds: CGRect) -> CGRect {
        let moved = CGRect(
            x: rect.origin.x + delta.width,
            y: rect.origin.y + delta.height,
            width: rect.width,
            height: rect.height
        )
        return clampRect(moved, within: bounds, minSize: min(rect.width, rect.height))
    }

    /// Converts a selection rect in AppKit display-local coordinates (origin bottom-left, points)
    /// into ScreenCaptureKit `sourceRect` coordinates (origin top-left, points).
    public static func screenCaptureSourceRect(
        appKitLocalRect: CGRect,
        displaySizePoints: CGSize
    ) -> CGRect {
        let clamped = clampRect(
            appKitLocalRect,
            within: CGRect(origin: .zero, size: displaySizePoints)
        )
        let flippedY = displaySizePoints.height - (clamped.origin.y + clamped.height)
        return CGRect(
            x: round(clamped.origin.x),
            y: round(max(0, flippedY)),
            width: round(clamped.width),
            height: round(clamped.height)
        )
    }

    /// Computes output capture pixel dimensions (even-aligned) for a logical point size and display backing scale.
    public static func capturePixelSize(logicalSize: CGSize, scaleFactor: CGFloat) -> (width: Int, height: Int) {
        let w = evenPixelDimension(logicalSize.width * max(1.0, scaleFactor))
        let h = evenPixelDimension(logicalSize.height * max(1.0, scaleFactor))
        return (w, h)
    }

    /// Default centered selection rect (60% width × 55% height, clamped cleanly) for a display.
    public static func defaultSelectionRect(for displaySize: CGSize) -> CGRect {
        let w = min(max(640, displaySize.width * 0.55), displaySize.width - 80)
        let h = min(max(400, displaySize.height * 0.55), displaySize.height - 140)
        let rect = CGRect(
            x: (displaySize.width - w) / 2.0,
            y: (displaySize.height - h) / 2.0,
            width: w,
            height: h
        )
        return clampRect(rect, within: CGRect(origin: .zero, size: displaySize))
    }
}
