import Carbon
import Foundation

enum PanelSize: String, CaseIterable { case compact = "Compact", regular = "Regular", large = "Large"
    /// Tile edge relative to the Regular tile of 148 pt, so Compact, Regular and Large draw 128, 148 and 172 pt tiles.
    var scale: CGFloat { tile / 148 }
}
enum AppearOn: String, CaseIterable { case cursor = "Screen with cursor", main = "Main display" }
enum AppearanceChoice: String, CaseIterable { case auto = "Auto", light = "Light", dark = "Dark"; var configName: String { rawValue.lowercased() } }
enum MaterialChoice: String, CaseIterable { case glass = "Glass", solid = "Solid"; var configName: String { rawValue.lowercased() } }
enum AnimationsChoice: String, CaseIterable { case full = "Full", reduced = "Reduced", off = "Off"; var configName: String { rawValue.lowercased() } }

/// Where the panel was left on one screen: the drawn top-left, in screen points.
struct PanelPlace: Equatable, Sendable {
    var screen: String
    var x: Double
    var y: Double
}

/// A global shortcut that opens one item.
struct ItemHotkey: Equatable, Sendable {
    var hotkey: Hotkey
    var path: String
}

/// What a person chose about single items with ⌘K: pins, hidden items and their own global shortcuts.
struct ItemPrefs: Equatable, Sendable {
    var pinned: [String] = []
    var hidden: [String] = []
    var hotkeys: [ItemHotkey] = []
}

/// Every setting, kept in `config.toml` in the data folder. The file is written after each change and can be revealed, exported and imported.
struct Prefs: Equatable {
    var hotkey = Hotkey.standard
    /// Global shortcut that opens Clipboard History from anywhere; ⇧⌘V by default.
    var clipboardHotkey = Hotkey(key: UInt32(kVK_ANSI_V), mods: UInt32(cmdKey | shiftKey))
    var showMenuIcon = true
    var showDockIcon = false
    var panelSize = PanelSize.regular
    var appearOn = AppearOn.cursor
    var defaultMode = Mode.search
    /// Search follows the typed text: a calculation opens Text, ":" or the word "emoji" opens Emoji.
    var switchModes = true
    /// Open Search with the last command run still typed and chosen, ready for Enter.
    var reopenLastCommand = true
    /// Search draws its result list a moment after the last key instead of with every key.
    var resultsAfterPause = true
    var appearance = AppearanceChoice.auto
    var material = MaterialChoice.glass
    /// Glass themes tint the focus ring and selected row in the mode's colour when on; off keeps the theme's accent.
    var ringFollowsMode = true
    var animations = AnimationsChoice.full
    var learn = true
    /// Days of learned history kept; 0 keeps it forever.
    var keepDays = 0
    var ignoreHidden = true
    /// Whether the clipboard history is on; off until the person turns it on, because macOS asks them to allow reading other apps' copies.
    var clipboardOn = false
    /// Days of clipboard history kept (1, 7 or 30); pinned entries stay.
    var clipboardDays = 7
    /// Leave out what is copied from 1Password, Bitwarden, Keychain Access and Passwords.
    var ignorePasswordManagers = true
    /// Plugin names switched off by the user in Settings > Plugins.
    var disabledPlugins: [String] = []
    var logLevel = LogLevel.errors
    /// Look for new versions now and then, and download them when found. Both on by default; they only act in a build that has an update address.
    var checkForUpdates = true
    var autoDownloadUpdates = true
    var updateChannel = UpdateChannel.stable
    /// Text mode looks up the latest exchange rates online when a currency is converted; off, it uses the table it saved or the one built in.
    var liveRates = true
    /// Folders whose names are searched; nil means the defaults.
    var indexFolders: [String]? = nil
    var theme: String? = nil
    var items = ItemPrefs()
    /// The rows a search with no result offers, in order; one left out is hidden.
    var fallbacks: [Fallback] = Fallback.allCases
    var webEngine = WebEngine.duckDuckGo
    /// Where the panel was left on each screen, as "screen|x|y" of the drawn top-left. Empty until it is dragged.
    var panelPlaces: [PanelPlace] = []

    static let defaultClipboardHotkey = Hotkey(key: UInt32(kVK_ANSI_V), mods: UInt32(cmdKey | shiftKey))
    static let clipboardChoices = ClipboardHistory.retentionChoices
    static let keepChoices: [(label: String, days: Int)] = [("30 days", 30), ("1 year", 365), ("Forever", 0)]
    /// Legacy retention values still accepted when reading an older config.toml.
    static let legacyKeepDays: Set<Int> = [90]

    private static let modifierNames: [(String, Int)] = [("command", cmdKey), ("option", optionKey), ("control", controlKey), ("shift", shiftKey)]

    /// The file's text: one `key = value` per line, with the keys a person may edit by hand.
    func toml() -> String {
        func str(_ s: String) -> String { String(data: (try? JSONEncoder.plain.encode(s)) ?? Data(), encoding: .utf8) ?? "\"\"" }
        var out = ["# Qwerky settings. Edit and use Import in Settings > Advanced, or change them in Settings."]
        out.append("hotkey_key_code = \(hotkey.key)")
        out.append("hotkey_modifiers = [" + Prefs.modifierNames.filter { hotkey.mods & UInt32($0.1) != 0 }.map { str($0.0) }.joined(separator: ", ") + "]")
        if clipboardHotkey != Prefs.defaultClipboardHotkey {
            out.append("clipboard_hotkey_key_code = \(clipboardHotkey.key)")
            out.append("clipboard_hotkey_modifiers = [" + Prefs.modifierNames.filter { clipboardHotkey.mods & UInt32($0.1) != 0 }.map { str($0.0) }.joined(separator: ", ") + "]")
        }
        out.append("show_menu_icon = \(showMenuIcon)")
        out.append("show_dock_icon = \(showDockIcon)")
        out.append("panel_size = " + str(panelSize.rawValue.lowercased()))
        out.append("appear_on = " + str(appearOn == .main ? "main" : "cursor"))
        out.append("default_mode = " + str(defaultMode.configName))
        out.append("switch_modes_as_you_type = \(switchModes)")
        out.append("reopen_last_command = \(reopenLastCommand)")
        out.append("results_after_pause = \(resultsAfterPause)")
        out.append("appearance = " + str(appearance.configName))
        out.append("material = " + str(material.configName))
        out.append("ring_follows_mode = \(ringFollowsMode)")
        out.append("animations = " + str(animations.configName))
        out.append("learn_from_use = \(learn)")
        out.append("keep_history_days = \(keepDays)")
        out.append("ignore_hidden = \(ignoreHidden)")
        out.append("clipboard_history = \(clipboardOn)")
        out.append("clipboard_days = \(clipboardDays)")
        out.append("ignore_password_managers = \(ignorePasswordManagers)")
        if !disabledPlugins.isEmpty { out.append("disabled_plugins = [" + disabledPlugins.sorted().map(str).joined(separator: ", ") + "]") }
        out.append("log_level = " + str(logLevel.rawValue.lowercased()))
        out.append("check_for_updates = \(checkForUpdates)")
        out.append("auto_download_updates = \(autoDownloadUpdates)")
        out.append("update_channel = " + str(updateChannel.configName))
        out.append("live_exchange_rates = \(liveRates)")
        if let f = indexFolders { out.append("index_folders = [" + f.map(str).joined(separator: ", ") + "]") }
        if let t = theme { out.append("theme = " + str(t)) }
        out.append("fallbacks = [" + fallbacks.map { str($0.configName) }.joined(separator: ", ") + "]")
        out.append("web_search = " + str(webEngine.configName))
        if !items.pinned.isEmpty { out.append("pinned_items = [" + items.pinned.map(str).joined(separator: ", ") + "]") }
        if !items.hidden.isEmpty { out.append("hidden_items = [" + items.hidden.map(str).joined(separator: ", ") + "]") }
        // "command+option:49:/path": modifiers, key code, then the item (a path may hold colons, so it is last).
        if !items.hotkeys.isEmpty { out.append("item_hotkeys = [" + items.hotkeys.map { h in str(Prefs.modifierNames.filter { h.hotkey.mods & UInt32($0.1) != 0 }.map(\.0).joined(separator: "+") + ":\(h.hotkey.key):" + h.path) }.joined(separator: ", ") + "]") }
        if !panelPlaces.isEmpty { out.append("panel_places = [" + panelPlaces.map { str("\($0.screen)|\($0.x)|\($0.y)") }.joined(separator: ", ") + "]") }
        return out.joined(separator: "\n") + "\n"
    }

    struct Failure: Error { let message: String }

    /// Reads settings text. A line that is not a setting, or has a value of the wrong kind, fails the whole text; unknown keys are ignored.
    static func parse(_ text: String) -> Result<Prefs, Failure> {
        var p = Prefs()
        for (n, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { return .failure(Failure(message: "Line \(n + 1) is not a setting.")) }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            guard let v = try? JSONSerialization.jsonObject(with: Data(value.utf8), options: .fragmentsAllowed) else { return .failure(Failure(message: "The value of \(key) on line \(n + 1) is not valid.")) }
            func bad() -> Result<Prefs, Failure> { .failure(Failure(message: "The value of \(key) on line \(n + 1) is not valid.")) }
            switch key {
            case "hotkey_key_code": guard let i = v as? Int, i >= 0, i < 128 else { return bad() }; p.hotkey.key = UInt32(i)
            case "hotkey_modifiers":
                guard let a = v as? [String] else { return bad() }
                var m: UInt32 = 0
                for name in a { guard let f = modifierNames.first(where: { $0.0 == name }) else { return bad() }; m |= UInt32(f.1) }
                guard m != 0 else { return bad() }
                p.hotkey.mods = m
            case "clipboard_hotkey_key_code": guard let i = v as? Int, i >= 0, i < 128 else { return bad() }; p.clipboardHotkey.key = UInt32(i)
            case "clipboard_hotkey_modifiers":
                guard let a = v as? [String] else { return bad() }
                var m: UInt32 = 0
                for name in a { guard let f = modifierNames.first(where: { $0.0 == name }) else { return bad() }; m |= UInt32(f.1) }
                guard m != 0 else { return bad() }
                p.clipboardHotkey.mods = m
            case "show_menu_icon": guard let b = v as? Bool else { return bad() }; p.showMenuIcon = b
            case "show_dock_icon": guard let b = v as? Bool else { return bad() }; p.showDockIcon = b
            case "panel_size": guard let s = v as? String, let c = PanelSize.allCases.first(where: { $0.rawValue.lowercased() == s }) else { return bad() }; p.panelSize = c
            case "appear_on": guard let s = v as? String, s == "main" || s == "cursor" else { return bad() }; p.appearOn = s == "main" ? .main : .cursor
            case "default_mode": guard let s = v as? String, let m = Mode(configName: s) else { return bad() }; p.defaultMode = m
            case "switch_modes_as_you_type": guard let b = v as? Bool else { return bad() }; p.switchModes = b
            case "reopen_last_command": guard let b = v as? Bool else { return bad() }; p.reopenLastCommand = b
            case "results_after_pause": guard let b = v as? Bool else { return bad() }; p.resultsAfterPause = b
            case "appearance": guard let s = v as? String, let a = AppearanceChoice.allCases.first(where: { $0.configName == s }) else { return bad() }; p.appearance = a
            case "material": guard let s = v as? String, let m = MaterialChoice.allCases.first(where: { $0.configName == s }) else { return bad() }; p.material = m
            case "ring_follows_mode": guard let b = v as? Bool else { return bad() }; p.ringFollowsMode = b
            case "animations": guard let s = v as? String, let a = AnimationsChoice.allCases.first(where: { $0.configName == s }) else { return bad() }; p.animations = a
            case "learn_from_use": guard let b = v as? Bool else { return bad() }; p.learn = b
            case "keep_history_days": guard let i = v as? Int, keepChoices.contains(where: { $0.days == i }) || legacyKeepDays.contains(i) else { return bad() }; p.keepDays = i
            case "ignore_hidden": guard let b = v as? Bool else { return bad() }; p.ignoreHidden = b
            case "clipboard_history": guard let b = v as? Bool else { return bad() }; p.clipboardOn = b
            case "clipboard_days": guard let i = v as? Int, clipboardChoices.contains(i) else { return bad() }; p.clipboardDays = i
            case "ignore_password_managers": guard let b = v as? Bool else { return bad() }; p.ignorePasswordManagers = b
            case "disabled_plugins": guard let a = v as? [String] else { return bad() }; p.disabledPlugins = a
            case "log_level": guard let s = v as? String, let l = LogLevel.allCases.first(where: { $0.rawValue.lowercased() == s }) else { return bad() }; p.logLevel = l
            case "check_for_updates": guard let b = v as? Bool else { return bad() }; p.checkForUpdates = b
            case "auto_download_updates": guard let b = v as? Bool else { return bad() }; p.autoDownloadUpdates = b
            case "live_exchange_rates": guard let b = v as? Bool else { return bad() }; p.liveRates = b
            case "update_channel": guard let s = v as? String, let c = UpdateChannel.allCases.first(where: { $0.configName == s }) else { return bad() }; p.updateChannel = c
            case "index_folders": guard let a = v as? [String], a.allSatisfy({ $0.hasPrefix("/") }) else { return bad() }; p.indexFolders = a
            case "theme": guard let s = v as? String else { return bad() }; p.theme = s
            case "fallbacks":
                guard let a = v as? [String] else { return bad() }
                let list = a.compactMap { n in Fallback.allCases.first { $0.configName == n } }
                guard list.count == a.count, Set(list).count == list.count else { return bad() }
                p.fallbacks = list
            case "web_search": guard let s = v as? String, let e = WebEngine.allCases.first(where: { $0.configName == s }) else { return bad() }; p.webEngine = e
            case "pinned_items": guard let a = v as? [String], a.allSatisfy({ $0.hasPrefix("/") }) else { return bad() }; p.items.pinned = a
            case "hidden_items": guard let a = v as? [String], a.allSatisfy({ $0.hasPrefix("/") }) else { return bad() }; p.items.hidden = a
            case "item_hotkeys":
                guard let a = v as? [String] else { return bad() }
                var list: [ItemHotkey] = []
                for e in a {
                    let parts = e.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                    guard parts.count == 3, let code = Int(parts[1]), code >= 0, code < 128, parts[2].hasPrefix("/") else { return bad() }
                    var m: UInt32 = 0
                    for name in parts[0].split(separator: "+") { guard let f = modifierNames.first(where: { $0.0 == name }) else { return bad() }; m |= UInt32(f.1) }
                    guard m != 0 else { return bad() }
                    list.append(ItemHotkey(hotkey: Hotkey(key: UInt32(code), mods: m), path: String(parts[2])))
                }
                p.items.hotkeys = list
            case "panel_places":
                guard let a = v as? [String] else { return bad() }
                var list: [PanelPlace] = []
                for e in a {
                    let parts = e.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
                    guard parts.count == 3, !parts[0].isEmpty, let x = Double(parts[1]), let y = Double(parts[2]) else { return bad() }
                    list.append(PanelPlace(screen: parts[0], x: x, y: y))
                }
                p.panelPlaces = list
            default: continue
            }
        }
        return .success(p)
    }

    static func path(in dir: String) -> String { dir + "/config.toml" }

    static func load(dir: String) -> Prefs {
        guard let text = try? String(contentsOfFile: path(in: dir), encoding: .utf8) else { return Prefs() }
        switch parse(text) {
        case .success(let p): return p
        case .failure(let f):
            Log.shared.error("config.toml not used: \(f.message)")
            return Prefs()
        }
    }

    func save(dir: String) {
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? toml().write(toFile: Prefs.path(in: dir), atomically: true, encoding: .utf8)
    }
}

extension JSONEncoder {
    /// Strings written as TOML needs them: a slash is not escaped.
    static let plain: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = [.withoutEscapingSlashes]; return e }()
}
