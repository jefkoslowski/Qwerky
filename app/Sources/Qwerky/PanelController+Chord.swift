import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// The ⌘K side panel.
@MainActor
extension PanelController {
    func toggleMenu(_ h: Hit) {
        if menu != nil { menu = nil; refresh(); return }
        // Under the pause the list may still be held back; the panel opens beside the list, so the list shows first.
        revealList()
        let mine = items.hotkeys.first { $0.path == h.path }
        let alias = core.aliases.first { $0.path == h.path }?.alias
        var rows = [MenuRow(act: .alias, title: "Set alias…", value: alias ?? "none", symbol: "tag")]
        rows.append(MenuRow(act: .shortcut, title: mine == nil ? "Assign hotkey" : "Change hotkey", value: mine?.hotkey.text ?? "none", symbol: "keyboard"))
        if mine != nil { rows.append(MenuRow(act: .removeShortcut, title: "Remove hotkey", value: "", symbol: "xmark.circle")) }
        let pinned = items.pinned.contains(h.path)
        rows.append(MenuRow(act: .pin, title: pinned ? "Unpin from top" : "Pin to top", value: pinned ? "on" : "off", symbol: pinned ? "pin.slash" : "pin"))
        rows.append(MenuRow(act: .hide, title: "Hide from results", value: "", symbol: "eye.slash"))
        rows.append(MenuRow(act: .forget, title: "Forget what was learned", value: field.stringValue, symbol: "trash", danger: true, separated: true))
        menuAll = rows
        menuFilter = ""
        side.filter.stringValue = ""
        menu = rows
        menuIdx = 0
        refresh()
        sideHoldsKeys = true
        panel.makeFirstResponder(side.filter)
    }

    /// The ⌘K rows whose names hold the typed letters in order.
    func filterMenu() {
        menu = menuFilter.isEmpty ? menuAll : menuAll.filter { ActionFilter.matches(menuFilter, $0.title) }
        menuIdx = 0
        refresh(animated: false)
    }

    func commit(_ next: ItemPrefs) -> Bool {
        guard onItems?(next) ?? true else { return false }
        items = next
        return true
    }

    func assignShortcut(_ k: Hotkey, to h: Hit) {
        var next = items
        if let other = next.hotkeys.first(where: { $0.hotkey == k && $0.path != h.path }) {
            notify("\(k.text) already opens \((other.path as NSString).lastPathComponent)", typed: "", path: h.path)
        } else {
            next.hotkeys.removeAll { $0.path == h.path }
            next.hotkeys.append(ItemHotkey(hotkey: k, path: h.path))
            notify(commit(next) ? "\(k.text) now opens \(h.name)" : "\(k.text) is taken by another app", typed: "", path: h.path)
        }
        refresh()
    }

    func runMenu(_ row: MenuRow) {
        guard let h = current else { return }
        menu = nil
        var next = items
        switch row.act {
        case .shortcut:
            recording = true
            recordingFor = h
            refresh()
        case .removeShortcut:
            next.hotkeys.removeAll { $0.path == h.path }
            _ = commit(next)
            notify("Removed the shortcut from \(h.name)", typed: "", path: h.path)
            refresh()
        case .alias:
            resetActionFilter()
            actionIdx = allActions(for: h).firstIndex { $0.act == .alias } ?? 0
            setFocus(2)
        case .pin:
            let wasPinned = next.pinned.contains(h.path)
            if let i = next.pinned.firstIndex(of: h.path) { next.pinned.remove(at: i) } else { next.pinned.append(h.path) }
            _ = commit(next)
            notify(wasPinned ? "Unpinned \(h.name)" : "Pinned \(h.name) to the top", typed: "", path: h.path)
            update(query: field.stringValue, keeping: h.path)
        case .hide:
            next.hidden.append(h.path)
            _ = commit(next)
            notify("Hid \(h.name) from results. Show it again in Settings › Keyboard", typed: "", path: h.path)
            update(query: field.stringValue)
        case .forget:
            confirming = .forget(h)
            refresh()
        }
    }

    func performConfirm() {
        guard let c = confirming else { return }
        confirming = nil
        switch c {
        case .quit(let hs):
            for h in hs { runningApp(h)?.terminate() }
            notify(hs.count == 1 ? "Quit \(hs[0].name)" : "Quit \(hs.count) apps", typed: "", path: hs[0].path)
            finish()
        case .trash(let hs):
            let name = hs.count == 1 ? hs[0].name : Chain.items(hs.count)
            // recycle keeps Finder's Put Back; the notice waits for the move so a failure is not reported as done.
            NSWorkspace.shared.recycle(hs.map { URL(fileURLWithPath: $0.path) }) { [weak self] _, error in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    self?.notify(error == nil ? "Moved \(name) to the Trash" : "Couldn’t move \(name) to the Trash", typed: "", path: hs[0].path)
                } }
            }
            finish()
        case .forget(let h):
            core.forgetItem(h.path)
            notify("Forgot what was learned about \(h.name)", typed: "", path: h.path)
            update(query: field.stringValue, keeping: h.path)
        case .clip(let key, let label):
            performClipDelete(key: key, label: label)
        }
    }

    /// The tile that was used gives a short press, then the panel closes; Reduce Motion and Animations Off close at once.
    func finish() {
        guard moves, panel.isVisible, !hiding else { hide(); return }
        pulsing = true
        panes[min(max(focus, 0), 2)].pulse()
        hideToken += 1
        let mine = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Shell.pulseDuration) { [weak self] in
            MainActor.assumeIsolated {
                // A show during the pulse owns the panel again.
                guard let self, self.hideToken == mine else { return }
                self.pulsing = false
                self.hide()
            }
        }
    }

    /// The typed words without the spaces around them.
    var words: String { field.stringValue.trimmingCharacters(in: .whitespaces) }

    /// What a search with no result offers: the fallbacks from Settings, in their order, once every search has answered.
    var fallbackRows: [Fallback] {
        guard mode == .search, results.isEmpty, levels.isEmpty, pendingAnswers == 0, pendingAlias == nil, !words.isEmpty else { return [] }
        return fallbacks
    }

    static func fallbackIcon(_ f: Fallback) -> NSImage? {
        let img = NSImage(systemSymbolName: f.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        img?.isTemplate = true
        return img
    }

    func runFallback(_ f: Fallback, words: String) {
        switch f {
        case .alias:
            // The alias is made once the person picks what it opens.
            pendingAlias = words
            field.stringValue = ""
            setPlaceholder(field, "What does “\(words)” open?")
            update(query: "")
        case .files:
            searchInsideFiles(words)
            notify("Searching inside files for “\(words)”", typed: "", path: "")
            hide()
        case .web:
            if let url = webEngine.url(for: words) { openURL(url) }
            notify("Searching the web for “\(words)”", typed: "", path: "")
            hide()
        }
    }

    func run() {
        if let m = menu {
            // A filter that matches nothing leaves Return with nothing to run, not the main panel's action.
            if m.indices.contains(menuIdx) { runMenu(m[menuIdx]) }
            return
        }
        if mode == .text { runText(); return }
        if mode == .clipboard { runClipboard(); return }
        if mode == .emoji { runEmoji(paste: false); return }
        if mode == .leader { return }
        let typed = field.stringValue
        if collecting, words.isEmpty || shownHit != nil { runMany(); return }
        if results.isEmpty, !typed.isEmpty, levels.isEmpty, pendingAnswers == 0, pendingAlias == nil {
            let rows = fallbackRows
            guard rows.indices.contains(fallbackIdx) else { return }
            runFallback(rows[fallbackIdx], words: words)
            return
        }
        guard results.indices.contains(sel) else { return }
        let hit = results[sel]
        if let alias = pendingAlias, !hit.isPlugin {
            core.setAlias(alias, path: hit.path)
            notify("Typing “\(alias.lowercased())” now opens \(hit.name)", typed: "", path: hit.path)
            finish()
            return
        }
        if hit.isPlugin {
            guard let text = hit.copy else { return }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            hide()
            return
        }
        let url = URL(fileURLWithPath: hit.path)
        guard actionList(for: shownHit).indices.contains(actionIdx) else { return }
        let act = actionNow.act
        if Self.needsTarget(act) && focus != 2 { setFocus(2); return }
        switch act {
        case .open:
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            openPath(hit.path)
            notify("Opened \(hit.name)", typed: typed, path: hit.path)
        case .openWith:
            guard openWithApps.indices.contains(owIdx) else { return }
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            NSWorkspace.shared.open([url], withApplicationAt: openWithApps[owIdx], configuration: NSWorkspace.OpenConfiguration())
            notify("Opened \(hit.name) with \(Self.appName(openWithApps[owIdx]))", typed: typed, path: hit.path)
        case .browse:
            setFocus(0)
            enterFolder()
            return
        case .show:
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            revealPath(hit.path)
            notify("Showed \(hit.name) in Finder", typed: typed, path: hit.path)
        case .copyPath:
            pasteboard.clearContents()
            pasteboard.setString(hit.path, forType: .string)
            notify("Copied the path of \(hit.name)", typed: "", path: hit.path)
        case .alias:
            let alias = aliasField.stringValue.trimmingCharacters(in: .whitespaces)
            guard !alias.isEmpty else { return }
            core.setAlias(alias, path: hit.path)
            notify("Typing “\(alias.lowercased())” now opens \(hit.name)", typed: "", path: hit.path)
        case .hide:
            runningApp(hit)?.hide()
            notify("Hid \(hit.name)", typed: "", path: hit.path)
        case .quit:
            confirming = .quit([hit])
            refresh()
            return
        case .trash:
            confirming = .trash([hit])
            refresh()
            return
        case .parent, .contents:
            chain(act, from: [hit])
            return
        case .copyText, .paste, .useSubject, .upper:
            return
        }
        finish()
    }

    /// Runs the chosen action on every item of the set (the held items and what is under the cursor).
    func runMany() {
        let items = subjectItems
        guard !items.isEmpty, actionList(for: shownHit).indices.contains(actionIdx) else { return }
        let n = Chain.items(items.count)
        switch actionNow.act {
        case .open:
            for h in items { openPath(h.path) }
            notify("Opened \(n)", typed: "", path: items[0].path)
        case .show:
            revealPaths(items.map(\.path))
            notify("Showed \(n) in Finder", typed: "", path: items[0].path)
        case .copyPath:
            pasteboard.clearContents()
            pasteboard.setString(Chain.pathsText(items), forType: .string)
            notify("Copied \(items.count == 1 ? "the path" : "\(items.count) paths")", typed: "", path: items[0].path)
        case .hide:
            for h in items { runningApp(h)?.hide() }
            notify("Hid \(items.count == 1 ? items[0].name : "\(items.count) apps")", typed: "", path: items[0].path)
        case .quit:
            confirming = .quit(items)
            refresh()
            return
        case .trash:
            confirming = .trash(items)
            refresh()
            return
        case .parent, .contents:
            chain(actionNow.act, from: items)
            return
        default:
            return
        }
        finish()
    }

    /// An action that returns items: they become the held set, the field is empty again and the next action runs on them.
    func chain(_ act: Act, from items: [Hit]) {
        let paths = act == .parent ? Chain.parents(of: items.map(\.path)) : Chain.contents(of: items.filter(\.isFolder).map(\.path))
        guard !paths.isEmpty else {
            notify(act == .parent ? "Nothing above \(Chain.items(items.count))" : "Nothing inside", typed: "", path: items.first?.path ?? "")
            return
        }
        held.replace(with: paths.map(Hit.item(at:)))
        heldChanged()
        field.stringValue = ""
        resetActionFilter()
        actionIdx = 0
        sel = 0
        setFocus(0)
        update(query: "")
    }

    /// The field's hint says another item is expected while items are held, and goes back to the mode's own words when none are.
    func heldChanged() {
        setPlaceholder(field, held.isEmpty ? (levels.isEmpty ? mode.placeholder : "filter this folder") : "add another…")
    }

    /// The comma: the item under the cursor (or a proxy's items) joins the held set and the field is ready for the next one.
    func commaTrick() -> Bool {
        guard mode == .search, focus == 0, menu == nil, confirming == nil, pendingAlias == nil, !recording, let h = shownHit, !h.isText else { return false }
        let add = h.isProxy ? (proxyCache[h.path] ?? []) : [h]
        guard !add.isEmpty else { return false }
        held.add(add)
        heldChanged()
        field.stringValue = ""
        resetActionFilter()
        actionIdx = 0
        update(query: "")
        scheduleReveal()
        return true
    }

    func loadProxy(_ h: Hit) {
        guard let p = ProxyObject(path: h.path), proxyCache[h.path] == nil, proxyLoading.insert(h.path).inserted else { return }
        let resolver = proxyResolver
        fileQueue.async { [weak self] in
            let found = resolver.items(p)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.proxyLoading.remove(h.path)
                self.proxyCache[h.path] = found
                self.refresh(animated: false)
            } }
        }
    }

    /// Only a command run from the main list is repeated at the next opening; one run inside a folder would reopen without that folder.
    func remember(_ typed: String, _ hit: Hit) {
        if levels.isEmpty { lastCommand = (typed, hit.path) }
    }

    /// Stands in for running a command, which would open the app; used by --pause-proof.
    func debugRemember(_ typed: String, path: String) { lastCommand = (typed, path) }

    /// "Opened Safari · “sfi” learned (3 uses)"; the learned part appears only when something was typed.
    func notify(_ text: String, typed: String, path: String) {
        var line = text
        if !typed.isEmpty {
            let n = core.uses(typed, path: path)
            line += " · “\(typed)” learned (\(n) \(n == 1 ? "use" : "uses"))"
        }
        toast.show(line, theme: theme, topCenter: NSPoint(x: drawnFrame.midX, y: drawnFrame.maxY))
    }
}
