import AppKit
import SwiftUI
import RekordCore

@MainActor
final class ScreenshotPreviewWindowController: NSObject, NSWindowDelegate {
    let id = UUID()
    private var window: NSWindow?
    private var viewModel: ScreenshotPreviewViewModel?
    private var onWindowClosed: ((UUID) -> Void)?

    var windowNumber: Int? {
        window?.windowNumber
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func hideTemporarily() {
        window?.orderOut(nil)
    }

    func restoreAfterCapture(bringToFront: Bool = false) {
        if bringToFront {
            window?.orderFrontRegardless()
        } else {
            window?.orderBack(nil)
        }
    }

    @discardableResult
    func show(
        capture: ScreenshotCaptureResult,
        settings: AppSettings,
        exportEngine: ScreenshotExportEngine,
        cascadeFrom previousNextCascadePoint: NSPoint? = nil,
        onExportCompleted: @escaping (URL, Int64, ScreenshotFormat, CGImage) -> Void,
        onCopyToClipboard: @escaping (CGImage, URL?, ScreenshotFormat) -> Void,
        onWindowClosed: @escaping (UUID) -> Void
    ) -> NSPoint {
        self.onWindowClosed = onWindowClosed

        let vm = ScreenshotPreviewViewModel(
            capture: capture,
            settings: settings,
            exportEngine: exportEngine,
            onExportCompleted: onExportCompleted,
            onCopyToClipboard: onCopyToClipboard,
            onRequestClose: { [weak self] in self?.close() }
        )
        self.viewModel = vm

        let rootView = ScreenshotPreviewView(viewModel: vm)
        let hosting = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hosting)
        win.title = "Rekord — Screenshot Preview & Export"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.titlebarAppearsTransparent = true
        win.setContentSize(NSSize(width: 920, height: 640))
        win.minSize = NSSize(width: 780, height: 540)
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)

        let nextCascadePoint: NSPoint
        if let previousNextCascadePoint {
            nextCascadePoint = win.cascadeTopLeft(from: previousNextCascadePoint)
        } else {
            win.center()
            let currentTopLeft = NSPoint(x: win.frame.minX, y: win.frame.maxY)
            nextCascadePoint = NSPoint(x: currentTopLeft.x + 28, y: currentTopLeft.y - 28)
        }

        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
        return nextCascadePoint
    }

    func close() {
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        viewModel = nil
        let callback = onWindowClosed
        onWindowClosed = nil
        callback?(id)
    }

    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window = nil
        viewModel = nil
        let callback = onWindowClosed
        onWindowClosed = nil
        callback?(id)
    }
}

enum PreviewZoomMode: Equatable {
    case fit
    case custom(CGFloat)

    var label: String {
        switch self {
        case .fit: return "Fit"
        case .custom(let factor): return "\(Int(round(factor * 100)))%"
        }
    }
}

@MainActor
final class ScreenshotPreviewViewModel: ObservableObject {
    let capture: ScreenshotCaptureResult
    let previewNSImage: NSImage
    let settings: AppSettings
    let exportEngine: ScreenshotExportEngine

    @Published var format: ScreenshotFormat {
        didSet {
            if format == .avif && quality > 99 {
                quality = 99
            }
        }
    }
    @Published var scaleMode: ExportScaleMode
    @Published var customWidthText: String
    @Published var quality: Int
    @Published var losslessWebP: Bool
    @Published var pdfPageSize: PDFPageSizePreset
    @Published var zoomMode: PreviewZoomMode = .fit

    @Published var isExporting: Bool = false
    @Published var exportedURL: URL?
    @Published var exportedFormat: ScreenshotFormat?
    @Published var exportedFileSize: Int64?
    @Published var warningBanner: String?
    @Published var statusBanner: String?
    @Published var errorMessage: String?

    private var lastExportedClipboardImage: CGImage?
    private let onExportCompleted: (URL, Int64, ScreenshotFormat, CGImage) -> Void
    private let onCopyToClipboard: (CGImage, URL?, ScreenshotFormat) -> Void
    private let onRequestClose: () -> Void

    init(
        capture: ScreenshotCaptureResult,
        settings: AppSettings,
        exportEngine: ScreenshotExportEngine,
        onExportCompleted: @escaping (URL, Int64, ScreenshotFormat, CGImage) -> Void,
        onCopyToClipboard: @escaping (CGImage, URL?, ScreenshotFormat) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.capture = capture
        self.previewNSImage = NSImage(cgImage: capture.cgImage, size: capture.logicalSize)
        self.settings = settings
        self.exportEngine = exportEngine
        self.onExportCompleted = onExportCompleted
        self.onCopyToClipboard = onCopyToClipboard
        self.onRequestClose = onRequestClose

        self.format = settings.defaultScreenshotFormat
        self.scaleMode = settings.defaultScreenshotScaleMode
        self.customWidthText = "\(settings.defaultScreenshotCustomWidth)"
        let initialQ = settings.defaultScreenshotQuality
        self.quality = (settings.defaultScreenshotFormat == .avif) ? min(99, initialQ) : initialQ
        self.losslessWebP = settings.defaultScreenshotLosslessWebP
        self.pdfPageSize = settings.defaultPDFPageSize
    }

    var currentExportOptions: ScreenshotExportOptions {
        let rawCustom = Int(customWidthText) ?? settings.defaultScreenshotCustomWidth
        let parsedCustom = min(ScreenshotExportOptions.maxCustomWidth, max(1, rawCustom))
        let clampedQuality = min(format.maxQuality, max(1, quality))
        return ScreenshotExportOptions(
            format: format,
            scaleMode: scaleMode,
            customWidth: parsedCustom,
            logicalWidth: max(1, Int(round(capture.logicalSize.width))),
            nativePixelWidth: max(1, Int(round(capture.pixelSize.width))),
            quality: clampedQuality,
            losslessWebP: losslessWebP,
            pdfPageSize: pdfPageSize,
            jpegBackgroundColor: .white
        )
    }

    var resolvedOutputDimensionsText: String {
        let dims = currentExportOptions.resolvedTargetSize(
            sourcePixelWidth: capture.cgImage.width,
            sourcePixelHeight: capture.cgImage.height
        )
        return "\(dims.width) × \(dims.height) px"
    }

    var exceedsWebPLimit: Bool {
        guard format == .webp else { return false }
        let dims = currentExportOptions.resolvedTargetSize(
            sourcePixelWidth: capture.cgImage.width,
            sourcePixelHeight: capture.cgImage.height
        )
        return max(dims.width, dims.height) > ScreenshotExportEngine.webpMaxDimension
    }

    func zoomIn() {
        let current: CGFloat
        switch zoomMode {
        case .fit: current = 1.0
        case .custom(let f): current = f
        }
        zoomMode = .custom(min(4.0, current + 0.25))
    }

    func zoomOut() {
        let current: CGFloat
        switch zoomMode {
        case .fit: current = 1.0
        case .custom(let f): current = f
        }
        zoomMode = .custom(max(0.25, current - 0.25))
    }

    func exportScreenshot(copyToClipboard: Bool) {
        guard !isExporting else { return }
        errorMessage = nil
        statusBanner = nil
        warningBanner = nil
        isExporting = true

        let options = currentExportOptions
        let selectedFormat = options.format
        let image = capture.cgImage
        let logicalSize = capture.logicalSize
        let scaleFactor = capture.displayScaleFactor

        Task { @MainActor in
            do {
                let outputURL = try settings.makeOutputFileURL(
                    kind: .screenshot,
                    fileExtension: selectedFormat.fileExtension
                )
                let result = try await exportEngine.export(
                    image: image,
                    logicalSize: logicalSize,
                    displayScaleFactor: scaleFactor,
                    outputURL: outputURL,
                    options: options
                )

                let clipboardImage = ScreenshotExportEngine.scaleImage(
                    image,
                    targetWidth: Int(result.outputPixelSize.width),
                    targetHeight: Int(result.outputPixelSize.height),
                    opaqueBackground: selectedFormat == .jpg ? options.jpegBackgroundColor : nil
                ) ?? image

                exportedURL = result.url
                exportedFormat = selectedFormat
                exportedFileSize = result.fileSize
                lastExportedClipboardImage = clipboardImage
                warningBanner = result.warningMessage
                isExporting = false

                let shouldCopy = copyToClipboard || settings.autoCopyToClipboard
                if shouldCopy {
                    onCopyToClipboard(clipboardImage, result.url, selectedFormat)
                    statusBanner = "\(selectedFormat.rawValue) tersimpan & disalin ke clipboard (\(Self.formatBytes(result.fileSize)))"
                } else {
                    statusBanner = "\(selectedFormat.rawValue) tersimpan: \(result.url.lastPathComponent) (\(Self.formatBytes(result.fileSize)))"
                }

                onExportCompleted(result.url, result.fileSize, selectedFormat, clipboardImage)
            } catch {
                isExporting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func revealExportedInFinder() {
        if let url = exportedURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func copyExportedAgain() {
        let fmt = exportedFormat ?? format
        let img = lastExportedClipboardImage ?? capture.cgImage
        onCopyToClipboard(img, exportedURL, fmt)
        statusBanner = "\(fmt.rawValue) disalin ulang ke clipboard!"
    }

    func closeWindow() {
        onRequestClose()
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Studio Preview & Export View

private struct ScreenshotPreviewView: View {
    @ObservedObject var viewModel: ScreenshotPreviewViewModel

    var body: some View {
        HStack(spacing: 0) {
            // LEFT: Interactive Preview Canvas + Zoom Bar
            VStack(spacing: 12) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(white: 0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                        )

                    CheckerboardBackdrop()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(10)

                    previewCanvasContent
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(10)

                    // Top-left metadata pill
                    HStack(spacing: 6) {
                        Image(systemName: "photo")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(viewModel.resolvedOutputDimensionsText) • \(viewModel.capture.sourceKind.badgeLabel)")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(.white.opacity(0.92))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color.black.opacity(0.45))))
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Bottom Zoom Bar
                HStack(spacing: 10) {
                    Text("Tampilan")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)

                    Button("Fit") {
                        viewModel.zoomMode = .fit
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(viewModel.zoomMode == .fit ? Color.white.opacity(0.20) : Color.white.opacity(0.08)))

                    Button("100%") {
                        viewModel.zoomMode = .custom(1.0)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .semibold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(viewModel.zoomMode == .custom(1.0) ? Color.white.opacity(0.20) : Color.white.opacity(0.08)))

                    Spacer()

                    HStack(spacing: 6) {
                        Button {
                            viewModel.zoomOut()
                        } label: {
                            Image(systemName: "minus")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)

                        Text(viewModel.zoomMode.label)
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .frame(minWidth: 44)

                        Button {
                            viewModel.zoomIn()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .frame(width: 24, height: 24)
                                .background(Circle().fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(Color.white.opacity(0.08))

            // RIGHT: 5-Format Export Inspector
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Export Screenshot")
                        .font(.system(size: 15.5, weight: .bold))
                    Spacer()
                    if viewModel.capture.hasAlphaTransparency {
                        Text("Alpha")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color(red: 0.55, green: 0.80, blue: 1.0))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.blue.opacity(0.20)))
                    }
                }

                // Format Picker (PNG | JPG | WebP | AVIF | PDF)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Format Output")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $viewModel.format) {
                        ForEach(ScreenshotFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                // Resolution Scale (1x / 2x / Custom)
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Resolusi Output")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(viewModel.resolvedOutputDimensionsText)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    Picker("", selection: $viewModel.scaleMode) {
                        ForEach(ExportScaleMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if viewModel.scaleMode == .custom {
                        HStack {
                            Text("Lebar (px):")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            TextField("1440", text: $viewModel.customWidthText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 90)
                        }
                        .padding(.top, 2)
                    }
                }

                // Dynamic Format-Specific Controls
                formatSpecificControls

                if viewModel.exceedsWebPLimit {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 11))
                        Text("WebP dibatasi maks. 16.383 px — gambar akan diskalakan otomatis. Gunakan PNG/PDF untuk resolusi penuh.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                    }
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.12)))
                }

                Spacer()

                // Progress / Feedback Banners
                if viewModel.isExporting {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Mengekspor \(viewModel.format.rawValue)…")
                            .font(.system(size: 12, weight: .medium))
                    }
                } else if let err = viewModel.errorMessage {
                    Text(err)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .lineLimit(3)
                } else if let banner = viewModel.statusBanner {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(banner)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.green)
                        if let warn = viewModel.warningBanner {
                            Text(warn)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.orange)
                        }
                        if viewModel.exportedURL != nil {
                            HStack(spacing: 8) {
                                Button("Reveal in Finder") {
                                    viewModel.revealExportedInFinder()
                                }
                                .controlSize(.small)
                                Button("Copy Lagi") {
                                    viewModel.copyExportedAgain()
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color.green.opacity(0.12)))
                }

                // Primary & Secondary Actions
                VStack(spacing: 8) {
                    Button {
                        viewModel.exportScreenshot(copyToClipboard: false)
                    } label: {
                        HStack {
                            Image(systemName: "square.and.arrow.down")
                            Text(viewModel.exportedURL == nil
                                 ? "Export & Save \(viewModel.format.rawValue)"
                                 : "Re-Export \(viewModel.format.rawValue)")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(red: 0.16, green: 0.52, blue: 0.98))
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isExporting)

                    Button {
                        viewModel.exportScreenshot(copyToClipboard: true)
                    } label: {
                        Label("Save & Copy \(viewModel.format.rawValue)", systemImage: "doc.on.doc")
                            .font(.system(size: 12, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.10)))
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isExporting)

                    Button {
                        viewModel.closeWindow()
                    } label: {
                        Text("Close")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding(18)
            .frame(width: 290)
            .background(Color(white: 0.11))
        }
        .background(Color(white: 0.09))
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private var previewCanvasContent: some View {
        switch viewModel.zoomMode {
        case .fit:
            Image(nsImage: viewModel.previewNSImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(16)
        case .custom(let zoom):
            ScrollView([.horizontal, .vertical]) {
                Image(nsImage: viewModel.previewNSImage)
                    .resizable()
                    .frame(
                        width: max(1, viewModel.capture.logicalSize.width * zoom),
                        height: max(1, viewModel.capture.logicalSize.height * zoom)
                    )
                    .padding(20)
            }
        }
    }

    @ViewBuilder
    private var formatSpecificControls: some View {
        switch viewModel.format {
        case .png:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(.green)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lossless PNG")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Tajam untuk teks & UI, mendukung transparansi penuh.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.05)))

        case .jpg, .webp, .avif:
            VStack(alignment: .leading, spacing: 8) {
                if viewModel.format == .webp {
                    Toggle("Lossless WebP", isOn: $viewModel.losslessWebP)
                        .font(.system(size: 12, weight: .medium))
                }

                let isSliderDisabled = (viewModel.format == .webp && viewModel.losslessWebP)
                let maxQ = viewModel.format.maxQuality

                HStack {
                    Text("Kualitas \(viewModel.format.rawValue)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(isSliderDisabled ? "Lossless" : "\(min(maxQ, viewModel.quality))%")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                }

                // Quick Presets
                HStack(spacing: 6) {
                    ForEach(ScreenshotQualityPreset.allCases) { preset in
                        let targetVal = min(maxQ, preset.qualityValue)
                        let selected = !isSliderDisabled && viewModel.quality == targetVal
                        Button(preset.rawValue) {
                            viewModel.quality = targetVal
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6)
                                .fill(selected ? Color(red: 0.16, green: 0.52, blue: 0.98).opacity(0.32) : Color.white.opacity(0.06))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .strokeBorder(selected ? Color(red: 0.16, green: 0.52, blue: 0.98) : Color.white.opacity(0.06), lineWidth: 1)
                                )
                        )
                    }
                }
                .disabled(isSliderDisabled)
                .opacity(isSliderDisabled ? 0.45 : 1.0)

                Slider(
                    value: Binding(
                        get: { Double(min(maxQ, viewModel.quality)) },
                        set: { viewModel.quality = Int(round($0)) }
                    ),
                    in: 1...Double(maxQ),
                    step: 1
                )
                .disabled(isSliderDisabled)

                if viewModel.format == .avif {
                    Text("Encoder native Apple AVIF mendukung 1–99% (near-lossless) dengan transparansi.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                } else if viewModel.format == .jpg && viewModel.capture.hasAlphaTransparency {
                    Text("Area transparan akan diratakan ke latar putih pada output JPG.")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }

        case .pdf:
            VStack(alignment: .leading, spacing: 6) {
                Text("Ukuran Halaman PDF")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Picker("", selection: $viewModel.pdfPageSize) {
                    ForEach(PDFPageSizePreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(viewModel.pdfPageSize == .autoFit
                     ? "1 halaman PDF berukuran persis dimensi gambar tanpa margin putih."
                     : "Dipasang ke kertas \(viewModel.pdfPageSize.rawValue) dengan margin; gambar panjang otomatis jadi multi-halaman.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct CheckerboardBackdrop: View {
    private let squareSize: CGFloat = 12

    var body: some View {
        Canvas { context, size in
            let cols = Int(ceil(size.width / squareSize))
            let rows = Int(ceil(size.height / squareSize))
            let light = Color.white.opacity(0.08)
            let dark = Color.white.opacity(0.03)
            for row in 0..<rows {
                for col in 0..<cols {
                    let rect = CGRect(
                        x: CGFloat(col) * squareSize,
                        y: CGFloat(row) * squareSize,
                        width: squareSize,
                        height: squareSize
                    )
                    context.fill(Path(rect), with: .color((row + col).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}
