import AppKit
import SwiftUI
import RekordCore

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?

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

    func show(settings: AppSettings, permissions: PermissionsManager) {
        permissions.refresh()

        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsView(settings: settings, permissions: permissions)
        let hosting = NSHostingController(rootView: view)

        let win = NSWindow(contentViewController: hosting)
        win.title = "Rekord Settings"
        win.styleMask = [.titled, .closable, .resizable]
        win.setContentSize(NSSize(width: 540, height: 680))
        win.minSize = NSSize(width: 500, height: 560)
        win.center()
        win.delegate = self
        win.isReleasedWhenClosed = false
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = win
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
    }
}

private struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var permissions: PermissionsManager

    var body: some View {
        Form {
            Section("Alur Export & Penyimpanan") {
                Toggle("Quick Export Screenshot (langsung simpan tanpa Preview)", isOn: $settings.quickExportScreenshotEnabled)
                Toggle("Quick Export Video (otomatis simpan begitu Stop tanpa Preview)", isOn: $settings.quickExportEnabled)
                Toggle("Auto-Copy hasil ke Clipboard setelah selesai", isOn: $settings.autoCopyToClipboard)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Folder Penyimpanan Bersama")
                        Text(settings.outputDirectoryPath)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer()
                    Button("Pilih…") {
                        pickOutputFolder()
                    }
                    Button {
                        try? FileManager.default.createDirectory(at: settings.outputDirectoryURL, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(settings.outputDirectoryURL)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .accessibilityLabel("Buka folder di Finder")
                    .help("Buka folder di Finder")
                }
            }

            Section("Pengaturan Default Screenshot") {
                Picker("Default Format Screenshot", selection: $settings.defaultScreenshotFormat) {
                    Text("PNG (Lossless & Transparan)").tag(ScreenshotFormat.png)
                    Text("JPG (Ringan, Tanpa Transparansi)").tag(ScreenshotFormat.jpg)
                    Text("WebP (Modern & Ringan)").tag(ScreenshotFormat.webp)
                    Text("AVIF (Kompresi Maksimal)").tag(ScreenshotFormat.avif)
                    Text("PDF (Dokumen Siap Bagi)").tag(ScreenshotFormat.pdf)
                }

                Picker("Skala Resolusi Screenshot", selection: $settings.defaultScreenshotScaleMode) {
                    ForEach(ExportScaleMode.allCases) { mode in
                        Text(mode.displayLabel).tag(mode)
                    }
                }

                if settings.defaultScreenshotScaleMode == .custom {
                    Stepper("Lebar Custom: \(settings.defaultScreenshotCustomWidth) px", value: $settings.defaultScreenshotCustomWidth, in: 240...3840, step: 80)
                }

                if settings.defaultScreenshotFormat.supportsLosslessToggle {
                    Toggle("Lossless WebP", isOn: $settings.defaultScreenshotLosslessWebP)
                }

                if settings.defaultScreenshotFormat.supportsQualitySlider {
                    let maxQ = settings.defaultScreenshotFormat.maxQuality
                    let disabled = settings.defaultScreenshotFormat == .webp && settings.defaultScreenshotLosslessWebP
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Kualitas \(settings.defaultScreenshotFormat.rawValue)")
                            Spacer()
                            Text(disabled ? "Lossless" : "\(min(maxQ, settings.defaultScreenshotQuality))%")
                                .font(.system(.body, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        Slider(
                            value: Binding(
                                get: { Double(min(maxQ, settings.defaultScreenshotQuality)) },
                                set: { settings.defaultScreenshotQuality = Int(round($0)) }
                            ),
                            in: 1...Double(maxQ),
                            step: 1
                        )
                        .disabled(disabled)
                    }
                }

                if settings.defaultScreenshotFormat == .pdf {
                    Picker("Ukuran Halaman PDF", selection: $settings.defaultPDFPageSize) {
                        ForEach(PDFPageSizePreset.allCases) { preset in
                            Text(preset.displayLabel).tag(preset)
                        }
                    }
                }

                Toggle("Sertakan Drop-Shadow pada Window Capture", isOn: $settings.windowCaptureIncludeShadow)
                Toggle("Putar Suara Shutter Saat Screenshot", isOn: $settings.playScreenshotSound)
            }

            Section("Pengaturan Default Video") {
                Picker("Default Format Video", selection: $settings.defaultFormat) {
                    Text("WebP (5–10× smaller size)").tag(ExportFormat.webp)
                    Text("GIF (Universal)").tag(ExportFormat.gif)
                }

                Picker("Default FPS", selection: $settings.defaultFPS) {
                    Text("10 FPS").tag(10)
                    Text("15 FPS (Recommended)").tag(15)
                    Text("24 FPS").tag(24)
                    Text("30 FPS").tag(30)
                }

                Picker("Skala Resolusi Video", selection: $settings.defaultScaleMode) {
                    ForEach(ExportScaleMode.allCases) { mode in
                        Text(mode.displayLabel).tag(mode)
                    }
                }

                if settings.defaultScaleMode == .custom {
                    Stepper("Lebar Custom: \(settings.defaultCustomWidth) px", value: $settings.defaultCustomWidth, in: 240...2560, step: 40)
                }

                Picker("Kualitas Video", selection: $settings.defaultQuality) {
                    ForEach(ExportQualityPreset.allCases) { preset in
                        Text("\(preset.rawValue) — \(preset.subtitle(for: settings.defaultFormat))").tag(preset)
                    }
                }

                Toggle("Loop terus menerus (Infinite)", isOn: $settings.defaultLoopForever)
            }

            Section("Perekaman & Kontrol") {
                Picker("Countdown Sebelum Tangkap / Rekam", selection: $settings.countdownSeconds) {
                    Text("Off").tag(0)
                    Text("3 detik").tag(3)
                }
                Toggle("Tampilkan Kursor Mouse", isOn: $settings.showCursor)
                Toggle("Highlight Efek Klik Mouse (Mode Rekam)", isOn: $settings.highlightClicks)
                Toggle("Izinkan Geser Posisi Frame Saat Merekam", isOn: $settings.allowPanDuringRecording)

                HStack {
                    Text("Global Hotkey Screenshot")
                    Spacer()
                    Text(GlobalHotkeyManager.screenshotShortcutLabel)
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.18)))
                }

                HStack {
                    Text("Global Hotkey Rekam Layar")
                    Spacer()
                    Text(GlobalHotkeyManager.recordShortcutLabel)
                        .font(.system(.body, design: .monospaced))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.18)))
                }
            }

            Section("Izin Sistem macOS") {
                HStack {
                    Image(systemName: permissions.hasScreenRecording ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(permissions.hasScreenRecording ? .green : .orange)
                    VStack(alignment: .leading) {
                        Text("Screen Recording")
                        Text("Wajib untuk screenshot, merekam layar, & Snap ke Jendela")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !permissions.hasScreenRecording {
                        Button("Buka Pengaturan") {
                            Task { @MainActor in
                                let granted = await permissions.triggerScreenRecordingSystemPrompt()
                                if !granted {
                                    permissions.openScreenRecordingSettings()
                                }
                            }
                        }
                    }
                }

                HStack {
                    Image(systemName: permissions.hasAccessibility ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(permissions.hasAccessibility ? .green : .secondary)
                    VStack(alignment: .leading) {
                        Text("Accessibility (Opsional)")
                        Text("Diperlukan untuk fitur Highlight Efek Klik Mouse")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !permissions.hasAccessibility {
                        Button("Izinkan") {
                            permissions.requestAccessibility(prompt: true)
                            permissions.openAccessibilitySettings()
                        }
                    }
                }

                HStack {
                    Spacer()
                    Button("Refresh Status Izin") {
                        permissions.refresh()
                    }
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .frame(minWidth: 500, minHeight: 560)
    }

    private func pickOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = settings.outputDirectoryURL
        if panel.runModal() == .OK, let url = panel.url {
            settings.outputDirectoryPath = url.path
        }
    }
}
