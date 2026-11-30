import CoreGraphics
import Foundation

public enum AnnotationTool: String, CaseIterable, Identifiable, Sendable {
    case select = "Select"
    case crop = "Crop"
    case arrow = "Arrow"
    case rectangle = "Rect"
    case text = "Text"
    case blur = "Blur"
    case numberedStep = "Step"
    case background = "Bg"

    public var id: String { rawValue }

    public var systemImage: String {
        switch self {
        case .select: return "cursorarrow"
        case .crop: return "crop"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .text: return "textformat"
        case .blur: return "eye.slash"
        case .numberedStep: return "1.circle.fill"
        case .background: return "square.on.square.squareshape.controlhandles"
        }
    }

    public var helpText: String {
        switch self {
        case .select: return "Select / Geser / Ubah Ukuran / Hapus (V)"
        case .crop: return "Crop gambar non-destructive (C)"
        case .arrow: return "Gambar panah (A)"
        case .rectangle: return "Gambar kotak highlight (R)"
        case .text: return "Tambah label teks (T)"
        case .blur: return "Sensor area dengan Pixelate / Blur (B)"
        case .numberedStep: return "Tambah lencana langkah 1, 2, 3… (N)"
        case .background: return "Atur Background Padding & Rounded Corners"
        }
    }
}

public struct AnnotationColor: Equatable, Codable, Sendable, Hashable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1.0) {
        self.red = min(1, max(0, red))
        self.green = min(1, max(0, green))
        self.blue = min(1, max(0, blue))
        self.alpha = min(1, max(0, alpha))
    }

    public static let red = AnnotationColor(red: 0.96, green: 0.26, blue: 0.24)
    public static let orange = AnnotationColor(red: 1.0, green: 0.58, blue: 0.14)
    public static let yellow = AnnotationColor(red: 0.99, green: 0.84, blue: 0.18)
    public static let green = AnnotationColor(red: 0.22, green: 0.82, blue: 0.44)
    public static let blue = AnnotationColor(red: 0.16, green: 0.54, blue: 0.99)
    public static let purple = AnnotationColor(red: 0.66, green: 0.36, blue: 0.98)
    public static let white = AnnotationColor(red: 1.0, green: 1.0, blue: 1.0)
    public static let black = AnnotationColor(red: 0.10, green: 0.10, blue: 0.12)

    public static let palette: [AnnotationColor] = [
        .red, .orange, .yellow, .green, .blue, .purple, .white, .black
    ]

    public var cgColor: CGColor {
        CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    /// Relative luminance heuristic to pick legible foreground text color.
    public var prefersDarkForeground: Bool {
        let lum = 0.299 * red + 0.587 * green + 0.114 * blue
        return lum > 0.68
    }
}

public enum AnnotationStrokeSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case small = "S"
    case medium = "M"
    case large = "L"

    public var id: String { rawValue }

    public var pointWidth: CGFloat {
        switch self {
        case .small: return 2.5
        case .medium: return 4.5
        case .large: return 7.5
        }
    }

    public var textFontSize: CGFloat {
        switch self {
        case .small: return 15
        case .medium: return 20
        case .large: return 28
        }
    }

    public var stepBadgeRadius: CGFloat {
        switch self {
        case .small: return 13
        case .medium: return 17
        case .large: return 22
        }
    }
}

public enum AnnotationBlurStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case pixelate = "Pixelate"
    case gaussian = "Blur"

    public var id: String { rawValue }
}

public enum AnnotationPaddingSize: String, CaseIterable, Identifiable, Codable, Sendable {
    case none = "Off"
    case small = "S"
    case medium = "M"
    case large = "L"

    public var id: String { rawValue }

    public var points: CGFloat {
        switch self {
        case .none: return 0
        case .small: return 24
        case .medium: return 48
        case .large: return 76
        }
    }
}

public enum AnnotationBackdropPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case transparent = "Transparan"
    case solidWhite = "Putih"
    case solidDark = "Gelap"
    case gradientOcean = "Ocean"
    case gradientSunset = "Sunset"
    case gradientViolet = "Violet"
    case gradientEmerald = "Emerald"

    public var id: String { rawValue }

    public var isOpaque: Bool {
        self != .transparent
    }

    public var gradientColors: (start: AnnotationColor, end: AnnotationColor)? {
        switch self {
        case .transparent:
            return nil
        case .solidWhite:
            return (AnnotationColor(red: 0.97, green: 0.97, blue: 0.98), AnnotationColor(red: 0.97, green: 0.97, blue: 0.98))
        case .solidDark:
            return (AnnotationColor(red: 0.11, green: 0.12, blue: 0.15), AnnotationColor(red: 0.11, green: 0.12, blue: 0.15))
        case .gradientOcean:
            return (AnnotationColor(red: 0.08, green: 0.44, blue: 0.92), AnnotationColor(red: 0.14, green: 0.76, blue: 0.86))
        case .gradientSunset:
            return (AnnotationColor(red: 0.95, green: 0.32, blue: 0.36), AnnotationColor(red: 0.99, green: 0.68, blue: 0.24))
        case .gradientViolet:
            return (AnnotationColor(red: 0.36, green: 0.20, blue: 0.86), AnnotationColor(red: 0.84, green: 0.30, blue: 0.72))
        case .gradientEmerald:
            return (AnnotationColor(red: 0.06, green: 0.56, blue: 0.46), AnnotationColor(red: 0.28, green: 0.84, blue: 0.54))
        }
    }
}

public struct AnnotationBackgroundConfig: Equatable, Codable, Sendable {
    public var padding: AnnotationPaddingSize
    public var cornerRadius: CGFloat
    public var shadowEnabled: Bool
    public var backdrop: AnnotationBackdropPreset

    public init(
        padding: AnnotationPaddingSize = .none,
        cornerRadius: CGFloat = 12,
        shadowEnabled: Bool = true,
        backdrop: AnnotationBackdropPreset = .gradientOcean
    ) {
        self.padding = padding
        self.cornerRadius = max(0, min(48, cornerRadius))
        self.shadowEnabled = shadowEnabled
        self.backdrop = backdrop
    }

    public static let none = AnnotationBackgroundConfig(padding: .none, cornerRadius: 0, shadowEnabled: false, backdrop: .transparent)

    public var isActive: Bool {
        padding != .none || cornerRadius > 0
    }
}

/// Geometry coordinates are stored normalized in `0...1` over the cropped image (top-left origin).
public enum AnnotationItemKind: Equatable, Codable, Sendable {
    case arrow(start: CGPoint, end: CGPoint)
    case rectangle(rect: CGRect, cornerRadius: CGFloat, filled: Bool)
    case text(origin: CGPoint, text: String, fontSize: CGFloat, hasPillBackground: Bool)
    case blur(rect: CGRect, style: AnnotationBlurStyle, intensity: CGFloat)
    case numberedStep(center: CGPoint, number: Int)
}

public struct AnnotationItem: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var kind: AnnotationItemKind
    public var color: AnnotationColor
    public var strokeSize: AnnotationStrokeSize

    public init(
        id: UUID = UUID(),
        kind: AnnotationItemKind,
        color: AnnotationColor = .red,
        strokeSize: AnnotationStrokeSize = .medium
    ) {
        self.id = id
        self.kind = kind
        self.color = color
        self.strokeSize = strokeSize
    }
}

public struct AnnotationSnapshot: Equatable, Codable, Sendable {
    public let items: [AnnotationItem]
    public let cropRect: CGRect?
    public let background: AnnotationBackgroundConfig
    public let nextStepNumber: Int
}

/// Non-destructive annotation document with bounded Undo/Redo history and normalized hit-testing.
public struct AnnotationDocument: Equatable, Sendable {
    public static let maxHistoryDepth = 50
    public static let minCropDimension: CGFloat = 0.05

    public private(set) var items: [AnnotationItem] = []
    public private(set) var cropRect: CGRect? = nil
    public private(set) var background: AnnotationBackgroundConfig = .none
    public private(set) var nextStepNumber: Int = 1

    private var undoStack: [AnnotationSnapshot] = []
    private var redoStack: [AnnotationSnapshot] = []

    public init() {}

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    public var hasAnnotations: Bool {
        !items.isEmpty || cropRect != nil || background.isActive
    }

    public func currentSnapshot() -> AnnotationSnapshot {
        AnnotationSnapshot(
            items: items,
            cropRect: cropRect,
            background: background,
            nextStepNumber: nextStepNumber
        )
    }

    /// Explicitly records a snapshot before a continuous drag gesture begins.
    public mutating func commitSnapshot(_ snapshot: AnnotationSnapshot? = nil) {
        let snap = snapshot ?? currentSnapshot()
        if undoStack.last == snap { return }
        undoStack.append(snap)
        if undoStack.count > Self.maxHistoryDepth {
            undoStack.removeFirst(undoStack.count - Self.maxHistoryDepth)
        }
        redoStack.removeAll()
    }

    public mutating func addItem(_ item: AnnotationItem) {
        commitSnapshot()
        items.append(item)
    }

    @discardableResult
    public mutating func addNumberedStep(
        at normalizedCenter: CGPoint,
        color: AnnotationColor,
        strokeSize: AnnotationStrokeSize
    ) -> AnnotationItem {
        commitSnapshot()
        let clamped = Self.clampNormalizedPoint(normalizedCenter)
        let item = AnnotationItem(
            kind: .numberedStep(center: clamped, number: nextStepNumber),
            color: color,
            strokeSize: strokeSize
        )
        items.append(item)
        nextStepNumber += 1
        return item
    }

    public mutating func updateItem(_ updated: AnnotationItem, recordUndo: Bool = true) {
        guard let idx = items.firstIndex(where: { $0.id == updated.id }) else { return }
        if items[idx] == updated { return }
        if recordUndo {
            commitSnapshot()
        }
        items[idx] = updated
    }

    public mutating func deleteItem(id: UUID) {
        guard let idx = items.firstIndex(where: { $0.id == id }) else { return }
        commitSnapshot()
        items.remove(at: idx)
    }

    public mutating func setCropRect(_ rect: CGRect?) {
        let clamped = rect.map { Self.clampNormalizedRect($0, minDimension: Self.minCropDimension) }
        let normalizedTarget: CGRect?
        if let r = clamped, r.minX <= 0.001 && r.minY <= 0.001 && r.width >= 0.998 && r.height >= 0.998 {
            normalizedTarget = nil
        } else {
            normalizedTarget = clamped
        }

        if cropRect == normalizedTarget { return }
        commitSnapshot()

        let oldCrop = cropRect ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        let newCrop = normalizedTarget ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        if !items.isEmpty {
            items = items.map { Self.remapItem($0, fromCrop: oldCrop, toCrop: newCrop) }
        }
        cropRect = normalizedTarget
    }

    /// Remaps an item's normalized coordinates from `oldCrop` through base-image space into `newCrop`
    /// so annotations (especially Blur redactions) remain anchored to the exact same underlying pixels.
    private static func remapItem(_ item: AnnotationItem, fromCrop oldCrop: CGRect, toCrop newCrop: CGRect) -> AnnotationItem {
        func mapPoint(_ p: CGPoint) -> CGPoint {
            let baseX = oldCrop.minX + p.x * oldCrop.width
            let baseY = oldCrop.minY + p.y * oldCrop.height
            return CGPoint(
                x: (baseX - newCrop.minX) / max(0.0001, newCrop.width),
                y: (baseY - newCrop.minY) / max(0.0001, newCrop.height)
            )
        }
        func mapRect(_ r: CGRect) -> CGRect {
            let p1 = mapPoint(CGPoint(x: r.minX, y: r.minY))
            let p2 = mapPoint(CGPoint(x: r.maxX, y: r.maxY))
            return CGRect(x: p1.x, y: p1.y, width: p2.x - p1.x, height: p2.y - p1.y)
        }

        var copy = item
        switch item.kind {
        case .arrow(let start, let end):
            copy.kind = .arrow(start: mapPoint(start), end: mapPoint(end))
        case .rectangle(let rect, let radius, let filled):
            copy.kind = .rectangle(rect: mapRect(rect), cornerRadius: radius, filled: filled)
        case .blur(let rect, let style, let intensity):
            copy.kind = .blur(rect: mapRect(rect), style: style, intensity: intensity)
        case .text(let origin, let text, let fontSize, let pill):
            copy.kind = .text(origin: mapPoint(origin), text: text, fontSize: fontSize, hasPillBackground: pill)
        case .numberedStep(let center, let number):
            copy.kind = .numberedStep(center: mapPoint(center), number: number)
        }
        return copy
    }

    public mutating func setBackground(_ newBackground: AnnotationBackgroundConfig, recordUndo: Bool = true) {
        if background == newBackground { return }
        if recordUndo {
            commitSnapshot()
        }
        background = newBackground
    }

    public mutating func resetAll() {
        guard hasAnnotations else { return }
        commitSnapshot()
        items.removeAll()
        cropRect = nil
        background = .none
        nextStepNumber = 1
    }

    public mutating func undo() {
        guard let prev = undoStack.popLast() else { return }
        redoStack.append(currentSnapshot())
        applySnapshot(prev)
    }

    public mutating func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentSnapshot())
        applySnapshot(next)
    }

    private mutating func applySnapshot(_ snapshot: AnnotationSnapshot) {
        items = snapshot.items
        cropRect = snapshot.cropRect
        background = snapshot.background
        nextStepNumber = snapshot.nextStepNumber
    }

    // MARK: - Geometry Clamping & Hit Testing

    public static func clampNormalizedPoint(_ pt: CGPoint) -> CGPoint {
        CGPoint(x: min(1.0, max(0.0, pt.x)), y: min(1.0, max(0.0, pt.y)))
    }

    public static func clampNormalizedRect(_ rect: CGRect, minDimension: CGFloat = minCropDimension) -> CGRect {
        let standardized = rect.standardized
        let minD = min(1.0, max(0.005, minDimension))
        let w = min(1.0, max(minD, standardized.width))
        let h = min(1.0, max(minD, standardized.height))
        let x = min(1.0 - w, max(0.0, standardized.origin.x))
        let y = min(1.0 - h, max(0.0, standardized.origin.y))
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Translates an item by `(dx, dy)` in normalized cropped-image space while keeping it inside `0...1`.
    public static func translatedItem(_ item: AnnotationItem, by delta: CGSize) -> AnnotationItem {
        var copy = item
        switch item.kind {
        case .arrow(let start, let end):
            let s = clampNormalizedPoint(CGPoint(x: start.x + delta.width, y: start.y + delta.height))
            let e = clampNormalizedPoint(CGPoint(x: end.x + delta.width, y: end.y + delta.height))
            copy.kind = .arrow(start: s, end: e)
        case .rectangle(let rect, let radius, let filled):
            let moved = CGRect(x: rect.origin.x + delta.width, y: rect.origin.y + delta.height, width: rect.width, height: rect.height)
            copy.kind = .rectangle(rect: clampNormalizedRect(moved, minDimension: 0.01), cornerRadius: radius, filled: filled)
        case .blur(let rect, let style, let intensity):
            let moved = CGRect(x: rect.origin.x + delta.width, y: rect.origin.y + delta.height, width: rect.width, height: rect.height)
            copy.kind = .blur(rect: clampNormalizedRect(moved, minDimension: 0.01), style: style, intensity: intensity)
        case .text(let origin, let text, let fontSize, let pill):
            let next = clampNormalizedPoint(CGPoint(x: origin.x + delta.width, y: origin.y + delta.height))
            copy.kind = .text(origin: next, text: text, fontSize: fontSize, hasPillBackground: pill)
        case .numberedStep(let center, let number):
            let next = clampNormalizedPoint(CGPoint(x: center.x + delta.width, y: center.y + delta.height))
            copy.kind = .numberedStep(center: next, number: number)
        }
        return copy
    }

    /// Top-most item hit-testing in normalized cropped-image coordinates.
    public func hitTest(normalizedPoint pt: CGPoint, imageLogicalSize: CGSize) -> UUID? {
        let w = max(1, imageLogicalSize.width)
        let h = max(1, imageLogicalSize.height)
        let ptPx = CGPoint(x: pt.x * w, y: pt.y * h)

        for item in items.reversed() {
            switch item.kind {
            case .arrow(let start, let end):
                let a = CGPoint(x: start.x * w, y: start.y * h)
                let b = CGPoint(x: end.x * w, y: end.y * h)
                let tolerance = max(12.0, item.strokeSize.pointWidth * 2.5)
                if Self.distanceFromPoint(ptPx, toSegment: a, b) <= tolerance {
                    return item.id
                }

            case .rectangle(let rect, _, let filled):
                let r = CGRect(x: rect.minX * w, y: rect.minY * h, width: rect.width * w, height: rect.height * h)
                let tol = max(10.0, item.strokeSize.pointWidth * 2.0)
                if filled {
                    if r.insetBy(dx: -tol, dy: -tol).contains(ptPx) { return item.id }
                } else {
                    let outer = r.insetBy(dx: -tol, dy: -tol)
                    let inner = r.insetBy(dx: tol, dy: tol)
                    if outer.contains(ptPx) && (inner.isNull || inner.isEmpty || !inner.contains(ptPx)) {
                        return item.id
                    }
                }

            case .blur(let rect, _, _):
                let r = CGRect(x: rect.minX * w, y: rect.minY * h, width: rect.width * w, height: rect.height * h)
                if r.insetBy(dx: -6, dy: -6).contains(ptPx) {
                    return item.id
                }

            case .numberedStep(let center, _):
                let c = CGPoint(x: center.x * w, y: center.y * h)
                let radius = item.strokeSize.stepBadgeRadius + 6
                if hypot(ptPx.x - c.x, ptPx.y - c.y) <= radius {
                    return item.id
                }

            case .text(let origin, let text, let fontSize, _):
                let approxW = max(48, CGFloat(max(1, text.count)) * fontSize * 0.62 + 20)
                let approxH = fontSize * 1.6 + 10
                let box = CGRect(x: origin.x * w - 6, y: origin.y * h - 6, width: approxW, height: approxH)
                if box.contains(ptPx) {
                    return item.id
                }
            }
        }
        return nil
    }

    private static func distanceFromPoint(_ p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lenSq = dx * dx + dy * dy
        if lenSq <= 0.0001 {
            return hypot(p.x - a.x, p.y - a.y)
        }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lenSq))
        let proj = CGPoint(x: a.x + t * dx, y: a.y + t * dy)
        return hypot(p.x - proj.x, p.y - proj.y)
    }
}
