import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Turning the typed query into results and drawing the surfaces from the current state.
@MainActor
extension PanelController {
    /// Core results show at once; plugin results are appended when they arrive, never holding the list up.
    /// `waitForPlugins` makes that arrival synchronous, for snapshots.
    func update(query: String, waitForPlugins: Bool = false, keeping: String? = nil) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { if !waitForPlugins { Metrics.shared.record(.key, since: t0) } }
        self.keeping = keeping
        generation += 1
        let gen = generation
        latest.set(gen)
        // A file search still running for the previous text stops at its next check instead of finishing a list nobody reads.
        core.cancelSearch()
        pendingAnswers = 0
        scroll = 0
        fallbackIdx = 0
        pluginHits = []
        if query.isEmpty { resetReveal() }
        switch mode {
        case .text: updateText(query, generation: gen, waitForPlugins: waitForPlugins); return
        case .emoji: emojiItems = EmojiCatalog.search(modeAuto ? ModeGuess.emojiQuery(query) : query, dir: leaderDir); emojiSel = 0; refresh(); return
        case .leader: refresh(); return
        case .clipboard: loadClipboard(query: query, keeping: keeping); refresh(); return
        case .search: break
        }
        if let dir = levels.last?.dir {
            // Until the folder is read the rows stay as they are, and nothing says the folder is empty.
            if browseReady {
                coreHits = core.browse(dir, query: query)
                results = coreHits
                sel = keeping == nil ? 0 : selection(in: results)
                refresh()
            }
            return
        }
        guard !query.isEmpty else {
            coreHits = suggestions()
            results = coreHits
            sel = 0
            refresh()
            return
        }
        if waitForPlugins {
            coreHits = withProxies(shape(core.searchAll(query)), query)
            results = coreHits
            sel = selection(in: results)
            refresh()
            append(plugins.search(query), generation: gen)
            return
        }
        // Apps answer now; the file search and the plugins join when they are done. File rows already on screen that still match stay until
        // then, so a name no app matches does not empty the list and shrink the panel between two keys.
        let apps = core.search(query)
        let appPaths = Set(apps.map(\.path))
        coreHits = withProxies(shape(apps + coreHits.filter { $0.kind != "app" && !$0.isProxy && !appPaths.contains($0.path) && ActionFilter.matches(query, $0.name) }), query)
        results = coreHits
        sel = selection(in: results)
        pendingAnswers = 2
        refresh()
        let core = self.core
        let plugins = self.plugins
        let latest = self.latest
        fileQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let hits = core.searchAll(query)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appendFiles(hits, generation: gen) } }
        }
        pluginQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let answer = plugins.search(query)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(answer, generation: gen) } }
        }
    }

    /// Text mode: currency, time zones and text changes answer at once; sums and units come from the plugins a moment later.
    func updateText(_ query: String, generation gen: Int, waitForPlugins: Bool) {
        let q = query.trimmingCharacters(in: .whitespaces)
        if TextEngine.isCurrencyQuery(q) { rates?.refreshIfNeeded() }
        coreHits = q.isEmpty ? [] : TextEngine.quick(q, now: rates?.clock.now ?? Date(), local: rates?.clock.zone ?? .current, rates: rates?.book ?? .builtInOnly).map { Hit(name: $0.title, path: "", score: 0, reason: "text", subtitle: $0.detail, copy: $0.copy) }
        results = coreHits
        sel = 0
        textAlsoSel = nil
        textAlso = results.first.map { TextEngine.alsoUnderstood(for: $0) } ?? []
        guard !q.isEmpty else { refresh(); return }
        if waitForPlugins {
            refresh()
            append(plugins.search(q), generation: gen)
            return
        }
        pendingAnswers = 1
        refresh()
        let plugins = self.plugins
        let latest = self.latest
        pluginQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let answer = plugins.search(q)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(answer, generation: gen) } }
        }
    }

    /// A fetch of exchange rates ended: the conversion on the tile is worked out again, in place, with the table it left.
    func ratesChanged() {
        guard mode == .text else { return }
        let q = words.trimmingCharacters(in: .whitespaces)
        guard TextEngine.isCurrencyQuery(q) else { return }
        let fresh = TextEngine.quick(q, now: rates?.clock.now ?? Date(), local: rates?.clock.zone ?? .current, rates: rates?.book ?? .builtInOnly).map { Hit(name: $0.title, path: "", score: 0, reason: "text", subtitle: $0.detail, copy: $0.copy) }
        guard !fresh.isEmpty else { return }
        coreHits = fresh
        results = coreHits + pluginHits
        textAlso = TextEngine.alsoUnderstood(for: results[0])
        refresh()
    }

    /// Proxy objects whose name the typed words start come after the apps and files.
    func withProxies(_ hits: [Hit], _ query: String) -> [Hit] {
        hits.filter { !$0.isProxy } + ProxyObject.matching(query).map(\.hit)
    }

    func selection(in list: [Hit]) -> Int {
        keeping.flatMap { p in list.firstIndex { $0.path == p } } ?? 0
    }

    /// The file search answered: its list replaces the apps-only one, and the highlight stays on the row the person moved to.
    func appendFiles(_ hits: [Hit], generation gen: Int) {
        guard gen == generation else { return }
        pendingAnswers -= 1
        let keep = (sel > 0 && results.indices.contains(sel) ? results[sel].path : nil) ?? keeping
        coreHits = withProxies(shape(hits), words)
        results = coreHits + pluginHits
        sel = keep.flatMap { p in results.firstIndex { $0.path == p } } ?? 0
        refresh()
    }

    func append(_ answer: PluginAnswer, generation gen: Int) {
        // A plugin turned off by a superseded search must still be reported, but its rows are stale.
        pluginWarnings.append(contentsOf: answer.warnings)
        let current = gen == generation
        let wasPending = current && pendingAnswers > 0
        if current { pendingAnswers = max(pendingAnswers - 1, 0) }
        guard current && !answer.hits.isEmpty || !answer.warnings.isEmpty || wasPending && results.isEmpty else { return }
        if current {
            // Text mode shows the sum and unit answers as its own rows; the emoji plugin belongs to Search.
            pluginHits = mode == .text
                ? answer.hits.filter { $0.subtitle?.hasPrefix("Emoji") != true }.map { Hit(name: $0.name, path: "", score: 0, reason: "text", subtitle: $0.subtitle, copy: $0.copy) }
                : answer.hits
            results = coreHits + pluginHits
            if mode == .text { textAlso = results.first.map { TextEngine.alsoUnderstood(for: $0) } ?? [] }
        }
        refresh()
    }

    /// Apps show their own icon. Files and folders show their type's icon, one per extension, so a long list of results stays light.
    /// An icon that is not cached yet comes back as a blank of the same size and arrives through `iconsArrived`.
    func icon(_ h: Hit) -> (image: NSImage, key: String) {
        let key: String
        let render: IconCache.Render
        switch h.kind {
        case "file":
            let ext = (h.path as NSString).pathExtension.lowercased()
            key = "ext:" + ext
            render = { IconCache.small(NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)) }
        case "folder":
            key = "folder"
            render = { IconCache.small(NSWorkspace.shared.icon(for: .folder)) }
        default:
            let path = h.path
            key = path
            render = { IconCache.small(NSWorkspace.shared.icon(forFile: path)) }
        }
        return (icons.icon(key, render: render), key)
    }

    /// The icon of the app or file at `path`, for the Open with list and its Target tile.
    func pathIcon(_ path: String) -> (image: NSImage, key: String) {
        (icons.icon(path) { IconCache.small(NSWorkspace.shared.icon(forFile: path)) }, path)
    }

    /// Puts icons that finished loading into the rows and tiles that asked for them; nothing else in the panel is redrawn.
    func iconsArrived(_ keys: Set<String>) {
        for case let r as RowView in listStack.arrangedSubviews {
            if let k = r.iconKey, keys.contains(k), let i = icons.image(k) { r.setIcon(i) }
        }
        for (pane, key) in zip(panes, tileIconKeys) {
            if let key, keys.contains(key), let i = icons.image(key) { pane.swapIcon(i) }
        }
    }

    var subject: String { field.stringValue }
    var subjectHint: String { field.placeholderAttributedString?.string ?? "" }
    /// Search with a query typed and the pause not over: the panes show, the list waits. Folders, aliases and the empty-result rows are never held.
    var listHeld: Bool { mode == .search && listPause > 0 && !listRevealed && !field.stringValue.isEmpty && levels.isEmpty && pendingAlias == nil }

    /// Draws the list now (↓, ↑, Tab, or the pause ending) and keeps it drawn for the rest of this query session.
    func revealList() {
        revealToken += 1
        guard !listRevealed else { return }
        listRevealed = true
        // No results is never held, so its rows may already be on screen when the pause ends. Fading them in from 0 would blink them out, and
        // refreshing without animation would snap a tray glide still running; only a list the pause kept hidden fades in.
        let drawn = listWasShown
        refresh(animated: drawn)
        if panel.isVisible && listPause > 0 && !drawn { fadeListIn() }
    }

    /// Restarts the wait after a key; the list appears `listPause` after the last one.
    func scheduleReveal() {
        revealToken += 1
        guard listHeld else { return }
        let mine = revealToken
        DispatchQueue.main.asyncAfter(deadline: .now() + listPause) { [weak self] in
            MainActor.assumeIsolated { if let self, self.revealToken == mine { self.revealList() } }
        }
    }

    func resetReveal() { revealToken += 1; listRevealed = false }

    /// The list settles in over 90 ms; Reduce Motion and snapshots draw it at once.
    func fadeListIn() {
        guard moves else { return }
        for v in [listStack as NSView] + (listHost.map { [$0] } ?? []) {
            v.wantsLayer = true
            guard let layer = v.layer else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.09
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "reveal")
        }
    }

    func refresh(animated: Bool = true) {
        let hasQuery = !field.stringValue.isEmpty
        let browsing = !levels.isEmpty
        let leading = mode == .leader || mode == .emoji || mode == .clipboard
        let hit = !leading && (hasQuery || browsing) && results.indices.contains(sel) ? results[sel] : nil
        if let h = hit, h.isProxy { loadProxy(h) }
        let collecting = self.collecting
        let items = subjectItems
        let pluginHit = hit?.isPlugin == true && !collecting
        let clipHasEntry = mode == .clipboard && confirming == nil && !results.isEmpty
        let emojiHasEntry = mode == .emoji && emojiItems.indices.contains(emojiSel)
        let actionVisible = (hit != nil && !(collecting && items.isEmpty)) || (collecting && !items.isEmpty) || clipHasEntry || emojiHasEntry
        let acts = actionList(for: pluginHit ? nil : hit)
        actionIdx = max(0, min(actionIdx, acts.count - 1))
        // A filter that matches nothing leaves no action; the tile then says so and Return does nothing.
        let row = acts.indices.contains(actionIdx) ? acts[actionIdx] : ActionRow(act: .open, title: "No action", keys: nil, symbol: "magnifyingglass", group: nil)
        let act = row.act
        let targetVisible = hit != nil && !pluginHit && Self.needsTarget(act)
        if focus == 2 && !targetVisible { focus = actionVisible ? 1 : 0 }
        if focus == 1 && hit == nil && !collecting { focus = 0 }
        if focus == 1 && collecting && items.isEmpty { focus = 0 }
        if (hit == nil && !collecting) || pluginHit {
            menu = nil
            // A clipboard entry is asked about while no item Action tile shows.
            if case .clip = confirming {} else { confirming = nil }
        }
        if act == .openWith, let h = hit, openWithPath != h.path { loadOpenWith(h) }
        tileIconKeys = [nil, nil, nil]
        panes[0].setWidth(subjectWidth)
        switch mode {
        case .text:
            let primary = hit.map { $0.name.hasPrefix("= ") ? String($0.name.dropFirst(2)) : $0.name }
            panes[0].setTextMode(query: subject, hint: subjectHint, answer: primary, detail: hit?.subtitle)
        case .leader:
            let g = leaderCurrentGroup
            let sub = leaderPath.isEmpty ? "Press a key" : leaderPath.map(String.init).joined(separator: " › ")
            panes[0].set(icon: nil, text: g.map { $0.label + "…" } ?? "Leader", subline: sub, showsField: false, symbol: "keyboard")
        case .clipboard:
            panes[0].set(icon: nil, text: history == nil ? "" : "\(history!.entries.count) copied", query: subject, hint: subjectHint, showsField: true, symbol: "doc.on.clipboard")
        case .emoji:
            panes[0].setEmojiTile(glyph: emojiHasEntry ? emojiItems[emojiSel].glyph : nil, name: emojiHasEntry ? emojiItems[emojiSel].name : nil, query: subject, hint: subjectHint)
        default:
            if collecting {
                // A set: held items with the one under the cursor, or a proxy object that has not answered yet.
                let proxy = hit?.isProxy == true ? ProxyObject(path: hit!.path) : nil
                let text = items.count > 1 || (!held.isEmpty && !items.isEmpty) ? Chain.items(items.count) : items.first?.name ?? proxy?.title ?? ""
                let single = items.count == 1 && held.isEmpty && proxy == nil ? items.first.map { icon($0) } : nil
                tileIconKeys[0] = single?.key
                panes[0].set(icon: single?.image, text: text, query: subject, hint: subjectHint, showsField: true, symbol: single != nil ? nil : items.count > 1 ? "square.on.square" : proxy?.symbol ?? "square.on.square")
            } else {
                let subjectIcon = pluginHit ? nil : hit.map { icon($0) }
                tileIconKeys[0] = subjectIcon?.key
                panes[0].set(icon: subjectIcon?.image, text: hit?.name ?? "", query: subject, hint: subjectHint, showsField: true, symbol: pluginHit ? "puzzlepiece.extension" : hit == nil ? "magnifyingglass" : nil)
            }
        }
        // Quit and Move to Trash turn the Action tile and its ring red from the moment they are chosen, and while they wait for a second Return.
        var waiting = false
        switch confirming { case .quit, .trash: waiting = true; default: break }
        tileRed = (hit != nil || collecting) && !pluginHit && row.destructive && (focus == 1 || waiting)
        if clipHasEntry {
            panes[1].set(icon: nil, text: "Paste", subline: "↵", showsField: false, symbol: "arrow.up.forward")
        } else if emojiHasEntry {
            panes[1].set(icon: nil, text: "Copy", subline: "↵", showsField: false, symbol: "doc.on.doc")
        } else {
            panes[1].set(icon: nil, text: pluginHit ? (hit?.copy == nil ? "—" : "Copy") : acts.isEmpty ? "No match" : row.title, query: actionField.stringValue,
                         hint: focus == 1 ? "type to filter" : (row.keys.map { mode == .text ? $0 : $0 + " to run" } ?? ""), showsField: !pluginHit, symbol: pluginHit ? "doc.on.doc" : acts.isEmpty ? "magnifyingglass" : row.symbol)
        }
        switch act {
        case .openWith where targetVisible && openWithApps.indices.contains(owIdx):
            let targetIcon = pathIcon(openWithApps[owIdx].path)
            tileIconKeys[2] = targetIcon.key
            panes[2].set(icon: targetIcon.image, text: Self.appName(openWithApps[owIdx]), showsField: false)
        case .openWith where targetVisible:
            panes[2].set(icon: nil, text: "No app", showsField: false, symbol: "questionmark.app")
        default:
            panes[2].set(icon: nil, text: "Alias", query: aliasField.stringValue, hint: "↵ to save", showsField: true, symbol: "character.cursor.ibeam", underlines: false)
        }
        // Action leaves with its result, so it returns with the default action, never a leftover choice.
        if hit == nil && !collecting { actionIdx = 0 }
        let shown = [true, actionVisible, targetVisible]
        shownTiles = shown.filter { $0 }.count
        panes[0].setChip(mode.title, color: Shell.color(mode, theme))
        let animateIn = moves && panel.isVisible
        for (p, on) in zip(panes, shown) where p.isHidden == on {
            p.isHidden = !on
            if on && animateIn { p.slideIn() }
        }

        hover.isHidden = true
        for v in listStack.arrangedSubviews {
            v.removeFromSuperview()
            if let r = v as? RowView { shelve(r) }
        }
        var selectedRow: RowView?
        func add(icon: NSImage? = nil, iconKey: String? = nil, leadingKeycap: String? = nil, title: String, badge: String? = nil, trailing: String? = nil, keycap: Bool = false, keys: [String] = [], danger: Bool = false, action: Bool = false, query: String = "", indices: [Int] = [], twoLines: Bool = false, selected: Bool, role: MouseRole? = nil) {
            let structure = RowView.structure(icon: icon, leadingKeycap: leadingKeycap, badge: badge, trailing: trailing, keycap: keycap, keys: keys, danger: danger, action: action, query: query, indices: indices, twoLines: twoLines, selected: selected)
            let row: RowView
            if let spare = rowPool[structure]?.popLast() {
                spare.recycle(title: title, badge: badge, trailing: trailing, icon: icon, iconKey: iconKey, query: query, indices: indices)
                row = spare
            } else {
                row = RowView(theme: theme, icon: icon, iconKey: iconKey, leadingKeycap: leadingKeycap, title: title, badge: badge, trailing: trailing, keycap: keycap, keys: keys, danger: danger, action: action, query: query, indices: indices, twoLines: twoLines, selected: selected)
            }
            row.mouseRole = role
            listStack.addArrangedSubview(row)
            if selected { selectedRow = row }
        }
        /// A line of small text above the rows: the count, the trail, a warning.
        func note(_ text: String, color: NSColor, wraps: Bool = false, weight: NSFont.Weight = .regular, head: Bool = false) {
            let c = CaptionView(text, theme: theme, color: color, wraps: wraps, weight: weight, head: head, width: listWidth - 28)
            listStack.addArrangedSubview(c)
        }
        let lastNoResults = noResultsDrawn
        noResultsDrawn = nil
        let warning = confirming != nil ? "" : ([themeWarning] + pluginWarnings.suffix(3).map { Optional($0) }).compactMap { $0 }.joined(separator: "\n")
        if !warning.isEmpty, focus != 1 {
            note(warning, color: theme.accent, wraps: true)
        }
        // The result list drops under the active pane; with the action pane focused it lists actions.
        if confirming != nil {
            // The strip takes the list's place until Return or Esc.
        } else if mode == .leader {
            listStack.addArrangedSubview(BreadcrumbView(parts: ["Leader"] + leaderPath.map { String($0) }, theme: theme, folder: false, width: listWidth))
            let level = leaderLevel
            if !leaderProblems.isEmpty {
                note(leaderProblems.prefix(2).joined(separator: "\n") + " Edit leader.txt in the data folder.", color: theme.accent, wraps: true)
            }
            if level.isEmpty { add(title: "No leader keys. Add some to leader.txt.", selected: false) }
            for n in level { add(leadingKeycap: String(n.key), title: n.label, badge: n.subtitle, trailing: n.isGroup ? RowView.groupChevron : nil, twoLines: true, selected: false, role: .leader(n.key)) }
        } else if mode == .emoji {
            let head = !hasQuery ? "Frequently used" : emojiItems.isEmpty ? "No emoji for “\(field.stringValue)”" : "\(emojiItems.count) \(emojiItems.count == 1 ? "emoji" : "emojis") · “\(field.stringValue)”"
            note(head, color: theme.secondary)
            if !emojiItems.isEmpty {
                emojiGrid.set(emojiItems, selected: emojiSel)
                listStack.addArrangedSubview(emojiGrid)
            }
        } else if recording {
            note("Press the shortcut for “\(recordingFor?.name ?? "")” (it needs ⌘, ⌃ or ⌥). Esc cancels.", color: theme.text, wraps: true)
        } else if focus == 1 && pluginHit {
            add(title: "Copy", selected: true)
        } else if focus == 1 {
            if collecting { note("Actions for \(Chain.items(items.count))", color: theme.secondary) }
            else if let h = hit, !h.isText { note("Actions for “\(h.name)”", color: theme.secondary) }
            if acts.isEmpty { note("No actions match “\(actionFilter)”", color: theme.secondary) }
            var last: Group?
            for (i, a) in acts.enumerated() {
                if let g = a.group, g != last {
                    listStack.addArrangedSubview(SectionView(g == .suggested ? "Suggested" : g == .item ? (collecting ? "These items" : hit?.name ?? "This item") : "Can’t be undone", theme: theme, danger: g == .danger))
                }
                last = a.group
                let glyph = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
                add(icon: glyph, title: a.title, keys: a.keys.map(KeycapStack.split) ?? [], danger: a.destructive, action: true, query: actionFilter, selected: i == actionIdx, role: .action(i))
            }
        } else if focus == 2 && act == .openWith {
            if let h = hit { note("Open “\(h.name)” with", color: theme.secondary) }
            for (i, u) in openWithApps.enumerated() {
                let appIcon = pathIcon(u.path)
                add(icon: appIcon.image, iconKey: appIcon.key, title: Self.appName(u), badge: i == 0 ? "Default for this file" : Self.shortPath(u.path), twoLines: true, selected: i == owIdx, role: .openWith(i))
            }
            if openWithApps.isEmpty { add(title: "No app can open this file", selected: false) }
        } else if focus == 2 && act == .alias, hit != nil {
            let typed = aliasField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
            listStack.addArrangedSubview(CenteredHint(theme: theme, lines: [typed.isEmpty ? "Type the word that should open this item." : "Typing “\(typed)” in Search will open this item first.", "↵ saves · esc goes back to the action"], width: listWidth - 28))
        } else {
            func caption(_ text: String, wraps: Bool = false, head: Bool = false) { note(text, color: theme.secondary, wraps: wraps, head: head) }
            if !held.isEmpty {
                let names = held.items.map(\.name).joined(separator: ", ")
                caption("Holding \(Chain.items(held.count)) · \(names)")
            }
            func emptyState(_ title: String, _ detail: String, symbol: String = "magnifyingglass") {
                listStack.addArrangedSubview(EmptyStateView(theme: theme, symbol: symbol, title: title, detail: detail, width: listWidth - 28))
            }
            func offerFallbacks(_ rows: [Fallback], for typed: String) {
                fallbackIdx = min(fallbackIdx, max(rows.count - 1, 0))
                guard !rows.isEmpty else { return }
                note("USE “\(typed)” WITH", color: theme.secondary, weight: .semibold)
                for (i, f) in rows.enumerated() {
                    add(icon: Self.fallbackIcon(f), title: f.title(typed), trailing: i == fallbackIdx ? "↵" : nil, keycap: true, selected: i == fallbackIdx, role: .fallback(i))
                }
            }
            if mode == .clipboard {
                let status = history?.access ?? .off
                let notice: String? = switch status {
                case .off: "Clipboard history is off. Turn it on in Settings › Clipboard."
                case .waiting: "Waiting for you to allow Qwerky under Privacy & Security › Paste from Other Apps."
                case .denied: "macOS is blocking Qwerky from reading the clipboard. Change it under Privacy & Security › Paste from Other Apps."
                case .ok: nil
                }
                if let notice { caption(notice, wraps: true) }
                else if results.isEmpty {
                    if hasQuery { emptyState("No results", "Nothing copied matches “\(field.stringValue)”") }
                    else { caption("Nothing copied yet. What you copy appears here.", wraps: true) }
                } else {
                    caption(hasQuery ? "\(results.count) \(results.count == 1 ? "result" : "results") · “\(field.stringValue)”" : "\(results.count) \(results.count == 1 ? "copy" : "copies") · newest first")
                }
            } else if browsing {
                let parts = trailParts()
                if parts.isEmpty { caption(trail(), head: true) } else { listStack.addArrangedSubview(BreadcrumbView(parts: parts, theme: theme, folder: true, width: listWidth)) }
            } else if let a = pendingAlias {
                caption("Alias “\(a)” · choose what it opens")
            } else if !hasQuery && !results.isEmpty {
                caption("Suggestions · by use")
            } else if mode == .search && hasQuery && !results.isEmpty && !listHeld {
                caption("\(results.count) \(results.count == 1 ? "result" : "results") · “\(field.stringValue)”")
            } else if mode == .text && !hasQuery {
                caption("12*3 · 5 km to mi · 100 usd to eur · time in tokyo · 3pm london to tokyo", wraps: true)
            }
            if mode == .text && results.isEmpty && hasQuery && pendingAnswers == 0 {
                caption("No answer for “\(field.stringValue)”")
            } else if mode == .text && !results.isEmpty {
                if !textAlso.isEmpty {
                    caption("Also understood")
                    for (i, alt) in textAlso.enumerated() {
                        let glyph = NSImage(systemSymbolName: alt.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
                        glyph?.isTemplate = true
                        add(icon: glyph, title: alt.label, trailing: alt.value, selected: textAlsoSel == i, role: .textAlt(i))
                    }
                }
            } else if mode == .search && results.isEmpty && !browsing && hasQuery && pendingAnswers > 0, let last = lastNoResults {
                // A key typed while No results shows keeps its rows as drawn, the earlier words included, until this key's searches answer,
                // instead of blanking them for the frames in between. Drawn with the new words they would say No results before the search ran.
                emptyState("No results", "Nothing matches “\(last.query)”")
                offerFallbacks(last.fallbacks, for: last.words)
                noResultsDrawn = last
            } else if mode != .clipboard && results.isEmpty && !browsing && hasQuery && pendingAnswers > 0 {
                // The searches have not answered yet and no No results is drawn to keep. A blank line keeps the list's surface up instead of
                // hiding it for the frame or two before the empty state appears.
                caption(" ")
            } else if mode != .clipboard && results.isEmpty && (browsing && browseReady || !browsing && hasQuery && pendingAnswers == 0) {
                if browsing {
                    if hasQuery { emptyState("No results", "Nothing in this folder matches “\(field.stringValue)”", symbol: "folder") }
                    else { emptyState("Empty folder", "Nothing inside to show", symbol: "folder") }
                } else {
                    emptyState("No results", "Nothing matches “\(field.stringValue)”")
                }
                let rows = fallbackRows
                offerFallbacks(rows, for: words)
                if mode == .search && !browsing { noResultsDrawn = (field.stringValue, words, rows) }
            }
            // Every row is in the list; the surface shows eight and the rest scroll.
            if mode != .text {
                for (i, h) in results.enumerated() where !listHeld {
                    if h.isClip {
                        let thumb = clipEntry(h).flatMap { history?.thumbPath($0) }.flatMap { Self.picture($0) }
                        // Every row has an icon, so titles line up: the thumbnail of a picture, a symbol for text and a link.
                        let symbol = clipEntry(h).map { ClipboardHistory.kind($0) == "link" ? "link" : "doc.text" } ?? "doc.text"
                        add(icon: thumb ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil), title: h.name, badge: h.subtitle, twoLines: true, selected: i == sel, role: .result(i))
                        continue
                    }
                    if h.isPlugin {
                        add(title: h.name, badge: h.subtitle, selected: i == sel, role: .result(i))
                        continue
                    }
                    if h.isProxy {
                        let state = proxyCache[h.path].map { $0.isEmpty ? "nothing found" : $0.count == 1 ? $0[0].name : Chain.items($0.count) } ?? "reading…"
                        let glyph = ProxyObject(path: h.path).flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) }
                        add(icon: glyph, title: h.name, badge: "Proxy object · \(state)", twoLines: true, selected: i == sel, role: .result(i))
                        continue
                    }
                    let trailText = h.reason == "alias" ? "alias \(field.stringValue.trimmingCharacters(in: .whitespaces))" : h.isFolder ? RowView.groupChevron : nil
                    let resultIcon = icon(h)
                    add(icon: resultIcon.image, iconKey: resultIcon.key, title: h.name, badge: badge(h, browsing: browsing), trailing: trailText,
                        query: browsing ? field.stringValue : field.stringValue.trimmingCharacters(in: .whitespaces), indices: h.indices ?? [], twoLines: true, selected: i == sel, role: .result(i))
                }
            }
        }
        let previewEntry = confirming == nil && mode == .clipboard && results.indices.contains(sel) ? clipEntry(results[sel]) : nil
        fillPreview(previewEntry)
        let hasRows = !listStack.arrangedSubviews.isEmpty
        // Full-width rows by constraint: an NSStackView has no width alignment for a vertical stack.
        let inner = listStack.edgeInsets.left + listStack.edgeInsets.right
        for v in listStack.arrangedSubviews { v.widthAnchor.constraint(equalTo: listStack.widthAnchor, constant: -inner).isActive = true }
        listStack.edgeInsets.top = (listStack.arrangedSubviews.first is CaptionView || listStack.arrangedSubviews.first is BreadcrumbView) ? 0 : Shell.listPadBottom
        setTrayWidth(trayWidth, animated: animated && moves && panel.isVisible && max(trayWidth, listWidth) >= (trayWidthC?.constant ?? 0))
        trayHeightC?.constant = trayHeight
        listWidthC?.constant = listWidth
        listHost?.isHidden = !hasRows
        setShown(previewHost, previewEntry != nil, slide: CGPoint(x: -10, y: 0), duration: Shell.sideDuration)
        if let c = confirming { fillStrip(c) }
        setShown(stripHost, confirming != nil, slide: CGPoint(x: 0, y: 8), duration: Shell.stripDuration)
        if let extra = extraSide {
            side.set(name: extra.title, lines: extra.lines, selected: -1, theme: theme, mode: mode)
        } else if let rows = menu, let h = hit {
            side.set(name: h.name, lines: rows.map { SidePanelView.Line(symbol: $0.symbol, title: $0.title, value: $0.value, danger: $0.danger, separated: $0.separated) }, selected: menuIdx, theme: theme, mode: mode)
        }
        let sideOn = extraSide != nil || (menu != nil && hit != nil)
        setShown(sideHost, sideOn, slide: CGPoint(x: -10, y: 0), duration: Shell.sideDuration)
        listStack.layoutSubtreeIfNeeded()
        // The surface shows at most eight rows; a longer list scrolls inside it, and the window keeps today's height.
        let contentH = hasRows ? listStack.fittingSize.height : 0
        let listH = hasRows ? min(contentH, Shell.listMaxHeight) : 0
        let previewH = previewEntry == nil ? 0 : previewStack.fittingSize.height + 24
        let grows = animated && moves && panel.isVisible
        setListHeight(listH, animated: grows, appearing: hasRows && !listWasShown)
        listWasShown = hasRows

        var f = panel.frame
        let top = f.maxY - windowMargin, mid = f.midX
        let m2 = 2 * backdrop.margin
        windowMargin = backdrop.margin
        f.size.height = trayHeight + Shell.listGap + max(Shell.listMaxHeight, listH, previewH) + m2
        // A side panel (⌘K or Clipboard Preview) hangs off the list's right edge; the window grows symmetrically so the tray and list stay centred.
        // Mode buttons do the same, so a pointer move does not shove the tray sideways.
        let sideW = sideOn ? (Shell.sideWidth + Shell.sideGap) : previewEntry != nil ? (Shell.previewWidth + Shell.sideGap) : 0
        let barExtra: CGFloat = modeButtonsShown ? ModeBar.barWidth + 8 : 0
        f.size.width = max(trayWidth, listWidth) + m2 + 2 * sideW + 2 * barExtra
        f.origin = NSPoint(x: mid - f.width / 2, y: top + windowMargin - f.height)
        let chosen = selectedRow
        // The window takes its new size at once; only the tray's width, the list's own surface and the ring glide.
        panel.setFrame(f, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        backdrop.pivot = CGPoint(x: backdrop.bounds.midX, y: backdrop.bounds.maxY - backdrop.margin - trayHeight / 2)
        paintRing(animated: ringGlides && moves && panel.isVisible)
        ringGlides = false
        for (i, p) in panes.enumerated() {
            p.setFocused(i == focus)
            p.mouseRole = .tile(i)
        }
        panes[0].setChipHovered(false)
        modeBar.apply(theme, current: mode)
        modeBarHost?.isHidden = !modeButtonsShown
        moveHighlight(to: chosen)
        if sel != lastScrolledSel || results.count != lastScrolledCount, let chosen {
            let r = chosen.convert(chosen.bounds, to: listDoc)
            listScroll.contentView.scrollToVisible(r)
            lastScrolledSel = sel
            lastScrolledCount = results.count
        }
        highlight.layer?.backgroundColor = ((chosen?.isDanger ?? false) ? Shell.destructiveFill(theme) : Shell.rowFill(mode, theme)).cgColor
        // The ⌘K filter holds the keyboard only while the side panel shows; when it goes, the typing returns to the tile that had it.
        // Hiding the panel above has already taken the keyboard from its filter, so the flag, not the field editor, says it was held.
        if menu == nil, sideHoldsKeys { sideHoldsKeys = false; panel.makeFirstResponder(focus == 2 ? aliasField : focus == 1 ? actionField : field) }
    }

    /// Shows or hides one of the surfaces that come and go (the confirmation strip, the ⌘K panel); a first showing slides in from `slide` while fading.
    func setShown(_ host: NSView?, _ on: Bool, slide: CGPoint, duration: CFTimeInterval) {
        guard let host else { return }
        let was = !host.isHidden
        host.isHidden = !on
        guard on, !was, animates, !Motion.off, panel.isVisible, let layer = host.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        if Motion.reduced {
            group.animations = [fade]
            group.duration = Shell.reducedDuration
            group.timingFunction = CAMediaTimingFunction(name: .linear)
        } else {
            let move = CABasicAnimation(keyPath: "transform.translation")
            move.fromValue = NSValue(size: NSSize(width: slide.x, height: slide.y))
            move.toValue = NSValue(size: .zero)
            move.isAdditive = true
            group.animations = [fade, move]
            group.duration = duration
            group.timingFunction = Shell.settleCurve
        }
        layer.add(group, forKey: "enter")
    }

    /// The strip's words for what is waiting for a second Return.
    func fillStrip(_ c: Confirm) {
        switch c {
        case .quit(let hs):
            strip.set(title: hs.count == 1 ? "Quit \(hs[0].name)?" : "Quit \(hs.count) apps?", reason: hs.count == 1 ? quitReason(hs[0]) : "Unsaved changes may be lost", theme: theme)
        case .trash(let hs):
            strip.set(title: hs.count == 1 ? "Move \(hs[0].name) to the Trash?" : "Move \(hs.count) items to the Trash?", reason: "You can restore \(hs.count == 1 ? "it" : "them") from the Trash", theme: theme)
        case .forget(let h):
            strip.set(title: "Forget \(h.name)?", reason: "Typed shortcuts stop ranking it first. Aliases stay.", theme: theme)
        case .clip(_, let label):
            strip.set(title: "Delete \(label)?", reason: "It leaves the clipboard history for good", theme: theme)
        }
    }

    /// Narrows the tray when tiles leave (a search with nothing to act on shows the Subject tile alone) over 220 ms; it never glides wider,
    /// because a tile that arrives slides in by itself.
    func setTrayWidth(_ w: CGFloat, animated: Bool) {
        guard let c = trayWidthC else { return }
        if animated && trayGliding && trayTarget == w { return }
        guard animated, w < c.constant - 0.5 else {
            trayGlideToken += 1
            if trayGliding { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0; c.animator().constant = w } }
            trayGliding = false
            trayTarget = nil
            c.constant = w
            return
        }
        trayGlideToken += 1
        let token = trayGlideToken
        trayGliding = true
        trayTarget = w
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Shell.trayShrinkDuration
            ctx.timingFunction = Shell.settleCurve
            ctx.allowsImplicitAnimation = true
            c.animator().constant = w
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.trayGlideToken == token else { return }
                self.trayGliding = false
                self.trayTarget = nil
            }
        })
    }

    /// Sizes the list's surface to its rows. With `animated` it grows or shrinks over 240 ms; its first rows also fade in from slightly shorter.
    func setListHeight(_ h: CGFloat, animated: Bool, appearing: Bool) {
        guard let c = listHeightC else { return }
        // Only the surface glides; the scroll view inside it takes the final height at once, and the surface's edge cuts it meanwhile.
        // A scroll view gliding with the surface would be shorter than rows that fit for those frames and show its scroller, and a legacy
        // scroller (a Mac with a mouse, or scroll bars set to always show) takes 15 pt from the rows: the highlight, sized from the
        // narrowed rows, would stop that far short of them once the scroller hid, with the ↵ keycap on its edge.
        listScrollHeightC?.constant = h
        guard animated, abs(c.constant - h) > 0.5 || appearing else {
            // A glide still running would carry on past this value, so it is replaced by a zero-length one.
            if listGliding { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0; c.animator().constant = h } }
            c.constant = h
            if !sheetVisible { listHost?.layer?.removeAllAnimations(); listHost?.alphaValue = 1 }
            return
        }
        if appearing { c.constant = h * 0.72 }
        listGliding = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Shell.listDuration
            ctx.timingFunction = Shell.settleCurve
            ctx.allowsImplicitAnimation = true
            c.animator().constant = h
            if appearing && !sheetVisible { listHost?.alphaValue = 0; listHost?.animator().alphaValue = 1 }
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.listGliding = false } })
    }

    /// The ring and its tint sit on the focused tile, in the mode's colour (a glass theme) or the theme's own accent.
    func paintRing(animated: Bool) {
        let c = tileRed ? Shell.destructive : Shell.color(mode, theme)
        let r = Shell.tileRadius(theme)
        let x: CGFloat = focus == 0 ? Shell.inset : Shell.inset + subjectWidth + Shell.gap + CGFloat(focus - 1) * (tile + Shell.gap)
        let w: CGFloat = focus == 0 ? subjectWidth : tile
        let frame = NSRect(x: x, y: Shell.inset, width: w, height: tile)
        ringFill.layer?.backgroundColor = c.withAlphaComponent(Shell.ringFillAlpha).cgColor
        ringFill.layer?.cornerRadius = r
        ringFill.layer?.cornerCurve = .continuous
        ringLine.paint(color: c, radius: r)
        guard animated else {
            if ringGliding { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0; ringFill.animator().frame = frame; ringLine.animator().frame = frame } }
            ringFill.frame = frame; ringLine.frame = frame
            return
        }
        ringGliding = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Shell.ringDuration
            ctx.timingFunction = Shell.ringCurve
            ringFill.animator().frame = frame
            ringLine.animator().frame = frame
        } completionHandler: { [weak self] in MainActor.assumeIsolated { self?.ringGliding = false } }
    }

    /// The second line of a result: its kind, "learned" when that is why it ranks, and where it lives
    /// ("Application · /Applications", "File · ~/Downloads", "Application · “sfi” used 3×"). Inside a folder the place is the trail above, so it is left out.
    func badge(_ h: Hit, browsing: Bool) -> String? {
        var parts: [String] = [h.kind == "file" ? "File" : h.isFolder ? "Folder" : "Application"]
        if h.reason == "learned" {
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
            let n = typed.isEmpty ? 0 : core.uses(typed, path: h.path)
            parts.append(n > 0 ? "“\(typed)” used \(n)×" : "learned")
        }
        if !browsing && !h.path.isEmpty { parts.append(Self.shortPath((h.path as NSString).deletingLastPathComponent)) }
        return parts.joined(separator: " · ")
    }

    static func shortPath(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }

    /// "Documents › Projects › launcher": path components separated by › (dropping a leading ~/ or /).
    func trail() -> String {
        let parts = trailParts()
        return parts.isEmpty ? (levels.last.map { Self.shortPath($0.dir) } ?? "") : parts.joined(separator: " › ")
    }

    func trailParts() -> [String] {
        guard let dir = levels.last?.dir else { return [] }
        let short = Self.shortPath(dir)
        let trimmed = short.hasPrefix("~/") ? String(short.dropFirst(2)) : short.hasPrefix("/") ? String(short.dropFirst()) : short
        let parts = trimmed.split(separator: "/").map(String.init)
        return parts.isEmpty ? [short] : parts
    }

    /// The highlight lands on the chosen row within one frame: it glides for no key, so a held arrow never trails behind.
    func moveHighlight(to row: RowView?) {
        guard let row else { highlight.isHidden = true; highlightShown = false; return }
        highlight.isHidden = false
        highlight.frame = row.frame
        highlightShown = true
    }
}
