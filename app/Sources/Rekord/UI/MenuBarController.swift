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

private struct MenuBarPopoverView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: PermissionsManager

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.settings = coordinator.settings
        self.permissions = coordinator.permissions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                Image(systemName: "record.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(Color(red: 0.96, green: 0.27, blue: 0.24))
                Text("Rekord")
                    .font(.system(size: 14, weight: .bold))
                Spacer()
                HStack(spacing: 4) {
                    Text(GlobalHotkeyManager.screenshotShortcutLabel)
                    Text("•").foregroundStyle(.tertiary)
                    Text(GlobalHotkeyManager.recordShortcutLabel)
                }
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.15)))
            }

            if !permissions.hasScreenRecording {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Izin Screen Recording Diperlukan")
                            .font(.system(size: 11.5, weight: .semibold))
                        Text("Aktifkan agar bisa screenshot & merekam layar.")
                            .font(.system(size: 10.5))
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
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.orange.opacity(0.14)))
            }

            // Primary Actions
            actionSection

            Divider()

            // Quick Toggles (separate Quick Export for Screenshot & Video, shared Auto-Copy)
            VStack(spacing: 8) {
                Toggle(isOn: $settings.quickExportScreenshotEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Quick Export Screenshot (\(settings.defaultScreenshotFormat.rawValue))")
                            .font(.system(size: 12, weight: .medium))
                        Text("Langsung simpan tanpa buka Preview")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: $settings.quickExportEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Quick Export Video (\(settings.defaultFormat.rawValue))")
                            .font(.system(size: 12, weight: .medium))
                        Text("Langsung simpan \(settings.defaultFormat.rawValue) begitu Stop")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: $settings.autoCopyToClipboard) {
                    Text("Auto-Copy ke Clipboard")
                        .font(.system(size: 12, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            // Unified Last Export Card (Video & Screenshot)
            if let last = coordinator.lastExport {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ekspor Terakhir")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        if let thumb = last.thumbnail {
                            Image(nsImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 34, height: 34)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(Color.secondary.opacity(0.25), lineWidth: 1)
                                )
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(last.url.lastPathComponent)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(last.format.displayLabel) • \(PreviewExportViewModel.formatBytes(last.fileSize))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            coordinator.copyLastExportToClipboard(last)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .controlSize(.small)
                        .help("Salin \(last.format.displayLabel) ke Clipboard")

                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([last.url])
                        } label: {
                            Image(systemName: "folder")
                        }
                        .controlSize(.small)
                        .help("Tampilkan di Finder")
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.10)))
            }

            if let errorMsg = coordinator.lastError {
                Text(errorMsg)
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .lineLimit(3)
            }

            Divider()

            // Footer
            HStack {
                Button {
                    coordinator.openSettings()
                } label: {
                    Label("Settings…", systemImage: "gearshape")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    NSApp.terminate(nil)
                } label: {
                    Text("Quit")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 316)
    }

    @ViewBuilder
    private var actionSection: some View {
        switch coordinator.sessionState {
        case .idle, .previewing:
            HStack(spacing: 8) {
                Button {
                    coordinator.beginSelection(mode: .screenshot)
                } label: {
                    VStack(spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: "camera.viewfinder")
                            Text("Screenshot")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        Text(GlobalHotkeyManager.screenshotShortcutLabel)
                            .font(.system(size: 10, design: .monospaced))
                            .opacity(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.16, green: 0.52, blue: 0.98)))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    coordinator.beginSelection(mode: .record)
                } label: {
                    VStack(spacing: 3) {
                        HStack(spacing: 5) {
                            Image(systemName: "record.circle")
                            Text("Rekam")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        Text(GlobalHotkeyManager.recordShortcutLabel)
                            .font(.system(size: 10, design: .monospaced))
                            .opacity(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.27, blue: 0.24)))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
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
                    Text(mode == .screenshot ? "Ambil Screenshot" : (mode == .scroll ? "Mulai Scroll" : "Mulai Rekam"))
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(
                                    mode == .screenshot
                                        ? Color(red: 0.16, green: 0.52, blue: 0.98)
                                        : (mode == .scroll ? Color(red: 0.56, green: 0.36, blue: 0.96) : Color(red: 0.96, green: 0.27, blue: 0.24))
                                )
                        )
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button("Batal") {
                    coordinator.cancelSession()
                }
            }

        case .countdown(let sec, _):
            HStack {
                ProgressView().controlSize(.small)
                Text("Memulai dalam \(sec)…")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                Button("Batal") { coordinator.cancelSession() }
                    .controlSize(.small)
            }

        case .capturingScreenshot:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Mengambil screenshot…")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }

        case .scrollingCapture(let height, let frames, let limitReached):
            VStack(spacing: 8) {
                HStack {
                    Circle()
                        .fill(limitReached ? Color.orange : Color.purple)
                        .frame(width: 8, height: 8)
                    Text(limitReached ? "Batas 25.000 px tercapai" : "Scrolling Capture…")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(height) px • \(frames)f")
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                }
                HStack(spacing: 8) {
                    Button {
                        coordinator.finishScrollCapture()
                    } label: {
                        Label("Done", systemImage: "checkmark")
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(red: 0.56, green: 0.36, blue: 0.96)))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Button("Batal") {
                        coordinator.cancelSession()
                    }
                }
            }

        case .recording, .paused:
            VStack(spacing: 8) {
                HStack {
                    Circle()
                        .fill(coordinator.sessionState == .paused ? Color.orange : Color.red)
                        .frame(width: 8, height: 8)
                    Text(coordinator.sessionState == .paused ? "Rekaman Dijeda" : "Sedang Merekam…")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text(RecordingTimeline.formatDuration(coordinator.elapsedSeconds, includeTenths: true))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                }
                HStack(spacing: 8) {
                    Button {
                        coordinator.togglePauseResume()
                    } label: {
                        Label(coordinator.sessionState == .paused ? "Resume" : "Pause",
                              systemImage: coordinator.sessionState == .paused ? "play.fill" : "pause.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.2)))
                    }
                    .buttonStyle(.plain)

                    Button {
                        coordinator.stopRecording()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 7).fill(Color(red: 0.96, green: 0.27, blue: 0.24)))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }

        case .stopping:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Menyelesaikan rekaman…")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
            }

        case .quickExporting(let progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("Quick Export mengonversi (\(Int(progress * 100))%)…")
                    .font(.system(size: 12, weight: .medium))
                ProgressView(value: progress)
            }
        }
    }
}
