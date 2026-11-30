import AppKit
import AVFoundation
import AVKit
import SwiftUI
import RekordCore

@MainActor
final class PreviewExportWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var viewModel: PreviewExportViewModel?
    var onCloseCleanup: ((URL) -> Void)?

    var windowNumber: Int? {
        window?.windowNumber
    }

    var isVisible: Bool {
        window?.isVisible ?? false
    }

    func hideTemporarily() {
        window?.orderOut(nil)
    }

    func restoreAfterCapture() {
        window?.orderBack(nil)
    }

    func show(
        recording: RecordingResult,
        settings: AppSettings,
        exportEngine: ExportEngine,
        onExportCompleted: @escaping (URL, Int64, ExportMediaFormat) -> Void,
        onCopyMedia: @escaping (URL, ExportFormat) -> Void
    ) {
        close()

        let vm = PreviewExportViewModel(
            recording: recording,
            settings: settings,
            exportEngine: exportEngine,
            onExportCompleted: onExportCompleted,
            onCopyMedia: onCopyMedia,
            onRequestClose: { [weak self] in self?.close() }
        )
        self.viewModel = vm

        let rootView = PreviewExportView(viewModel: vm)
        let hosting = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hosting)
        win.title = "Rekord — Preview & Export"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.titlebarAppearsTransparent = true
        win.setContentSize(NSSize(width: 880, height: 630))
        win.minSize = NSSize(width: 760, height: 560)
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.window = win
    }

    func close() {
        viewModel?.teardown()
        if let rawURL = viewModel?.recording.videoURL {
            onCloseCleanup?(rawURL)
        }
        window?.delegate = nil
        window?.orderOut(nil)
        window = nil
        viewModel = nil
    }

    func windowWillClose(_ notification: Notification) {
        viewModel?.teardown()
        if let rawURL = viewModel?.recording.videoURL {
            onCloseCleanup?(rawURL)
        }
        window = nil
        viewModel = nil
    }
}

@MainActor
final class PreviewExportViewModel: ObservableObject {
    let recording: RecordingResult
    let settings: AppSettings
    let exportEngine: ExportEngine
    let player: AVPlayer

    @Published var trimStart: TimeInterval = 0
    @Published var trimEnd: TimeInterval
    @Published var currentTime: TimeInterval = 0
    @Published var isPlaying: Bool = true

    @Published var format: ExportFormat
    @Published var fps: Int
    @Published var scaleMode: ExportScaleMode
    @Published var customWidthText: String
    @Published var quality: ExportQualityPreset
    @Published var loopForever: Bool

    @Published var isExporting: Bool = false
    @Published var exportProgress: Double = 0
    @Published var exportedURL: URL?
    @Published var exportedFormat: ExportFormat?
    @Published var exportedFileSize: Int64?
    @Published var statusBanner: String?
    @Published var errorMessage: String?

    private var timeObserver: Any?
    private let onExportCompleted: (URL, Int64, ExportMediaFormat) -> Void
    private let onCopyMedia: (URL, ExportFormat) -> Void
    private let onRequestClose: () -> Void

    init(
        recording: RecordingResult,
        settings: AppSettings,
        exportEngine: ExportEngine,
        onExportCompleted: @escaping (URL, Int64, ExportMediaFormat) -> Void,
        onCopyMedia: @escaping (URL, ExportFormat) -> Void,
        onRequestClose: @escaping () -> Void
    ) {
        self.recording = recording
        self.settings = settings
        self.exportEngine = exportEngine
        self.onExportCompleted = onExportCompleted
        self.onCopyMedia = onCopyMedia
        self.onRequestClose = onRequestClose

        self.trimEnd = recording.duration
        self.format = settings.defaultFormat
        self.fps = settings.defaultFPS
        self.scaleMode = settings.defaultScaleMode
        self.customWidthText = "\(settings.defaultCustomWidth)"
        self.quality = settings.defaultQuality
        self.loopForever = settings.defaultLoopForever

        let item = AVPlayerItem(url: recording.videoURL)
        self.player = AVPlayer(playerItem: item)
        self.player.actionAtItemEnd = .none

        setupPlaybackLoop()
        player.play()
    }

    var currentExportOptions: ExportOptions {
        let parsedCustom = Int(customWidthText) ?? settings.defaultCustomWidth
        let range = TrimRange(start: trimStart, end: trimEnd, totalDuration: recording.duration)
        return ExportOptions(
            format: format,
            fps: fps,
            scaleMode: scaleMode,
            customWidth: parsedCustom,
            logicalWidth: Int(round(recording.logicalSize.width)),
            nativePixelWidth: Int(round(recording.pixelSize.width)),
            quality: quality,
            loopForever: loopForever,
            trimRange: range,
            totalDuration: recording.duration
        )
    }

    var resolvedOutputDimensionsText: String {
        let opts = currentExportOptions
        let w = opts.resolvedTargetWidth
        let aspect = recording.logicalSize.height / max(1, recording.logicalSize.width)
        let h = CaptureGeometry.evenPixelDimension(CGFloat(w) * aspect)
        return "\(w) × \(h) px"
    }

    func togglePlayPause() {
        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if currentTime < trimStart || currentTime >= trimEnd - 0.05 {
                seek(to: trimStart)
            }
            player.play()
            isPlaying = true
        }
    }

    func seek(to time: TimeInterval) {
        let clamped = min(max(0, time), recording.duration)
        currentTime = clamped
        let cm = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cm, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func exportAnimation(copyToClipboard: Bool) {
        guard !isExporting else { return }
        errorMessage = nil
        statusBanner = nil
        isExporting = true
        exportProgress = 0.02

        let options = currentExportOptions
        let selectedFormat = options.format
        let inputURL = recording.videoURL

        Task { @MainActor in
            do {
                let outputURL = try settings.makeOutputFileURL(kind: .video, fileExtension: selectedFormat.fileExtension)
                let resultURL = try await exportEngine.exportAnimation(
                    inputURL: inputURL,
                    outputURL: outputURL,
                    options: options
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.exportProgress = progress
                    }
                }

                let fileSize = (try? FileManager.default.attributesOfItem(atPath: resultURL.path)[.size] as? Int64) ?? 0
                exportedURL = resultURL
                exportedFormat = selectedFormat
                exportedFileSize = fileSize
                isExporting = false
                exportProgress = 1.0

                let shouldCopy = copyToClipboard || settings.autoCopyToClipboard
                if shouldCopy {
                    onCopyMedia(resultURL, selectedFormat)
                    statusBanner = "\(selectedFormat.rawValue) tersimpan & disalin ke clipboard (\(Self.formatBytes(fileSize)))"
                } else {
                    statusBanner = "\(selectedFormat.rawValue) tersimpan: \(resultURL.lastPathComponent) (\(Self.formatBytes(fileSize)))"
                }
                onExportCompleted(resultURL, fileSize, .video(selectedFormat))
            } catch {
                isExporting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func exportMP4() {
        guard !isExporting else { return }
        errorMessage = nil
        statusBanner = nil
        isExporting = true
        exportProgress = 0.05

        let range = TrimRange(start: trimStart, end: trimEnd, totalDuration: recording.duration)
        let inputURL = recording.videoURL
        let totalDur = recording.duration

        Task { @MainActor in
            do {
                let outputURL = try settings.makeOutputFileURL(kind: .video, fileExtension: "mp4")
                let resultURL = try await exportEngine.exportMP4(
                    inputURL: inputURL,
                    outputURL: outputURL,
                    trimRange: range,
                    totalDuration: totalDur
                ) { [weak self] progress in
                    Task { @MainActor in
                        self?.exportProgress = progress
                    }
                }
                let fileSize = (try? FileManager.default.attributesOfItem(atPath: resultURL.path)[.size] as? Int64) ?? 0
                isExporting = false
                exportProgress = 1.0
                statusBanner = "MP4 tersimpan: \(resultURL.lastPathComponent) (\(Self.formatBytes(fileSize)))"
                onExportCompleted(resultURL, fileSize, .mp4)
                NSWorkspace.shared.activateFileViewerSelecting([resultURL])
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
        if let url = exportedURL {
            let fmt = exportedFormat ?? format
            onCopyMedia(url, fmt)
            statusBanner = "\(fmt.rawValue) disalin ulang ke clipboard!"
        }
    }

    func cancelExportOrDiscard() {
        if isExporting {
            exportEngine.cancel()
            isExporting = false
            statusBanner = "Ekspor dibatalkan."
        } else {
            onRequestClose()
        }
    }

    func teardown() {
        exportEngine.cancel()
        player.pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
    }

    private func setupPlaybackLoop() {
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let secs = CMTimeGetSeconds(time)
                guard secs.isFinite else { return }
                self.currentTime = secs
                if self.isPlaying && secs >= self.trimEnd - 0.02 {
                    self.seek(to: self.trimStart)
                    self.player.play()
                }
            }
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

// MARK: - Studio Preview & Export SwiftUI View

private struct PreviewExportView: View {
    @ObservedObject var viewModel: PreviewExportViewModel

    private let fpsChoices = [10, 15, 24, 30]

    var body: some View {
        HStack(spacing: 0) {
            // LEFT: Video Preview Canvas + Interactive Trim Scrubber
            VStack(spacing: 14) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(white: 0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.08), lineWidth: 1)
                        )

                    LoopingPlayerNSView(player: viewModel.player)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(10)

                    // Subtle badge
                    HStack(spacing: 6) {
                        Image(systemName: "film")
                            .font(.system(size: 10, weight: .semibold))
                        Text("\(viewModel.resolvedOutputDimensionsText) • \(RecordingTimeline.formatDuration(viewModel.trimEnd - viewModel.trimStart, includeTenths: true))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    }
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.ultraThinMaterial).overlay(Capsule().fill(Color.black.opacity(0.45))))
                    .padding(18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Trim Timeline Controls
                VStack(spacing: 8) {
                    HStack {
                        Button {
                            viewModel.togglePlayPause()
                        } label: {
                            Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 12, weight: .bold))
                                .frame(width: 28, height: 28)
                                .background(Circle().fill(Color.white.opacity(0.12)))
                        }
                        .buttonStyle(.plain)

                        Text("Trim")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Spacer()

                        Text("\(RecordingTimeline.formatDuration(viewModel.trimStart, includeTenths: true))  →  \(RecordingTimeline.formatDuration(viewModel.trimEnd, includeTenths: true))")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.85))
                    }

                    TrimTimelineScrubber(
                        totalDuration: viewModel.recording.duration,
                        trimStart: $viewModel.trimStart,
                        trimEnd: $viewModel.trimEnd,
                        playhead: viewModel.currentTime,
                        onSeek: { t in viewModel.seek(to: t) }
                    )
                    .frame(height: 34)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                )
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(Color.white.opacity(0.08))

            // RIGHT: Export Inspector (WebP default + GIF)
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Export")
                        .font(.system(size: 16, weight: .bold))
                    Spacer()
                    if viewModel.format == .webp {
                        Text("5–10× smaller size")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color(red: 0.45, green: 0.92, blue: 0.62))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Color.green.opacity(0.16)))
                    }
                }

                // Format Switcher (WebP default | GIF)
                VStack(alignment: .leading, spacing: 5) {
                    Text("Format Output")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $viewModel.format) {
                        ForEach(ExportFormat.allCases) { fmt in
                            Text(fmt.rawValue).tag(fmt)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                // FPS
                VStack(alignment: .leading, spacing: 6) {
                    Text("Frame Rate (FPS)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Picker("", selection: $viewModel.fps) {
                        ForEach(fpsChoices, id: \.self) { value in
                            Text("\(value)").tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                // Scale Mode (1x / 2x / Custom)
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
                            TextField("800", text: $viewModel.customWidthText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 84)
                        }
                        .padding(.top, 2)
                    }
                }

                // Quality Preset
                VStack(alignment: .leading, spacing: 6) {
                    Text(viewModel.format == .webp ? "Kualitas WebP (Animated)" : "Kualitas Palet (2-Pass GIF)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    VStack(spacing: 6) {
                        ForEach(ExportQualityPreset.allCases) { preset in
                            Button {
                                viewModel.quality = preset
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(preset.rawValue)
                                            .font(.system(size: 12.5, weight: .semibold))
                                        Text(preset.subtitle(for: viewModel.format))
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if viewModel.quality == preset {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(Color(red: 0.96, green: 0.30, blue: 0.26))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(viewModel.quality == preset ? Color.white.opacity(0.11) : Color.white.opacity(0.04))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                .strokeBorder(
                                                    viewModel.quality == preset ? Color(red: 0.96, green: 0.30, blue: 0.26).opacity(0.75) : Color.white.opacity(0.06),
                                                    lineWidth: 1
                                                )
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Toggle("Loop terus menerus (Infinite)", isOn: $viewModel.loopForever)
                    .font(.system(size: 12))

                Spacer()

                // Progress / Feedback Banners
                if viewModel.isExporting {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("Mengonversi dengan FFmpeg…")
                                .font(.system(size: 11.5, weight: .medium))
                            Spacer()
                            Text("\(Int(viewModel.exportProgress * 100))%")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: viewModel.exportProgress)
                            .tint(Color(red: 0.96, green: 0.30, blue: 0.26))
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

                // Primary Actions
                VStack(spacing: 8) {
                    Button {
                        viewModel.exportAnimation(copyToClipboard: false)
                    } label: {
                        HStack {
                            Image(systemName: "sparkles")
                            Text(viewModel.exportedURL == nil
                                 ? "Export & Save \(viewModel.format.rawValue)"
                                 : "Re-Export \(viewModel.format.rawValue)")
                                .font(.system(size: 13, weight: .semibold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(red: 0.96, green: 0.27, blue: 0.24))
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(viewModel.isExporting)

                    HStack(spacing: 8) {
                        Button {
                            viewModel.exportAnimation(copyToClipboard: true)
                        } label: {
                            Label("Copy \(viewModel.format.rawValue)", systemImage: "doc.on.doc")
                                .font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isExporting)

                        Button {
                            viewModel.exportMP4()
                        } label: {
                            Label("Save MP4", systemImage: "film")
                                .font(.system(size: 12, weight: .medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 7).fill(Color.white.opacity(0.10)))
                        }
                        .buttonStyle(.plain)
                        .disabled(viewModel.isExporting)
                    }

                    Button(role: .destructive) {
                        viewModel.cancelExportOrDiscard()
                    } label: {
                        Text(viewModel.isExporting ? "Cancel Export" : "Discard & Close")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
            .padding(18)
            .frame(width: 280)
            .background(Color(white: 0.11))
        }
        .background(Color(white: 0.09))
        .environment(\.colorScheme, .dark)
    }
}

private struct LoopingPlayerNSView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}

private struct TrimTimelineScrubber: View {
    let totalDuration: TimeInterval
    @Binding var trimStart: TimeInterval
    @Binding var trimEnd: TimeInterval
    let playhead: TimeInterval
    let onSeek: (TimeInterval) -> Void

    private let thumbWidth: CGFloat = 12
    private let minGap: TimeInterval = 0.2

    var body: some View {
        GeometryReader { geo in
            let trackWidth = max(1, geo.size.width - thumbWidth * 2)
            let safeTotal = max(minGap, totalDuration)
            let startX = CGFloat(trimStart / safeTotal) * trackWidth
            let endX = CGFloat(trimEnd / safeTotal) * trackWidth
            let playheadX = CGFloat(min(max(0, playhead), safeTotal) / safeTotal) * trackWidth + thumbWidth

            ZStack(alignment: .leading) {
                // Track base
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(0.08))
                    .frame(height: 24)
                    .padding(.horizontal, thumbWidth / 2)

                // Active trim highlight bar
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.96, green: 0.27, blue: 0.24).opacity(0.26))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color(red: 0.96, green: 0.27, blue: 0.24), lineWidth: 2)
                    )
                    .frame(width: max(thumbWidth * 2, (endX - startX) + thumbWidth * 2), height: 28)
                    .offset(x: startX)

                // Playhead indicator
                Rectangle()
                    .fill(Color.white)
                    .frame(width: 2, height: 32)
                    .offset(x: playheadX)

                // Start thumb
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.96, green: 0.27, blue: 0.24))
                    .overlay(
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 2, height: 12)
                    )
                    .frame(width: thumbWidth, height: 28)
                    .offset(x: startX)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let fraction = min(max(0, value.location.x / trackWidth), 1)
                                let candidate = TimeInterval(fraction) * safeTotal
                                trimStart = min(candidate, max(0, trimEnd - minGap))
                                onSeek(trimStart)
                            }
                    )

                // End thumb
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color(red: 0.96, green: 0.27, blue: 0.24))
                    .overlay(
                        RoundedRectangle(cornerRadius: 1)
                            .fill(Color.white.opacity(0.85))
                            .frame(width: 2, height: 12)
                    )
                    .frame(width: thumbWidth, height: 28)
                    .offset(x: endX + thumbWidth)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let fraction = min(max(0, (value.location.x - thumbWidth) / trackWidth), 1)
                                let candidate = TimeInterval(fraction) * safeTotal
                                trimEnd = max(candidate, min(safeTotal, trimStart + minGap))
                                onSeek(trimEnd)
                            }
                    )
            }
            .contentShape(Rectangle())
            .onTapGesture { loc in
                let fraction = min(max(0, (loc.x - thumbWidth) / trackWidth), 1)
                let t = TimeInterval(fraction) * safeTotal
                onSeek(min(max(t, trimStart), trimEnd))
            }
        }
    }
}
