import AppKit
import Carbon
import ServiceManagement

// The nine canvas Settings sections.
extension SettingsController {
    // MARK: 1. General

    func generalPage() -> [NSView] {
        let p = host.prefs
        let showInIdx: Int = p.showMenuIcon && p.showDockIcon ? 2 : p.showDockIcon ? 1 : p.showMenuIcon ? 0 : 3
        let sizes = PanelSize.allCases, places = AppearOn.allCases, modes = Mode.allCases
        let channels = UpdateChannel.allCases
        let updatesSub: String? = host.updatesAvailable ? nil : "This build has no update address, so it never checks for updates."
        return [
            header("Startup"),
            group([
                row("Open at login", "Start Qwerky when you sign in.", control: toggle(SMAppService.mainApp.status == .enabled, accessibility: "Open at login") { [unowned self] on in setLogin(on) }),
                row("Show Qwerky in", control: segmented(["Menu bar", "Dock", "Both", "Neither"], selected: showInIdx, accessibility: "Show Qwerky in") { [unowned self] i in
                    host.change {
                        $0.showMenuIcon = (i == 0 || i == 2)
                        $0.showDockIcon = (i == 1 || i == 2)
                    }
                    if i == 3 { tell("Press ⌘, in the panel or reopen Qwerky to open Settings.") } else { tell("") }
                }),
            ]),
            header("Panel"),
            group([
                row("Panel size", control: segmented(sizes.map(\.rawValue), selected: sizes.firstIndex(of: p.panelSize) ?? 1, accessibility: "Panel size") { [unowned self] i in host.change { $0.panelSize = sizes[i] } }),
                row("Appear on", control: segmented(places.map(\.rawValue), selected: places.firstIndex(of: p.appearOn) ?? 0, accessibility: "Appear on") { [unowned self] i in host.change { $0.appearOn = places[i] } }),
                row("Default mode", control: popup(modes.map(\.title), selected: modes.firstIndex(of: p.defaultMode) ?? 0, accessibility: "Default mode") { [unowned self] i in host.change { $0.defaultMode = modes[i] } }),
                row("Switch modes as you type", "A calculation opens Text; a colon or the word emoji opens Emoji.", control: toggle(p.switchModes, accessibility: "Switch modes as you type") { [unowned self] on in host.change { $0.switchModes = on } }),
                row("Reopen with the last command", "Search opens with what you last ran, ready for Return.", control: toggle(p.reopenLastCommand, accessibility: "Reopen with the last command") { [unowned self] on in host.change { $0.reopenLastCommand = on } }),
                row("Show results", control: segmented(["As you type", "After a pause"], selected: p.resultsAfterPause ? 1 : 0, accessibility: "Show results") { [unowned self] i in host.change { $0.resultsAfterPause = (i == 1) } }),
                row("Reset Position", "Puts the panel back in the centre of the screen.", control: button("Reset Position", accessibility: "Reset Position") { [unowned self] in host.resetPanelPosition() }),
            ]),
            header("Currency"),
            group([
                row("Live exchange rates", host.ratesNote, control: toggle(p.liveRates, accessibility: "Live exchange rates") { [unowned self] on in host.change { $0.liveRates = on } }),
            ]),
            header("Updates"),
            group([
                row("Check for updates automatically", updatesSub, control: toggle(p.checkForUpdates, accessibility: "Check for updates automatically") { [unowned self] on in host.change { $0.checkForUpdates = on } }),
                row("Channel", control: segmented(channels.map(\.rawValue), selected: channels.firstIndex(of: p.updateChannel) ?? 0, accessibility: "Update channel") { [unowned self] i in host.change { $0.updateChannel = channels[i] } }),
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

    // MARK: 2. Appearance

    func appearancePage() -> [NSView] {
        let p = host.prefs
        let list = themes.list()
        let current = host.effectiveTheme(nil)

        let preview: AppearancePreviewView
        if let existing = previewView {
            preview = existing
        } else {
            let fresh = AppearancePreviewView()
            fresh.apply(theme: current.theme, ringFollowsMode: p.ringFollowsMode, animate: false)
            previewView = fresh
            preview = fresh
        }

        let cards: [NSView] = list.map { info in
            let resolved = host.effectiveTheme(info.id)
            let kindText: String
            switch info.id {
            case "liquid": kindText = "Glass · default"
            case "daylight": kindText = "Glass · light"
            case "quicksilver-classic": kindText = "Bezel · solid"
            case "retro-phosphor": kindText = "CRT · solid"
            case "qwerky": kindText = "Glass · brand"
            default: kindText = resolved.theme.material == "glass" ? "Glass · custom" : "Solid · custom"
            }
            let h = Handler { [unowned self] _ in pickTheme(info.id) }
            handlers.append(h)
            return ThemeCardView(theme: resolved.theme, kindText: kindText, selected: info.id == current.id, target: h, action: #selector(Handler.fire(_:)))
        }
        var rows: [NSView] = []
        for i in stride(from: 0, to: cards.count, by: 5) {
            var slice = Array(cards[i..<min(i + 5, cards.count)])
            while slice.count < 5 { slice.append(NSView()) }
            let s = NSStackView(views: slice)
            s.distribution = .fillEqually
            s.spacing = 8
            rows.append(s)
        }
        let grid = NSStackView(views: rows)
        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 10
        for r in rows { r.widthAnchor.constraint(equalTo: grid.widthAnchor).isActive = true }

        let appearances = AppearanceChoice.allCases
        let materials = MaterialChoice.allCases
        let anims = AnimationsChoice.allCases
        return [
            preview,
            grid,
            group([
                row("Appearance", control: segmented(appearances.map(\.rawValue), selected: appearances.firstIndex(of: p.appearance) ?? 0, accessibility: "Appearance") { [unowned self] i in
                    host.change { $0.appearance = appearances[i] }
                    refreshAppearancePage()
                }),
                row("Material", "Solid is easier to read on busy wallpapers.", control: segmented(materials.map(\.rawValue), selected: materials.firstIndex(of: p.material) ?? 0, accessibility: "Material") { [unowned self] i in
                    host.change { $0.material = materials[i] }
                    refreshAppearancePage()
                }),
                row("Ring follows the mode's color", control: toggle(p.ringFollowsMode, accessibility: "Ring follows the mode's color") { [unowned self] on in
                    host.change { $0.ringFollowsMode = on }
                    refreshAppearancePreview()
                }),
                row("Animations", "Reduced uses short fades only. Follows Reduce Motion in System Settings.", control: segmented(anims.map(\.rawValue), selected: anims.firstIndex(of: p.animations) ?? 0, accessibility: "Animations") { [unowned self] i in
                    host.change { $0.animations = anims[i] }
                }),
            ]),
            group([
                row("Your themes", "Add a theme as a .toml file.", control: buttons([
                    button("Show in Finder") { [unowned self] in
                        try? FileManager.default.createDirectory(atPath: themes.themesDir, withIntermediateDirectories: true)
                        NSWorkspace.shared.open(URL(fileURLWithPath: themes.themesDir))
                    },
                    button("Reload") { [unowned self] in
                        let r = host.effectiveTheme(nil)
                        panel.apply(r.theme)
                        panel.themeWarning = core.warningLine(theme: r.warning)
                        refreshAppearancePage()
                        tell(r.warning ?? "Themes reloaded.")
                    },
                ])),
            ]),
        ]
    }

    private func refreshAppearancePreview() {
        let r = host.effectiveTheme(nil)
        previewView?.apply(theme: r.theme, ringFollowsMode: host.prefs.ringFollowsMode, animate: true)
    }

    /// Rebuilds the Appearance cards (so the Liquid swatch reflects Appearance/Material) and animates the kept preview once.
    func refreshAppearancePage() {
        guard tab == .appearance else { return }
        rebuildPage()
        refreshAppearancePreview()
    }

    /// Picks a theme: saves it, applies it to the panel, rebuilds card selection, and crossfades the live preview once over 250 ms.
    func pickTheme(_ id: String) {
        themes.setChoice(id)
        let r = host.effectiveTheme(id)
        host.change { _ in }
        panel.apply(r.theme)
        panel.themeWarning = core.warningLine(theme: r.warning)
        if tab == .appearance {
            rebuildPage()
            previewView?.apply(theme: r.theme, ringFollowsMode: host.prefs.ringFollowsMode, animate: true)
        }
        tell(r.warning ?? "")
    }

    /// Picks a theme through its card's own action, for proofs.
    func debugPick(_ id: String) { pickTheme(id) }

    // MARK: 3. Keyboard

    func keyboardPage() -> [NSView] {
        let p = host.prefs
        var globalRows: [NSView] = [
            row("Open Qwerky", control: buttons([
                keycaps(p.hotkey.modifierSymbols + [p.hotkey.keyName]),
                button("Record", accessibility: "Record Open Qwerky shortcut") { [unowned self] in recordShortcut { self.useShortcut($0) } },
            ])),
        ]
        if !host.hotkeyOK {
            globalRows.append(row("\(p.hotkey.text) is in use by another app", Widgets.spotlightHelp, control: button("Open Keyboard Settings…") {
                Widgets.openKeyboardSettings()
            }))
        }
        if spotlightIsOff() {
            globalRows.append(row("Spotlight's ⌘ Space shortcut", "Turned off. If Qwerky uses it, Qwerky moves to \(Hotkey.standard.text).", control: button("Give back to Spotlight") { [unowned self] in giveSpotlightBack() }))
        }
        let clipSub: String = p.clipboardOn
            ? (host.clipboardHotkeyOK ? "Only while the clipboard history is on." : "Another app holds \(p.clipboardHotkey.text), so Qwerky cannot use it.")
            : "Only while the clipboard history is on."
        globalRows.append(row("Clipboard history", clipSub, control: buttons([
            keycaps(p.clipboardHotkey.modifierSymbols + [p.clipboardHotkey.keyName]),
            button("Record", accessibility: "Record Clipboard history shortcut") { [unowned self] in recordShortcut { self.useClipboardShortcut($0) } },
        ])))

        var out: [NSView] = [
            header("Global"),
            group(globalRows),
            header("Leader keys"),
            leaderEditorCard(),
            header("Aliases"),
            aliasesCard(),
        ]

        let items = p.items
        func edit(_ mutate: @escaping (inout ItemPrefs) -> Void) { var n = host.prefs.items; mutate(&n); _ = host.setItems(n); panel.reload(); rebuildPage() }
        if !items.hotkeys.isEmpty {
            out.append(header("Item shortcuts"))
            out.append(group(items.hotkeys.map { h in
                row(itemName(h.path), tilde(h.path), control: buttons([
                    keycaps(h.hotkey.modifierSymbols + [h.hotkey.keyName]),
                    button("Remove", accessibility: "Remove shortcut for \(itemName(h.path))") { edit { $0.hotkeys.removeAll { x in x.path == h.path } } },
                ]))
            }))
        }
        let marked = items.pinned.map { ($0, "Pinned to the top of results", "Unpin") } + items.hidden.map { ($0, "Hidden from results", "Show again") }
        if !marked.isEmpty {
            out.append(header("Pinned and hidden"))
            out.append(group(marked.map { m in
                row(itemName(m.0), m.1 + " · " + tilde(m.0), control: button(m.2, accessibility: "\(m.2) \(itemName(m.0))") {
                    edit { $0.pinned.removeAll { $0 == m.0 }; $0.hidden.removeAll { $0 == m.0 } }
                })
            }))
        }
        return out
    }

    private func leaderEditorCard() -> NSView {
        let doc = Leader.Document.load(dir: host.dataDir)
        let roots = doc.roots
        var rows: [NSView] = []

        func kindDescription(_ node: LeaderNode) -> String {
            if node.isGroup { return "\(node.children.count) \(node.children.count == 1 ? "key" : "keys")" }
            guard let t = node.target else { return "" }
            if t.hasPrefix("http://") || t.hasPrefix("https://") { return "Open link" }
            if t.hasSuffix(".app") { return "Open app" }
            var isDir: ObjCBool = false
            let expanded = (t as NSString).expandingTildeInPath
            if FileManager.default.fileExists(atPath: expanded, isDirectory: &isDir), isDir.boolValue { return "Open folder" }
            return "Open file"
        }

        func appendNodes(_ nodes: [LeaderNode], parentKeys: [Character], depth: Int) {
            for (idx, node) in nodes.enumerated() {
                let path = parentKeys + [node.key]
                let pathKey = String(path)
                let isSelected = leaderSelected == path
                let cap = keycaps([String(node.key)])
                let titleText = node.isGroup ? "\(node.label)…" : node.label
                let title = label(titleText, size: 13, weight: node.isGroup ? .semibold : .regular)
                let spacer = NSView()
                spacer.setContentHuggingPriority(.init(1), for: .horizontal)
                let kind = label(kindDescription(node), size: 11.5, color: .secondaryLabelColor)

                let inner = NSStackView(views: [cap, title, spacer, kind])
                inner.orientation = .horizontal
                inner.alignment = .centerY
                inner.spacing = 10
                inner.edgeInsets = NSEdgeInsets(top: 8, left: CGFloat(14 + depth * 26), bottom: 8, right: 14)

                let rowView = LeaderRowView(
                    path: path,
                    parentKeys: parentKeys,
                    siblingIndex: idx,
                    isGroup: node.isGroup,
                    selected: isSelected,
                    content: inner,
                    onSelect: { [unowned self] in
                        self.leaderSelected = path
                        if node.isGroup {
                            if self.leaderExpanded.contains(pathKey) { self.leaderExpanded.remove(pathKey) } else { self.leaderExpanded.insert(pathKey) }
                        }
                        self.rebuildPage()
                    },
                    onRemove: { [unowned self] in
                        self.removeLeaderEntry(path: path)
                    },
                    onReorder: { [unowned self] parent, from, to in
                        self.reorderLeaderEntry(parentKeys: parent, from: from, to: to)
                    }
                )
                rowView.setAccessibilityElement(true)
                rowView.setAccessibilityRole(.row)
                rowView.setAccessibilityLabel("Leader key \(node.key), \(node.label), \(kindDescription(node))")
                rows.append(rowView)

                if node.isGroup && leaderExpanded.contains(pathKey) {
                    appendNodes(node.children, parentKeys: path, depth: depth + 1)
                }
            }
        }

        appendNodes(roots, parentKeys: [], depth: 0)
        if rows.isEmpty {
            rows.append(row("No Leader keys yet", "Add a key below to start your Leader tree."))
        }

        if leaderAdding {
            rows.append(leaderAddForm(roots: roots))
        }

        let addBtn = button("+ Add key", accessibility: "Add Leader key") { [unowned self] in
            self.leaderAdding.toggle()
            self.leaderInlineError = nil
            self.rebuildPage()
        }
        addBtn.isBordered = false
        addBtn.contentTintColor = .controlAccentColor
        addBtn.font = .systemFont(ofSize: 12.5, weight: .medium)
        let hint = label("Drag to reorder · ⌫ removes", size: 11, color: .secondaryLabelColor)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = NSStackView(views: [addBtn, spacer, hint])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        rows.append(footer)

        return group(rows)
    }

    private func leaderAddForm(roots: [LeaderNode]) -> NSView {
        let keyField = NSTextField(string: leaderDraftKey)
        keyField.placeholderString = "Key"
        keyField.setAccessibilityLabel("Leader key character")
        keyField.widthAnchor.constraint(equalToConstant: 44).isActive = true

        var groupChoices: [(title: String, keys: [Character])] = [("Top level", [])]
        func collectGroups(_ nodes: [LeaderNode], prefix: [Character]) {
            for n in nodes where n.isGroup {
                let p = prefix + [n.key]
                groupChoices.append(("\(String(p)) · \(n.label)", p))
                collectGroups(n.children, prefix: p)
            }
        }
        collectGroups(roots, prefix: [])
        let parentIdx = groupChoices.firstIndex { String($0.keys) == leaderDraftParent } ?? 0
        leaderDraftParent = String(groupChoices[parentIdx].keys)
        let parentPop = popup(groupChoices.map(\.title), selected: parentIdx, accessibility: "Leader group") { [unowned self] i in
            self.leaderDraftParent = String(groupChoices[i].keys)
        }

        let labelField = NSTextField(string: leaderDraftLabel)
        labelField.placeholderString = "Label (e.g. Safari)"
        labelField.setAccessibilityLabel("Leader key label")

        let targetField = NSTextField(string: leaderDraftTarget)
        targetField.placeholderString = "App, folder or URL (leave blank for a group)"
        targetField.setAccessibilityLabel("Leader key target")

        let saveBtn = button("Add", accessibility: "Save Leader key") { [unowned self] in
            let idx = parentPop.indexOfSelectedItem
            let parent = groupChoices.indices.contains(idx) ? groupChoices[idx].keys : []
            self.leaderDraftParent = String(parent)
            let targetText = targetField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            self.leaderDraftKey = keyField.stringValue
            self.leaderDraftLabel = labelField.stringValue
            self.leaderDraftTarget = targetField.stringValue
            _ = self.addLeaderEntry(parentKeys: parent, key: keyField.stringValue, label: labelField.stringValue, target: targetText.isEmpty ? nil : targetText)
        }
        let cancelBtn = button("Cancel", accessibility: "Cancel adding Leader key") { [unowned self] in
            self.leaderAdding = false
            self.leaderInlineError = nil
            self.rebuildPage()
        }

        let topRow = NSStackView(views: [keyField, parentPop, labelField])
        topRow.orientation = .horizontal
        topRow.spacing = 8
        let botRow = NSStackView(views: [targetField, saveBtn, cancelBtn])
        botRow.orientation = .horizontal
        botRow.spacing = 8

        var formRows: [NSView] = [topRow, botRow]
        if let err = leaderInlineError {
            formRows.append(label(err, size: 11.5, weight: .medium, color: .systemRed, wrap: true))
        }
        let form = NSStackView(views: formRows)
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8
        form.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        for v in formRows { v.widthAnchor.constraint(equalTo: form.widthAnchor, constant: -28).isActive = true }
        return form
    }

    @discardableResult
    func addLeaderEntry(parentKeys: [Character], key: String, label: String, target: String?) -> String? {
        var doc = Leader.Document.load(dir: host.dataDir)
        if let err = doc.add(parentKeys: parentKeys, key: key, label: label, target: target) {
            leaderInlineError = err
            leaderAdding = true
            rebuildPage()
            return err
        }
        doc.save(dir: host.dataDir)
        if !parentKeys.isEmpty { leaderExpanded.insert(String(parentKeys)) }
        leaderAdding = false
        leaderDraftKey = ""
        leaderDraftLabel = ""
        leaderDraftTarget = ""
        leaderInlineError = nil
        panel.reload()
        rebuildPage()
        tell("Saved to leader.txt.")
        return nil
    }

    func removeLeaderEntry(path: [Character]) {
        var doc = Leader.Document.load(dir: host.dataDir)
        doc.remove(path: path)
        doc.save(dir: host.dataDir)
        if leaderSelected == path { leaderSelected = nil }
        panel.reload()
        rebuildPage()
    }

    func reorderLeaderEntry(parentKeys: [Character], from: Int, to: Int) {
        var doc = Leader.Document.load(dir: host.dataDir)
        doc.move(parentKeys: parentKeys, from: from, to: to)
        doc.save(dir: host.dataDir)
        panel.reload()
        rebuildPage()
    }

    private func aliasesCard() -> NSView {
        let list = core.aliases
        var rows: [NSView] = list.map { a in
            let cap = keycaps([a.alias])
            let name = label(itemName(a.path), weight: .medium)
            let path = label(tilde(a.path), size: 11, color: .secondaryLabelColor)
            let texts = NSStackView(views: [name, path])
            texts.orientation = .vertical
            texts.alignment = .leading
            texts.spacing = 1
            let left = NSStackView(views: [cap, texts])
            left.orientation = .horizontal
            left.alignment = .centerY
            left.spacing = 10
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let rem = button("Remove", accessibility: "Remove alias \(a.alias)") { [unowned self] in
                core.removeAlias(a.alias); panel.reload(); rebuildPage()
            }
            let r = NSStackView(views: [left, spacer, rem])
            r.orientation = .horizontal
            r.alignment = .centerY
            r.spacing = 12
            r.edgeInsets = NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
            return r
        }
        if rows.isEmpty {
            rows.append(row("No aliases yet", "Add one here, or type something that finds nothing and choose what it should open."))
        }
        let addBtn = button("+ Add alias…", accessibility: "Add alias") { [unowned self] in addAlias() }
        addBtn.isBordered = false
        addBtn.contentTintColor = .controlAccentColor
        addBtn.font = .systemFont(ofSize: 12.5, weight: .medium)
        let addKeyBtn = button("Add item hotkey…", accessibility: "Add item hotkey") { [unowned self] in addItemHotkey() }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = NSStackView(views: [addBtn, spacer, addKeyBtn])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.edgeInsets = NSEdgeInsets(top: 8, left: 14, bottom: 8, right: 14)
        rows.append(footer)
        return group(rows)
    }

    /// Undoes Replace Spotlight. Qwerky leaves ⌘ Space first, so the two never hold it at once, and Spotlight's shortcut is only switched on once Qwerky has another.
    func giveSpotlightBack() {
        if host.prefs.hotkey == Hotkey.spotlight {
            let next = [Hotkey.standard, Hotkey.standard.alternative].first { host.setHotkey($0) }
            guard let next else {
                tell("Qwerky could not move off ⌘ Space. Record another shortcut first, then give it back.")
                return
            }
            guard giveBackSpotlight() else {
                _ = host.setHotkey(Hotkey.spotlight)
                tell("Could not turn Spotlight's shortcut back on. Turn it on in System Settings › Keyboard › Keyboard Shortcuts.")
                rebuildPage()
                return
            }
            tell("Spotlight has ⌘ Space again. Qwerky opens with \(next.text).")
        } else {
            guard giveBackSpotlight() else {
                tell("Could not turn Spotlight's shortcut back on. Turn it on in System Settings › Keyboard › Keyboard Shortcuts.")
                return
            }
            tell("Spotlight has ⌘ Space again.")
        }
        rebuildPage()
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
        alert.informativeText = host.hotkeyOK ? "Qwerky cannot use it, and your shortcut stays \(host.prefs.hotkey.text)." : "Qwerky cannot use it. Choose another shortcut."
        alert.addButton(withTitle: "Use \(alt.text) instead")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            if host.setHotkey(alt) { tell("Shortcut set to \(alt.text)."); rebuildPage() } else { tell("\(alt.text) is taken too. Record another shortcut.") }
        }
    }

    func useClipboardShortcut(_ k: Hotkey) {
        if k == host.prefs.clipboardHotkey && (!host.prefs.clipboardOn || host.clipboardHotkeyOK) {
            tell("\(k.text) is already your clipboard shortcut.")
            return
        }
        if k == host.prefs.hotkey {
            tell("\(k.text) already opens Qwerky.")
            return
        }
        if let other = host.prefs.items.hotkeys.first(where: { $0.hotkey == k }) {
            tell("\(k.text) already opens \(itemName(other.path)).")
            return
        }
        if host.setClipboardHotkey(k) {
            tell("Clipboard shortcut set to \(k.text).")
            rebuildPage()
            return
        }
        let alt = k.alternative
        let alert = NSAlert()
        alert.messageText = "“\(k.text)” is already used by another app"
        alert.informativeText = "Qwerky cannot use it, and your clipboard shortcut stays \(host.prefs.clipboardHotkey.text)."
        alert.addButton(withTitle: "Use \(alt.text) instead")
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            if host.setClipboardHotkey(alt) { tell("Clipboard shortcut set to \(alt.text)."); rebuildPage() }
            else { tell("\(alt.text) is taken too. Record another shortcut.") }
        }
    }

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
        if k == host.prefs.hotkey { tell("\(k.text) already opens Qwerky."); return }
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
        field.setAccessibilityLabel("Alias text")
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

    // MARK: 4. Search (Folders + Learning + When nothing matches)

    func searchPage() -> [NSView] {
        let p = host.prefs
        let idxStatus = Dictionary(core.indexStatus.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let roots = core.indexRoots
        var anyDenied = false
        var folderRows: [NSView] = roots.map { r in
            let detail: String
            switch idxStatus[r]?.access {
            case .denied:
                anyDenied = true
                detail = "No access. Allow it in System Settings › Privacy & Security › Files & Folders."
            case .missing: detail = "This folder is not there."
            case .some: detail = spacedCount(idxStatus[r]!.files, "item", "items")
            case .none: detail = "Reading…"
            }
            let displayName = (r as NSString).lastPathComponent.isEmpty ? tilde(r) : (r as NSString).lastPathComponent
            return row(displayName, detail, control: button("Remove", accessibility: "Remove folder \(displayName)") { [unowned self] in
                host.change { $0.indexFolders = (($0.indexFolders ?? roots).filter { $0 != r }) }
                rebuildPage()
            })
        }
        if folderRows.isEmpty { folderRows = [row("No folders", "Add a folder to search its files and folders by name.")] }

        let total = idxStatus.values.reduce(0) { $0 + $1.files }
        var leftBtns: [NSView] = [
            button("Add Folder…") { [unowned self] in addFolder() },
            button("Rebuild Index") { [unowned self] in host.rebuildIndex(); rebuildPage(); tell("Reading the folders again…") },
        ]
        if anyDenied {
            leftBtns.append(button("Open System Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!) })
        }
        let rightSummary: NSView
        if host.isRebuildingIndex {
            let spin = NSProgressIndicator()
            spin.style = .spinning
            spin.controlSize = .small
            spin.startAnimation(nil)
            rightSummary = buttons([spin, label("Rebuilding…", size: 11.5, color: .secondaryLabelColor)])
        } else {
            rightSummary = label("\(spacedCount(total, "item", "items")) · names only", size: 11.5, color: .secondaryLabelColor)
        }
        let fSpacer = NSView()
        fSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let folderFooter = NSStackView(views: [buttons(leftBtns), fSpacer, rightSummary])
        folderFooter.orientation = .horizontal
        folderFooter.alignment = .centerY
        folderFooter.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        folderRows.append(folderFooter)

        let l = core.learning()
        let keeps = Prefs.keepChoices
        let keepIdx = keeps.firstIndex { $0.days == p.keepDays } ?? -1
        let keepSub: String? = keepIdx == -1 ? "Currently set to \(p.keepDays) days in config.toml." : nil
        var learningRows: [NSView] = [
            row("Learn from what I open", "Abbreviations you type rank first next time.", control: toggle(p.learn, accessibility: "Learn from what I open") { [unowned self] on in host.change { $0.learn = on } }),
            row("Keep learned data", keepSub, control: segmented(keeps.map(\.label), selected: keepIdx, accessibility: "Keep learned data") { [unowned self] i in host.change { $0.keepDays = keeps[i].days }; rebuildPage() }),
        ]
        for r in l.top {
            learningRows.append(row("\(r.abbreviation) → \(itemName(r.path))", "chosen \(r.times) \(r.times == 1 ? "time" : "times")", control: button("Forget", accessibility: "Forget \(r.abbreviation)") { [unowned self] in
                core.forgetAbbreviation(r.abbreviation); panel.reload(); rebuildPage()
            }))
        }
        if l.top.isEmpty {
            learningRows.append(row("Nothing learned yet", "Abbreviations you type and the item you then open appear here."))
        }
        learningRows.append(row("Forget all learned data", "Erases abbreviations and counts. Aliases and settings stay.", control: button("Forget All…", danger: true, accessibility: "Forget all learned data") { [unowned self] in confirmForget() }))

        return [
            header("Folders"),
            group(folderRows),
            group([
                row("Ignore hidden files and folders", control: toggle(p.ignoreHidden, accessibility: "Ignore hidden files and folders") { [unowned self] on in host.change { $0.ignoreHidden = on } }),
            ]),
            header("Learning"),
            group(learningRows),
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
                let b = button("", accessibility: "\(label) \(f.label)") { [unowned self] in
                    host.change { n in
                        guard let i = n.fallbacks.firstIndex(of: f), n.fallbacks.indices.contains(i + d) else { return }
                        n.fallbacks.swapAt(i, i + d)
                    }
                    rebuildPage()
                }
                b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
                b.imagePosition = .imageOnly
                b.bezelStyle = .texturedRounded
                b.isEnabled = shown.map { $0 + d >= 0 && $0 + d < p.fallbacks.count } ?? false
                return b
            }
            let sw = toggle(shown != nil, accessibility: "Show \(f.label) when nothing matches") { [unowned self] on in
                host.change { n in
                    if on { n.fallbacks.append(f) } else { n.fallbacks.removeAll { $0 == f } }
                }
                rebuildPage()
            }
            return row(f.label, nil, control: buttons([move("chevron.up", "Move up", by: -1), move("chevron.down", "Move down", by: 1), sw]))
        }
        let engines = WebEngine.allCases
        let pick = popup(engines.map(\.label), selected: engines.firstIndex(of: p.webEngine) ?? 0, accessibility: "Web search engine") { [unowned self] i in host.change { $0.webEngine = engines[i] } }
        rows.append(row("Web search engine", "Search the web opens your default browser on this site.", control: pick))
        return rows
    }

    private func addFolder() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.message = "Choose folders whose file and folder names Qwerky should search"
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

    /// Alert 3: Forget All, with the real counts and the file it erases from.
    func confirmForget() {
        let l = core.learning()
        let alert = NSAlert()
        alert.messageText = "Forget all learned data?"
        alert.informativeText = "This deletes all learned abbreviations and usage counts (\(count(l.abbreviations, "abbreviation", "abbreviations")), \(count(l.launches, "launch", "launches"))) kept in \(tilde(host.dataDir + "/learned.bin")). Aliases and settings stay."
        alert.alertStyle = .warning
        let go = alert.addButton(withTitle: "Forget All"); go.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            core.forgetLearning(); panel.reload(); rebuildPage(); tell("Learning erased.")
        }
    }

    // MARK: 5. Clipboard

    func clipboardPage() -> [NSView] {
        let p = host.prefs
        return [
            group([
                row("Keep a clipboard history", control: toggle(p.clipboardOn, accessibility: "Keep a clipboard history") { [unowned self] on in
                    host.change { $0.clipboardOn = on }
                    rebuildPage()
                }),
                row("Keep copies for", control: segmented(ClipboardHistory.retentionChoices.map { $0 == 1 ? "1 day" : "\($0) days" }, selected: ClipboardHistory.retentionChoices.firstIndex(of: p.clipboardDays) ?? 1, accessibility: "Keep copies for") { [unowned self] i in
                    host.change { $0.clipboardDays = ClipboardHistory.retentionChoices[i] }
                }),
                row("Ignore password managers", "1Password, Bitwarden, Keychain Access and Passwords.", control: toggle(p.ignorePasswordManagers, accessibility: "Ignore password managers") { [unowned self] on in
                    host.change { $0.ignorePasswordManagers = on }
                }),
                row("Clear the history", control: button("Clear…", danger: true, accessibility: "Clear clipboard history") { [unowned self] in confirmClearClipboard() }),
            ]),
        ]
    }

    private func confirmClearClipboard() {
        let alert = NSAlert()
        alert.messageText = "Clear clipboard history?"
        alert.informativeText = "This erases every saved copy and image from Qwerky's clipboard history. Your current system clipboard stays."
        alert.alertStyle = .warning
        let go = alert.addButton(withTitle: "Clear History"); go.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            host.clearClipboardHistory()
            panel.reload()
            rebuildPage()
            tell("Clipboard history cleared.")
        }
    }

    // MARK: 6. Plugins

    func pluginsPage() -> [NSView] {
        let l = plugins.list
        let disabled = Set(host.prefs.disabledPlugins)
        let pluginRows: [NSView] = l.plugins.map { p in
            let (sym, badgeColor, desc): (String, NSColor, String) = {
                switch p.name {
                case "Calculator": return ("plus.forwardslash.minus", .systemOrange, "Built in · results in Text mode")
                case "Emoji": return ("face.smiling", .systemPink, "Built in · Emoji mode")
                case "Unit converter": return ("number", .systemTeal, "Built in · units and currencies")
                default:
                    let perms = p.permissions.isEmpty ? "No permissions" : "Can: " + p.permissions.map { $0 == "clipboard" ? "copy to clipboard" : $0 }.joined(separator: ", ")
                    return ("puzzlepiece.extension", .systemPurple, "v\(p.version) · \(perms)")
                }
            }()
            let subtitle = p.off ? desc + " · turned off for this session" : desc
            let badge = NSView()
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 7
            badge.layer?.cornerCurve = .continuous
            badge.layer?.backgroundColor = badgeColor.cgColor
            badge.translatesAutoresizingMaskIntoConstraints = false
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            let img = NSImageView(image: NSImage(systemSymbolName: sym, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage())
            img.contentTintColor = .white
            img.setAccessibilityElement(false)
            img.translatesAutoresizingMaskIntoConstraints = false
            badge.addSubview(img)
            NSLayoutConstraint.activate([
                badge.widthAnchor.constraint(equalToConstant: 28), badge.heightAnchor.constraint(equalToConstant: 28),
                img.centerXAnchor.constraint(equalTo: badge.centerXAnchor), img.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
            ])

            let texts = NSStackView(views: [label(p.name, weight: .medium), label(subtitle, size: 11, color: .secondaryLabelColor, wrap: true)])
            texts.orientation = .vertical
            texts.alignment = .leading
            texts.spacing = 2
            let left = NSStackView(views: [badge, texts])
            left.orientation = .horizontal
            left.alignment = .centerY
            left.spacing = 12
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let sw = toggle(!disabled.contains(p.name), accessibility: "Enable \(p.name) plugin") { [unowned self] on in
                host.change { prefs in
                    var set = Set(prefs.disabledPlugins)
                    if on { set.remove(p.name) } else { set.insert(p.name) }
                    prefs.disabledPlugins = set.sorted()
                }
            }
            let r = NSStackView(views: [left, spacer, sw])
            r.orientation = .horizontal
            r.alignment = .centerY
            r.spacing = 12
            r.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
            return r
        }

        let onLabel = label("On", size: 11.5, weight: .semibold, color: .systemGreen)
        let onPill = FillView(fill: NSColor.systemGreen.withAlphaComponent(0.18), radius: 10)
        onLabel.translatesAutoresizingMaskIntoConstraints = false
        onPill.addSubview(onLabel)
        NSLayoutConstraint.activate([
            onLabel.leadingAnchor.constraint(equalTo: onPill.leadingAnchor, constant: 10),
            onLabel.trailingAnchor.constraint(equalTo: onPill.trailingAnchor, constant: -10),
            onLabel.topAnchor.constraint(equalTo: onPill.topAnchor, constant: 3),
            onLabel.bottomAnchor.constraint(equalTo: onPill.bottomAnchor, constant: -3),
        ])

        return [
            group(pluginRows),
            header("Limits"),
            group([
                row("Time per keystroke", "A slower plugin is turned off for the session.", control: label("\(l.callMs) ms", size: 12.5, color: .secondaryLabelColor)),
                row("Memory per plugin", control: label("\(l.memoryMb) MB", size: 12.5, color: .secondaryLabelColor)),
                row("Sandbox", "Plugins cannot read files, use the network or run programs.", control: onPill),
            ]),
            buttons([
                button("Install from File…") { [unowned self] in choosePluginFolder() },
                button("Open Plugins Folder") { [unowned self] in
                    let dir = host.dataDir + "/plugins"
                    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: dir))
                },
            ]),
        ]
    }

    private func choosePluginFolder() {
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
            alert.informativeText = "\(can) It cannot read files, use the network or run programs, and it is turned off if it takes more than \(plugins.list.callMs) ms or \(plugins.list.memoryMb) MB."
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

    // MARK: 7. Privacy

    func privacyPage() -> [NSView] {
        let openSettings = { (anchor: String) in _ = NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!) }

        let note = NSTextField(wrappingLabelWithString: "")
        let attr = NSMutableAttributedString(string: "Everything stays on this Mac. ", attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold), .foregroundColor: NSColor.labelColor])
        attr.append(NSAttributedString(string: "Qwerky reads only names of files and folders you chose, and what you copy while the clipboard history is on. It contacts the network only to check for updates and, while Live exchange rates is on, to fetch exchange rates: one request for the whole table, with nothing you type.", attributes: [.font: NSFont.systemFont(ofSize: 12.5), .foregroundColor: NSColor.secondaryLabelColor]))
        note.attributedStringValue = attr
        let noteRow = NSStackView(views: [note])
        noteRow.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)

        func allowedBadge() -> NSView {
            let dot = NSView()
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 4
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            dot.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([dot.widthAnchor.constraint(equalToConstant: 8), dot.heightAnchor.constraint(equalToConstant: 8)])
            let s = NSStackView(views: [dot, label("Allowed", size: 12.5, weight: .medium, color: .systemGreen)])
            s.spacing = 6
            s.alignment = .centerY
            return s
        }

        let axControl: NSView = AXIsProcessTrusted()
            ? allowedBadge()
            : button("Allow…", accessibility: "Allow Accessibility") { openSettings("Privacy_Accessibility") }
        let fdaControl: NSView = FullDiskAccess.state == "Allowed"
            ? allowedBadge()
            : button("Allow…", accessibility: "Allow Full Disk Access") { openSettings("Privacy_AllFiles") }
        let clipControl: NSView = {
            switch host.clipboardAccess {
            case .ok: return allowedBadge()
            case .off: return label("Asked when history is on", size: 12, color: .secondaryLabelColor)
            case .waiting: return buttons([label("Waiting for you", size: 12, color: .secondaryLabelColor), button("Allow…", accessibility: "Allow Clipboard access") { openSettings("Privacy_Pasteboard") }])
            case .denied: return buttons([label("Blocked", size: 12, color: .systemRed), button("Allow…", accessibility: "Allow Clipboard access") { openSettings("Privacy_Pasteboard") }])
            }
        }()

        return [
            group([noteRow]),
            header("Permissions"),
            group([
                row("Accessibility", "Needed only to paste into the app in front.", control: axControl),
                row("Full Disk Access", "Optional. To search folders macOS protects, such as Mail.", control: fdaControl),
                row("Clipboard", control: clipControl),
            ]),
            header("Your data"),
            group([
                row("Show what is stored", control: button("Show in Finder") { [unowned self] in
                    try? FileManager.default.createDirectory(atPath: host.dataDir, withIntermediateDirectories: true)
                    NSWorkspace.shared.open(URL(fileURLWithPath: host.dataDir))
                }),
                row("Delete all data", "Learned data, aliases, history, saved exchange rates and settings. Plugins and themes stay.", control: button("Delete…", danger: true, accessibility: "Delete all data") { [unowned self] in confirmDeleteAll() }),
            ]),
        ]
    }

    private func confirmDeleteAll() {
        let alert = NSAlert()
        alert.messageText = "Delete all data?"
        alert.informativeText = "This erases everything Qwerky learned, your aliases, your clipboard history, saved exchange rates and your settings, and goes back to the default theme. Plugins and theme files you added stay."
        alert.alertStyle = .warning
        let go = alert.addButton(withTitle: "Delete all data"); go.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        present(alert) { [unowned self] r in
            guard r == .alertFirstButtonReturn else { return }
            host.deleteAllData(); rebuildPage(); tell("All data deleted.")
        }
    }

    // MARK: 8. Advanced

    func advancedPage() -> [NSView] {
        let p = host.prefs
        let levels = LogLevel.allCases
        let configPath = Prefs.path(in: host.dataDir)

        func metricCard(_ caption: String) -> (NSView, NSTextField) {
            let v = label("Not measured yet", size: 13, weight: .semibold, color: .secondaryLabelColor)
            let c = label(caption, size: 11, color: .secondaryLabelColor)
            let s = NSStackView(views: [v, c])
            s.orientation = .vertical
            s.alignment = .leading
            s.spacing = 4
            s.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
            let card = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.05), radius: 10, border: .separatorColor)
            s.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(s)
            NSLayoutConstraint.activate([
                s.topAnchor.constraint(equalTo: card.topAnchor), s.bottomAnchor.constraint(equalTo: card.bottomAnchor),
                s.leadingAnchor.constraint(equalTo: card.leadingAnchor), s.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            ])
            return (card, v)
        }

        let (c1, v1) = metricCard("hotkey → panel")
        let (c2, v2) = metricCard("keystroke → results")
        let (c3, v3) = metricCard("memory")
        let cards = NSStackView(views: [c1, c2, c3])
        cards.distribution = .fillEqually
        cards.alignment = .top
        cards.spacing = 10
        NSLayoutConstraint.activate([
            c3.heightAnchor.constraint(greaterThanOrEqualToConstant: 72),
            c1.heightAnchor.constraint(equalTo: c3.heightAnchor),
            c2.heightAnchor.constraint(equalTo: c3.heightAnchor),
        ])

        func setMetric(_ field: NSTextField, _ value: Double?) {
            if let x = value {
                field.stringValue = x < 10 ? String(format: "%.1f ms", x) : String(format: "%.0f ms", x)
                field.font = .systemFont(ofSize: 22, weight: .semibold)
                field.textColor = .labelColor
            } else {
                field.stringValue = "Not measured yet"
                field.font = .systemFont(ofSize: 13, weight: .semibold)
                field.textColor = .secondaryLabelColor
            }
        }
        let refresh = { @MainActor () -> Void in
            setMetric(v1, Metrics.shared.stats(.show)?.p50)
            setMetric(v2, Metrics.shared.stats(.key)?.p50)
            v3.stringValue = String(format: "%.0f MB", Metrics.footprintMB)
            v3.font = .systemFont(ofSize: 22, weight: .semibold)
            v3.textColor = .labelColor
        }
        refresh()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated { refresh() } }

        return [
            cards,
            group([
                row("Log level", "Logs stay in \(tilde(Log.directory)).", control: segmented(levels.map(\.rawValue), selected: levels.firstIndex(of: p.logLevel) ?? 1, accessibility: "Log level") { [unowned self] i in host.change { $0.logLevel = levels[i] } }),
                row("Configuration file", "config.toml", control: buttons([
                    button("Reveal") { [unowned self] in host.change { _ in }; NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: configPath)]) },
                    button("Export…") { [unowned self] in exportConfig() },
                    button("Import…") { [unowned self] in importConfig() },
                ])),
                row("Reset to defaults", "Keeps learned data and plugins.", control: button("Reset…", accessibility: "Reset settings to defaults") { [unowned self] in confirmReset() }),
            ]),
        ]
    }

    private func exportConfig() {
        guard let w = window else { return }
        host.change { _ in }
        let save = NSSavePanel()
        save.nameFieldStringValue = "qwerky-config.toml"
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
        open.message = "Choose a Qwerky configuration file (.toml)"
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

    // MARK: 9. About

    /// Whether the app's own signature is an Apple Developer ID one, read from the signature on disk.
    static func appleVerification() -> (verified: Bool, detail: String) {
        guard let code = CodeSigning.staticCode(at: Bundle.main.bundleURL) else { return (false, "The app's signature could not be read.") }
        return (CodeSigning.hasDeveloperID(code), CodeSigning.aboutLine(for: code))
    }

    func aboutPage() -> [NSView] {
        let info = Bundle.main.infoDictionary
        let ver = (info?["CFBundleShortVersionString"] as? String) ?? "Unknown"
        let v = Self.appleVerification()

        let iconView = NSImageView(image: NSApp.applicationIconImage ?? NSImage())
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.setAccessibilityLabel("Qwerky icon")
        iconView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([iconView.widthAnchor.constraint(equalToConstant: 96), iconView.heightAnchor.constraint(equalToConstant: 96)])

        let logotype = QwerkyLogotypeView()
        let heritage = label("Quicksilver, but qwerky.", size: 13, color: .secondaryLabelColor)
        DispatchQueue.main.async { logotype.typeIn() }

        let versionLine = label("Version \(ver) · free and open source", size: 12, color: .secondaryLabelColor)
        let signLine = label(v.detail, size: 12, color: .secondaryLabelColor)

        let checkBtn = button("Check for Updates") { [unowned self] in
            if host.updatesAvailable { host.checkForUpdatesNow() }
            else { tell("This build has no update address, so it never checks for updates.") }
        }
        let licBtn = button("Licenses") { [unowned self] in showLicenses() }
        let supportBtn = button("Support Qwerky…") { [unowned self] in host.showSupport() }
        let btns = buttons([checkBtn, licBtn, supportBtn])

        var centerItems: [NSView] = [iconView, logotype, heritage, versionLine, signLine, btns]
        if host.updatesAvailable && !host.updateStatus.isEmpty {
            centerItems.append(label(host.updateStatus, size: 11.5, color: .secondaryLabelColor))
        }
        let centerStack = NSStackView(views: centerItems)
        centerStack.orientation = .vertical
        centerStack.alignment = .centerX
        centerStack.spacing = 6
        centerStack.setCustomSpacing(10, after: iconView)
        centerStack.setCustomSpacing(10, after: logotype)
        centerStack.setCustomSpacing(14, after: heritage)
        centerStack.setCustomSpacing(14, after: signLine)
        centerStack.edgeInsets = NSEdgeInsets(top: 32, left: 0, bottom: 24, right: 0)
        return [centerStack]
    }

    private func showLicenses() {
        let summary = NSTextField(wrappingLabelWithString: """
        Qwerky is free software: you can share and change it under the GNU General Public License, version 3 or any later version. It comes with no warranty.

        Copyright © 2026 Jeferson Koslowski
        Source code: github.com/jefkoslowski/Qwerky
        """)
        summary.font = .systemFont(ofSize: 12)
        summary.isSelectable = true

        // The GPL asks that every copy of Qwerky come with its text, so scripts/build.sh puts the repository's LICENSE in the app.
        let license = Bundle.main.url(forResource: "LICENSE", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "This copy of Qwerky is missing LICENSE.txt, the text of the GNU General Public License, version 3. The source code at github.com/jefkoslowski/Qwerky has it."
        // scripts/gen-notices.sh writes the notices from what the core links, and scripts/build.sh puts them in the app.
        let notices = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            ?? "This copy of Qwerky is missing ThirdPartyNotices.txt, the license notices of the libraries built into it. The source code at github.com/jefkoslowski/Qwerky has them."
        let texts = [(text: license, label: "Qwerky's license, the GNU General Public License, version 3"),
                     (text: notices, label: "Licenses of the libraries built into Qwerky")]
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        // Both texts come hard-wrapped at 80 columns or fewer, so the box is 80 columns wide and they keep their own line breaks.
        let column = ("0" as NSString).size(withAttributes: [.font: mono]).width
        let padding = NSTextContainer().lineFragmentPadding
        let textWidth = ceil(column * 80 + padding * 2)
        // An overlay scroller draws over the box's right edge; this much room past the 80th column keeps it off the text.
        let scrollerRoom = NSScroller.scrollerWidth(for: .regular, scrollerStyle: .overlay)

        let switcher = NSSegmentedControl(labels: ["Qwerky", "Libraries"], trackingMode: .selectOne, target: nil, action: nil)
        switcher.selectedSegment = 0
        switcher.setAccessibilityLabel("Whose license to show")
        switcher.sizeToFit()
        let gap: CGFloat = 12
        // The switcher and the box share 270 points, which keeps the sheet, with its shadow, inside the Settings window.
        let content = NSSize(width: textWidth + scrollerRoom, height: 270 - switcher.frame.height - gap)
        let frame = NSScrollView.frameSize(forContentSize: content, horizontalScrollerClass: nil, verticalScrollerClass: NSScroller.self,
                                           borderType: .noBorder, controlSize: .regular, scrollerStyle: NSScroller.preferredScrollerStyle)
        // One box per text, shown in turn, so each keeps its place when a person switches away and back.
        let boxes = texts.map { text, label in
            // TextKit 1, because TextKit 2 estimates the height of text it has not drawn (about a tenth too tall for these notices) and the scroller would be wrong.
            let tv = ReadingTextView(usingTextLayoutManager: false)
            tv.font = mono
            tv.isEditable = false
            tv.drawsBackground = false
            // No side inset: the line fragment padding alone keeps the text off the box's edge, and lines it up with the summary above.
            tv.textContainerInset = NSSize(width: 0, height: 6)
            tv.setAccessibilityLabel(label)
            let sv = NSScrollView(frame: NSRect(origin: .zero, size: frame))
            sv.hasVerticalScroller = true
            sv.automaticallyAdjustsContentInsets = false
            tv.frame = NSRect(origin: .zero, size: sv.contentSize)
            tv.minSize = NSSize(width: 0, height: sv.contentSize.height)
            tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            tv.isVerticallyResizable = true
            tv.isHorizontallyResizable = false
            tv.autoresizingMask = [.width]
            tv.textContainer?.widthTracksTextView = false
            tv.textContainer?.containerSize = NSSize(width: textWidth, height: CGFloat.greatestFiniteMagnitude)
            sv.documentView = tv
            tv.string = text
            // Laid out whole now, the box opens with its scroller at its final size instead of resizing as layout catches up.
            if let lm = tv.layoutManager, let tc = tv.textContainer { lm.ensureLayout(for: tc) }
            tv.sizeToFit()
            return sv
        }
        func show(_ i: Int) { for (n, b) in boxes.enumerated() { b.isHidden = n != i } }
        show(0)
        // Not in `handlers`: the page drops those when it rebuilds, as it does on an appearance change while the sheet is up.
        let pick = Handler { _ in show(switcher.selectedSegment) }
        switcher.target = pick
        switcher.action = #selector(Handler.fire(_:))

        // A label draws its text 2 points inside its frame; this frame puts its text over the box's 80 columns, edge to edge.
        let summaryWidth = textWidth - padding * 2 + 4
        summary.preferredMaxLayoutWidth = summaryWidth
        let summaryHeight = ceil(summary.fittingSize.height)
        let switcherY = frame.height + gap
        let summaryY = switcherY + switcher.frame.height + gap
        let box = NSView(frame: NSRect(x: 0, y: 0, width: frame.width, height: summaryY + summaryHeight))
        summary.frame = NSRect(x: padding - 2, y: summaryY, width: summaryWidth, height: summaryHeight)
        switcher.setFrameOrigin(NSPoint(x: round((frame.width - switcher.frame.width) / 2), y: switcherY))
        box.addSubview(summary)
        box.addSubview(switcher)
        boxes.forEach(box.addSubview)

        let alert = NSAlert()
        alert.messageText = "Licenses"
        alert.accessoryView = box
        alert.addButton(withTitle: "OK")
        present(alert) { _ in withExtendedLifetime(pick) {} }
    }
}

/// A read-only text box that keyboard focus passes over. AppKit's focus system scrolls a focused view into sight, which for text many
/// times taller than its box lands on its middle, both when the sheet opens and on Tab. Clicking still selects text to copy.
private final class ReadingTextView: NSTextView {
    override var canBecomeKeyView: Bool { false }
}
