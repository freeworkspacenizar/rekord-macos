import AppKit
import SwiftUI
import RekordCore

extension AnnotationColor {
    var swiftUIColor: Color {
        Color(red: Double(red), green: Double(green), blue: Double(blue), opacity: Double(alpha))
    }
}

/// Shared editor state observed by both `AnnotationToolbarView` and `InteractiveAnnotationCanvas`.
@MainActor
final class AnnotationEditorState: ObservableObject {
    @Published var activeTool: AnnotationTool = .select
    @Published var selectedItemID: UUID? = nil
    @Published var activeColor: AnnotationColor = .red
    @Published var activeStrokeSize: AnnotationStrokeSize = .medium
    @Published var activeRectFilled: Bool = false
    @Published var activeBlurStyle: AnnotationBlurStyle = .pixelate
    @Published var activeTextPillBackground: Bool = true
    @Published var showBackgroundPopover: Bool = false

    // Inline text editing state
    @Published var pendingTextAnchor: CGPoint? = nil
    @Published var editingTextItemID: UUID? = nil
    @Published var draftText: String = ""

    // Non-destructive crop draft (normalized 0...1 over full baseImage)
    @Published var draftCropRect: CGRect = CGRect(x: 0, y: 0, width: 1, height: 1)

    var isEditingText: Bool {
        pendingTextAnchor != nil || editingTextItemID != nil
    }

    func beginNewText(at normalizedPoint: CGPoint) {
        editingTextItemID = nil
        pendingTextAnchor = normalizedPoint
        draftText = ""
    }

    func beginEditingText(item: AnnotationItem) {
        guard case .text(let origin, let text, _, _) = item.kind else { return }
        editingTextItemID = item.id
        pendingTextAnchor = origin
        draftText = text
    }

    func cancelTextEditing() {
        editingTextItemID = nil
        pendingTextAnchor = nil
        draftText = ""
    }
}

// MARK: - Top Studio Annotation Toolbar

struct AnnotationToolbarView: View {
    @ObservedObject var editor: AnnotationEditorState
    @Binding var document: AnnotationDocument

    let onEnterCrop: () -> Void
    let onApplyCrop: () -> Void
    let onResetCrop: () -> Void
    let onUndo: () -> Void
    let onRedo: () -> Void
    let onResetAll: () -> Void

    @State private var cornerRadiusPreDragSnapshot: AnnotationSnapshot? = nil

    var body: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    // 8 Core Tools
                    HStack(spacing: 2) {
                        ForEach(AnnotationTool.allCases) { tool in
                            if tool == .background {
                                backgroundToolButton
                            } else {
                                Button {
                                    selectTool(tool)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: tool.systemImage)
                                            .font(.system(size: 11.5, weight: .semibold))
                                        if editor.activeTool == tool {
                                            Text(tool.rawValue)
                                                .font(.system(size: 11, weight: .semibold))
                                        }
                                    }
                                    .padding(.horizontal, editor.activeTool == tool ? 9 : 7)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(editor.activeTool == tool ? Color(red: 0.16, green: 0.52, blue: 0.98) : Color.clear)
                                    )
                                    .foregroundStyle(editor.activeTool == tool ? .white : .white.opacity(0.78))
                                }
                                .buttonStyle(.plain)
                                .help(tool.helpText)
                            }
                        }
                    }
                    .padding(3)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(0.07)))

                    Divider().frame(height: 18).overlay(Color.white.opacity(0.14))

                    // Contextual Tool Options
                    if editor.activeTool == .crop {
                        Button("Terapkan Crop") {
                            onApplyCrop()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color(red: 0.16, green: 0.52, blue: 0.98)))
                        .foregroundStyle(.white)

                        Button("Reset Crop") {
                            onResetCrop()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(Color.white.opacity(0.10)))
                        .foregroundStyle(.white.opacity(0.85))
                    } else if editor.activeTool == .blur {
                        Picker("", selection: $editor.activeBlurStyle) {
                            ForEach(AnnotationBlurStyle.allCases) { style in
                                Text(style.rawValue).tag(style)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(width: 130)
                    } else {
                        // Quick Color Palette
                        HStack(spacing: 4) {
                            ForEach(AnnotationColor.palette, id: \.self) { swatch in
                                Button {
                                    editor.activeColor = swatch
                                    updateSelectedItemColor(swatch)
                                } label: {
                                    Circle()
                                        .fill(swatch.swiftUIColor)
                                        .frame(width: 15, height: 15)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(
                                                    editor.activeColor == swatch ? Color.white : Color.white.opacity(0.28),
                                                    lineWidth: editor.activeColor == swatch ? 2 : 1
                                                )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        // Stroke / Size (S / M / L)
                        HStack(spacing: 2) {
                            ForEach(AnnotationStrokeSize.allCases) { size in
                                Button(size.rawValue) {
                                    editor.activeStrokeSize = size
                                    updateSelectedItemStroke(size)
                                }
                                .buttonStyle(.plain)
                                .font(.system(size: 10.5, weight: .bold))
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: 5)
                                        .fill(editor.activeStrokeSize == size ? Color.white.opacity(0.22) : Color.clear)
                                )
                                .foregroundStyle(editor.activeStrokeSize == size ? .white : .white.opacity(0.65))
                            }
                        }
                        .padding(2)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06)))

                        if editor.activeTool == .rectangle {
                            Button {
                                editor.activeRectFilled.toggle()
                            } label: {
                                Text("Fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(editor.activeRectFilled ? Color.white.opacity(0.24) : Color.white.opacity(0.08)))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .help("Aktifkan isian semi-transparan pada persegi")
                        } else if editor.activeTool == .text {
                            Button {
                                editor.activeTextPillBackground.toggle()
                            } label: {
                                Text("Pill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(editor.activeTextPillBackground ? Color.white.opacity(0.24) : Color.white.opacity(0.08)))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .help("Latar kapsul kontras di belakang teks")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider().frame(height: 18).overlay(Color.white.opacity(0.14))

            // Pinned Undo / Redo / Reset
            HStack(spacing: 4) {
                Button {
                    onUndo()
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(!document.canUndo)
                .opacity(document.canUndo ? 1 : 0.35)
                .help("Undo (⌘Z)")

                Button {
                    onRedo()
                } label: {
                    Image(systemName: "arrow.uturn.forward")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .disabled(!document.canRedo)
                .opacity(document.canRedo ? 1 : 0.35)
                .help("Redo (⌘⇧Z)")

                if document.hasAnnotations {
                    Button {
                        onResetAll()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.red.opacity(0.85))
                            .frame(width: 26, height: 26)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.red.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .help("Reset semua anotasi")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
    }

    private var backgroundToolButton: some View {
        Button {
            editor.showBackgroundPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: AnnotationTool.background.systemImage)
                    .font(.system(size: 11.5, weight: .semibold))
                if document.background.isActive {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(document.background.isActive ? Color.indigo.opacity(0.45) : Color.clear)
            )
            .foregroundStyle(.white.opacity(0.9))
        }
        .buttonStyle(.plain)
        .help(AnnotationTool.background.helpText)
        .popover(isPresented: $editor.showBackgroundPopover, arrowEdge: .bottom) {
            backgroundPopoverContent
        }
    }

    private var backgroundPopoverContent: some View {
        let bg = document.background
        return VStack(alignment: .leading, spacing: 12) {
            Text("Background Padding & Bingkai")
                .font(.system(size: 12.5, weight: .bold))

            VStack(alignment: .leading, spacing: 5) {
                Text("Padding")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: Binding(
                    get: { bg.padding },
                    set: { nextPad in
                        var updated = bg
                        let wasNone = (bg.padding == .none)
                        updated.padding = nextPad
                        if nextPad != .none && wasNone {
                            if updated.backdrop == .transparent {
                                updated.backdrop = .gradientOcean
                            }
                            if updated.cornerRadius == 0 {
                                updated.cornerRadius = 12
                            }
                            updated.shadowEnabled = true
                        } else if nextPad == .none {
                            updated.cornerRadius = 0
                            updated.shadowEnabled = false
                        }
                        document.setBackground(updated)
                    }
                )) {
                    ForEach(AnnotationPaddingSize.allCases) { p in
                        Text(p.rawValue).tag(p)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Latar Belakang")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 6)], spacing: 6) {
                    ForEach(AnnotationBackdropPreset.allCases) { preset in
                        Button {
                            var updated = bg
                            updated.backdrop = preset
                            if updated.padding == .none && preset != .transparent {
                                updated.padding = .medium
                                updated.cornerRadius = max(updated.cornerRadius, 12)
                                updated.shadowEnabled = true
                            }
                            document.setBackground(updated)
                        } label: {
                            VStack(spacing: 3) {
                                backdropSwatch(preset)
                                    .frame(height: 24)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5)
                                            .strokeBorder(bg.backdrop == preset ? Color.white : Color.white.opacity(0.2), lineWidth: bg.backdrop == preset ? 2 : 1)
                                    )
                                Text(preset.rawValue)
                                    .font(.system(size: 9.5))
                                    .lineLimit(1)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Sudut Membulat")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(Int(round(bg.cornerRadius))) pt")
                        .font(.system(size: 11, design: .monospaced))
                }
                Slider(
                    value: Binding(
                        get: { Double(bg.cornerRadius) },
                        set: { val in
                            var updated = document.background
                            updated.cornerRadius = CGFloat(round(val))
                            document.setBackground(updated, recordUndo: false)
                        }
                    ),
                    in: 0...36,
                    step: 2,
                    onEditingChanged: { editing in
                        if editing {
                            cornerRadiusPreDragSnapshot = document.currentSnapshot()
                        } else if let snap = cornerRadiusPreDragSnapshot {
                            if snap.background != document.background {
                                document.commitSnapshot(snap)
                            }
                            cornerRadiusPreDragSnapshot = nil
                        }
                    }
                )
            }

            Toggle("Drop-Shadow Bingkai", isOn: Binding(
                get: { bg.shadowEnabled },
                set: { enabled in
                    var updated = bg
                    updated.shadowEnabled = enabled
                    document.setBackground(updated)
                }
            ))
            .font(.system(size: 12))
            .disabled(bg.padding == .none)
        }
        .padding(14)
        .frame(width: 264)
    }

    @ViewBuilder
    private func backdropSwatch(_ preset: AnnotationBackdropPreset) -> some View {
        if let colors = preset.gradientColors {
            LinearGradient(
                colors: [colors.start.swiftUIColor, colors.end.swiftUIColor],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            ZStack {
                Color.gray.opacity(0.25)
                Image(systemName: "checkerboard.rectangle")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func selectTool(_ tool: AnnotationTool) {
        if editor.activeTool == .crop && tool != .crop {
            onApplyCrop()
        }
        editor.cancelTextEditing()
        editor.activeTool = tool
        if tool == .crop {
            editor.selectedItemID = nil
            onEnterCrop()
        } else if tool != .select {
            editor.selectedItemID = nil
        }
    }

    private func updateSelectedItemColor(_ color: AnnotationColor) {
        guard let id = editor.selectedItemID,
              var item = document.items.first(where: { $0.id == id }) else { return }
        item.color = color
        document.updateItem(item, recordUndo: true)
    }

    private func updateSelectedItemStroke(_ size: AnnotationStrokeSize) {
        guard let id = editor.selectedItemID,
              var item = document.items.first(where: { $0.id == id }) else { return }
        item.strokeSize = size
        if case .text(let origin, let text, _, let pill) = item.kind {
            item.kind = .text(origin: origin, text: text, fontSize: size.textFontSize, hasPillBackground: pill)
        }
        document.updateItem(item, recordUndo: true)
    }
}

// MARK: - Interactive Drawing, Selection, & Crop Canvas

struct InteractiveAnnotationCanvas: View {
    let baseNSImage: NSImage
    let baseLogicalSize: CGSize
    let renderedNSImage: NSImage
    let renderedOutput: AnnotationRenderOutput
    let zoomMode: PreviewZoomMode

    @ObservedObject var editor: AnnotationEditorState
    @Binding var document: AnnotationDocument

    let onApplyCrop: () -> Void
    let onResetCrop: () -> Void

    @State private var dragStartNorm: CGPoint?
    @State private var dragCurrentNorm: CGPoint?
    @State private var activeHandleDrag: HandleDragState?
    @State private var cropDragState: CropDragState?
    @FocusState private var isInlineTextFocused: Bool

    private enum SelectionHandle: Equatable {
        case move
        case arrowStart, arrowEnd
        case topLeft, topRight, bottomLeft, bottomRight
    }

    private struct HandleDragState {
        let itemID: UUID
        let handle: SelectionHandle
        let startNorm: CGPoint
        let originalItem: AnnotationItem
        let preDragSnapshot: AnnotationSnapshot
        var didCommitUndo: Bool = false
    }

    private enum CropHandle: CaseIterable {
        case move, topLeft, topRight, bottomLeft, bottomRight
    }

    private struct CropDragState {
        let handle: CropHandle
        let startNorm: CGPoint
        let originalRect: CGRect
    }

    var body: some View {
        if editor.activeTool == .crop {
            cropCanvasView
        } else {
            annotatedCanvasView
        }
    }

    // MARK: - Annotated Mode (Select / Draw / Blur / Text / Step)

    @ViewBuilder
    private var annotatedCanvasView: some View {
        switch zoomMode {
        case .fit:
            GeometryReader { geo in
                let fitted = fittedSize(contentSize: renderedOutput.logicalSize, in: geo.size)
                ZStack {
                    canvasSurface(displaySize: fitted)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .padding(14)

        case .custom(let zoom):
            let displaySize = CGSize(
                width: max(1, renderedOutput.logicalSize.width * zoom),
                height: max(1, renderedOutput.logicalSize.height * zoom)
            )
            ScrollView([.horizontal, .vertical]) {
                canvasSurface(displaySize: displaySize)
                    .padding(20)
            }
        }
    }

    private func canvasSurface(displaySize: CGSize) -> some View {
        let imgFrameNorm = renderedOutput.imageFrameInCanvas
        let imgRectInView = CGRect(
            x: imgFrameNorm.minX * displaySize.width,
            y: imgFrameNorm.minY * displaySize.height,
            width: max(1, imgFrameNorm.width * displaySize.width),
            height: max(1, imgFrameNorm.height * displaySize.height)
        )
        let croppedImageLogicalSize = CGSize(
            width: max(1, renderedOutput.logicalSize.width * imgFrameNorm.width),
            height: max(1, renderedOutput.logicalSize.height * imgFrameNorm.height)
        )

        return ZStack(alignment: .topLeading) {
            Image(nsImage: renderedNSImage)
                .resizable()
                .frame(width: displaySize.width, height: displaySize.height)

            // Live rubber-band preview while drawing Arrow / Rectangle / Blur
            if let start = dragStartNorm, let current = dragCurrentNorm, activeHandleDrag == nil {
                liveDrawingPreview(start: start, current: current, imageRect: imgRectInView)
            }

            // Selection handles & quick delete button for currently selected item
            if editor.activeTool == .select,
               let selectedID = editor.selectedItemID,
               let selectedItem = document.items.first(where: { $0.id == selectedID }) {
                selectionOverlay(for: selectedItem, imageRect: imgRectInView)
            }

            // Inline Text Editor overlay
            if let anchor = editor.pendingTextAnchor {
                inlineTextEditor(anchorNorm: anchor, imageRect: imgRectInView, canvasSize: displaySize)
            }
        }
        .frame(width: displaySize.width, height: displaySize.height)
        .contentShape(Rectangle())
        .simultaneousGesture(
            SpatialTapGesture(count: 2)
                .onEnded { value in
                    guard editor.activeTool == .select else { return }
                    let norm = viewToNormalized(value.location, imageRect: imgRectInView)
                    if let hitID = document.hitTest(normalizedPoint: norm, imageLogicalSize: croppedImageLogicalSize),
                       let item = document.items.first(where: { $0.id == hitID }),
                       case .text = item.kind {
                        editor.selectedItemID = hitID
                        editor.beginEditingText(item: item)
                    }
                }
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    handleCanvasDragChanged(value: value, imageRect: imgRectInView, croppedLogicalSize: croppedImageLogicalSize)
                }
                .onEnded { value in
                    handleCanvasDragEnded(value: value, imageRect: imgRectInView)
                }
        )
    }

    private func handleCanvasDragChanged(value: DragGesture.Value, imageRect: CGRect, croppedLogicalSize: CGSize) {
        if editor.isEditingText { return }
        let startNorm = viewToNormalized(value.startLocation, imageRect: imageRect)
        let currNorm = viewToNormalized(value.location, imageRect: imageRect)

        switch editor.activeTool {
        case .select:
            if activeHandleDrag == nil {
                // Check handle hit on currently selected item first — defer Undo snapshot until an actual drag mutation occurs
                if let selID = editor.selectedItemID,
                   let selItem = document.items.first(where: { $0.id == selID }),
                   let handle = hitTestHandle(at: value.startLocation, item: selItem, imageRect: imageRect) {
                    activeHandleDrag = HandleDragState(
                        itemID: selID,
                        handle: handle,
                        startNorm: startNorm,
                        originalItem: selItem,
                        preDragSnapshot: document.currentSnapshot()
                    )
                } else if let hitID = document.hitTest(normalizedPoint: startNorm, imageLogicalSize: croppedLogicalSize),
                          let hitItem = document.items.first(where: { $0.id == hitID }) {
                    editor.selectedItemID = hitID
                    activeHandleDrag = HandleDragState(
                        itemID: hitID,
                        handle: .move,
                        startNorm: startNorm,
                        originalItem: hitItem,
                        preDragSnapshot: document.currentSnapshot()
                    )
                } else {
                    editor.selectedItemID = nil
                }
            }

            if var drag = activeHandleDrag {
                let delta = CGSize(width: currNorm.x - drag.startNorm.x, height: currNorm.y - drag.startNorm.y)
                let updated = applyHandleDrag(drag: drag, currentNorm: currNorm, delta: delta)
                if updated != drag.originalItem {
                    if !drag.didCommitUndo {
                        document.commitSnapshot(drag.preDragSnapshot)
                        drag.didCommitUndo = true
                        activeHandleDrag = drag
                    }
                    document.updateItem(updated, recordUndo: false)
                }
            }

        case .arrow, .rectangle, .blur:
            if dragStartNorm == nil {
                dragStartNorm = startNorm
            }
            dragCurrentNorm = currNorm

        case .numberedStep, .text, .background, .crop:
            break
        }
    }

    private func handleCanvasDragEnded(value: DragGesture.Value, imageRect: CGRect) {
        if editor.isEditingText { return }
        let startNorm = viewToNormalized(value.startLocation, imageRect: imageRect)
        let endNorm = viewToNormalized(value.location, imageRect: imageRect)
        let dragPixels = hypot(value.location.x - value.startLocation.x, value.location.y - value.startLocation.y)

        switch editor.activeTool {
        case .select:
            activeHandleDrag = nil

        case .arrow:
            if dragPixels >= 8 {
                let item = AnnotationItem(
                    kind: .arrow(start: startNorm, end: endNorm),
                    color: editor.activeColor,
                    strokeSize: editor.activeStrokeSize
                )
                document.addItem(item)
                editor.selectedItemID = item.id
            }

        case .rectangle:
            if dragPixels >= 8 {
                let raw = CGRect(
                    x: min(startNorm.x, endNorm.x),
                    y: min(startNorm.y, endNorm.y),
                    width: abs(endNorm.x - startNorm.x),
                    height: abs(endNorm.y - startNorm.y)
                )
                let rect = AnnotationDocument.clampNormalizedRect(raw, minDimension: 0.01)
                let item = AnnotationItem(
                    kind: .rectangle(rect: rect, cornerRadius: 8, filled: editor.activeRectFilled),
                    color: editor.activeColor,
                    strokeSize: editor.activeStrokeSize
                )
                document.addItem(item)
                editor.selectedItemID = item.id
            }

        case .blur:
            if dragPixels >= 8 {
                let raw = CGRect(
                    x: min(startNorm.x, endNorm.x),
                    y: min(startNorm.y, endNorm.y),
                    width: abs(endNorm.x - startNorm.x),
                    height: abs(endNorm.y - startNorm.y)
                )
                let rect = AnnotationDocument.clampNormalizedRect(raw, minDimension: 0.01)
                let item = AnnotationItem(
                    kind: .blur(rect: rect, style: editor.activeBlurStyle, intensity: 1.0),
                    color: editor.activeColor,
                    strokeSize: editor.activeStrokeSize
                )
                document.addItem(item)
                editor.selectedItemID = item.id
            }

        case .numberedStep:
            let added = document.addNumberedStep(
                at: endNorm,
                color: editor.activeColor,
                strokeSize: editor.activeStrokeSize
            )
            editor.selectedItemID = added.id

        case .text:
            editor.beginNewText(at: endNorm)

        case .background, .crop:
            break
        }

        dragStartNorm = nil
        dragCurrentNorm = nil
    }

    @ViewBuilder
    private func liveDrawingPreview(start: CGPoint, current: CGPoint, imageRect: CGRect) -> some View {
        let p1 = normalizedToView(start, imageRect: imageRect)
        let p2 = normalizedToView(current, imageRect: imageRect)

        switch editor.activeTool {
        case .arrow:
            Path { path in
                path.move(to: p1)
                path.addLine(to: p2)
            }
            .stroke(editor.activeColor.swiftUIColor, style: StrokeStyle(lineWidth: editor.activeStrokeSize.pointWidth, lineCap: .round))

        case .rectangle:
            let rect = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            RoundedRectangle(cornerRadius: 6)
                .fill(editor.activeRectFilled ? editor.activeColor.swiftUIColor.opacity(0.20) : Color.clear)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(editor.activeColor.swiftUIColor, lineWidth: editor.activeStrokeSize.pointWidth)
                )
                .frame(width: max(1, rect.width), height: max(1, rect.height))
                .position(x: rect.midX, y: rect.midY)

        case .blur:
            let rect = CGRect(x: min(p1.x, p2.x), y: min(p1.y, p2.y), width: abs(p2.x - p1.x), height: abs(p2.y - p1.y))
            Rectangle()
                .fill(Color.white.opacity(0.18))
                .overlay(
                    Rectangle()
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                )
                .frame(width: max(1, rect.width), height: max(1, rect.height))
                .position(x: rect.midX, y: rect.midY)

        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private func selectionOverlay(for item: AnnotationItem, imageRect: CGRect) -> some View {
        switch item.kind {
        case .arrow(let start, let end):
            let p1 = normalizedToView(start, imageRect: imageRect)
            let p2 = normalizedToView(end, imageRect: imageRect)
            ZStack {
                handleDot(at: p1)
                handleDot(at: p2)
                deleteBadge(at: CGPoint(x: (p1.x + p2.x) / 2, y: min(p1.y, p2.y) - 18), itemID: item.id)
            }

        case .rectangle(let rect, _, _), .blur(let rect, _, _):
            let r = CGRect(
                x: imageRect.minX + rect.minX * imageRect.width,
                y: imageRect.minY + rect.minY * imageRect.height,
                width: rect.width * imageRect.width,
                height: rect.height * imageRect.height
            )
            ZStack {
                Rectangle()
                    .stroke(Color(red: 0.16, green: 0.54, blue: 0.99), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: max(1, r.width), height: max(1, r.height))
                    .position(x: r.midX, y: r.midY)
                handleDot(at: CGPoint(x: r.minX, y: r.minY))
                handleDot(at: CGPoint(x: r.maxX, y: r.minY))
                handleDot(at: CGPoint(x: r.minX, y: r.maxY))
                handleDot(at: CGPoint(x: r.maxX, y: r.maxY))
                deleteBadge(at: CGPoint(x: r.maxX + 12, y: max(14, r.minY - 12)), itemID: item.id)
            }

        case .numberedStep(let center, _):
            let c = normalizedToView(center, imageRect: imageRect)
            let r = item.strokeSize.stepBadgeRadius * (imageRect.width / max(1, renderedOutput.logicalSize.width * renderedOutput.imageFrameInCanvas.width)) + 5
            ZStack {
                Circle()
                    .stroke(Color(red: 0.16, green: 0.54, blue: 0.99), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                    .frame(width: max(20, r * 2), height: max(20, r * 2))
                    .position(c)
                deleteBadge(at: CGPoint(x: c.x + max(16, r), y: max(14, c.y - max(16, r))), itemID: item.id)
            }

        case .text(let origin, _, _, _):
            let p = normalizedToView(origin, imageRect: imageRect)
            ZStack {
                handleDot(at: p)
                deleteBadge(at: CGPoint(x: p.x - 14, y: max(14, p.y - 14)), itemID: item.id)
            }
        }
    }

    private func handleDot(at point: CGPoint) -> some View {
        Circle()
            .fill(Color.white)
            .overlay(Circle().stroke(Color(red: 0.16, green: 0.54, blue: 0.99), lineWidth: 2))
            .frame(width: 10, height: 10)
            .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
            .position(point)
    }

    private func deleteBadge(at point: CGPoint, itemID: UUID) -> some View {
        Button {
            document.deleteItem(id: itemID)
            editor.selectedItemID = nil
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(Color.red.opacity(0.92)))
                .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
        }
        .buttonStyle(.plain)
        .position(point)
        .help("Hapus anotasi (Delete)")
    }

    private func inlineTextEditor(anchorNorm: CGPoint, imageRect: CGRect, canvasSize: CGSize) -> some View {
        let rawPos = normalizedToView(anchorNorm, imageRect: imageRect)
        let clampedX = min(max(115, rawPos.x + 90), max(115, canvasSize.width - 115))
        let clampedY = min(max(28, rawPos.y + 18), max(28, canvasSize.height - 28))

        return HStack(spacing: 6) {
            TextField("Ketik label…", text: $editor.draftText)
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
                .focused($isInlineTextFocused)
                .onSubmit {
                    commitTextInput()
                }
                .onAppear {
                    DispatchQueue.main.async {
                        isInlineTextFocused = true
                    }
                }
            Button("OK") {
                commitTextInput()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)

            Button {
                editor.cancelTextEditing()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
            }
            .buttonStyle(.plain)
        }
        .padding(7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.22), lineWidth: 1))
        )
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
        .position(x: clampedX, y: clampedY)
    }

    private func commitTextInput() {
        let trimmed = editor.draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let anchor = editor.pendingTextAnchor else {
            editor.cancelTextEditing()
            return
        }

        if let existingID = editor.editingTextItemID {
            if trimmed.isEmpty {
                document.deleteItem(id: existingID)
                editor.selectedItemID = nil
            } else if var existing = document.items.first(where: { $0.id == existingID }),
                      case .text(let origin, _, let fontSize, let pill) = existing.kind {
                existing.kind = .text(origin: origin, text: trimmed, fontSize: fontSize, hasPillBackground: pill)
                document.updateItem(existing, recordUndo: true)
            }
        } else if !trimmed.isEmpty {
            let item = AnnotationItem(
                kind: .text(
                    origin: anchor,
                    text: trimmed,
                    fontSize: editor.activeStrokeSize.textFontSize,
                    hasPillBackground: editor.activeTextPillBackground
                ),
                color: editor.activeColor,
                strokeSize: editor.activeStrokeSize
            )
            document.addItem(item)
            editor.selectedItemID = item.id
        }

        editor.cancelTextEditing()
    }

    private func hitTestHandle(at pt: CGPoint, item: AnnotationItem, imageRect: CGRect) -> SelectionHandle? {
        let tol: CGFloat = 12
        switch item.kind {
        case .arrow(let start, let end):
            let p1 = normalizedToView(start, imageRect: imageRect)
            let p2 = normalizedToView(end, imageRect: imageRect)
            if hypot(pt.x - p1.x, pt.y - p1.y) <= tol { return .arrowStart }
            if hypot(pt.x - p2.x, pt.y - p2.y) <= tol { return .arrowEnd }
            return nil
        case .rectangle(let rect, _, _), .blur(let rect, _, _):
            let r = CGRect(
                x: imageRect.minX + rect.minX * imageRect.width,
                y: imageRect.minY + rect.minY * imageRect.height,
                width: rect.width * imageRect.width,
                height: rect.height * imageRect.height
            )
            if hypot(pt.x - r.minX, pt.y - r.minY) <= tol { return .topLeft }
            if hypot(pt.x - r.maxX, pt.y - r.minY) <= tol { return .topRight }
            if hypot(pt.x - r.minX, pt.y - r.maxY) <= tol { return .bottomLeft }
            if hypot(pt.x - r.maxX, pt.y - r.maxY) <= tol { return .bottomRight }
            return nil
        case .numberedStep, .text:
            return nil
        }
    }

    private func applyHandleDrag(drag: HandleDragState, currentNorm: CGPoint, delta: CGSize) -> AnnotationItem {
        if drag.handle == .move {
            return AnnotationDocument.translatedItem(drag.originalItem, by: delta)
        }

        var copy = drag.originalItem
        let clampedPt = AnnotationDocument.clampNormalizedPoint(currentNorm)

        switch drag.originalItem.kind {
        case .arrow(let start, let end):
            if drag.handle == .arrowStart {
                copy.kind = .arrow(start: clampedPt, end: end)
            } else if drag.handle == .arrowEnd {
                copy.kind = .arrow(start: start, end: clampedPt)
            }
        case .rectangle(let rect, let radius, let filled):
            let resized = resizeNormalizedRect(rect, handle: drag.handle, to: clampedPt)
            copy.kind = .rectangle(rect: resized, cornerRadius: radius, filled: filled)
        case .blur(let rect, let style, let intensity):
            let resized = resizeNormalizedRect(rect, handle: drag.handle, to: clampedPt)
            copy.kind = .blur(rect: resized, style: style, intensity: intensity)
        case .text, .numberedStep:
            break
        }
        return copy
    }

    private func resizeNormalizedRect(_ rect: CGRect, handle: SelectionHandle, to pt: CGPoint) -> CGRect {
        var minX = rect.minX
        var maxX = rect.maxX
        var minY = rect.minY
        var maxY = rect.maxY

        switch handle {
        case .topLeft: minX = pt.x; minY = pt.y
        case .topRight: maxX = pt.x; minY = pt.y
        case .bottomLeft: minX = pt.x; maxY = pt.y
        case .bottomRight: maxX = pt.x; maxY = pt.y
        default: break
        }
        let raw = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
        return AnnotationDocument.clampNormalizedRect(raw, minDimension: 0.01)
    }

    // MARK: - Interactive Crop Mode

    private var cropCanvasView: some View {
        GeometryReader { geo in
            let fitted = fittedSize(contentSize: baseLogicalSize, in: geo.size)
            let cropPx = CGRect(
                x: editor.draftCropRect.minX * fitted.width,
                y: editor.draftCropRect.minY * fitted.height,
                width: editor.draftCropRect.width * fitted.width,
                height: editor.draftCropRect.height * fitted.height
            )

            ZStack {
                ZStack(alignment: .topLeading) {
                    Image(nsImage: baseNSImage)
                        .resizable()
                        .frame(width: fitted.width, height: fitted.height)

                    // Dimmed scrim outside crop box
                    Canvas { context, size in
                        var path = Path()
                        path.addRect(CGRect(origin: .zero, size: size))
                        path.addRect(cropPx)
                        context.fill(path, with: .color(Color.black.opacity(0.52)), style: FillStyle(eoFill: true))
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .allowsHitTesting(false)

                    // Crop outline + 4 corner handles
                    Rectangle()
                        .stroke(Color.white, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .frame(width: max(1, cropPx.width), height: max(1, cropPx.height))
                        .position(x: cropPx.midX, y: cropPx.midY)

                    handleDot(at: CGPoint(x: cropPx.minX, y: cropPx.minY))
                    handleDot(at: CGPoint(x: cropPx.maxX, y: cropPx.minY))
                    handleDot(at: CGPoint(x: cropPx.minX, y: cropPx.maxY))
                    handleDot(at: CGPoint(x: cropPx.maxX, y: cropPx.maxY))
                }
                .frame(width: fitted.width, height: fitted.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            handleCropDragChanged(value: value, displaySize: fitted, cropPx: cropPx)
                        }
                        .onEnded { _ in
                            cropDragState = nil
                        }
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .padding(14)
    }

    private func handleCropDragChanged(value: DragGesture.Value, displaySize: CGSize, cropPx: CGRect) {
        let startNorm = CGPoint(
            x: min(1, max(0, value.startLocation.x / max(1, displaySize.width))),
            y: min(1, max(0, value.startLocation.y / max(1, displaySize.height)))
        )
        let currNorm = CGPoint(
            x: min(1, max(0, value.location.x / max(1, displaySize.width))),
            y: min(1, max(0, value.location.y / max(1, displaySize.height)))
        )

        if cropDragState == nil {
            let tol: CGFloat = 16
            let p = value.startLocation
            let handle: CropHandle
            if hypot(p.x - cropPx.minX, p.y - cropPx.minY) <= tol { handle = .topLeft }
            else if hypot(p.x - cropPx.maxX, p.y - cropPx.minY) <= tol { handle = .topRight }
            else if hypot(p.x - cropPx.minX, p.y - cropPx.maxY) <= tol { handle = .bottomLeft }
            else if hypot(p.x - cropPx.maxX, p.y - cropPx.maxY) <= tol { handle = .bottomRight }
            else { handle = .move }

            cropDragState = CropDragState(handle: handle, startNorm: startNorm, originalRect: editor.draftCropRect)
        }

        guard let drag = cropDragState else { return }
        let orig = drag.originalRect
        var next = orig

        switch drag.handle {
        case .move:
            let dx = currNorm.x - drag.startNorm.x
            let dy = currNorm.y - drag.startNorm.y
            let clampedX = min(1.0 - orig.width, max(0.0, orig.origin.x + dx))
            let clampedY = min(1.0 - orig.height, max(0.0, orig.origin.y + dy))
            next = CGRect(x: clampedX, y: clampedY, width: orig.width, height: orig.height)
        case .topLeft:
            let minX = min(orig.maxX - AnnotationDocument.minCropDimension, max(0, currNorm.x))
            let minY = min(orig.maxY - AnnotationDocument.minCropDimension, max(0, currNorm.y))
            next = CGRect(x: minX, y: minY, width: orig.maxX - minX, height: orig.maxY - minY)
        case .topRight:
            let maxX = max(orig.minX + AnnotationDocument.minCropDimension, min(1, currNorm.x))
            let minY = min(orig.maxY - AnnotationDocument.minCropDimension, max(0, currNorm.y))
            next = CGRect(x: orig.minX, y: minY, width: maxX - orig.minX, height: orig.maxY - minY)
        case .bottomLeft:
            let minX = min(orig.maxX - AnnotationDocument.minCropDimension, max(0, currNorm.x))
            let maxY = max(orig.minY + AnnotationDocument.minCropDimension, min(1, currNorm.y))
            next = CGRect(x: minX, y: orig.minY, width: orig.maxX - minX, height: maxY - orig.minY)
        case .bottomRight:
            let maxX = max(orig.minX + AnnotationDocument.minCropDimension, min(1, currNorm.x))
            let maxY = max(orig.minY + AnnotationDocument.minCropDimension, min(1, currNorm.y))
            next = CGRect(x: orig.minX, y: orig.minY, width: maxX - orig.minX, height: maxY - orig.minY)
        }

        editor.draftCropRect = AnnotationDocument.clampNormalizedRect(next, minDimension: AnnotationDocument.minCropDimension)
    }

    // MARK: - Coordinate Conversion Helpers

    private func fittedSize(contentSize: CGSize, in container: CGSize) -> CGSize {
        let cw = max(1, contentSize.width)
        let ch = max(1, contentSize.height)
        let scale = min(max(1, container.width) / cw, max(1, container.height) / ch)
        return CGSize(width: max(1, cw * scale), height: max(1, ch * scale))
    }

    private func viewToNormalized(_ pt: CGPoint, imageRect: CGRect) -> CGPoint {
        let nx = (pt.x - imageRect.minX) / max(1, imageRect.width)
        let ny = (pt.y - imageRect.minY) / max(1, imageRect.height)
        return AnnotationDocument.clampNormalizedPoint(CGPoint(x: nx, y: ny))
    }

    private func normalizedToView(_ norm: CGPoint, imageRect: CGRect) -> CGPoint {
        CGPoint(
            x: imageRect.minX + norm.x * imageRect.width,
            y: imageRect.minY + norm.y * imageRect.height
        )
    }
}
