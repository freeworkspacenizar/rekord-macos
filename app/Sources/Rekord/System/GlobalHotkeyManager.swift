import Carbon
import Foundation

enum GlobalHotkeyAction: Equatable, Sendable {
    case record
    case screenshot
    case cancelEscape
}

/// Registers system-wide macOS hotkeys using Carbon's RegisterEventHotKey
/// so recording (`⌘⇧6`), screenshot (`⌘⇧7`), and temporary mid-scroll `Esc` cancel work from any app
/// without requiring Accessibility permissions.
@MainActor
final class GlobalHotkeyManager {
    private var recordHotKeyRef: EventHotKeyRef?
    private var screenshotHotKeyRef: EventHotKeyRef?
    private var escapeHotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private let onTrigger: @MainActor (GlobalHotkeyAction) -> Void

    static let recordShortcutLabel = "⌘⇧6"
    static let screenshotShortcutLabel = "⌘⇧7"
    static let shortcutDisplayLabel = recordShortcutLabel

    private static let signature: OSType = 0x524B5244 // 'RKRD'
    private static let recordID: UInt32 = 1
    private static let screenshotID: UInt32 = 2
    private static let escapeID: UInt32 = 3

    init(onTrigger: @escaping @MainActor (GlobalHotkeyAction) -> Void) {
        self.onTrigger = onTrigger
    }

    deinit {
        if let recordHotKeyRef {
            UnregisterEventHotKey(recordHotKeyRef)
        }
        if let screenshotHotKeyRef {
            UnregisterEventHotKey(screenshotHotKeyRef)
        }
        if let escapeHotKeyRef {
            UnregisterEventHotKey(escapeHotKeyRef)
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
        }
    }

    func register() {
        unregister()

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, userData in
                guard let userData, let eventRef else { return noErr }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, hotKeyID.signature == GlobalHotkeyManager.signature else {
                    return noErr
                }

                let action: GlobalHotkeyAction
                switch hotKeyID.id {
                case GlobalHotkeyManager.screenshotID:
                    action = .screenshot
                case GlobalHotkeyManager.escapeID:
                    action = .cancelEscape
                default:
                    action = .record
                }

                let manager = Unmanaged<GlobalHotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                Task { @MainActor in
                    manager.onTrigger(action)
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            &eventHandlerRef
        )

        guard status == noErr else { return }

        let modifiers = UInt32(cmdKey | shiftKey)

        let recordKeyID = EventHotKeyID(signature: Self.signature, id: Self.recordID)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_6),
            modifiers,
            recordKeyID,
            GetApplicationEventTarget(),
            0,
            &recordHotKeyRef
        )

        let screenshotKeyID = EventHotKeyID(signature: Self.signature, id: Self.screenshotID)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_7),
            modifiers,
            screenshotKeyID,
            GetApplicationEventTarget(),
            0,
            &screenshotHotKeyRef
        )
    }

    /// Temporarily registers global `Esc` while Scrolling Capture (click-through overlay) or Countdown is active.
    func registerTemporaryEscapeCancel() {
        guard escapeHotKeyRef == nil, eventHandlerRef != nil else { return }
        let escapeKeyID = EventHotKeyID(signature: Self.signature, id: Self.escapeID)
        RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            escapeKeyID,
            GetApplicationEventTarget(),
            0,
            &escapeHotKeyRef
        )
    }

    func unregisterTemporaryEscapeCancel() {
        if let escapeHotKeyRef {
            UnregisterEventHotKey(escapeHotKeyRef)
            self.escapeHotKeyRef = nil
        }
    }

    func unregister() {
        unregisterTemporaryEscapeCancel()
        if let recordHotKeyRef {
            UnregisterEventHotKey(recordHotKeyRef)
            self.recordHotKeyRef = nil
        }
        if let screenshotHotKeyRef {
            UnregisterEventHotKey(screenshotHotKeyRef)
            self.screenshotHotKeyRef = nil
        }
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
    }
}
