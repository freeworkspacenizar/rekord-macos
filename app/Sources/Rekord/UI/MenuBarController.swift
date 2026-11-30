import AppKit
import SwiftUI
import RekordCore

struct LastExportInfo: Equatable {
    let url: URL
    let fileSize: Int64
    let format: ExportFormat
    let date: Date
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
        case .countdown(let sec):
            button.title = " \(sec)"
            button.image = NSImage(systemSymbolName: "timer", accessibilityDescription: "Countdown")
            button.contentTintColor = .systemOrange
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
                Text(GlobalHotkeyManager.shortcutDisplayLabel)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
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
                        Text("Aktifkan agar bisa merekam layar.")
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

            // Primary Action
            actionSection

            Divider()

            // Quick Toggles
            VStack(spacing: 8) {
                Toggle(isOn: $settings.quickExportEnabled) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Quick Export (\(settings.defaultFormat.rawValue))")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Langsung simpan \(settings.defaultFormat.rawValue) begitu Stop")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.small)

                Toggle(isOn: $settings.autoCopyToClipboard) {
                    Text("Auto-Copy ke Clipboard")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            // Last Export Card
            if let last = coordinator.lastExport {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Ekspor Terakhir")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(last.url.lastPathComponent)
                                .font(.system(size: 11.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text("\(last.format.rawValue) • \(PreviewExportViewModel.formatBytes(last.fileSize))")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            coordinator.copyMediaToClipboard(url: last.url, format: last.format)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .controlSize(.small)
                        .help("Salin \(last.format.rawValue) ke Clipboard")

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
        .frame(width: 300)
    }

    @ViewBuilder
    private var actionSection: some View {
        switch coordinator.sessionState {
        case .idle, .previewing:
            Button {
                coordinator.beginSelection()
            } label: {
                HStack {
                    Image(systemName: "viewfinder")
                    Text("Pilih Area & Rekam")
                        .font(.system(size: 13, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.27, blue: 0.24)))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)

        case .selecting:
            HStack(spacing: 8) {
                Button {
                    coordinator.startRecordingFromSelection()
                } label: {
                    Text("Mulai Rekam")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(red: 0.96, green: 0.27, blue: 0.24)))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button("Batal") {
                    coordinator.cancelSession()
                }
            }

        case .countdown(let sec):
            HStack {
                ProgressView().controlSize(.small)
                Text("Memulai dalam \(sec)…")
                    .font(.system(size: 12.5, weight: .medium))
                Spacer()
                Button("Batal") { coordinator.cancelSession() }
                    .controlSize(.small)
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
                Text("Quick Export mengonversi \(settings.defaultFormat.rawValue) (\(Int(progress * 100))%)…")
                    .font(.system(size: 12, weight: .medium))
                ProgressView(value: progress)
            }
        }
    }
}
