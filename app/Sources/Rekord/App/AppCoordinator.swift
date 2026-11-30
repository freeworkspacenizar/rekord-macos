import AppKit
import AudioToolbox
import UniformTypeIdentifiers
import UserNotifications
import RekordCore

enum AppSessionState: Equatable {
    case idle
    case selecting(OverlayCaptureMode)
    case countdown(Int, target: OverlayCaptureMode)
    case capturingScreenshot
    case scrollingCapture(pixelHeight: Int, frameCount: Int, limitReached: Bool)
    case recording
    case paused
    case stopping
    case previewing
    case quickExporting(Double)
}

/// Central application coordinator managing the full lifecycle:
/// Menu Bar / Global Hotkeys (⌘⇧6 Record, ⌘⇧7 Screenshot) -> Unified Selection Overlay -> Countdown ->
/// ScreenCaptureKit (Video + Click Ripple / Area / Full Screen / Window+Shadow) ->
/// Multi-Window Studio Screenshot Preview or Video Preview / Quick Export -> 5-Format Screenshot & WebP/GIF/MP4 Video.
@MainActor
final class AppCoordinator: ObservableObject {
    @Published private(set) var sessionState: AppSessionState = .idle
    @Published private(set) var elapsedSeconds: TimeInterval = 0
    @Published private(set) var lastExport: LastExportInfo?
    @Published var lastError: String?

    let settings = AppSettings()
    let permissions = PermissionsManager()
    let exportEngine = ExportEngine()
    let screenshotExportEngine = ScreenshotExportEngine()

    private lazy var overlayController = SelectionOverlayController(settings: settings)
    private let countdownHUD = CountdownHUD()
    private let clickHighlightOverlay = ClickHighlightOverlay()
    private let captureEngine = ScreenCaptureEngine()
    private let screenshotCaptureEngine = ScreenshotCaptureEngine()
    private let scrollCaptureEngine = ScrollCaptureEngine()
    private let previewController = PreviewExportWindowController()
    private var screenshotPreviewControllers: [UUID: ScreenshotPreviewWindowController] = [:]
    private var lastScreenshotCascadePoint: NSPoint?
    private var hiddenScreenshotWindowIDs: Set<UUID> = []
    private var hidSettingsDuringCapture: Bool = false
    private var hidVideoPreviewDuringCapture: Bool = false
    private var screenshotCaptureTask: Task<Void, Never>?
    private let settingsController = SettingsWindowController()
    private var menuBarController: MenuBarController?
    private var hotkeyManager: GlobalHotkeyManager?

    func start() {
        setupCallbacks()
        menuBarController = MenuBarController(coordinator: self)

        hotkeyManager = GlobalHotkeyManager { [weak self] action in
            self?.handleGlobalHotkey(action)
        }
        hotkeyManager?.register()

        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }

        // Automatically trigger macOS Screen Recording & Accessibility prompts sequentially on first launch.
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

    func handleGlobalHotkey(_ action: GlobalHotkeyAction) {
        switch action {
        case .record:
            switch sessionState {
            case .idle, .previewing:
                beginSelection(mode: .record)
            case .selecting:
                startRecordingFromSelection()
            case .countdown:
                cancelSession()
            case .recording, .paused:
                stopRecording()
            case .capturingScreenshot, .scrollingCapture, .stopping, .quickExporting:
                break
            }

        case .screenshot:
            switch sessionState {
            case .idle, .previewing:
                beginSelection(mode: .screenshot)
            case .selecting(let mode):
                if mode == .scroll {
                    startScrollCaptureFromSelection()
                } else {
                    captureScreenshotFromSelection()
                }
            case .countdown:
                cancelSession()
            case .scrollingCapture:
                finishScrollCapture()
            case .capturingScreenshot, .recording, .paused, .stopping, .quickExporting:
                break
            }

        case .cancelEscape:
            switch sessionState {
            case .scrollingCapture, .countdown:
                cancelSession()
            default:
                hotkeyManager?.unregisterTemporaryEscapeCancel()
            }
        }
    }

    func beginSelection(mode: OverlayCaptureMode = .record) {
        lastError = nil
        menuBarController?.closePopover()
        permissions.refresh()

        if !permissions.hasScreenRecording {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let granted = await self.permissions.triggerScreenRecordingSystemPrompt()
                if granted {
                    self.openSelectionOverlay(initialMode: mode)
                } else {
                    self.lastError = "Aktifkan izin Screen Recording untuk Rekord di System Settings, lalu buka ulang Rekord."
                }
            }
            return
        }

        openSelectionOverlay(initialMode: mode)
    }

    private func openSelectionOverlay(initialMode: OverlayCaptureMode) {
        hideOpenAuxiliaryWindowsForCapture()
        guard overlayController.showForSelection(initialMode: initialMode) else {
            restoreHiddenAuxiliaryWindows()
            lastError = "Tidak ada layar aktif yang terdeteksi."
            sessionState = .idle
            syncMenuBar()
            menuBarController?.openPopover()
            return
        }
        sessionState = .selecting(initialMode)
        elapsedSeconds = 0
        syncMenuBar()
    }

    private func hideOpenAuxiliaryWindowsForCapture() {
        hiddenScreenshotWindowIDs.removeAll()
        for (id, controller) in screenshotPreviewControllers where controller.isVisible {
            controller.hideTemporarily()
            hiddenScreenshotWindowIDs.insert(id)
        }
        if settingsController.isVisible {
            settingsController.hideTemporarily()
            hidSettingsDuringCapture = true
        }
        if previewController.isVisible {
            previewController.hideTemporarily()
            hidVideoPreviewDuringCapture = true
        }
    }

    private func restoreHiddenAuxiliaryWindows() {
        for id in hiddenScreenshotWindowIDs {
            screenshotPreviewControllers[id]?.restoreAfterCapture(bringToFront: false)
        }
        hiddenScreenshotWindowIDs.removeAll()
        if hidSettingsDuringCapture {
            settingsController.restoreAfterCapture()
            hidSettingsDuringCapture = false
        }
        if hidVideoPreviewDuringCapture {
            previewController.restoreAfterCapture()
            hidVideoPreviewDuringCapture = false
        }
    }

    private var allExcludedRekordWindowIDs: Set<CGWindowID> {
        var ids = overlayController.excludedWindowIDs
        for controller in screenshotPreviewControllers.values {
            if let num = controller.windowNumber {
                ids.insert(CGWindowID(num))
            }
        }
        if let num = settingsController.windowNumber {
            ids.insert(CGWindowID(num))
        }
        if let num = previewController.windowNumber {
            ids.insert(CGWindowID(num))
        }
        return ids
    }

    // MARK: - Screenshot Capture Lifecycle

    func captureScreenshotFromSelection() {
        guard case .selecting = sessionState else { return }
        lastError = nil
        menuBarController?.closePopover()

        let countdownSec = settings.countdownSeconds
        if countdownSec > 0 {
            sessionState = .countdown(countdownSec, target: .screenshot)
            overlayController.transition(to: .countdown)
            syncMenuBar()

            countdownHUD.run(seconds: countdownSec, centeredIn: overlayController.selectionGlobalRect) { [weak self] in
                self?.launchActualScreenshotCapture()
            }
        } else {
            launchActualScreenshotCapture()
        }
    }

    private func launchActualScreenshotCapture() {
        guard let screen = overlayController.targetScreen else {
            lastError = "Display target tidak ditemukan untuk mengambil screenshot."
            cancelSession()
            menuBarController?.openPopover()
            return
        }

        let displayID = overlayController.targetDisplayID
        let rect = overlayController.selectionRect
        let selectedWindowID = overlayController.selectedWindowID
        let isFullScreen = overlayController.isFullScreenSelection
        let excludedIDs = allExcludedRekordWindowIDs
        let scaleFactor = screen.backingScaleFactor
        let showCursor = settings.showCursor
        let includeShadow = settings.windowCaptureIncludeShadow

        // Transition immediately to `.capturingScreenshot` to block duplicate hotkey triggers.
        sessionState = .capturingScreenshot
        syncMenuBar()
        overlayController.close()

        screenshotCaptureTask?.cancel()
        screenshotCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.screenshotCaptureTask = nil }

            // Tiny flush so WindowServer clears the overlay panels cleanly.
            try? await Task.sleep(nanoseconds: 50_000_000)
            guard !Task.isCancelled else { return }

            do {
                let capture: ScreenshotCaptureResult
                if let windowID = selectedWindowID {
                    capture = try await self.screenshotCaptureEngine.captureWindow(
                        windowID: windowID,
                        includeShadow: includeShadow,
                        showCursor: showCursor,
                        fallbackDisplayID: displayID,
                        fallbackAppKitLocalRect: rect,
                        displaySizePoints: screen.frame.size,
                        scaleFactor: scaleFactor,
                        excludedWindowNumbers: excludedIDs
                    )
                } else {
                    capture = try await self.screenshotCaptureEngine.captureDisplayRegion(
                        displayID: displayID,
                        appKitLocalRect: rect,
                        displaySizePoints: screen.frame.size,
                        scaleFactor: scaleFactor,
                        showCursor: showCursor,
                        isFullScreen: isFullScreen,
                        excludedWindowNumbers: excludedIDs
                    )
                }

                guard !Task.isCancelled else { return }

                if self.settings.playScreenshotSound {
                    self.playShutterSound()
                }

                self.restoreHiddenAuxiliaryWindows()

                if self.settings.quickExportScreenshotEnabled {
                    await self.performQuickScreenshotExport(capture: capture)
                } else {
                    self.openScreenshotPreviewWindow(capture: capture)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.restoreHiddenAuxiliaryWindows()
                let detail = error.localizedDescription
                self.lastError = detail.hasPrefix("Gagal mengambil screenshot:")
                    ? detail
                    : "Gagal mengambil screenshot: \(detail)"
                self.sessionState = .idle
                self.syncMenuBar()
                self.permissions.refresh()

                if !self.permissions.hasScreenRecording || detail.localizedCaseInsensitiveContains("TCC") || detail.localizedCaseInsensitiveContains("declined") {
                    self.presentScreenRecordingPermissionAlert()
                } else {
                    self.menuBarController?.openPopover()
                }
            }
        }
    }

    private func openScreenshotPreviewWindow(capture: ScreenshotCaptureResult) {
        let controller = ScreenshotPreviewWindowController()
        let controllerID = controller.id
        screenshotPreviewControllers[controllerID] = controller

        // Multi-window screenshot previews are independent and do not lock AppSessionState.
        sessionState = .idle
        syncMenuBar()

        let nextCascade = controller.show(
            capture: capture,
            settings: settings,
            exportEngine: screenshotExportEngine,
            cascadeFrom: lastScreenshotCascadePoint,
            onExportCompleted: { [weak self] url, size, format, cgImage in
                self?.recordExportSuccess(
                    url: url,
                    size: size,
                    format: .screenshot(format),
                    thumbnail: self?.makeThumbnail(from: cgImage)
                )
            },
            onCopyToClipboard: { [weak self] cgImage, url, format in
                self?.copyScreenshotToClipboard(image: cgImage, url: url, format: format)
            },
            onWindowClosed: { [weak self] closedID in
                self?.screenshotPreviewControllers.removeValue(forKey: closedID)
                if self?.screenshotPreviewControllers.isEmpty == true {
                    self?.lastScreenshotCascadePoint = nil
                }
            }
        )
        lastScreenshotCascadePoint = nextCascade
    }

    private func performQuickScreenshotExport(capture: ScreenshotCaptureResult) async {
        sessionState = .quickExporting(0.25)
        syncMenuBar()

        let format = settings.defaultScreenshotFormat
        let quality = min(format.maxQuality, max(1, settings.defaultScreenshotQuality))
        let options = ScreenshotExportOptions(
            format: format,
            scaleMode: settings.defaultScreenshotScaleMode,
            customWidth: settings.defaultScreenshotCustomWidth,
            logicalWidth: max(1, Int(round(capture.logicalSize.width))),
            nativePixelWidth: max(1, Int(round(capture.pixelSize.width))),
            quality: quality,
            losslessWebP: settings.defaultScreenshotLosslessWebP,
            pdfPageSize: settings.defaultPDFPageSize,
            jpegBackgroundColor: .white
        )

        do {
            let outputURL = try settings.makeOutputFileURL(
                kind: .screenshot,
                fileExtension: format.fileExtension
            )
            let result = try await screenshotExportEngine.export(
                image: capture.cgImage,
                logicalSize: capture.logicalSize,
                displayScaleFactor: capture.displayScaleFactor,
                outputURL: outputURL,
                options: options
            )

            let clipboardImage = ScreenshotExportEngine.scaleImage(
                capture.cgImage,
                targetWidth: Int(result.outputPixelSize.width),
                targetHeight: Int(result.outputPixelSize.height),
                opaqueBackground: nil
            ) ?? capture.cgImage

            if settings.autoCopyToClipboard {
                copyScreenshotToClipboard(image: clipboardImage, url: result.url, format: format)
            }

            let mediaFmt = ExportMediaFormat.screenshot(format)
            recordExportSuccess(
                url: result.url,
                size: result.fileSize,
                format: mediaFmt,
                thumbnail: makeThumbnail(from: capture.cgImage)
            )
            sendExportNotification(
                url: result.url,
                size: result.fileSize,
                formatLabel: mediaFmt.displayLabel,
                copied: settings.autoCopyToClipboard,
                warningMessage: result.warningMessage,
                playSound: !settings.playScreenshotSound
            )
            sessionState = .idle
            syncMenuBar()
        } catch {
            lastError = "Quick Export Screenshot gagal: \(error.localizedDescription)"
            sessionState = .idle
            syncMenuBar()
        }
    }

    // MARK: - Scrolling Screenshot Lifecycle

    func startScrollCaptureFromSelection() {
        guard case .selecting = sessionState else { return }
        lastError = nil
        menuBarController?.closePopover()

        let countdownSec = settings.countdownSeconds
        if countdownSec > 0 {
            sessionState = .countdown(countdownSec, target: .scroll)
            overlayController.transition(to: .countdown)
            syncMenuBar()

            countdownHUD.run(seconds: countdownSec, centeredIn: overlayController.selectionGlobalRect) { [weak self] in
                self?.launchActualScrollCapture()
            }
        } else {
            launchActualScrollCapture()
        }
    }

    private func launchActualScrollCapture() {
        guard let screen = overlayController.targetScreen else {
            lastError = "Display target tidak ditemukan untuk Scrolling Screenshot."
            cancelSession()
            menuBarController?.openPopover()
            return
        }

        let displayID = overlayController.targetDisplayID
        let rect = overlayController.selectionRect
        let excludedIDs = allExcludedRekordWindowIDs
        let scaleFactor = screen.backingScaleFactor
        let showCursor = settings.showCursor

        overlayController.transition(to: .scrollingCapture)
        sessionState = .scrollingCapture(pixelHeight: 0, frameCount: 0, limitReached: false)
        hotkeyManager?.registerTemporaryEscapeCancel()
        syncMenuBar()

        screenshotCaptureTask?.cancel()
        screenshotCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.screenshotCaptureTask = nil }
            do {
                try await self.scrollCaptureEngine.start(
                    displayID: displayID,
                    appKitLocalRect: rect,
                    displaySizePoints: screen.frame.size,
                    scaleFactor: scaleFactor,
                    showCursor: showCursor,
                    excludedWindowNumbers: excludedIDs
                )
            } catch {
                guard !Task.isCancelled else { return }
                let detail = error.localizedDescription
                self.lastError = "Gagal memulai Scrolling Screenshot: \(detail)"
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

    func finishScrollCapture() {
        guard case .scrollingCapture = sessionState else { return }
        hotkeyManager?.unregisterTemporaryEscapeCancel()
        sessionState = .capturingScreenshot
        syncMenuBar()
        menuBarController?.closePopover()
        overlayController.close()

        screenshotCaptureTask?.cancel()
        screenshotCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.screenshotCaptureTask = nil }
            do {
                let capture = try await self.scrollCaptureEngine.stopAndFinalize()
                guard !Task.isCancelled else { return }

                if self.settings.playScreenshotSound {
                    self.playShutterSound()
                }

                self.restoreHiddenAuxiliaryWindows()

                if self.settings.quickExportScreenshotEnabled {
                    await self.performQuickScreenshotExport(capture: capture)
                } else {
                    self.openScreenshotPreviewWindow(capture: capture)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.restoreHiddenAuxiliaryWindows()
                self.lastError = error.localizedDescription
                self.sessionState = .idle
                self.syncMenuBar()
                self.menuBarController?.openPopover()
            }
        }
    }

    // MARK: - Video Recording Lifecycle

    func startRecordingFromSelection() {
        guard case .selecting = sessionState else { return }
        lastError = nil
        menuBarController?.closePopover()

        let countdownSec = settings.countdownSeconds
        if countdownSec > 0 {
            sessionState = .countdown(countdownSec, target: .record)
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
        restoreHiddenAuxiliaryWindows()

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
                            self?.recordExportSuccess(url: url, size: size, format: format, thumbnail: nil)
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
        hotkeyManager?.unregisterTemporaryEscapeCancel()
        countdownHUD.cancel()
        screenshotCaptureTask?.cancel()
        screenshotCaptureTask = nil
        captureEngine.abort()
        scrollCaptureEngine.abort()
        clickHighlightOverlay.stop()
        overlayController.close()
        restoreHiddenAuxiliaryWindows()
        sessionState = .idle
        elapsedSeconds = 0
        syncMenuBar()
    }

    func openSettings() {
        menuBarController?.closePopover()
        settingsController.show(settings: settings, permissions: permissions)
    }

    // MARK: - Multi-Representation Clipboard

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

    func copyScreenshotToClipboard(image: CGImage, url: URL?, format: ScreenshotFormat) {
        let engine = screenshotExportEngine
        Task.detached(priority: .userInitiated) {
            let pngData = try? engine.encodeImageData(image, format: .png)
            let tiffData: Data? = (format == .pdf) ? nil : NSBitmapImageRep(cgImage: image).tiffRepresentation
            let pdfData: Data? = (format == .pdf) ? url.flatMap { try? Data(contentsOf: $0) } : nil

            await MainActor.run {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let item = NSPasteboardItem()

                if format == .pdf {
                    if let pdfData {
                        item.setData(pdfData, forType: NSPasteboard.PasteboardType(UTType.pdf.identifier))
                    }
                    if let pngData {
                        item.setData(pngData, forType: NSPasteboard.PasteboardType(UTType.png.identifier))
                    }
                } else {
                    if let pngData {
                        item.setData(pngData, forType: NSPasteboard.PasteboardType(UTType.png.identifier))
                    }
                    if let tiffData {
                        item.setData(tiffData, forType: .tiff)
                    }
                }

                if let url {
                    item.setString(url.absoluteString, forType: .fileURL)
                }

                pasteboard.writeObjects([item])
            }
        }
    }

    func copyLastExportToClipboard(_ info: LastExportInfo) {
        switch info.format {
        case .video(let fmt):
            copyMediaToClipboard(url: info.url, format: fmt)
        case .mp4:
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            let item = NSPasteboardItem()
            item.setString(info.url.absoluteString, forType: .fileURL)
            pasteboard.writeObjects([item])
        case .screenshot(let fmt):
            if let nsImg = NSImage(contentsOf: info.url),
               let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                copyScreenshotToClipboard(image: cgImg, url: info.url, format: fmt)
            } else {
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                let item = NSPasteboardItem()
                if fmt == .pdf, let pdfData = try? Data(contentsOf: info.url) {
                    item.setData(pdfData, forType: NSPasteboard.PasteboardType(UTType.pdf.identifier))
                }
                item.setString(info.url.absoluteString, forType: .fileURL)
                pasteboard.writeObjects([item])
            }
        }
    }

    // MARK: - Private

    private func setupCallbacks() {
        overlayController.onStartRecording = { [weak self] in
            self?.startRecordingFromSelection()
        }
        overlayController.onCaptureScreenshot = { [weak self] in
            self?.captureScreenshotFromSelection()
        }
        overlayController.onStartScrollCapture = { [weak self] in
            self?.startScrollCaptureFromSelection()
        }
        overlayController.onFinishScrollCapture = { [weak self] in
            self?.finishScrollCapture()
        }
        overlayController.onCaptureModeChanged = { [weak self] mode in
            guard let self else { return }
            if case .selecting = self.sessionState {
                self.sessionState = .selecting(mode)
                self.syncMenuBar()
            }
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

        scrollCaptureEngine.onProgressUpdate = { [weak self] progress in
            Task { @MainActor [weak self] in
                guard let self, case .scrollingCapture = self.sessionState else { return }
                self.sessionState = .scrollingCapture(
                    pixelHeight: progress.pixelHeight,
                    frameCount: progress.acceptedFrameCount,
                    limitReached: progress.isLimitReached
                )
                self.overlayController.updateScrollProgress(progress)
                self.syncMenuBar()
            }
        }

        scrollCaptureEngine.onStreamError = { [weak self] error in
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
        let excludedIDs = allExcludedRekordWindowIDs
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
            let outputURL = try settings.makeOutputFileURL(kind: .video, fileExtension: format.fileExtension)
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
            let mediaFmt = ExportMediaFormat.video(format)
            recordExportSuccess(url: exportedURL, size: fileSize, format: mediaFmt, thumbnail: nil)
            sendExportNotification(
                url: exportedURL,
                size: fileSize,
                formatLabel: mediaFmt.displayLabel,
                copied: settings.autoCopyToClipboard
            )
            sessionState = .idle
            syncMenuBar()
        } catch {
            lastError = "Quick Export gagal: \(error.localizedDescription)"
            sessionState = .idle
            syncMenuBar()
        }
    }

    private func recordExportSuccess(url: URL, size: Int64, format: ExportMediaFormat, thumbnail: NSImage?) {
        lastExport = LastExportInfo(url: url, fileSize: size, format: format, date: Date(), thumbnail: thumbnail)
    }

    private func makeThumbnail(from cgImage: CGImage) -> NSImage? {
        let maxSide: CGFloat = 72
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        guard w > 0 && h > 0 else { return nil }
        let ratio = min(maxSide / w, maxSide / h, 1.0)
        let targetW = max(1, Int(round(w * ratio)))
        let targetH = max(1, Int(round(h * ratio)))
        guard let scaled = ScreenshotExportEngine.scaleImage(
            cgImage,
            targetWidth: targetW,
            targetHeight: targetH,
            opaqueBackground: nil
        ) else {
            return NSImage(cgImage: cgImage, size: NSSize(width: targetW, height: targetH))
        }
        return NSImage(cgImage: scaled, size: NSSize(width: targetW, height: targetH))
    }

    private func playShutterSound() {
        let shutterPath = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
        if FileManager.default.fileExists(atPath: shutterPath),
           let sound = NSSound(contentsOfFile: shutterPath, byReference: true) {
            sound.play()
        } else {
            AudioServicesPlaySystemSound(1108)
        }
    }

    private func sendExportNotification(
        url: URL,
        size: Int64,
        formatLabel: String,
        copied: Bool,
        warningMessage: String? = nil,
        playSound: Bool = true
    ) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        let content = UNMutableNotificationContent()
        content.title = "Rekord — \(formatLabel) Siap (\(PreviewExportViewModel.formatBytes(size)))"
        let baseBody = copied
            ? "\(url.lastPathComponent) tersimpan & disalin ke clipboard."
            : "\(url.lastPathComponent) tersimpan di \(url.deletingLastPathComponent().lastPathComponent)."
        if let warningMessage, !warningMessage.isEmpty {
            content.body = "\(baseBody)\n\(warningMessage)"
        } else {
            content.body = baseBody
        }
        content.sound = playSound ? .default : nil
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
        alert.informativeText = "Aktifkan \"Rekord\" di System Settings → Privacy & Security → Screen Recording, lalu coba lagi."
        alert.addButton(withTitle: "Buka System Settings")
        alert.addButton(withTitle: "Nanti")
        if alert.runModal() == .alertFirstButtonReturn {
            permissions.requestScreenRecording()
            permissions.openScreenRecordingSettings()
        }
    }
}
