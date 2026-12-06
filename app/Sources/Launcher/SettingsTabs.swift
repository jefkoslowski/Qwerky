import AppKit
import Carbon
import ServiceManagement

// The nine tabs. A control appears only when what it does exists, so none is left without an effect.
extension SettingsController {
    // MARK: General

    func generalPage() -> [NSView] {
        let p = host.prefs
        var first: [NSView] = [
            row("Global hotkey", "Opens the launcher from any app.", control: buttons([keycaps(p.hotkey.modifierSymbols + [p.hotkey.keyName]), button("Record…") { [unowned self] in recordShortcut { self.useShortcut($0) } }])),
        ]
        if !host.hotkeyOK {
            first.append(row("\(p.hotkey.text) is in use by another app", Widgets.spotlightHelp, control: button("Open Keyboard Settings…") {
                Widgets.openKeyboardSettings()
            }))
        }
        first.append(row("Open at login", "Start the launcher when you sign in to your Mac.", control: toggle(SMAppService.mainApp.status == .enabled) { [unowned self] on in setLogin(on) }))
        first.append(row("Show icon in the menu bar", control: toggle(p.showMenuIcon) { [unowned self] on in
            if !on && !host.prefs.showDockIcon { tell("Keep the menu bar or the Dock icon on, or Settings could not be opened."); rebuildPage(); return }
            host.change { $0.showMenuIcon = on }
        }))
        first.append(row("Show icon in the Dock", control: toggle(p.showDockIcon) { [unowned self] on in
            if !on && !host.prefs.showMenuIcon { tell("Keep the menu bar or the Dock icon on, or Settings could not be opened."); rebuildPage(); return }
            host.change { $0.showDockIcon = on }
        }))
        let sizes = PanelSize.allCases, places = AppearOn.allCases, modes = Mode.allCases
        return [
            group(first),
            header("Behavior"),
            group([
                row("Panel size", control: segmented(sizes.map(\.rawValue), selected: sizes.firstIndex(of: p.panelSize) ?? 1) { [unowned self] i in host.change { $0.panelSize = sizes[i] } }),
                row("Appear on", control: segmented(places.map(\.rawValue), selected: places.firstIndex(of: p.appearOn) ?? 0) { [unowned self] i in host.change { $0.appearOn = places[i] } }),
                row("Default mode", "The mode the panel opens in.", control: popup(modes.map(\.title), selected: modes.firstIndex(of: p.defaultMode) ?? 0) { [unowned self] i in host.change { $0.defaultMode = modes[i] } }),
                row("Reopen with the last command", "Search opens with what you last ran typed and chosen, ready for Return. Typing replaces it.", control: toggle(p.reopenLastCommand) { [unowned self] on in host.change { $0.reopenLastCommand = on } }),
                row("Show results after a pause", "Search lists results half a second after you stop typing, or at once with ↓ or Tab.", control: toggle(p.resultsAfterPause) { [unowned self] on in host.change { $0.resultsAfterPause = on } }),
            ]),
        ]
    }

    func setLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            tell("")
        } catch {
            Log.shared.error("Open at login could not be changed: \(error)")
            tell("Could not change it: run the app installed in Applications.")
            rebuildPage()
        }
    }

    /// Alert 1: Record shortcut. The window listens for the next key combination with ⌘, ⌃ or ⌥ in it.
    func recordShortcut(_ done: @escaping (Hotkey) -> Void) {
        guard let w = window else { return }
        let alert = NSAlert()
        alert.messageText = "Record shortcut"
        alert.informativeText = "Press the new shortcut now. It must include ⌘, ⌃ or ⌥. Press Esc to cancel."
        alert.addButton(withTitle: "Cancel")
        var captured: Hotkey?
        var monitor: Any?
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask), code = e.keyCode
            let taken: Bool = MainActor.assumeIsolated {
                let mods = Hotkey.mask(flags)
                guard mods & UInt32(cmdKey | controlKey | optionKey) != 0 else { return false }
                captured = Hotkey(key: UInt32(code), mods: mods)
                if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
                w.endSheet(alert.window, returnCode: .OK)
                return true
            }
            return taken ? nil : e
        }
        present(alert) { _ in
            if let m = monitor { NSEvent.removeMonitor(m) }
            guard let k = captured else { return }
            // The next sheet can only start once this one has closed.
            DispatchQueue.main.async { MainActor.assumeIsolated { done(k) } }
        }
    }

    /// Alert 2: the combination belongs to another app; offers the nearest free one.
    func useShortcut(_ k: Hotkey) {
        if k == host.prefs.hotkey && host.hotkeyOK { tell("\(k.text) is already your shortcut."); return }
        if host.setHotkey(k) { tell("Shortcut set to \(k.text)."); rebuildPage(); return }
        let alt = k.alternative
        let alert = NSAlert()
        alert.messageText = "“\(k.text)” is already used by another app"
        alert.informativeText = host.hotkeyOK ? "Launcher cannot use it, and your shortcut stays \(host.prefs.hotkey.text)." : "Launcher cannot use it. Choose another shortcut."
        alert.addButton(withTitle: "Use \(alt.text) instead")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            if host.setHotkey(alt) { tell("Shortcut set to \(alt.text)."); rebuildPage() } else { tell("\(alt.text) is taken too. Record another shortcut.") }
        }
    }

    // MARK: Shortcuts & aliases

    func shortcutsPage() -> [NSView] {
        let list = core.aliases
        var rows: [NSView] = []
        for a in list {
            rows.append(row(itemName(a.path), tilde(a.path), control: buttons([keycaps([a.alias]), button("Remove") { [unowned self] in
                core.removeAlias(a.alias); panel.reload(); rebuildPage()
            }])))
        }
        if rows.isEmpty { rows.append(row("No aliases yet", "Add one here, or type something that finds nothing and choose what it should open.")) }
        var out: [NSView] = [group(rows)]
        out.append(header("Modes"))
        out.append(group(Mode.allCases.map { m in row(m.title + " mode", control: keycaps(["⌘", m.digit])) }
            + [row("Clipboard history, from anywhere", host.prefs.clipboardOn ? (host.clipboardHotkeyOK ? nil : "Another app holds ⇧⌘V, so Launcher cannot use it.") : "Launcher holds ⇧⌘V only while the clipboard history is on (Privacy).", control: keycaps(["⇧", "⌘", "V"]))]
            + [row("Leader keys", "One key, then another. They are set in leader.txt in the data folder.", control: button("Open leader.txt") { [unowned self] in openLeaderFile() })]))
        let items = host.prefs.items
        func edit(_ mutate: @escaping (inout ItemPrefs) -> Void) { var n = host.prefs.items; mutate(&n); _ = host.setItems(n); panel.reload(); rebuildPage() }
        if !items.hotkeys.isEmpty {
            out.append(group(items.hotkeys.map { h in
                row(itemName(h.path), tilde(h.path), control: buttons([keycaps(h.hotkey.modifierSymbols + [h.hotkey.keyName]), button("Remove") { edit { $0.hotkeys.removeAll { x in x.path == h.path } } }]))
            }))
        }
        let marked = items.pinned.map { ($0, "Pinned to the top of results", "Unpin") } + items.hidden.map { ($0, "Hidden from results", "Show again") }
        if !marked.isEmpty {
            out.append(group(marked.map { m in
                row(itemName(m.0), m.1 + " · " + tilde(m.0), control: button(m.2) { edit { $0.pinned.removeAll { $0 == m.0 }; $0.hidden.removeAll { $0 == m.0 } } })
            }))
        }
        out.append(buttons([button("Add alias…") { [unowned self] in addAlias() }, button("Add hotkey…") { [unowned self] in addItemHotkey() }]))
        return out
    }

    func openLeaderFile() {
        _ = Leader.load(dir: host.dataDir)
        NSWorkspace.shared.open(URL(fileURLWithPath: host.dataDir + "/" + Leader.fileName))
    }

    /// Chooses an app, file or folder, then records the shortcut that opens it from anywhere.
    func addItemHotkey() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        open.message = "Choose the app, file or folder the shortcut should open"
        open.directoryURL = URL(fileURLWithPath: "/Applications")
        open.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK, let url = open.url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.recordShortcut { self.assignItemHotkey($0, to: url.path) } } }
        }
    }

    func assignItemHotkey(_ k: Hotkey, to path: String) {
        var next = host.prefs.items
        if k == host.prefs.hotkey { tell("\(k.text) already opens Launcher."); return }
        if let other = next.hotkeys.first(where: { $0.hotkey == k && $0.path != path }) { tell("\(k.text) already opens \(itemName(other.path))."); return }
        next.hotkeys.removeAll { $0.path == path }
        next.hotkeys.append(ItemHotkey(hotkey: k, path: path))
        if host.setItems(next) { rebuildPage(); tell("\(k.text) now opens \(itemName(path)).") } else { tell("\(k.text) is taken by another app.") }
    }

    func addAlias() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        open.message = "Choose the app, file or folder the alias should open"
        open.directoryURL = URL(fileURLWithPath: "/Applications")
        open.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK, let url = open.url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.askAlias(for: url.path) } }
        }
    }

    private func askAlias(for path: String) {
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.placeholderString = "alias"
        let alert = NSAlert()
        alert.messageText = "Alias for “\(itemName(path))”"
        alert.informativeText = "Typing the alias will find it first."
        alert.accessoryView = field
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        present(alert) { [unowned self] r in
            let a = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard r == .alertFirstButtonReturn, !a.isEmpty else { return }
            core.setAlias(a, path: path)
            panel.reload()
            rebuildPage()
            tell("Alias “\(a.lowercased())” → \(itemName(path)).")
        }
    }

    // MARK: Learning

    func learningPage() -> [NSView] {
        let p = host.prefs
        let l = core.learning()
        let keeps = Prefs.keepChoices
        var top: [NSView] = l.top.map { r in
            row(r.abbreviation, "\(itemName(r.path)) · chosen \(r.times) \(r.times == 1 ? "time" : "times")", control: button("Forget") { [unowned self] in
                core.forgetAbbreviation(r.abbreviation); panel.reload(); rebuildPage()
            })
        }
        if top.isEmpty { top = [row("Nothing learned yet", "Abbreviations you type and the item you then open appear here.")] }
        return [
            group([
                row("Learn from use", "Remember what you type and open, so it ranks first next time.", control: toggle(p.learn) { [unowned self] on in host.change { $0.learn = on } }),
                row("Keep history for", "Older abbreviations and counts are dropped.", control: popup(keeps.map(\.label), selected: keeps.firstIndex { $0.days == p.keepDays } ?? 3) { [unowned self] i in host.change { $0.keepDays = keeps[i].days } }),
            ]),
            header("What it knows"),
            group([
                row("Abbreviations remembered", control: label(l.abbreviations.formatted(), color: .secondaryLabelColor)),
                row("Items opened", control: label(l.launches.formatted(), color: .secondaryLabelColor)),
            ]),
            header("Most used abbreviations"),
            group(top),
            group([row("Forget everything…", "Erases abbreviations and counts. Aliases and settings stay.", control: button("Forget everything…", danger: true) { [unowned self] in confirmForget() })]),
        ]
    }

    /// Alert 3: Forget everything, with the real counts and the file it erases from.
    func confirmForget() {
        let l = core.learning()
        let alert = NSAlert()
        alert.messageText = "Forget everything?"
        alert.informativeText = "This deletes all learned abbreviations and usage counts (\(count(l.abbreviations, "abbreviation", "abbreviations")), \(count(l.launches, "launch", "launches"))) kept in \(tilde(host.dataDir + "/learned.bin")). Aliases and settings stay."
        alert.alertStyle = .warning
        let go = alert.addButton(withTitle: "Forget everything"); go.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            core.forgetLearning(); panel.reload(); rebuildPage(); tell("Learning erased.")
        }
    }

    // MARK: Themes

    func themesPage() -> [NSView] {
        let list = themes.list()
        themeIDs = list.map(\.id)
        let current = themes.load(themes.choice)
        let cards = list.map { themeCard($0, selected: $0.id == current.id) }
        var lines: [NSView] = []
        for i in stride(from: 0, to: cards.count, by: 3) {
            let s = NSStackView(views: Array(cards[i..<min(i + 3, cards.count)]))
            s.spacing = 10
            lines.append(s)
        }
        let grid = NSStackView(views: lines)
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 10
        let material = current.theme.material == "glass" ? "Liquid Glass" : "solid colours"
        return [
            grid,
            group([
                row("Current theme", "\(current.theme.name), drawn with \(material). Picking a theme shows it on the panel beside this window."),
                row("Open themes folder", tilde(themes.themesDir) + ". Add a theme as a .toml file.", control: button("Open themes folder") { [unowned self] in
                    try? FileManager.default.createDirectory(atPath: themes.themesDir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: themes.themesDir))
                }),
                row("Reload themes", "Picks up files added to or changed in the folder.", control: button("Reload themes") { [unowned self] in
                    let r = themes.load(themes.choice)
                    panel.apply(r.theme)
                    panel.themeWarning = core.warningLine(theme: r.warning)
                    rebuildPage()
                    tell(r.warning ?? "Themes reloaded.")
                })
            ]),
        ]
    }

    private func themeCard(_ info: ThemeInfo, selected: Bool) -> NSView {
        let t = themes.load(info.id).theme
        let card = NSView()
        card.wantsLayer = true
        card.layer?.cornerRadius = 10
        card.layer?.backgroundColor = Theme.color(t.colors.background).withAlphaComponent(1).cgColor
        card.layer?.borderWidth = selected ? 2.5 : 1
        card.layer?.borderColor = (selected ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        let name = label(t.name, size: 12, weight: .semibold, color: t.text)
        let kind = label(t.material == "glass" ? "Liquid Glass" : "Solid", size: 11, color: t.secondary)
        let pane = NSView()
        pane.wantsLayer = true
        pane.layer?.cornerRadius = 5
        pane.layer?.backgroundColor = Theme.color(t.colors.pane).cgColor
        let accent = NSView()
        accent.wantsLayer = true
        accent.layer?.cornerRadius = 4
        accent.layer?.backgroundColor = t.accent.cgColor
        for v in [pane, accent, name, kind] { v.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(v) }
        NSLayoutConstraint.activate([
            card.widthAnchor.constraint(equalToConstant: 168), card.heightAnchor.constraint(equalToConstant: 92),
            pane.topAnchor.constraint(equalTo: card.topAnchor, constant: 10), pane.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            pane.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10), pane.heightAnchor.constraint(equalToConstant: 30),
            accent.centerYAnchor.constraint(equalTo: pane.centerYAnchor), accent.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 8),
            accent.widthAnchor.constraint(equalToConstant: 40), accent.heightAnchor.constraint(equalToConstant: 8),
            name.topAnchor.constraint(equalTo: pane.bottomAnchor, constant: 8), name.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            name.trailingAnchor.constraint(lessThanOrEqualTo: card.trailingAnchor, constant: -10),
            kind.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 1), kind.leadingAnchor.constraint(equalTo: name.leadingAnchor),
        ])
        let h = Handler { [unowned self] _ in pickTheme(info.id) }
        handlers.append(h)
        let click = NSClickGestureRecognizer(target: h, action: #selector(Handler.fire(_:)))
        card.addGestureRecognizer(click)
        return card
    }

    /// Picks a theme: it is saved, and the panel opens beside this window to show it.
    func pickTheme(_ id: String) {
        let r = themes.load(id)
        themes.setChoice(id)
        host.change { _ in }
        panel.preview(r.theme, beside: window?.frame)
        panel.themeWarning = core.warningLine(theme: r.warning)
        if tab == .themes { rebuildPage() }
        tell(r.warning ?? "")
    }

    /// Picks a theme through its card's own action, for --settings-live.
    func debugPick(_ id: String) { pickTheme(id) }

    // MARK: Plugins

    func pluginsPage() -> [NSView] {
        let l = plugins.list
        let rows: [NSView] = l.plugins.map { p in
            var perms = p.permissions.isEmpty ? "No permissions" : "Can: " + p.permissions.map { $0 == "clipboard" ? "copy to the clipboard" : $0 }.joined(separator: ", ")
            if p.off { perms += " · turned off for this session" }
            return row("\(p.name)  \(p.version)", "\(p.origin == "built-in" ? "Built in" : "From the plugins folder: \(p.origin)") · \(perms)")
        }
        return [
            group(rows),
            header("Limits for every plugin"),
            group([
                row("Time per keystroke", "A plugin that takes longer is turned off for the session.", control: label("\(l.call_ms) ms", color: .secondaryLabelColor)),
                row("Memory per plugin", "A plugin that needs more is turned off for the session.", control: label("\(l.memory_mb) MB", color: .secondaryLabelColor)),
                row("Sandbox", "Plugins cannot read files, use the network or run programs."),
            ]),
            buttons([
                button("Install from file…") { [unowned self] in chooseHtmlPlugin() },
                button("Open plugins folder") { [unowned self] in
                    let dir = host.dataDir + "/plugins"
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: dir))
                },
            ]),
        ]
    }

    private func chooseHtmlPlugin() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = false
        open.message = "Choose a plugin folder (it holds plugin.toml and main.luau)"
        open.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK, let url = open.url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.confirmInstall(url) } }
        }
    }

    /// Alert 4: names what the plugin can do before it is copied in.
    func confirmInstall(_ folder: URL) {
        let alert = NSAlert()
        switch Plugins.inspect(folder.path) {
        case .failure(let e):
            alert.messageText = "This folder cannot be installed"
            alert.informativeText = e.message
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            present(alert) { _ in }
        case .success(let info):
            if plugins.list.plugins.contains(where: { $0.name == info.name }) {
                alert.messageText = "A plugin named “\(info.name)” is already installed"
                alert.informativeText = "Remove the old one from the plugins folder first."
                alert.addButton(withTitle: "OK")
                present(alert) { _ in }
                return
            }
            let can = info.permissions.isEmpty ? "It asks for no permissions." : "It can " + info.permissions.map { $0 == "clipboard" ? "copy results to the clipboard" : $0 }.joined(separator: ", ") + "."
            alert.messageText = "Install “\(info.name)” \(info.version)?"
            alert.informativeText = "\(can) It cannot read files, use the network or run programs, and it is turned off if it takes more than \(plugins.list.call_ms) ms or \(plugins.list.memory_mb) MB."
            alert.addButton(withTitle: "Install")
            alert.addButton(withTitle: "Cancel")
            present(alert) { [unowned self] r in
                guard r == .alertFirstButtonReturn else { return }
                install(folder, name: info.name)
            }
        }
    }

    private func install(_ folder: URL, name: String) {
        let root = host.dataDir + "/plugins"
        let dest = root + "/" + folder.lastPathComponent
        do {
            try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
            guard !FileManager.default.fileExists(atPath: dest) else { tell("A folder named \(folder.lastPathComponent) is already in the plugins folder."); return }
            try FileManager.default.copyItem(at: folder, to: URL(fileURLWithPath: dest))
        } catch {
            Log.shared.error("Plugin \(name) could not be installed: \(error)")
            tell("Could not install it: \(error.localizedDescription)")
            return
        }
        plugins.reload()
        panel.reloadPluginWarnings()
        rebuildPage()
        tell("Installed “\(name)”.")
    }

    // MARK: Index

    func indexPage() -> [NSView] {
        let p = host.prefs
        let status = Dictionary(core.indexStatus.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let roots = core.indexRoots
        var rows: [NSView] = roots.map { r in
            let detail: String
            switch status[r]?.access {
            case "denied": detail = "No access. Allow it in System Settings › Privacy & Security › Files & Folders."
            case "missing": detail = "This folder is not there."
            case .some: detail = count(status[r]!.files, "item", "items")
            case .none: detail = "Reading…"
            }
            return row(tilde(r), detail, control: button("Remove") { [unowned self] in
                host.change { $0.indexFolders = (($0.indexFolders ?? roots).filter { $0 != r }) }
                rebuildPage()
            })
        }
        if rows.isEmpty { rows = [row("No folders", "Add a folder to search its files and folders by name.")] }
        let total = status.values.reduce(0) { $0 + $1.files }
        return [
            group(rows),
            buttons([
                button("Add folder…") { [unowned self] in addFolder() },
                button("Rebuild index") { [unowned self] in host.rebuildIndex(); rebuildPage(); tell("Reading the folders again…") },
                button("Open System Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!) },
            ]),
            group([
                row("Ignore hidden files and folders", "Names that start with a dot are left out.", control: toggle(p.ignoreHidden) { [unowned self] on in host.change { $0.ignoreHidden = on } }),
                row("Index", "Only names are read, never what is inside a file.", control: label("\(count(total, "item", "items")) in \(count(roots.count, "folder", "folders"))", color: .secondaryLabelColor)),
            ]),
            header("When nothing matches"),
            group(fallbackRows(p)),
        ]
    }

    /// One row per fallback the list can offer: shown ones first in their order, with a switch and arrows to move them, then hidden ones;
    /// and the engine "Search the web" uses.
    func fallbackRows(_ p: Prefs) -> [NSView] {
        let hidden = Fallback.allCases.filter { !p.fallbacks.contains($0) }
        var rows: [NSView] = (p.fallbacks + hidden).map { f in
            let shown = p.fallbacks.firstIndex(of: f)
            @MainActor func move(_ symbol: String, _ label: String, by d: Int) -> NSButton {
                let b = button("") { [unowned self] in
                    host.change { n in
                        guard let i = n.fallbacks.firstIndex(of: f), n.fallbacks.indices.contains(i + d) else { return }
                        n.fallbacks.swapAt(i, i + d)
                    }
                    rebuildPage()
                }
                b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
                b.imagePosition = .imageOnly
                b.bezelStyle = .texturedRounded
                b.setAccessibilityLabel("\(label) \(f.label)")
                b.isEnabled = shown.map { $0 + d >= 0 && $0 + d < p.fallbacks.count } ?? false
                return b
            }
            let sw = toggle(shown != nil) { [unowned self] on in
                host.change { n in
                    if on { n.fallbacks.append(f) } else { n.fallbacks.removeAll { $0 == f } }
                }
                rebuildPage()
            }
            sw.setAccessibilityLabel("Show \(f.label) when nothing matches")
            return row(f.label, nil, control: buttons([move("chevron.up", "Move up", by: -1), move("chevron.down", "Move down", by: 1), sw]))
        }
        let engines = WebEngine.allCases
        let pick = popup(engines.map(\.label), selected: engines.firstIndex(of: p.webEngine) ?? 0) { [unowned self] i in host.change { $0.webEngine = engines[i] } }
        pick.setAccessibilityLabel("Web search engine")
        rows.append(row("Web search engine", "Search the web opens your default browser on this site.", control: pick))
        return rows
    }

    private func addFolder() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.message = "Choose folders whose file and folder names Launcher should search"
        open.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK else { return }
            let chosen = open.urls.map(\.path)
            host.change { p in
                var list = p.indexFolders ?? core.indexRoots
                for c in chosen where !list.contains(c) { list.append(c) }
                p.indexFolders = list
            }
            rebuildPage()
        }
    }

    // MARK: Privacy

    func clipboardAccessLabel(_ a: ClipboardAccess) -> String {
        switch a { case .off: return "Off"; case .ok: return "Allowed"; case .waiting: return "Waiting for you"; case .denied: return "Blocked" }
    }

    func clipboardAccessNote(_ a: ClipboardAccess) -> String {
        switch a {
        case .off: return "Asked of macOS only when the history is on. Under Paste from Other Apps, choose Allow for Launcher."
        case .ok: return "macOS lets Launcher read what other apps copy."
        case .waiting: return "Nothing is kept yet. Under Paste from Other Apps, choose Allow for Launcher; “Ask Every Time” would interrupt each copy."
        case .denied: return "macOS is blocking Launcher, so nothing is kept. Under Paste from Other Apps, choose Allow for Launcher."
        }
    }

    func privacyPage() -> [NSView] {
        let settings = { (anchor: String) in _ = NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!) }
        return [
            group([
                row("Everything stays on this Mac", "Launcher reads the names of files and folders under the folders you chose, never their contents, and, while the clipboard history is on, the text and pictures you copy. The only thing it uses the network for is looking for and downloading new versions of itself (About & updates, which you can turn off); nothing about you, your files or your use is sent."),
            ]),
            header("Clipboard history"),
            group([
                row("Keep a clipboard history", "Off until you turn it on. macOS then asks whether Launcher may read what other apps copy, and what you answer there leaves Launcher on Ask; nothing is kept until you set it to Allow under Paste from Other Apps (the button below opens it). Turning it off stops keeping new copies; what is kept stays until its time is up or you delete it.", control: toggle(host.prefs.clipboardOn) { [unowned self] on in host.change { $0.clipboardOn = on }; rebuildPage() }),
                row("Clipboard access", clipboardAccessNote(host.clipboardAccess), control: buttons([label(clipboardAccessLabel(host.clipboardAccess), color: .secondaryLabelColor), button("Open System Settings…") { settings("Privacy_Pasteboard") }])),
                row("Keep history for", "Text and pictures you copy, from any app, are kept on this Mac only. Pinned items stay. Copies marked secret or temporary are never kept.", control: segmented(ClipboardHistory.retentionChoices.map { $0 == 1 ? "1 day" : "\($0) days" }, selected: ClipboardHistory.retentionChoices.firstIndex(of: host.prefs.clipboardDays) ?? 1) { [unowned self] i in host.change { $0.clipboardDays = ClipboardHistory.retentionChoices[i] } }),
                row("Ignore password managers", "Leave out copies made while 1Password, Bitwarden, Keychain Access or Passwords is in front. A password manager in a browser is left out only when it marks its copies as secret.", control: toggle(host.prefs.ignorePasswordManagers) { [unowned self] on in host.change { $0.ignorePasswordManagers = on } }),
            ]),
            header("Permissions"),
            group([
                row("Accessibility", "Not needed for searching or opening. Only Paste uses it, to send ⌘V to the app in front; without it Paste only copies.", control: buttons([label(AXIsProcessTrusted() ? "Allowed" : "Not allowed", color: .secondaryLabelColor), button("Open System Settings…") { settings("Privacy_Accessibility") }])),
                row("Full Disk Access", "Needed only to search folders macOS protects, such as Mail.", control: buttons([label(FullDiskAccess.state, color: .secondaryLabelColor), button("Open System Settings…") { settings("Privacy_AllFiles") }])),
            ]),
            header("Your data"),
            group([
                row("What is stored", "Learned abbreviations and counts, your aliases, your clipboard history, these settings and your theme choice, in \(tilde(host.dataDir)). Nothing else.", control: button("Show what is stored") { [unowned self] in
                    try? FileManager.default.createDirectory(atPath: host.dataDir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: host.dataDir))
                }),
                row("Delete all data…", "Erases learned data, aliases, clipboard history, settings and the theme choice. Your plugins and theme files stay.", control: button("Delete all data…", danger: true) { [unowned self] in confirmDeleteAll() }),
            ]),
        ]
    }

    private func confirmDeleteAll() {
        let alert = NSAlert()
        alert.messageText = "Delete all data?"
        alert.informativeText = "This erases everything Launcher learned, your aliases, your clipboard history and your settings, and goes back to the default theme. Plugins and theme files you added stay."
        alert.alertStyle = .warning
        let go = alert.addButton(withTitle: "Delete all data"); go.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            host.deleteAllData(); rebuildPage(); tell("All data deleted.")
        }
    }

    // MARK: Advanced & diagnostics

    func advancedPage() -> [NSView] {
        let p = host.prefs
        let levels = LogLevel.allCases
        let configPath = Prefs.path(in: host.dataDir)
        func tile(_ caption: String) -> (NSView, NSTextField) {
            let v = label("—", size: 22, weight: .semibold)
            let s = NSStackView(views: [v, label(caption, size: 11, color: .secondaryLabelColor, wrap: true, width: 120)])
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = 2
            return (s, v)
        }
        let (t1, v1) = tile("hotkey → panel visible (p50)"), (t2, v2) = tile("same, slowest 1% (p99)"), (t3, v3) = tile("keystroke → results (p50)"), (t4, v4) = tile("memory in use")
        let tiles = NSStackView(views: [t1, t2, t3, t4])
        tiles.distribution = .fillEqually
        tiles.alignment = .top
        tiles.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        func ms(_ x: Double?) -> String { x.map { $0 < 10 ? String(format: "%.1f ms", $0) : String(format: "%.0f ms", $0) } ?? "—" }
        let refresh = { @MainActor () -> Void in
            let show = Metrics.shared.stats(.show), key = Metrics.shared.stats(.key)
            v1.stringValue = ms(show?.p50); v2.stringValue = ms(show?.p99); v3.stringValue = ms(key?.p50)
            v4.stringValue = String(format: "%.0f MB", Metrics.footprintMB)
        }
        refresh()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { refresh() } }
        return [
            group([tiles]),
            header("Logs and configuration"),
            group([
                row("Log level", "Logs stay in \(tilde(Log.directory)).", control: segmented(levels.map(\.rawValue), selected: levels.firstIndex(of: p.logLevel) ?? 1) { [unowned self] i in host.change { $0.logLevel = levels[i] } }),
                row("Configuration file", tilde(configPath)),
                row("Back up or share your settings", "Export writes a copy; Import reads one and applies it.", control: buttons([
                    button("Reveal") { [unowned self] in host.change { _ in }; NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: configPath)]) },
                    button("Export…") { [unowned self] in exportConfig() },
                    button("Import…") { [unowned self] in importConfig() },
                ])),
                row("Reset to defaults", "Keeps learned data and plugins.", control: button("Reset settings…", danger: true) { [unowned self] in confirmReset() }),
            ]),
        ]
    }

    private func exportConfig() {
        guard let w = window else { return }
        host.change { _ in }
        let save = NSSavePanel()
        save.nameFieldStringValue = "launcher-config.toml"
        save.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK, let url = save.url else { return }
            do {
                try? FileManager.default.removeItem(at: url)
                try FileManager.default.copyItem(atPath: Prefs.path(in: host.dataDir), toPath: url.path)
                tell("Exported to \(tilde(url.path)).")
            } catch { tell("Could not export: \(error.localizedDescription)") }
        }
    }

    private func importConfig() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        open.message = "Choose a Launcher configuration file (.toml)"
        open.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK, let url = open.url else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.importConfig(from: url.path) } }
        }
    }

    func importConfig(from path: String) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { tell("Could not read the file."); return }
        switch Prefs.parse(text) {
        case .success(let p):
            let note = host.importPrefs(p)
            rebuildPage()
            tell(note ?? "Imported \(tilde(path)).")
        case .failure(let f):
            let alert = NSAlert()
            alert.messageText = "This file cannot be imported"
            alert.informativeText = f.message + " Nothing was changed."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "OK")
            present(alert) { _ in }
        }
    }

    private func confirmReset() {
        let alert = NSAlert()
        alert.messageText = "Reset settings?"
        alert.informativeText = "Every setting goes back to its default, including the shortcut, the theme and the folders. Learned data, aliases and plugins stay."
        alert.alertStyle = .warning
        let go = alert.addButton(withTitle: "Reset settings"); go.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            host.resetSettings(); rebuildPage(); tell("Settings reset.")
        }
    }

    // MARK: About

    /// Whether the app's own signature is an Apple Developer ID one, read from the signature on disk.
    static func appleVerification() -> (verified: Bool, detail: String) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code else { return (false, "The app's signature could not be read.") }
        var devID: SecRequirement?
        SecRequirementCreateWithString("anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13]" as CFString, [], &devID)
        if let devID, SecStaticCodeCheckValidity(code, [], devID) == errSecSuccess { return (true, "Signed with an Apple Developer ID certificate.") }
        if SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess { return (false, "Signed on this Mac only, not by an Apple Developer ID.") }
        return (false, "This copy is not signed.")
    }

    func aboutPage() -> [NSView] {
        let info = Bundle.main.infoDictionary
        let version = (info?["CFBundleShortVersionString"] as? String).map { "Version \($0)" + ((info?["CFBundleVersion"] as? String).map { " (\($0))" } ?? "") } ?? "Development build"
        let v = Self.appleVerification()
        return [
            group([
                row("Launcher", version + ". Free and open source."),
                row("Verified by Apple", v.detail, control: label(v.verified ? "Yes" : "No", weight: .medium, color: v.verified ? .systemGreen : .secondaryLabelColor)),
                row("Licenses", "The libraries built into Launcher.", control: button("Licenses") { [unowned self] in showLicenses() }),
            ]),
        ] + updatesGroup()
    }

    /// Update controls, shown only in a build that knows where its updates come from, so no control is left without an effect.
    private func updatesGroup() -> [NSView] {
        guard host.updatesAvailable else {
            return [group([row("Updates", "This build has no update address, so it never uses the network. Install new versions from the website.")])]
        }
        let channels = UpdateChannel.allCases
        return [group([
            row("Check for updates", host.updateStatus, control: button("Check now") { [unowned self] in host.checkForUpdatesNow() }),
            row("Check automatically", "Looks once a day. Only the update list is requested; nothing about you or your files is sent.", control: toggle(host.prefs.checkForUpdates) { [unowned self] on in host.change { $0.checkForUpdates = on }; rebuildPage() }),
            row("Automatically download updates", host.prefs.checkForUpdates ? "A new version is downloaded, checked against Launcher's signature and kept ready; you choose when to restart." : "Turn on Check automatically first.", control: toggle(host.prefs.autoDownloadUpdates) { [unowned self] on in host.change { $0.autoDownloadUpdates = on } }),
            row("Channel", "Beta also offers versions still being tried.", control: popup(channels.map(\.rawValue), selected: channels.firstIndex(of: host.prefs.updateChannel) ?? 0) { [unowned self] i in host.change { $0.updateChannel = channels[i] } }),
        ])]
    }

    private func showLicenses() {
        let text = """
        Launcher is free and open source software.

        Libraries built into the app:
        • mlua and Luau (plugins): MIT
        • serde and serde_json: MIT or Apache-2.0
        • toml: MIT or Apache-2.0
        • postcard: MIT or Apache-2.0
        • crc32fast: MIT or Apache-2.0
        """
        let tv = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 130))
        tv.string = text
        tv.isEditable = false
        tv.font = .systemFont(ofSize: 12)
        tv.drawsBackground = false
        let sv = NSScrollView(frame: tv.frame)
        sv.documentView = tv
        sv.hasVerticalScroller = true
        let alert = NSAlert()
        alert.messageText = "Licenses"
        alert.accessoryView = sv
        alert.addButton(withTitle: "OK")
        present(alert) { _ in }
    }
}
