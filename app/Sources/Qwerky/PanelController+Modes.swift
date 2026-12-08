import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Mode-specific behaviour: text, emoji, clipboard and the other non-search modes.
@MainActor
extension PanelController {
    /// Switches the panel to another mode with an empty field; each mode keeps nothing of the one before.
    /// `keeping` leaves the typed text in the field and searches it in the new mode; it is what the automatic switch and ⌘1 after it use.
    func setMode(_ m: Mode, keeping text: String? = nil, auto: Bool = false) {
        mode = m
        modeAuto = auto
        searchPinned = false
        resetReveal()
        highlight.layer?.backgroundColor = Shell.rowFill(m, theme).cgColor
        if text == nil { field.stringValue = "" }
        setPlaceholder(field, m.placeholder)
        levels = []
        held.clear()
        pendingAlias = nil
        menu = nil
        confirming = nil
        resetActionFilter()
        recording = false
        focus = 0
        actionIdx = 0
        sel = 0
        leaderPath = []
        emojiSel = 0
        textAlso = []
        textAlsoSel = nil
        coreHits = suggestions()
        pluginHits = []
        results = coreHits
        if m == .leader { loadLeader() }
        // The calculation was already answered by the plugins to confirm the switch, so Text draws its answer in this frame, not a moment later.
        update(query: text ?? "", waitForPlugins: auto && m == .text)
        if m == .leader { panel.makeFirstResponder(nil) }
        else if text == nil || panel.firstResponder !== field.currentEditor() { panel.makeFirstResponder(field) }
        if let text { field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0) }
    }

    /// The mode the text just typed calls for, from Search only; true when it switched, with the answer already drawn.
    func followText() -> Bool {
        let text = field.stringValue
        if text.isEmpty { searchPinned = false }
        guard switchesModes else { return false }
        switch mode {
        case .search:
            guard !searchPinned, levels.isEmpty, held.isEmpty, pendingAlias == nil, !text.isEmpty else { return false }
            let target = ModeGuess.mode(for: text) { [plugins] q in
                plugins.search(q).hits.contains { $0.subtitle?.hasPrefix("Emoji") != true } || !TextEngine.quick(q).isEmpty
            }
            guard target != .search else { return false }
            setMode(target, keeping: text, auto: true)
            return true
        case .text where modeAuto, .emoji where modeAuto:
            let keeps = mode == .text ? ModeGuess.startsWithNumber(text) : ModeGuess.isEmojiShaped(text)
            guard text.isEmpty || !keeps else { return false }
            setMode(.search, keeping: text)
            return true
        default: return false
        }
    }

    /// Clipboard mode: what was copied, pinned first, narrowed to the entries holding every word typed; the row `keeping` stays chosen.
    func loadClipboard(query: String, keeping: String? = nil) {
        let words = query.split(separator: " ").map(String.init)
        let now = Date()
        // Entries past the retention may have aged out while nothing was copied.
        history?.prune()
        // A picture has no text to match, so only its description ("Image", its size, the app) does.
        let list = (history?.listed ?? []).filter { e in
            let hay = e.image == nil ? e.text : "Image \(e.width ?? 0) × \(e.height ?? 0) \(e.app ?? "")"
            return words.allSatisfy { hay.range(of: $0, options: .caseInsensitive) != nil }
        }
        coreHits = list.map { e in
            let parts = (e.pinned ? ["Pinned"] : []) + [ClipboardHistory.kind(e), ClipboardHistory.age(e.date, now: now)]
            let name = e.image == nil ? ClipboardHistory.preview(e.text) : "Image · \(e.width ?? 0) × \(e.height ?? 0)"
            return Hit(name: name, path: e.key, score: 0, reason: "clip", subtitle: parts.joined(separator: " · "), copy: e.image == nil ? e.text : nil)
        }
        pluginHits = []
        results = coreHits
        sel = keeping.flatMap { k in results.firstIndex { $0.path == k } } ?? 0
        scroll = 0
    }

    /// Opens the panel on the clipboard history, as the menu bar item and ⇧⌘V do.
    func showClipboard() { show(mode: .clipboard) }

    func pinClipboard() {
        guard results.indices.contains(sel), let h = history else { return }
        let text = results[sel].path
        h.togglePin(text)
        update(query: field.stringValue, keeping: text)
    }

    /// ⌘⌫ asks first; the entry goes when Return answers the strip.
    func deleteClipboard() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]) else { return }
        confirming = .clip(key: e.key, label: e.image == nil ? "“\(ClipboardHistory.preview(e.text).prefix(24))”" : "the picture")
        refresh()
    }

    func performClipDelete(key: String, label: String) {
        guard let h = history else { return }
        h.delete(key)
        // The next entry takes the place, so a second ⌘⌫ deletes the one after, not the top one.
        let at = sel
        update(query: field.stringValue)
        sel = max(0, min(at, results.count - 1))
        notify("Deleted \(label) from the history", typed: "", path: key)
        refresh()
    }

    func runClipboard() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]), let h = history else { return }
        paste(what: e.image == nil ? "“\(ClipboardHistory.preview(e.text).prefix(24))”" : "the picture") { h.put(e, on: $0) }
        h.markSeen()
    }

    /// ⌘C: puts the chosen entry back on the clipboard without pasting it.
    func copyAgain() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]), let h = history else { return }
        h.put(e, on: pasteboard)
        h.markSeen()
        notify(e.image == nil ? "Copied “\(ClipboardHistory.preview(e.text).prefix(24))” again" : "Copied the picture again", typed: "", path: "")
        finish()
    }

    func clipEntry(_ h: Hit) -> ClipEntry? { h.isClip ? history?.entries.first { $0.key == h.path } : nil }

    static let pictures: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 64; return c }()
    /// A kept picture's small file, loaded once; the cache is bounded, so deleted entries do not pile up.
    static func picture(_ path: String) -> NSImage? {
        if let c = pictures.object(forKey: path as NSString) { return c }
        guard let i = NSImage(contentsOfFile: path) else { return nil }
        pictures.setObject(i, forKey: path as NSString)
        return i
    }

    /// Fills the loose glass preview side panel for the chosen entry, sized to its own content.
    func fillPreview(_ e: ClipEntry?) {
        previewStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let e else { return }
        let inner = Shell.previewWidth - 24
        let heading = NSTextField(labelWithString: "PREVIEW")
        heading.font = theme.font(-4, weight: .semibold)
        heading.textColor = theme.secondary
        heading.identifier = NSUserInterfaceItemIdentifier("clip-heading")
        let copied = NSTextField(labelWithString: "Copied" + (e.app.map { " in \($0)" } ?? "") + " · " + ClipboardHistory.stamp(e.date, now: Date()))
        copied.font = theme.font(-3, weight: .semibold)
        copied.textColor = theme.secondary
        copied.lineBreakMode = .byTruncatingTail
        let body: NSView
        if let p = history?.previewPath(e), let image = Self.picture(p), image.size.width > 0, image.size.height > 0 {
            // Never larger than it is, and never wider than the pane or taller than 180 points.
            let k = min(1, inner / image.size.width, 180 / image.size.height)
            let v = NSImageView(image: image)
            v.imageScaling = .scaleProportionallyDown
            v.widthAnchor.constraint(equalToConstant: image.size.width * k).isActive = true
            v.heightAnchor.constraint(equalToConstant: image.size.height * k).isActive = true
            body = v
        } else {
            let t = NSTextField(wrappingLabelWithString: String(e.text.prefix(1000)))
            t.font = theme.font(-1)
            t.textColor = theme.text
            t.maximumNumberOfLines = 10
            // Tail truncation as the line break mode would cut every paragraph to one line; wrapping with the last visible line
            // truncated shows up to ten lines and ends a longer copy with an ellipsis.
            t.cell?.truncatesLastVisibleLine = true
            t.preferredMaxLayoutWidth = inner
            // As wide as the pane, not only its widest line: AppKit fits the last line's ellipsis inside the label's own width, so a narrower
            // label would cut that line's last letters ("li…" for "list…") to make room.
            t.widthAnchor.constraint(equalToConstant: inner).isActive = true
            t.identifier = NSUserInterfaceItemIdentifier("clip-text")
            body = t
        }
        let roles: [MouseRole] = [.previewPaste, .previewCopy, .previewPin, .previewDelete]
        let keys = NSStackView(views: [("Paste", "↵", false), ("Copy again", "⌘C", false), (e.pinned ? "Unpin" : "Pin", "⌘P", false), ("Delete", "⌘⌫", true)].enumerated().map { i, item in
            let (title, key, danger) = item
            let l = NSTextField(labelWithString: title)
            l.font = theme.font(-2)
            l.textColor = danger ? Shell.destructiveInk(theme) : theme.text
            if danger { l.identifier = NSUserInterfaceItemIdentifier("danger") }
            let cap = KeycapStack(keys: KeycapStack.split(key), theme: theme, selected: false, ink: danger ? Shell.destructiveInk(theme) : nil)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let r = NSStackView(views: [l, spacer, cap])
            r.spacing = 8
            r.widthAnchor.constraint(equalToConstant: inner).isActive = true
            r.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            r.mouseRole = roles[i]
            r.setAccessibilityElement(true)
            r.setAccessibilityRole(.button)
            r.setAccessibilityLabel(title)
            return r
        })
        keys.orientation = .vertical
        keys.alignment = .leading
        keys.spacing = 6
        keys.identifier = NSUserInterfaceItemIdentifier("clip-keys")
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: inner).isActive = true
        previewStack.addArrangedSubview(heading)
        previewStack.addArrangedSubview(body)
        previewStack.addArrangedSubview(copied)
        previewStack.addArrangedSubview(divider)
        previewStack.addArrangedSubview(keys)
        previewStack.layoutSubtreeIfNeeded()
    }

    func loadLeader() {
        guard let dir = leaderDir else { leaderRoots = []; leaderProblems = []; return }
        (leaderRoots, leaderProblems) = Leader.load(dir: dir)
    }

    /// The keys pressed so far, as the list header shows them: "Leader" or "Leader › g".
    var leaderTrail: String { (["Leader"] + leaderPath.map { String($0) }).joined(separator: " › ") }

    var leaderCurrentGroup: LeaderNode? {
        var level = leaderRoots
        var cur: LeaderNode?
        for k in leaderPath {
            guard let n = level.first(where: { $0.key == k }) else { return cur }
            cur = n
            level = n.children
        }
        return cur
    }

    var leaderLevel: [LeaderNode] {
        var level = leaderRoots
        for k in leaderPath { level = level.first { $0.key == k }?.children ?? [] }
        return level
    }

    /// Shakes the tray horizontally for 260 ms (−6, +5, −2 pt) on an unbound Leader key; Reduce Motion skips motion.
    func shakeTray() {
        debugShakeCount += 1
        trayHost?.layer?.removeAnimation(forKey: "shake")
        guard moves, let layer = trayHost?.layer else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = Shell.leaderShakeOffsets
        anim.keyTimes = [0, 0.25, 0.55, 0.8, 1]
        anim.duration = Shell.leaderShakeDuration
        anim.isAdditive = true
        layer.add(anim, forKey: "shake")
    }

    /// A key in Leader mode: a group opens its keys, a leaf opens its place and closes the panel, Backspace goes up one level, Esc goes to root.
    func leaderKey(_ e: NSEvent) -> Bool {
        if e.keyCode == 53 { stepBack(); return true }
        if e.keyCode == 51 {
            if !leaderPath.isEmpty { leaderPath.removeLast(); refresh() }
            return true
        }
        guard let c = e.charactersIgnoringModifiers?.lowercased().first, e.charactersIgnoringModifiers?.count == 1 else { return true }
        activateLeader(c)
        return true
    }

    /// Emoji mode: arrows move over the grid, ↵ copies and ⌘↵ pastes.
    func moveEmoji(_ dx: Int, _ dy: Int) {
        guard !emojiItems.isEmpty else { return }
        emojiSel = max(0, min(emojiItems.count - 1, emojiSel + dx + dy * EmojiGrid.columns))
        refresh()
    }

    /// Puts `text` on the clipboard, then types it into the app that was in front. Without the Accessibility permission it only copies, says so, and asks for the permission.
    func paste(_ text: String, what: String) {
        paste(what: what) { $0.clearContents(); $0.setString(text, forType: .string) }
    }

    /// `write` puts what is pasted on the clipboard: text, or for the clipboard history a picture.
    func paste(what: String, write: (NSPasteboard) -> Void) {
        write(pasteboard)
        guard pasteGate(true) else {
            notify("Copied \(what). Allow Qwerky in Privacy & Security › Accessibility to paste", typed: "", path: "")
            finish()
            return
        }
        notify("Pasted \(what)", typed: "", path: "")
        finish()
        let delay = (animates && !Motion.reduced ? Shell.pulseDuration : 0) + 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { self.sendPaste() } }
    }

    func runText() {
        let alt: TextAlternative? = (focus == 0 ? textAlsoSel : nil).flatMap { textAlso.indices.contains($0) ? textAlso[$0] : nil }
        guard alt != nil || (results.indices.contains(sel) && results[sel].copy != nil), !actionList(for: shownHit).isEmpty else { return }
        let primary = results.indices.contains(sel) ? results[sel] : nil
        let primaryShown = primary.map { $0.name.hasPrefix("= ") ? String($0.name.dropFirst(2)) : $0.name } ?? ""
        let text = alt?.copy ?? primary?.copy ?? ""
        let shown = alt?.value ?? primaryShown
        switch actionNow.act {
        case .paste:
            paste(text, what: shown)
            return
        case .useSubject:
            textAlsoSel = nil
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            actionIdx = 0
            focus = 0
            update(query: text)
            return
        case .upper:
            // The answer as shown, unit and all, in capitals ("3.10686 MI"); Copy gives the bare number.
            let up = shown.uppercased()
            pasteboard.clearContents()
            pasteboard.setString(up, forType: .string)
            notify("Copied \(up)", typed: "", path: "")
        default:
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            notify("Copied \(shown)", typed: "", path: "")
        }
        finish()
    }

    func runEmoji(paste doPaste: Bool) {
        guard emojiItems.indices.contains(emojiSel) else { return }
        let e = emojiItems[emojiSel]
        EmojiCatalog.recordUse(e.glyph, dir: leaderDir)
        if doPaste { paste(e.glyph, what: e.glyph); return }
        pasteboard.clearContents()
        pasteboard.setString(e.glyph, forType: .string)
        notify("Copied \(e.glyph) \(e.name)", typed: "", path: "")
        finish()
    }
}
