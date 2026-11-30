import AppKit
import UniformTypeIdentifiers
import UserNotifications
import RekordCore

enum AppSessionState: Equatable {
    case idle
    case selecting
    case countdown(Int)
    case recording
    case paused
    case stopping
    case previewing
    case quickExporting(Double)
}

/// Central application coordinator managing the full lifecycle:
/// Menu Bar / Global Hotkey -> Dynamic Frame Selection -> Countdown -> ScreenCaptureKit (+Click Ripple) -> Preview/Quick Export -> Bundled FFmpeg WebP/GIF/MP4.
@MainActor
final class AppCoordinator: ObservableObject {
    @Published private(set) var sessionState: AppSessionState = .idle
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var lastExport: LastExportInfo?
    @Published var lastError: String?

    let settings = AppSettings()
    let permissions = PermissionsManager()
    let exportEngine = ExportEngine()

    private lazy var overlayController = SelectionOverlayController(settings: settings)
    private let countdownHUD = CountdownHUD()
    private let clickHighlightOverlay = ClickHighlightOverlay()
    private let captureEngine = ScreenCaptureEngine()
    private let previewController = PreviewExportWindowController()
    private let settingsController = SettingsWindowController()
    private var menuBarController: MenuBarController?
    private var hotkeyManager: GlobalHotkeyManager?

    func start() {
        setupCallbacks()
        menuBarController = MenuBarController(coordinator: self)

        hotkeyManager = GlobalHotkeyManager { [weak self] _ in
            self?.handleGlobalHotkey()
        }
        hotkeyManager?.register()

        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        // Automatically trigger macOS Screen Recording & Accessibility (Click Highlight) prompts sequentially on first launch
        // so opening /Applications/Rekord.app registers both permissions cleanly in System Settings.
        permissions.refresh()
        let needsScreen = !permissions.hasScreenRecording
        let needsAccessibility = !permissions.hasAccessibility && !settings.hasPromptedInitialAccessibility
        if needsScreen || needsAccessibility {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self else { return }

                if !self.permissions.hasScreenRecording {
                    _ = await self.permissions.triggerScreenRecordingSystemPrompt()
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }

                if !self.permissions.hasAccessibility && !self.settings.hasPromptedInitialAccessibility {
                    self.settings.hasPromptedInitialAccessibility = true
                    _ = self.permissions.requestAccessibility(prompt: true)
                }
            }
        }
    }

    func handleGlobalHotkey() {
        switch sessionState {
        case .idle, .previewing:
            beginSelection()
        case .selecting:
            startRecordingFromSelection()
        case .countdown:
            cancelSession()
        case .recording, .paused:
            stopRecording()
        case .stopping, .quickExporting:
            break
        }
    }

    func beginSelection() {
        lastError = nil
        menuBarController?.closePopover()
        permissions.refresh()

        if !permissions.hasScreenRecording {
            // Trigger macOS's native ScreenCaptureKit prompt BEFORE opening the full-screen overlay
            // so the system dialog appears unobstructed and automatically registers Rekord in System Settings.
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.permissions.triggerScreenRecordingSystemPrompt()
                if granted {
                    self.openSelectionOverlay()
                } else {
                    self.lastError = "Aktifkan izin Screen Recording untuk Rekord di System Settings, lalu buka ulang Rekord."
                }
            }
            return
        }

        openSelectionOverlay()
    }

    private func openSelectionOverlay() {
        guard overlayController.showForSelection() else {
            lastError = "Tidak ada layar aktif yang terdeteksi untuk perekaman."
            sessionState = .idle
            syncMenuBar()
            menuBarController?.openPopover()
            return
        }
        sessionState = .selecting
        elapsedSeconds = 0
        syncMenuBar()
    }

    func startRecordingFromSelection() {
        guard sessionState == .selecting else { return }
        lastError = nil
        menuBarController?.closePopover()

        let countdownSec = settings.countdownSeconds
        if countdownSec > 0 {
            sessionState = .countdown(countdownSec)
            overlayController.transition(to: .countdown)
            syncMenuBar()

            countdownHUD.run(seconds: countdownSec, centeredIn: overlayController.selectionGlobalRect) { [weak self] in
                self?.launchActualCapture()
            }
        } else {
            launchActualCapture()
        }
    }

    func togglePauseResume() {
        switch sessionState {
        case .recording:
            captureEngine.pause()
            sessionState = .paused
            overlayController.transition(to: .paused)
            syncMenuBar()
        case .paused:
            captureEngine.resume()
            sessionState = .recording
            overlayController.transition(to: .recording)
            syncMenuBar()
        default:
            break
        }
    }

    func stopRecording() {
        guard sessionState == .recording || sessionState == .paused else { return }
        sessionState = .stopping
        syncMenuBar()
        menuBarController?.closePopover()
        clickHighlightOverlay.stop()
        overlayController.close()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let result = try await captureEngine.stop()
                if settings.quickExportEnabled {
                    await performQuickExport(recording: result)
                } else {
                    sessionState = .previewing
                    syncMenuBar()
                    previewController.onCloseCleanup = { [weak self] rawURL in
                        try? FileManager.default.removeItem(at: rawURL)
                        if self?.sessionState == .previewing {
                            self?.sessionState = .idle
                            self?.syncMenuBar()
                        }
                    }
                    previewController.show(
                        recording: result,
                        settings: settings,
                        exportEngine: exportEngine,
                        onExportCompleted: { [weak self] url, size, format in
                            self?.recordExportSuccess(url: url, size: size, format: format)
                        },
                        onCopyMedia: { [weak self] url, format in
                            self?.copyMediaToClipboard(url: url, format: format)
                        }
                    )
                }
            } catch {
                lastError = error.localizedDescription
                sessionState = .idle
                syncMenuBar()
            }
        }
    }

    func cancelSession() {
        countdownHUD.cancel()
        captureEngine.abort()
        clickHighlightOverlay.stop()
        overlayController.close()
        sessionState = .idle
        elapsedSeconds = 0
        syncMenuBar()
    }

    func openSettings() {
        menuBarController?.closePopover()
        settingsController.show(settings: settings, permissions: permissions)
    }

    func copyMediaToClipboard(url: URL, format: ExportFormat) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        if let mediaData = try? Data(contentsOf: url) {
            let utType: UTType = (format == .webp) ? .webP : .gif
            item.setData(mediaData, forType: NSPasteboard.PasteboardType(utType.identifier))
        }
        item.setString(url.absoluteString, forType: .fileURL)
        pasteboard.writeObjects([item])
    }

    // MARK: - Private

    private func setupCallbacks() {
        overlayController.onStartRecording = { [weak self] in
            self?.startRecordingFromSelection()
        }
        overlayController.onStopRecording = { [weak self] in
            self?.stopRecording()
        }
        overlayController.onTogglePause = { [weak self] in
            self?.togglePauseResume()
        }
        overlayController.onCancel = { [weak self] in
            self?.cancelSession()
        }
        overlayController.onPanDuringRecording = { [weak self] newRect in
            self?.captureEngine.updateRegion(appKitLocalRect: newRect)
        }
        overlayController.onRequestAccessibility = { [weak self] in
            guard let self else { return }
            if !self.permissions.hasAccessibility {
                self.permissions.requestAccessibility(prompt: true)
            }
        }

        captureEngine.onDurationUpdate = { [weak self] secs in
            Task { @MainActor [weak self] in
                guard let self, self.sessionState == .recording else { return }
                self.elapsedSeconds = secs
                self.overlayController.updateElapsed(secs)
                self.syncMenuBar()
            }
        }

        captureEngine.onStreamError = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastError = error.localizedDescription
                self.cancelSession()
            }
        }
    }

    private func launchActualCapture() {
        guard let screen = overlayController.targetScreen else {
            lastError = "Display target tidak ditemukan untuk perekaman."
            cancelSession()
            menuBarController?.openPopover()
            return
        }
        let displayID = overlayController.targetDisplayID
        let rect = overlayController.selectionRect
        let excludedIDs = overlayController.excludedWindowIDs
        let scaleFactor = screen.backingScaleFactor
        let showCursor = settings.showCursor

        if settings.highlightClicks {
            permissions.refresh()
            clickHighlightOverlay.start(on: screen)
        }

        overlayController.transition(to: .recording)
        sessionState = .recording
        elapsedSeconds = 0
        syncMenuBar()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await captureEngine.start(
                    displayID: displayID,
                    appKitLocalRect: rect,
                    displaySizePoints: screen.frame.size,
                    scaleFactor: scaleFactor,
                    captureFPS: max(30, settings.defaultFPS),
                    showCursor: showCursor,
                    excludedWindowNumbers: excludedIDs
                )
            } catch {
                let detail = error.localizedDescription
                self.lastError = "Gagal memulai perekaman: \(detail)"
                self.cancelSession()
                self.permissions.refresh()

                if !self.permissions.hasScreenRecording || detail.localizedCaseInsensitiveContains("TCC") || detail.localizedCaseInsensitiveContains("declined") {
                    self.presentScreenRecordingPermissionAlert()
                } else {
                    self.menuBarController?.openPopover()
                }
            }
        }
    }

    private func performQuickExport(recording: RecordingResult) async {
        defer { try? FileManager.default.removeItem(at: recording.videoURL) }

        sessionState = .quickExporting(0.05)
        syncMenuBar()

        let format = settings.defaultFormat
        let options = ExportOptions(
            format: format,
            fps: settings.defaultFPS,
            scaleMode: settings.defaultScaleMode,
            customWidth: settings.defaultCustomWidth,
            logicalWidth: Int(round(recording.logicalSize.width)),
            nativePixelWidth: Int(round(recording.pixelSize.width)),
            quality: settings.defaultQuality,
            loopForever: settings.defaultLoopForever,
            trimRange: nil,
            totalDuration: recording.duration
        )

        do {
            let outputURL = try settings.makeOutputFileURL(fileExtension: format.fileExtension)
            let exportedURL = try await exportEngine.exportAnimation(
                inputURL: recording.videoURL,
                outputURL: outputURL,
                options: options
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.sessionState = .quickExporting(progress)
                    self?.syncMenuBar()
                }
            }

            let fileSize = (try? FileManager.default.attributesOfItem(atPath: exportedURL.path)[.size] as? Int64) ?? 0
            if settings.autoCopyToClipboard {
                copyMediaToClipboard(url: exportedURL, format: format)
            }
            recordExportSuccess(url: exportedURL, size: fileSize, format: format)
            sendExportNotification(url: exportedURL, size: fileSize, format: format, copied: settings.autoCopyToClipboard)
            sessionState = .idle
            syncMenuBar()
        } catch {
            lastError = "Quick Export gagal: \(error.localizedDescription)"
            sessionState = .idle
            syncMenuBar()
        }
    }

    private func recordExportSuccess(url: URL, size: Int64, format: ExportFormat) {
        lastExport = LastExportInfo(url: url, fileSize: size, format: format, date: Date())
    }

    private func sendExportNotification(url: URL, size: Int64, format: ExportFormat, copied: Bool) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Rekord — \(format.rawValue) Siap (\(PreviewExportViewModel.formatBytes(size)))"
        content.body = copied
            ? "\(url.lastPathComponent) tersimpan & disalin ke clipboard."
            : "\(url.lastPathComponent) tersimpan di \(url.deletingLastPathComponent().lastPathComponent)."
        content.sound = .default
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    private func syncMenuBar() {
        menuBarController?.updateStatusButton(state: sessionState, elapsed: elapsedSeconds)
    }

    private func presentScreenRecordingPermissionAlert() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Izin Screen Recording Diperlukan"
        alert.informativeText = "Aktifkan \"Rekord\" di System Settings → Privacy & Security → Screen Recording, lalu coba rekam kembali."
        alert.addButton(withTitle: "Buka System Settings")
        alert.addButton(withTitle: "Nanti")
        if alert.runModal() == .alertFirstButtonReturn {
            permissions.requestScreenRecording()
            permissions.openScreenRecordingSettings()
        }
    }
}
