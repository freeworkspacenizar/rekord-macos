import AppKit
import SwiftUI
import RekordCore

struct LastExportInfo: Equatable {
    let url: URL
    let fileSize: Int64
    let format: ExportMediaFormat
    let date: Date
    let thumbnail: NSImage?

    static func == (lhs: LastExportInfo, rhs: LastExportInfo) -> Bool {
        lhs.url == rhs.url &&
        lhs.fileSize == rhs.fileSize &&
        lhs.format == rhs.format &&
        lhs.date == rhs.date
    }
}

@MainActor
final class MenuBarController: NSObject {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private weak var coordinator: AppCoordinator?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.popover = NSPopover()
        super.init()

        popover.behavior = .transient
        let hosting = NSHostingController(rootView: MenuBarPopoverView(coordinator: coordinator))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            updateStatusButton(state: .idle, elapsed: 0)
        }
    }

    func updateStatusButton(state: AppSessionState, elapsed: TimeInterval) {
        guard let button = statusItem.button else { return }

        switch state {
        case .idle, .selecting, .previewing:
            button.title = ""
            let img = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Rekord")
            img?.isTemplate = true
            button.image = img
            button.contentTintColor = nil
        case .countdown(let sec, _):
            button.title = " \(sec)"
            button.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Countdown")
            button.contentTintColor = .systemOrange
        case .capturingScreenshot:
            button.title = " …"
            button.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Capturing")
            button.contentTintColor = .systemBlue
        case .scrollingCapture(let height, _, let limitReached):
            button.title = limitReached ? " MAX" : (height > 0 ? " \(height)px" : " …")
            button.image = NSImage(systemSymbolName: "arrow.up.and.down.text.horizontal", accessibilityDescription: "Scrolling Capture")
            button.contentTintColor = limitReached ? .systemOrange : .systemPurple
        case .recording:
            button.title = " " + RecordingTimeline.formatDuration(elapsed)
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
            button.contentTintColor = .systemRed
        case .paused:
            button.title = " PAUSED"
            button.image = NSImage(systemSymbolName: "pause.circle.fill", accessibilityDescription: "Paused")
            button.contentTintColor = .systemOrange
        case .stopping:
            button.title = " …"
            button.image = NSImage(systemSymbolName: "stop.circle", accessibilityDescription: "Stopping")
            button.contentTintColor = .systemOrange
        case .quickExporting(let progress):
            button.title = " \(Int(progress * 100))%"
            button.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Exporting")
            button.contentTintColor = .systemBlue
        }
    }

    func closePopover() {
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    func openPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        coordinator?.permissions.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            coordinator?.permissions.refresh()
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

// MARK: - Redesigned Studio Menu Bar Popover

private struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: PermissionsManager

    @Environment(\.colorScheme) private var colorScheme
    @State private var didJustCopyLastExport = false

    private let captureBlue = Color(red: 0.28, green: 0.63, blue: 1.0)
    private let rekordCrimson = Color(red: 0.96, green: 0.29, blue: 0.27)
    private let surfaceFill = Color.primary.opacity(0.055)
    private let borderStroke = Color.primary.opacity(0.095)
    private let rowRule = Color.primary.opacity(0.075)

    private var recessedTrayFill: Color {
        colorScheme == .dark ? Color.black.opacity(0.22) : Color.black.opacity(0.035)
    }

    private var recessedTrayBorder: Color {
        Color.primary.opacity(colorScheme == .dark ? 0.07 : 0.08)
    }

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.settings = coordinator.settings
        self.permissions = coordinator.permissions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 1. Header — Rekord mark + quick output folder button
            HStack(spacing: 8) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(rekordCrimson)
                        .frame(width: 9, height: 9)
                        .overlay(
                            Circle()
                                .strokeBorder(rekordCrimson.opacity(0.35), lineWidth: 3)
                                .frame(width: 15, height: 15)
                        )
                        .frame(width: 16, height: 16)

                    Text("Rekord")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                }

                Spacer()

                PopoverFooterButton(
                    title: settings.outputDirectoryURL.lastPathComponent,
                    systemImage: "folder",
                    isMuted: true
                ) {
                    try? FileManager.default.createDirectory(at: settings.outputDirectoryURL, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(settings.outputDirectoryURL)
                }
                .help("Buka folder output (\(settings.outputDirectoryPath))")
            }

            // Permission Notice (only when Screen Recording is missing)
            if !permissions.hasScreenRecording {
                HStack(spacing: 9) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Izin Screen Recording dibutuhkan")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Aktifkan agar bisa menangkap layar.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Izinkan") {
                        Task { @MainActor in
                            let granted = await permissions.triggerScreenRecordingSystemPrompt()
                            if !granted {
                                permissions.openScreenRecordingSettings()
                            }
                        }
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.orange.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
                        )
                )
            }

            // 2. Primary Capture Deck (all 3 jobs 1 click away, closed grid)
            actionSection

            // 3. Quick Preferences (single grouped inset panel, flush right switches)
            VStack(spacing: 0) {
                PopoverSwitchRow(
                    title: "Quick Export Screenshot",
                    badge: settings.defaultScreenshotFormat.rawValue,
                    subtitle: "Langsung simpan tanpa Preview",
                    isOn: $settings.quickExportScreenshotEnabled
                )

                Rectangle()
                    .fill(rowRule)
                    .frame(height: 1)
                    .padding(.leading, 12)

                PopoverSwitchRow(
                    title: "Quick Export Video",
                    badge: settings.defaultFormat.rawValue,
                    subtitle: "Langsung simpan begitu Stop",
                    isOn: $settings.quickExportEnabled
                )

                Rectangle()
                    .fill(rowRule)
                    .frame(height: 1)
                    .padding(.leading, 12)

                PopoverSwitchRow(
                    title: "Auto-Copy ke Clipboard",
                    badge: nil,
                    subtitle: nil,
                    isOn: $settings.autoCopyToClipboard
                )
            }
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(recessedTrayFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(recessedTrayBorder, lineWidth: 1)
                    )
            )

            // 4. Unified Last Export Card
            if let last = coordinator.lastExport {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ekspor terakhir")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Group {
                            if let thumb = last.thumbnail {
                                Image(nsImage: thumb)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                ZStack {
                                    Color.primary.opacity(0.06)
                                    Image(systemName: "film")
                                        .font(.system(size: 15, weight: .regular))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(width: 38, height: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(borderStroke, lineWidth: 1)
                        )

                        VStack(alignment: .leading, spacing: 2) {
                            Text(last.url.lastPathComponent)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(last.format.displayLabel) · \(PreviewExportViewModel.formatBytes(last.fileSize))")
                                .font(.system(size: 11))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 5) {
                            PopoverIconButton(
                                systemImage: didJustCopyLastExport ? "checkmark" : "doc.on.doc",
                                tint: didJustCopyLastExport ? .green : .primary,
                                helpText: "Salin \(last.format.displayLabel) ke Clipboard"
                            ) {
                                coordinator.copyLastExportToClipboard(last)
                                didJustCopyLastExport = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                    didJustCopyLastExport = false
                                }
                            }

                            PopoverIconButton(
                                systemImage: "folder",
                                tint: .primary,
                                helpText: "Tampilkan di Finder"
                            ) {
                                NSWorkspace.shared.activateFileViewerSelecting([last.url])
                            }
                        }
                    }
                    .padding(9)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(surfaceFill)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(borderStroke, lineWidth: 1)
                            )
                    )
                }
            }

            if let errorMsg = coordinator.lastError {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(rekordCrimson)
                        .padding(.top, 1)
                    Text(errorMsg)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(3)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(rekordCrimson.opacity(0.11))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(rekordCrimson.opacity(0.25), lineWidth: 1)
                        )
                )
            }

            // 5. Quiet Footer Utility Bar
            Rectangle()
                .fill(rowRule)
                .frame(height: 1)

            HStack {
                PopoverFooterButton(title: "Settings…", systemImage: "gearshape", isMuted: false) {
                    coordinator.openSettings()
                }

                Spacer()

                PopoverFooterButton(title: "Quit", systemImage: nil, isMuted: true) {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(14)
        .frame(width: 336)
    }

    @ViewBuilder
    private var actionSection: some View {
        switch coordinator.sessionState {
        case .idle, .previewing:
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    CaptureTileButton(
                        title: "Screenshot",
                        subtitle: "\(settings.defaultScreenshotFormat.rawValue) · \(settings.defaultScreenshotScaleMode.rawValue)",
                        shortcut: GlobalHotkeyManager.screenshotShortcutLabel,
                        systemImage: "camera.viewfinder",
                        accentColor: captureBlue
                    ) {
                        coordinator.beginSelection(mode: .screenshot)
                    }

                    CaptureTileButton(
                        title: "Rekam",
                        subtitle: "\(settings.defaultFormat.rawValue) · \(settings.defaultFPS) fps",
                        shortcut: GlobalHotkeyManager.recordShortcutLabel,
                        systemImage: "record.circle.fill",
                        accentColor: rekordCrimson
                    ) {
                        coordinator.beginSelection(mode: .record)
                    }
                }

                CaptureWideRowButton(
                    title: "Scrolling Screenshot",
                    meta: "Manual live-stitch",
                    systemImage: "arrow.up.and.down.text.horizontal",
                    accentColor: captureBlue
                ) {
                    coordinator.beginSelection(mode: .scroll)
                }
            }

        case .selecting(let mode):
            HStack(spacing: 8) {
                Button {
                    switch mode {
                    case .screenshot:
                        coordinator.captureScreenshotFromSelection()
                    case .scroll:
                        coordinator.startScrollCaptureFromSelection()
                    case .record:
                        coordinator.startRecordingFromSelection()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: mode.systemImage)
                            .font(.system(size: 12, weight: .semibold))
                        Text(mode == .screenshot ? "Ambil Screenshot" : (mode == .scroll ? "Mulai Scroll" : "Mulai Rekam"))
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(mode == .record ? rekordCrimson : captureBlue)
                    )
                    .foregroundStyle(Color.white)
                }
                .buttonStyle(.plain)

                Button("Batal") {
                    coordinator.cancelSession()
                }
                .controlSize(.regular)
            }

        case .countdown(let sec, _):
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Memulai dalam \(sec)…")
                    .font(.system(size: 12.5, weight: .medium))
                    .monospacedDigit()
                Spacer()
                Button("Batal") { coordinator.cancelSession() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(surfaceFill)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderStroke, lineWidth: 1))
            )

        case .capturingScreenshot:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Memproses screenshot…")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(surfaceFill)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderStroke, lineWidth: 1))
            )

        case .scrollingCapture(let height, let frames, let limitReached):
            VStack(spacing: 9) {
                HStack {
                    Circle()
                        .fill(limitReached ? Color.orange : captureBlue)
                        .frame(width: 7, height: 7)
                    Text(limitReached ? "Batas 25.000 px tercapai" : "Scrolling Capture")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(height) px · \(frames)f")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: min(1.0, Double(height) / Double(ImageStitcher.maxStitchedHeight)))
                    .tint(limitReached ? .orange : captureBlue)
                HStack(spacing: 8) {
                    Button {
                        coordinator.finishScrollCapture()
                    } label: {
                        Label("Selesai & Jahit", systemImage: "checkmark")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(captureBlue))
                            .foregroundStyle(Color.white)
                    }
                    .buttonStyle(.plain)

                    Button("Batal") {
                        coordinator.cancelSession()
                    }
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(surfaceFill)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderStroke, lineWidth: 1))
            )

        case .recording, .paused:
            VStack(spacing: 9) {
                HStack {
                    Circle()
                        .fill(coordinator.sessionState == .paused ? Color.orange : rekordCrimson)
                        .frame(width: 8, height: 8)
                    Text(coordinator.sessionState == .paused ? "Rekaman dijeda" : "Sedang merekam")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(RecordingTimeline.formatDuration(coordinator.elapsedSeconds, includeTenths: true))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                }
                HStack(spacing: 8) {
                    Button {
                        coordinator.togglePauseResume()
                    } label: {
                        Label(
                            coordinator.sessionState == .paused ? "Resume" : "Pause",
                            systemImage: coordinator.sessionState == .paused ? "play.fill" : "pause.fill"
                        )
                        .font(.system(size: 12, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.08))
                                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(borderStroke, lineWidth: 1))
                        )
                    }
                    .buttonStyle(.plain)

                    Button {
                        coordinator.stopRecording()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(rekordCrimson))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(surfaceFill)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderStroke, lineWidth: 1))
            )

        case .stopping:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Menyelesaikan rekaman…")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(surfaceFill)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderStroke, lineWidth: 1))
            )

        case .quickExporting(let progress):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Quick Export sedang mengonversi…")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text("\(Int(progress * 100))%")
                        .font(.system(size: 11.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: progress)
            }
            .padding(10)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(surfaceFill)
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(borderStroke, lineWidth: 1))
            )
        }
    }
}

// MARK: - Studio Popover Subcomponents

private struct CaptureTileButton: View {
    let title: String
    let subtitle: String
    let shortcut: String
    let systemImage: String
    let accentColor: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(alignment: .top) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                            .fill(accentColor.opacity(isHovering ? 0.26 : 0.17))
                            .overlay(
                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                    .strokeBorder(accentColor.opacity(isHovering ? 0.38 : 0.24), lineWidth: 1)
                            )
                        Image(systemName: systemImage)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(accentColor)
                    }
                    .frame(width: 28, height: 28)

                    Spacer()

                    Text(shortcut)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.primary.opacity(0.055))
                        )
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(subtitle)
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? 0.055 : 0.035))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    accentColor.opacity(isHovering ? 0.15 : 0.085),
                                    accentColor.opacity(isHovering ? 0.065 : 0.03)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(accentColor.opacity(isHovering ? 0.40 : 0.20), lineWidth: 1)
                }
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

private struct CaptureWideRowButton: View {
    let title: String
    let meta: String
    let systemImage: String
    let accentColor: Color
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(accentColor.opacity(isHovering ? 1.0 : 0.82))
                    .frame(width: 20)

                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isHovering ? Color.primary : Color.primary.opacity(0.88))

                Spacer()

                Text(meta)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary.opacity(0.85))

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovering ? accentColor.opacity(0.90) : Color.secondary.opacity(0.55))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.primary.opacity(isHovering ? 0.075 : 0.038))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(
                                isHovering ? accentColor.opacity(0.24) : Color.primary.opacity(0.08),
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

private struct PopoverSwitchRow: View {
    let title: String
    let badge: String?
    let subtitle: String?
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let badge {
                        Text(badge)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.primary.opacity(0.08))
                            )
                    }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, subtitle == nil ? 9 : 8)
    }
}

private struct PopoverIconButton: View {
    let systemImage: String
    let tint: Color
    let helpText: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint.opacity(isHovering ? 1.0 : 0.82))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(isHovering ? 0.13 : 0.06))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(isHovering ? 0.18 : 0.09), lineWidth: 1)
                        )
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}

private struct PopoverFooterButton: View {
    let title: String
    let systemImage: String?
    let isMuted: Bool
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11.5, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isHovering ? Color.primary : (isMuted ? Color.secondary : Color.primary.opacity(0.88)))
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovering ? Color.primary.opacity(0.09) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
    }
}
