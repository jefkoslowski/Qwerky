import Carbon
import Foundation

nonisolated(unsafe) private var hotkeyAction: (@Sendable () -> Void)?
/// Called with the index in the item list of the shortcut that was pressed.
nonisolated(unsafe) private var itemAction: (@Sendable (Int) -> Void)?
nonisolated(unsafe) private var clipboardAction: (@Sendable () -> Void)?

/// A global shortcut: a Carbon key code and modifier mask (cmdKey, optionKey, controlKey, shiftKey).
struct Hotkey: Equatable, Sendable {
    var key: UInt32
    var mods: UInt32

    /// Default global shortcut for new installs: Shift-Command-Space (works alongside Spotlight).
    static let standard = Hotkey(key: UInt32(kVK_Space), mods: UInt32(cmdKey | shiftKey))
    /// Spotlight's built-in shortcut: Command-Space, used when the person chooses Replace Spotlight.
    static let spotlight = Hotkey(key: UInt32(kVK_Space), mods: UInt32(cmdKey))
    /// What to offer when the chosen combination belongs to another app.
    /// ⌘ becomes ⌃ (⌘ Space → ⌃ Space), then ⌃ becomes ⌥, and a shortcut with neither gains ⌃.
    var alternative: Hotkey {
        var m = mods
        if m & UInt32(cmdKey) != 0 { m = (m & ~UInt32(cmdKey)) | UInt32(controlKey) }
        else if m & UInt32(controlKey) != 0 { m = (m & ~UInt32(controlKey)) | UInt32(optionKey) }
        else { m |= UInt32(controlKey) }
        return Hotkey(key: key, mods: m)
    }

    /// "⌘ Space", with the modifiers in the order macOS menus write them.
    var text: String { (modifierSymbols + [keyName]).joined(separator: " ") }
    var modifierSymbols: [String] {
        [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")].filter { mods & UInt32($0.0) != 0 }.map(\.1)
    }
    var keyName: String { Hotkey.names[key] ?? "Key \(key)" }

    /// The keys a shortcut can use that have no printable name of their own.
    private static let names: [UInt32: String] = {
        var n: [UInt32: String] = [
            UInt32(kVK_Space): "Space", UInt32(kVK_Return): "Return", UInt32(kVK_Tab): "Tab", UInt32(kVK_Delete): "Delete", UInt32(kVK_Escape): "Esc",
            UInt32(kVK_LeftArrow): "←", UInt32(kVK_RightArrow): "→", UInt32(kVK_UpArrow): "↑", UInt32(kVK_DownArrow): "↓",
        ]
        let f: [Int] = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        for (i, c) in f.enumerated() { n[UInt32(c)] = "F\(i + 1)" }
        let letters: [(Int, String)] = [(kVK_ANSI_A, "A"), (kVK_ANSI_B, "B"), (kVK_ANSI_C, "C"), (kVK_ANSI_D, "D"), (kVK_ANSI_E, "E"), (kVK_ANSI_F, "F"), (kVK_ANSI_G, "G"), (kVK_ANSI_H, "H"), (kVK_ANSI_I, "I"), (kVK_ANSI_J, "J"), (kVK_ANSI_K, "K"), (kVK_ANSI_L, "L"), (kVK_ANSI_M, "M"), (kVK_ANSI_N, "N"), (kVK_ANSI_O, "O"), (kVK_ANSI_P, "P"), (kVK_ANSI_Q, "Q"), (kVK_ANSI_R, "R"), (kVK_ANSI_S, "S"), (kVK_ANSI_T, "T"), (kVK_ANSI_U, "U"), (kVK_ANSI_V, "V"), (kVK_ANSI_W, "W"), (kVK_ANSI_X, "X"), (kVK_ANSI_Y, "Y"), (kVK_ANSI_Z, "Z"), (kVK_ANSI_0, "0"), (kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_3, "3"), (kVK_ANSI_4, "4"), (kVK_ANSI_5, "5"), (kVK_ANSI_6, "6"), (kVK_ANSI_7, "7"), (kVK_ANSI_8, "8"), (kVK_ANSI_9, "9"), (kVK_ANSI_Comma, ","), (kVK_ANSI_Period, "."), (kVK_ANSI_Slash, "/"), (kVK_ANSI_Semicolon, ";"), (kVK_ANSI_Quote, "'"), (kVK_ANSI_Minus, "-"), (kVK_ANSI_Equal, "=")]
        for (c, t) in letters { n[UInt32(c)] = t }
        return n
    }()

    /// The Carbon mask for the modifier keys an event carries.
    static func mask(_ f: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if f.contains(.command) { m |= UInt32(cmdKey) }
        if f.contains(.option) { m |= UInt32(optionKey) }
        if f.contains(.control) { m |= UInt32(controlKey) }
        if f.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }
}

import AppKit

/// Owns the one global shortcut. Another app holding the combination makes `register` fail, and the previous shortcut keeps working.
@MainActor
final class HotkeyCenter {
    static let signature = OSType(0x5157524B)
    private var ref: EventHotKeyRef?
    private var installed = false
    private(set) var current: Hotkey?

    private var itemRefs: [EventHotKeyRef] = []

    func setAction(_ action: @escaping @Sendable () -> Void) { hotkeyAction = action }
    func setItemAction(_ action: @escaping @Sendable (Int) -> Void) { itemAction = action }
    func setClipboardAction(_ action: @escaping @Sendable () -> Void) { clipboardAction = action }
    private var clipboardRef: EventHotKeyRef?

    /// While paused no combination is held, so other apps get theirs back. What was asked for is kept and registered again by `resume`.
    /// A registration made while paused is still tried and let go at once, and refused when one of the launcher's own other shortcuts
    /// already wants the combination, as Carbon refuses a duplicate while they are held; so a combination another app or another
    /// slot holds is refused as it is otherwise, leaving the old shortcut in place.
    private(set) var paused = false
    private var wantedItems: [Hotkey] = []
    private var wantedClipboard: Hotkey?

    /// `others` are the combinations the launcher's other slots want; one equal to `k` is a duplicate.
    private func canHold(_ k: Hotkey, others: [Hotkey?]) -> Bool {
        if others.contains(where: { $0 == k }) { return false }
        var probe: EventHotKeyRef?
        guard RegisterEventHotKey(k.key, k.mods, EventHotKeyID(signature: Self.signature, id: 999), GetApplicationEventTarget(), 0, &probe) == noErr, let probe else { return false }
        UnregisterEventHotKey(probe)
        return true
    }

    func pause() {
        guard !paused else { return }
        paused = true
        if let r = ref { UnregisterEventHotKey(r); ref = nil }
        itemRefs.forEach { UnregisterEventHotKey($0) }
        itemRefs = []
        if let r = clipboardRef { UnregisterEventHotKey(r); clipboardRef = nil }
    }

    /// Registers again what `pause` released; answers whether `main` is active, each item shortcut is, and (when one was wanted) the clipboard one.
    func resume(main: Hotkey) -> (main: Bool, items: [Bool], clipboard: Bool?) {
        paused = false
        let m = register(main)
        let items = registerItems(wantedItems)
        let clip = wantedClipboard.map { registerClipboard($0) }
        return (m, items, clip)
    }

    /// The shortcut that opens the clipboard history; true when it is now active (restores the previous one on conflict).
    func registerClipboard(_ k: Hotkey) -> Bool {
        clipboardAttempts += 1
        if paused {
            guard canHold(k, others: [current] + wantedItems) else { return false }
            wantedClipboard = k
            return true
        }
        install()
        let oldWanted = wantedClipboard
        if let r = clipboardRef { UnregisterEventHotKey(r); clipboardRef = nil }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1000)
        if RegisterEventHotKey(k.key, k.mods, id, GetApplicationEventTarget(), 0, &next) == noErr, let next {
            clipboardRef = next
            wantedClipboard = k
            return true
        }
        // Restore the previous clipboard shortcut so a failed change never drops a working one.
        if let old = oldWanted {
            var back: EventHotKeyRef?
            if RegisterEventHotKey(old.key, old.mods, id, GetApplicationEventTarget(), 0, &back) == noErr { clipboardRef = back }
        }
        return false
    }

    var currentClipboard: Hotkey? { wantedClipboard }

    /// How many times the shortcut was asked for and how many times it was given back; a proof reads them.
    private(set) var clipboardAttempts = 0
    private(set) var clipboardReleases = 0
    var clipboardHeld: Bool { clipboardRef != nil }

    func unregisterClipboard() {
        clipboardReleases += 1
        wantedClipboard = nil
        if let r = clipboardRef { UnregisterEventHotKey(r); clipboardRef = nil }
    }

    /// Replaces the item shortcuts; answers, for each, whether it is now active (false: another app, or the main shortcut, holds it).
    func registerItems(_ list: [Hotkey]) -> [Bool] {
        wantedItems = list
        if paused {
            return list.enumerated().map { i, k in canHold(k, others: [current, wantedClipboard] + list.enumerated().filter { $0.offset != i }.map(\.element)) }
        }
        install()
        itemRefs.forEach { UnregisterEventHotKey($0) }
        itemRefs = []
        return list.enumerated().map { i, k in
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(i + 2))
            guard RegisterEventHotKey(k.key, k.mods, id, GetApplicationEventTarget(), 0, &ref) == noErr, let ref else { return false }
            itemRefs.append(ref)
            return true
        }
    }

    private func install() {
        guard !installed else { return }
        installed = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            DispatchQueue.main.async { if id.id == 1 { hotkeyAction?() } else if id.id == 1000 { clipboardAction?() } else { itemAction?(Int(id.id) - 2) } }
            return noErr
        }, 1, &spec, nil, nil)
    }

    /// True when `key` is now the shortcut.
    func register(_ key: Hotkey) -> Bool {
        if paused {
            guard canHold(key, others: [wantedClipboard] + wantedItems) else { return false }
            current = key
            return true
        }
        install()
        let previous = ref
        if let previous { UnregisterEventHotKey(previous); ref = nil }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: 1)
        if RegisterEventHotKey(key.key, key.mods, id, GetApplicationEventTarget(), 0, &next) == noErr {
            ref = next
            current = key
            return true
        }
        // The new combination is taken: put the old one back so the launcher never ends up with none.
        if let old = current {
            var back: EventHotKeyRef?
            if RegisterEventHotKey(old.key, old.mods, id, GetApplicationEventTarget(), 0, &back) == noErr { ref = back }
        }
        return false
    }
}

/// Turns off macOS's built-in Spotlight ⌘Space shortcut (symbolic hotkey 64) in `com.apple.symbolichotkeys`.
/// Proofs pass a scratch plist path so this Mac's real Spotlight setting is never touched and `activateSettings` is not run.
enum SpotlightShortcut {
    static let keyID = "64"
    static let domain = "com.apple.symbolichotkeys"
    static let activatePath = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"

    @discardableResult
    static func disable(plistPath: String? = nil) -> Bool {
        setEnabled(false, plistPath: plistPath)
    }

    /// Whether Spotlight's ⌘Space shortcut is switched off. A Mac that never touched it has no entry, which means on.
    static func isDisabled(plistPath: String? = nil) -> Bool {
        let entry: [String: Any]?
        if let plistPath {
            let data = FileManager.default.contents(atPath: plistPath)
            let plist = data.flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
            entry = (plist?["AppleSymbolicHotKeys"] as? [String: Any])?[keyID] as? [String: Any]
        } else {
            entry = (CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain as CFString) as? [String: Any])?[keyID] as? [String: Any]
        }
        return (entry?["enabled"] as? Bool) == false
    }

    /// Gives ⌘Space back to Spotlight. Only `enabled` changes, so the key combination the person had set stays.
    @discardableResult
    static func enable(plistPath: String? = nil) -> Bool {
        setEnabled(true, plistPath: plistPath)
    }

    private static func setEnabled(_ on: Bool, plistPath: String?) -> Bool {
        if let plistPath { return writeInFile(plistPath, enabled: on) }
        var root = (CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain as CFString) as? [String: Any]) ?? [:]
        root[keyID] = entry(from: root[keyID] as? [String: Any], enabled: on)
        CFPreferencesSetAppValue("AppleSymbolicHotKeys" as CFString, root as CFPropertyList, domain as CFString)
        let synced = CFPreferencesAppSynchronize(domain as CFString)
        if synced { runActivateSettings() }
        return synced
    }

    private static func writeInFile(_ path: String, enabled: Bool) -> Bool {
        var plist: [String: Any] = [:]
        if let data = FileManager.default.contents(atPath: path),
           let parsed = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] {
            plist = parsed
        }
        var hotkeys = (plist["AppleSymbolicHotKeys"] as? [String: Any]) ?? [:]
        hotkeys[keyID] = entry(from: hotkeys[keyID] as? [String: Any], enabled: enabled)
        plist["AppleSymbolicHotKeys"] = hotkeys
        guard let out = try? PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0) else { return false }
        do {
            try out.write(to: URL(fileURLWithPath: path), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func entry(from existing: [String: Any]?, enabled: Bool) -> [String: Any] {
        var entry = existing ?? [:]
        entry["enabled"] = enabled
        if entry["value"] == nil {
            entry["value"] = ["parameters": [32, 49, 1048576], "type": "standard"]
        }
        return entry
    }

    private static func runActivateSettings() {
        guard FileManager.default.isExecutableFile(atPath: activatePath) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: activatePath)
        p.arguments = ["-u"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {}
    }
}
