import Carbon
import Foundation

nonisolated(unsafe) private var hotkeyAction: (@Sendable () -> Void)?

/// Registers ⌘Space as a global shortcut. Returns false when another app holds it (Spotlight by default).
@MainActor
func registerHotkey(_ action: @escaping @Sendable () -> Void) -> Bool {
    hotkeyAction = action
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
        DispatchQueue.main.async { hotkeyAction?() }
        return noErr
    }, 1, &spec, nil, nil)
    var ref: EventHotKeyRef?
    let id = EventHotKeyID(signature: OSType(0x4C4E4348), id: 1)
    let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(cmdKey), id, GetApplicationEventTarget(), 0, &ref)
    return status == noErr
}
