import AppKit
import SwiftUI
import RekordCore

enum OverlayMode: Equatable {
    case selecting
    case countdown
    case recording
    case paused
}

@MainActor
final class OverlayToolbarState: ObservableObject {
    @Published var mode: OverlayMode = .selecting
    @Published var aspectRatio: AspectRatioPreset = .free
    @Published var selectionSize: CGSize = CGSize(width: 640, height: 400)
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var snapCandidates: [SnapWindowCandidate] = []
    @Published var showSnapPopover: Bool = false
}

/// Manages the transparent full-screen selection overlay window + floating frosted-glass control pill.
/// Both windows are excluded from ScreenCaptureKit so neither borders nor controls appear in the recorded output.
@MainActor
final class SelectionOverlayController {
    private var overlayPanel: KeyableOverlayPanel?
    private var toolbarPanel: NSPanel?
    private var canvasView: SelectionCanvasView?

    private(set) var targetScreen: NSScreen? = NSScreen.main ?? NSScreen.screens.first
    private(set) var selectionRect: CGRect = .zero

    let toolbarState = OverlayToolbarState()
    let settings: AppSettings

    var onStartRecording: (() -> Void)?
    var onStopRecording: (() -> Void)?
    var onTogglePause: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPanDuringRecording: ((CGRect) -> Void)?
    var onRequestAccessibility: (() -> Void)?

    init(settings: AppSettings) {
        self.settings = settings
    }

    var excludedWindowIDs: Set<CGWindowID> {
        var ids: Set<CGWindowID> = []
        if let overlayPanel { ids.insert(CGWindowID(overlayPanel.windowNumber)) }
        if let toolbarPanel { ids.insert(CGWindowID(toolbarPanel.windowNumber)) }
        return ids
    }

    var selectionGlobalRect: CGRect {
        let origin = targetScreen?.frame.origin ?? .zero
        return CGRect(
            x: origin.x + selectionRect.origin.x,
            y: origin.y + selectionRect.origin.y,
            width: selectionRect.width,
            height: selectionRect.height
        )
    }

    var targetDisplayID: CGDirectDisplayID {
        (targetScreen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)
            .map { CGDirectDisplayID($0.uint32Value) } ?? CGMainDisplayID()
    }

    @discardableResult
    func showForSelection() -> Bool {
        let mouseLoc = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouseLoc) }) ?? NSScreen.main ?? NSScreen.screens.first else {
            return false
        }
        targetScreen = screen

        if selectionRect.width < CaptureGeometry.minimumDimension || selectionRect.height < CaptureGeometry.minimumDimension ||
            !CGRect(origin: .zero, size: screen.frame.size).intersects(selectionRect) {
            selectionRect = CaptureGeometry.defaultSelectionRect(for: screen.frame.size)
        } else {
            selectionRect = CaptureGeometry.clampRect(selectionRect, within: CGRect(origin: .zero, size: screen.frame.size))
        }

        toolbarState.mode = .selecting
        toolbarState.elapsedSeconds = 0
        toolbarState.selectionSize = selectionRect.size
        toolbarState.showSnapPopover = false

        buildWindowsIfNeeded(on: screen)
        updateCanvasAndToolbar()

        overlayPanel?.ignoresMouseEvents = false
        overlayPanel?.makeKeyAndOrderFront(nil)
        toolbarPanel?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    func transition(to mode: OverlayMode) {
        toolbarState.mode = mode
        toolbarState.showSnapPopover = false
        canvasView?.overlayMode = mode
        canvasView?.needsDisplay = true

        switch mode {
        case .selecting:
            overlayPanel?.ignoresMouseEvents = false
            toolbarPanel?.orderFrontRegardless()
        case .countdown:
            overlayPanel?.ignoresMouseEvents = true
            toolbarPanel?.orderOut(nil)
        case .recording, .paused:
            // Make full-screen border window 100% click-through so user interacts freely with apps inside!
            overlayPanel?.ignoresMouseEvents = true
            toolbarPanel?.orderFrontRegardless()
        }
        repositionToolbar()
        DispatchQueue.main.async { [weak self] in
            self?.toolbarPanel?.contentView?.layoutSubtreeIfNeeded()
            self?.repositionToolbar()
        }
    }

    func updateElapsed(_ seconds: TimeInterval) {
        toolbarState.elapsedSeconds = seconds
    }

    func close() {
        overlayPanel?.orderOut(nil)
        toolbarPanel?.orderOut(nil)
        overlayPanel = nil
        toolbarPanel = nil
        canvasView = nil
    }

    func applyAspectRatio(_ preset: AspectRatioPreset) {
        guard let targetScreen else { return }
        toolbarState.aspectRatio = preset
        let fullBounds = CGRect(origin: .zero, size: targetScreen.frame.size)
        // Leave vertical breathing room for the floating control pill & dimension badge
        let safeBounds = fullBounds.height > 260
            ? fullBounds.insetBy(dx: 24, dy: 72)
            : fullBounds
        selectionRect = CaptureGeometry.applyAspectRatio(preset, to: selectionRect, within: safeBounds)
        updateCanvasAndToolbar()
    }

    func snapToWindow(_ candidate: SnapWindowCandidate) {
        toolbarState.aspectRatio = .free
        toolbarState.showSnapPopover = false
        selectionRect = candidate.appKitLocalRect
        updateCanvasAndToolbar()
    }

    func refreshSnapCandidates() {
        guard let screen = targetScreen else { return }
        Task { @MainActor [weak self] in
            let windows = await WindowSnapper.fetchCandidates(on: screen)
            self?.toolbarState.snapCandidates = windows
        }
    }

    /// Invoked when dragging the Pan Grip on the floating control pill during active recording.
    func panBy(delta: CGSize) {
        guard settings.allowPanDuringRecording, let targetScreen else { return }
        let bounds = CGRect(origin: .zero, size: targetScreen.frame.size)
        let nextRect = CaptureGeometry.pan(rect: selectionRect, by: delta, within: bounds)
        guard nextRect != selectionRect else { return }
        selectionRect = nextRect
        canvasView?.selectionRect = nextRect
        canvasView?.needsDisplay = true
        repositionToolbar()
        if toolbarState.mode == .recording || toolbarState.mode == .paused {
            onPanDuringRecording?(nextRect)
        }
    }

    // MARK: - Window Setup

    private func buildWindowsIfNeeded(on screen: NSScreen) {
        close()

        let panel = KeyableOverlayPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.onEscape = { [weak self] in self?.onCancel?() }
        panel.onReturnOrSpace = { [weak self] in
            guard let self, self.toolbarState.mode == .selecting else { return }
            self.onStartRecording?()
        }

        let canvas = SelectionCanvasView(frame: CGRect(origin: .zero, size: screen.frame.size))
        canvas.selectionRect = selectionRect
        canvas.aspectRatioProvider = { [weak self] in self?.toolbarState.aspectRatio ?? .free }
        canvas.onSelectionChanged = { [weak self] newRect in
            guard let self else { return }
            self.selectionRect = newRect
            self.toolbarState.selectionSize = newRect.size
            self.repositionToolbar()
        }
        panel.contentView = canvas

        let pillView = FloatingControlPillView(
            state: toolbarState,
            settings: settings,
            onSelectRatio: { [weak self] ratio in self?.applyAspectRatio(ratio) },
            onOpenSnap: { [weak self] in
                self?.refreshSnapCandidates()
                self?.toolbarState.showSnapPopover.toggle()
            },
            onPickSnapWindow: { [weak self] candidate in self?.snapToWindow(candidate) },
            onToggleClickHighlight: { [weak self] in
                guard let self else { return }
                self.settings.highlightClicks.toggle()
                if self.settings.highlightClicks {
                    self.onRequestAccessibility?()
                }
            },
            onRecord: { [weak self] in self?.onStartRecording?() },
            onPauseResume: { [weak self] in self?.onTogglePause?() },
            onStop: { [weak self] in self?.onStopRecording?() },
            onCancel: { [weak self] in self?.onCancel?() },
            onPanDelta: { [weak self] delta in self?.panBy(delta: delta) }
        )

        let hosting = NSHostingView(rootView: pillView)
        let pillPanel = NSPanel(
            contentRect: CGRect(x: 0, y: 0, width: 620, height: 50),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        pillPanel.backgroundColor = .clear
        pillPanel.isOpaque = false
        pillPanel.hasShadow = true
        pillPanel.level = .statusBar
        pillPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        pillPanel.contentView = hosting

        self.overlayPanel = panel
        self.canvasView = canvas
        self.toolbarPanel = pillPanel
    }

    private func updateCanvasAndToolbar() {
        canvasView?.selectionRect = selectionRect
        canvasView?.overlayMode = toolbarState.mode
        canvasView?.needsDisplay = true
        toolbarState.selectionSize = selectionRect.size
        repositionToolbar()
        DispatchQueue.main.async { [weak self] in
            self?.toolbarPanel?.contentView?.layoutSubtreeIfNeeded()
            self?.repositionToolbar()
        }
    }

    private func repositionToolbar() {
        guard let toolbarPanel, let contentView = toolbarPanel.contentView, let targetScreen else { return }
        let fitting = contentView.fittingSize
        let pillSize = CGSize(width: max(220, fitting.width), height: max(46, fitting.height))

        let globalSel = selectionGlobalRect
        let screenFrame = targetScreen.visibleFrame
        let gap: CGFloat = 14

        var x = globalSel.midX - pillSize.width / 2
        x = min(max(screenFrame.minX + 12, x), screenFrame.maxX - pillSize.width - 12)

        // Prefer placing pill cleanly below capture box; flip above if near bottom edge.
        var y = globalSel.minY - pillSize.height - gap
        if y < screenFrame.minY + 8 {
            y = globalSel.maxY + gap
        }
        if y + pillSize.height > screenFrame.maxY - 8 {
            y = screenFrame.minY + 12
        }

        toolbarPanel.setFrame(CGRect(origin: CGPoint(x: round(x), y: round(y)), size: pillSize), display: true)
    }
}

// MARK: - Keyable Transparent Panel

private final class KeyableOverlayPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onReturnOrSpace: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: // Escape
            onEscape?()
        case 36, 49: // Return or Space
            onReturnOrSpace?()
        default:
            super.keyDown(with: event)
        }
    }
}

// MARK: - Interactive Selection Canvas (8 Handles + Live Dimension Badge + Animated Border)

private final class SelectionCanvasView: NSView {
    var selectionRect: CGRect = .zero
    var overlayMode: OverlayMode = .selecting
    var aspectRatioProvider: (() -> AspectRatioPreset)?
    var onSelectionChanged: ((CGRect) -> Void)?

    private enum DragAction {
        case none
        case move(startPoint: CGPoint, originalRect: CGRect)
        case resize(handle: ResizeHandle, startPoint: CGPoint, originalRect: CGRect)
    }

    private var dragAction: DragAction = .none
    private let handleHitRadius: CGFloat = 11

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        // 1. Dimmed outer scrim during selection/countdown only (clear during active recording)
        if overlayMode == .selecting || overlayMode == .countdown {
            let fullPath = CGMutablePath()
            fullPath.addRect(bounds)
            fullPath.addRect(selectionRect)
            ctx.saveGState()
            ctx.addPath(fullPath)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.38).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }

        // 2. Crisp selection / recording border drawn OUTSIDE selectionRect so interior pixels stay exact
        let strokeWidth: CGFloat = (overlayMode == .selecting) ? 2.0 : 2.5
        let borderRect = selectionRect.insetBy(dx: -(strokeWidth / 2.0 + 1.0), dy: -(strokeWidth / 2.0 + 1.0))

        ctx.saveGState()
        let borderColor: NSColor
        switch overlayMode {
        case .selecting:
            borderColor = NSColor.white.withAlphaComponent(0.95)
            ctx.setLineDash(phase: 0, lengths: [7, 4])
        case .countdown:
            borderColor = NSColor.systemOrange
            ctx.setLineDash(phase: 0, lengths: [6, 4])
        case .recording:
            borderColor = NSColor(red: 1.0, green: 0.27, blue: 0.23, alpha: 0.96)
        case .paused:
            borderColor = NSColor.systemAmberFallback
            ctx.setLineDash(phase: 0, lengths: [8, 5])
        }
        ctx.setStrokeColor(borderColor.cgColor)
        ctx.setLineWidth(strokeWidth)
        ctx.stroke(borderRect)
        ctx.restoreGState()

        // 3. Precision corner & edge handles + live W×H dimension pill during selection mode
        if overlayMode == .selecting {
            drawHandles(in: ctx)
            drawRuleOfThirdsGuides(in: ctx)
            drawDimensionPill(in: ctx)
        }
    }

    private func drawRuleOfThirdsGuides(in ctx: CGContext) {
        guard case .none = dragAction else {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.18).cgColor)
            ctx.setLineWidth(0.75)
            for i in 1...2 {
                let x = selectionRect.minX + selectionRect.width * CGFloat(i) / 3.0
                let y = selectionRect.minY + selectionRect.height * CGFloat(i) / 3.0
                ctx.move(to: CGPoint(x: x, y: selectionRect.minY))
                ctx.addLine(to: CGPoint(x: x, y: selectionRect.maxY))
                ctx.move(to: CGPoint(x: selectionRect.minX, y: y))
                ctx.addLine(to: CGPoint(x: selectionRect.maxX, y: y))
            }
            ctx.strokePath()
            ctx.restoreGState()
            return
        }
    }

    private func drawHandles(in ctx: CGContext) {
        for handle in ResizeHandle.allCases {
            let pt = point(for: handle, in: selectionRect)
            let isCorner = (handle == .topLeft || handle == .topRight || handle == .bottomLeft || handle == .bottomRight)
            let radius: CGFloat = isCorner ? 5.5 : 4.2
            let dotRect = CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2)

            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: dotRect)
            ctx.setStrokeColor(NSColor(red: 0.14, green: 0.56, blue: 1.0, alpha: 1.0).cgColor)
            ctx.setLineWidth(1.6)
            ctx.strokeEllipse(in: dotRect)
            ctx.restoreGState()
        }
    }

    private func drawDimensionPill(in ctx: CGContext) {
        let label = "\(Int(round(selectionRect.width))) × \(Int(round(selectionRect.height)))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = (label as NSString).size(withAttributes: attrs)
        let padH: CGFloat = 10
        let padV: CGFloat = 4
        let pillSize = CGSize(width: textSize.width + padH * 2, height: textSize.height + padV * 2)

        var pillOrigin = CGPoint(x: selectionRect.minX, y: selectionRect.maxY + 8)
        if pillOrigin.y + pillSize.height > bounds.maxY - 6 {
            pillOrigin.y = selectionRect.maxY - pillSize.height - 8
            pillOrigin.x = selectionRect.minX + 8
        }
        let pillRect = CGRect(origin: pillOrigin, size: pillSize)
        let path = CGPath(roundedRect: pillRect, cornerWidth: pillSize.height / 2, cornerHeight: pillSize.height / 2, transform: nil)

        ctx.saveGState()
        ctx.addPath(path)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.76).cgColor)
        ctx.fillPath()
        ctx.addPath(path)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(1)
        ctx.strokePath()
        ctx.restoreGState()

        (label as NSString).draw(
            at: CGPoint(x: pillRect.minX + padH, y: pillRect.minY + padV),
            withAttributes: attrs
        )
    }

    private func point(for handle: ResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: return CGPoint(x: rect.minX, y: rect.maxY)
        case .top: return CGPoint(x: rect.midX, y: rect.maxY)
        case .topRight: return CGPoint(x: rect.maxX, y: rect.maxY)
        case .right: return CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: return CGPoint(x: rect.maxX, y: rect.minY)
        case .bottom: return CGPoint(x: rect.midX, y: rect.minY)
        case .bottomLeft: return CGPoint(x: rect.minX, y: rect.minY)
        case .left: return CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func hitTestHandle(at pt: CGPoint) -> ResizeHandle? {
        for handle in ResizeHandle.allCases {
            let hp = point(for: handle, in: selectionRect)
            if hypot(pt.x - hp.x, pt.y - hp.y) <= handleHitRadius {
                return handle
            }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        guard overlayMode == .selecting else { return }
        let pt = convert(event.locationInWindow, from: nil)
        if let handle = hitTestHandle(at: pt) {
            dragAction = .resize(handle: handle, startPoint: pt, originalRect: selectionRect)
        } else if selectionRect.contains(pt) {
            dragAction = .move(startPoint: pt, originalRect: selectionRect)
        } else {
            dragAction = .none
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard overlayMode == .selecting else { return }
        let pt = convert(event.locationInWindow, from: nil)

        switch dragAction {
        case .none:
            return
        case .move(let start, let orig):
            let delta = CGSize(width: pt.x - start.x, height: pt.y - start.y)
            selectionRect = CaptureGeometry.pan(rect: orig, by: delta, within: bounds)
        case .resize(let handle, let start, let orig):
            let delta = CGSize(width: pt.x - start.x, height: pt.y - start.y)
            let ratio = aspectRatioProvider?() ?? .free
            selectionRect = CaptureGeometry.resize(
                rect: orig,
                handle: handle,
                delta: delta,
                aspectRatio: ratio,
                within: bounds
            )
        }
        needsDisplay = true
        onSelectionChanged?(selectionRect)
    }

    override func mouseUp(with event: NSEvent) {
        dragAction = .none
        needsDisplay = true
    }

    override func resetCursorRects() {
        guard overlayMode == .selecting else { return }
        addCursorRect(selectionRect, cursor: .openHand)
    }
}

private extension NSColor {
    static var systemAmberFallback: NSColor {
        NSColor(red: 1.0, green: 0.72, blue: 0.16, alpha: 0.96)
    }
}

// MARK: - Frosted-Glass Floating Control Pill

private struct FloatingControlPillView: View {
    @ObservedObject var state: OverlayToolbarState
    @ObservedObject var settings: AppSettings

    let onSelectRatio: (AspectRatioPreset) -> Void
    let onOpenSnap: () -> Void
    let onPickSnapWindow: (SnapWindowCandidate) -> Void
    let onToggleClickHighlight: () -> Void
    let onRecord: () -> Void
    let onPauseResume: () -> Void
    let onStop: () -> Void
    let onCancel: () -> Void
    let onPanDelta: (CGSize) -> Void

    var body: some View {
        HStack(spacing: 10) {
            if state.mode == .selecting {
                selectionControls
            } else {
                recordingControls
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(0.45))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                )
        )
        .environment(\.colorScheme, .dark)
        .fixedSize()
    }

    @ViewBuilder
    private var selectionControls: some View {
        // Aspect Ratio Presets
        HStack(spacing: 4) {
            ForEach(AspectRatioPreset.allCases) { preset in
                Button(preset.rawValue) {
                    onSelectRatio(preset)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .semibold))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                    Capsule().fill(state.aspectRatio == preset ? Color.white.opacity(0.24) : Color.clear)
                )
                .foregroundStyle(state.aspectRatio == preset ? .white : .white.opacity(0.72))
            }
        }

        Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

        // Snap to Window Popover
        Button {
            onOpenSnap()
        } label: {
            Label("Snap", systemImage: "macwindow.on.rectangle")
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.white.opacity(0.10)))
        }
        .buttonStyle(.plain)
        .popover(isPresented: $state.showSnapPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Snap ke Jendela")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)

                if state.snapCandidates.isEmpty {
                    Text("Tidak ada jendela terbuka yang terdeteksi.\nPastikan izin Screen Recording aktif.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(10)
                } else {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(state.snapCandidates.prefix(12)) { win in
                                Button {
                                    onPickSnapWindow(win)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "macwindow")
                                            .foregroundStyle(.secondary)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(win.appName)
                                                .font(.system(size: 12, weight: .semibold))
                                                .lineLimit(1)
                                            Text("\(win.title) • \(Int(win.appKitLocalRect.width))×\(Int(win.appKitLocalRect.height))")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 240)
                }
            }
            .frame(width: 280)
            .padding(6)
        }

        Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

        // Quick Toggles: Countdown, Cursor, Click Highlight
        Button {
            settings.countdownSeconds = (settings.countdownSeconds == 0) ? 3 : 0
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "timer")
                Text(settings.countdownSeconds == 0 ? "Off" : "3s")
            }
            .font(.system(size: 11.5, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(Capsule().fill(settings.countdownSeconds > 0 ? Color.orange.opacity(0.32) : Color.white.opacity(0.08)))
            .foregroundStyle(settings.countdownSeconds > 0 ? Color.orange : .white.opacity(0.78))
        }
        .buttonStyle(.plain)
        .help("Countdown sebelum mulai merekam (Off / 3 detik)")

        Button {
            settings.showCursor.toggle()
        } label: {
            Image(systemName: "cursorarrow")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 26)
                .background(Capsule().fill(settings.showCursor ? Color.blue.opacity(0.35) : Color.white.opacity(0.08)))
                .foregroundStyle(settings.showCursor ? .white : .white.opacity(0.45))
        }
        .buttonStyle(.plain)
        .help("Tampilkan / sembunyikan kursor mouse")

        Button {
            onToggleClickHighlight()
        } label: {
            Image(systemName: "cursorarrow.click.2")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 28, height: 26)
                .background(Capsule().fill(settings.highlightClicks ? Color.pink.opacity(0.35) : Color.white.opacity(0.08)))
                .foregroundStyle(settings.highlightClicks ? .white : .white.opacity(0.45))
        }
        .buttonStyle(.plain)
        .help("Highlight efek klik mouse (butuh izin Accessibility)")

        Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

        // Record & Cancel Actions
        Button {
            onRecord()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.white)
                    .frame(width: 8, height: 8)
                Text("Record")
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(
                Capsule().fill(Color(red: 0.96, green: 0.25, blue: 0.22))
            )
        }
        .buttonStyle(.plain)

        Button {
            onCancel()
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.white.opacity(0.1)))
        }
        .buttonStyle(.plain)
        .help("Batal (Esc)")
    }

    @ViewBuilder
    private var recordingControls: some View {
        // Optional Live Pan Grip during recording
        if settings.allowPanDuringRecording {
            PanDragGrip(onDelta: onPanDelta)
                .help("Seret untuk menggeser posisi frame saat merekam")
        }

        // Status Indicator + Live Monospace Duration
        HStack(spacing: 7) {
            Circle()
                .fill(state.mode == .paused ? Color.orange : Color(red: 1.0, green: 0.26, blue: 0.22))
                .frame(width: 9, height: 9)
            Text(state.mode == .paused ? "PAUSED" : RecordingTimeline.formatDuration(state.elapsedSeconds, includeTenths: true))
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white)
                .frame(minWidth: 64, alignment: .leading)
        }

        Divider().frame(height: 18).overlay(Color.white.opacity(0.18))

        // Pause / Resume
        Button {
            onPauseResume()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: state.mode == .paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11))
                Text(state.mode == .paused ? "Resume" : "Pause")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(0.16)))
        }
        .buttonStyle(.plain)

        // Stop Button
        Button {
            onStop()
        } label: {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2.5)
                    .fill(Color.white)
                    .frame(width: 9, height: 9)
                Text("Stop")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(red: 0.96, green: 0.25, blue: 0.22)))
        }
        .buttonStyle(.plain)
    }
}

private struct PanDragGrip: NSViewRepresentable {
    let onDelta: (CGSize) -> Void

    func makeNSView(context: Context) -> PanGripNSView {
        let view = PanGripNSView()
        view.onDelta = onDelta
        return view
    }

    func updateNSView(_ nsView: PanGripNSView, context: Context) {
        nsView.onDelta = onDelta
    }
}

private final class PanGripNSView: NSView {
    var onDelta: ((CGSize) -> Void)?
    private var lastScreenPoint: CGPoint?

    override var intrinsicContentSize: NSSize { NSSize(width: 24, height: 24) }

    override func draw(_ dirtyRect: NSRect) {
        let color = NSColor.white.withAlphaComponent(0.65)
        color.setFill()
        let cols: [CGFloat] = [8, 14]
        let rows: [CGFloat] = [7, 12, 17]
        for x in cols {
            for y in rows {
                NSBezierPath(ovalIn: CGRect(x: x - 1.2, y: y - 1.2, width: 2.4, height: 2.4)).fill()
            }
        }
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        lastScreenPoint = NSEvent.mouseLocation
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        let current = NSEvent.mouseLocation
        if let prev = lastScreenPoint {
            let delta = CGSize(width: current.x - prev.x, height: current.y - prev.y)
            onDelta?(delta)
        }
        lastScreenPoint = current
    }

    override func mouseUp(with event: NSEvent) {
        lastScreenPoint = nil
        NSCursor.pop()
    }
}
