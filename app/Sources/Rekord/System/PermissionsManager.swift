import AppKit
import ApplicationServices
import CoreGraphics
import ScreenCaptureKit

@MainActor
public final class PermissionsManager: ObservableObject {
    @Published public private(set) var hasScreenRecording: Bool = false
    @Published public private(set) var hasAccessibility: Bool = false

    public init() {
        refresh()
    }

    public func refresh() {
        hasScreenRecording = CGPreflightScreenCaptureAccess()
        hasAccessibility = AXIsProcessTrusted()
    }

    @discardableResult
    public func requestScreenRecording() -> Bool {
        let granted = CGRequestScreenCaptureAccess()
        refresh()
        return granted
    }

    /// Triggers macOS's native Screen Recording consent prompt via ScreenCaptureKit
    /// so macOS automatically registers Rekord inside System Settings -> Screen & System Audio Recording.
    public func triggerScreenRecordingSystemPrompt() async -> Bool {
        _ = CGRequestScreenCaptureAccess()
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            hasScreenRecording = true
            hasAccessibility = AXIsProcessTrusted()
            return true
        } catch {
            refresh()
            return false
        }
    }

    @discardableResult
    public func requestAccessibility(prompt: Bool = true) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        refresh()
        return trusted
    }

    public func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
