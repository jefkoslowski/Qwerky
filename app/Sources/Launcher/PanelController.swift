import Carbon
import AppKit
import UniformTypeIdentifiers

/// Panes (Quicksilver-style) launcher. It opens with the subject pane alone; the action pane joins when there is a result and the target pane only when the action needs one.
@MainActor
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let core: Core
    private let plugins: Plugins
    private let pluginQueue = DispatchQueue(label: "launcher.plugins")
    private let fileQueue = DispatchQueue(label: "launcher.files", qos: .userInitiated)
    /// Changes with each query and each show; a late plugin answer for an older number keeps its warnings but its rows are dropped.
    private var generation = 0
    /// Newest query number, readable from the plugin queue so superseded searches skip themselves.
    private let latest = LatestGeneration()
    /// Where a plugin's copy action writes; a test can point it at a private pasteboard.
    var pasteboard: NSPasteboard = .general
    private var pluginWarnings: [String] = []
    let panel: LauncherPanel
    private let field = NSTextField()
    private let aliasField = NSTextField()
    private let panes: [PaneView]
    private let listStack = NSStackView()
    /// Clipboard mode's preview pane, to the right of the list: the whole copy, where and when it was made, and the keys.
    private let previewStack = NSStackView()
    private var previewHost: NSView?
    private var previewIsGlass = false
    private var previewConstraints: [NSLayoutConstraint] = []
    private var listTrailing: NSLayoutConstraint?
    private var listTrailingBase: CGFloat = -20
    private var listMinHeight: NSLayoutConstraint?
    private static let previewW: CGFloat = 300
    /// What the list shows: `coreHits` (apps now; apps, files and folders once the file search answers) then `pluginHits`.
    private var results: [Hit] = []
    private var coreHits: [Hit] = []
    private var pluginHits: [Hit] = []
    private var sel = 0
    private var focus = 0
    private var actionIdx = 0
    /// Folders entered with → (the last one is shown); each remembers the query and row to return to with ←.
    private struct Level { let dir: String; let backQuery: String }
    private var levels: [Level] = []
    /// The browsed folder's children are in memory (read off the main thread after → or ←); until then the list is empty.
    private var browseReady = false
    /// Set after "Create alias" on the empty state: the next result chosen gets this alias.
    private var pendingAlias: String?
    /// Searches (files, plugins) that have not answered the newest keystroke yet; "Nothing found" waits for none.
    private var pendingAnswers = 0
    private var scroll = 0
    /// Set by `reload`: the path to keep highlighted when the list is rebuilt.
    private var keeping: String?
    private static let maxRows = 8
    /// Six two-line rows of 48 pt, the count caption above them and the stack's 2 pt gaps: a search returns at most six results.
    private static let sixRowsBelowCaption: CGFloat = 6 * 48 + 6 * 2
    /// What the Action pane offers depends on the item: apps, files and folders each get their own list (`actionList`).
    private enum Act { case open, openWith, browse, show, copyPath, alias, hide, quit, copyText, paste, useSubject, upper }
    private struct ActionRow { let act: Act; let title: String; let keys: String? }
    /// Actions that ask for something in the Target pane before they run.
    private static func needsTarget(_ a: Act) -> Bool { a == .alias || a == .openWith || a == .quit }
    /// Apps that can open the chosen file, default first, for "Open with…"; read when that action is chosen.
    private var openWithApps: [URL] = []
    private var openWithPath = ""
    private var owIdx = 0
    /// The ⌘K menu: nil while closed.
    private enum MenuAct { case shortcut, removeShortcut, alias, pin, hide, forget }
    private struct MenuRow { let act: MenuAct; let title: String; let badge: String? }
    private var menu: [MenuRow]?
    private var menuIdx = 0
    /// While true the next key combination becomes the chosen item's global shortcut.
    private(set) var recording = false
    private var recordingFor: Hit?
    /// Pins, hidden items and per-item shortcuts. `onItems` saves a change and answers false when it cannot be kept (a shortcut another app holds).
    var items = ItemPrefs()
    var onItems: ((ItemPrefs) -> Bool)?
    private var iconCache: [String: NSImage] = [:]
    /// The mode the panel is in; each open starts in `defaultMode`.
    private(set) var mode = Mode.search
    var defaultMode = Mode.search
    /// Whether a Search opening shows the last command run again; kept in memory only, so a restart starts clean.
    var reopensLastCommand = true
    private var lastCommand: (typed: String, path: String)?
    private let modeBar = ModeBar()
    /// Leader mode: the keys pressed so far and the tree they walk (read again at each open, so an edit to leader.txt shows at once).
    private var leaderPath: [Character] = []
    private var leaderRoots: [LeaderNode] = []
    private var leaderProblems: [String] = []
    /// Where leader.txt lives; nil leaves the tree empty.
    var leaderDir: String?
    /// Clipboard mode reads this; nil shows an empty list.
    var history: ClipboardHistory?
    private let emojiGrid = EmojiGrid()
    private var emojiItems: [EmojiItem] = []
    private var emojiSel = 0
    /// What the shown row is, whether or not it takes the item actions: the row a person sees chosen.
    private var shownHit: Hit? {
        mode != .clipboard && (!field.stringValue.isEmpty || !levels.isEmpty) && results.indices.contains(sel) && !results[sel].isPlugin ? results[sel] : nil
    }
    /// The shown item when it is an app, file or folder; Text answers have their own actions.
    private var current: Hit? { shownHit.flatMap { $0.isText ? nil : $0 } }
    private func runningApp(_ h: Hit) -> NSRunningApplication? {
        guard h.kind == "app" || h.kind == nil else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == h.path }
    }
    private func actionList(for h: Hit?) -> [ActionRow] {
        if h?.isText == true {
            return [ActionRow(act: .copyText, title: "Copy", keys: "↵"), ActionRow(act: .paste, title: "Paste", keys: "⌘↵"), ActionRow(act: .useSubject, title: "Use as subject", keys: "→"), ActionRow(act: .upper, title: "UPPERCASE", keys: "⌘U")]
        }
        guard let h, !h.isPlugin else { return [ActionRow(act: .open, title: "Open", keys: "↵")] }
        var r = [ActionRow(act: .open, title: "Open", keys: "↵")]
        if h.isFolder { r.append(ActionRow(act: .browse, title: "Browse", keys: "→")) }
        if h.kind == "file" { r.append(ActionRow(act: .openWith, title: "Open with…", keys: nil)) }
        r.append(ActionRow(act: .show, title: "Show in Finder", keys: "⌘↵"))
        r.append(ActionRow(act: .copyPath, title: "Copy path", keys: "⌘C"))
        r.append(ActionRow(act: .alias, title: "Set alias…", keys: nil))
        if runningApp(h) != nil {
            r.append(ActionRow(act: .hide, title: "Hide", keys: "⌘H"))
            r.append(ActionRow(act: .quit, title: "Quit", keys: "⌘Q"))
        }
        return r
    }
    private var actionNow: ActionRow {
        let l = actionList(for: shownHit)
        return l[max(0, min(actionIdx, l.count - 1))]
    }
    /// Pinned items first, hidden items gone; each keeps the order it had.
    private func shape(_ hits: [Hit]) -> [Hit] {
        guard !items.hidden.isEmpty || !items.pinned.isEmpty else { return hits }
        let kept = hits.filter { !items.hidden.contains($0.path) }
        return kept.filter { items.pinned.contains($0.path) } + kept.filter { !items.pinned.contains($0.path) }
    }
    private let backdrop = Backdrop()
    /// Slides to the selected row instead of each row painting its own selection.
    private let highlight = NSView()
    private var highlightShown = false
    private var hideToken = 0
    /// The list's own glass shape (nil unless the theme uses shapes); hidden while the list is empty.
    private var listGlass: NSView?
    private var listConstraints: [NSLayoutConstraint] = []
    private var rowView = NSView()
    /// True while the panel is open only to show a theme change made in Settings; it closes with that window.
    private var previewing = false
    /// Set by the contrast proof: the panel stays up when another app takes the keyboard, so a capture never finds it gone.
    var staysOpen = false
    private var pendingTheme: Theme?
    /// True during the 120 ms fade-out: the panel still shows, but it is closing, so the shortcut reopens it and keys are ignored.
    private var hiding = false
    private let toast = Toast()
    var debugToast: String { toast.debugState }
    var debugToastFace: (text: String, label: NSRect, capsule: NSRect, radius: CGFloat, window: Int, visible: Bool) { toast.debugFace }
    /// False for snapshots, which capture a settled panel.
    var animates = true
    private var moves: Bool { animates && !Motion.reduced }
    /// Seconds after the last key before Search draws its result list; 0 draws it with every key. Only the real app and `--pause-proof` set it,
    /// so every other proof and snapshot sees the list at once.
    var listPause: TimeInterval = 0 { didSet { if listPause == 0 { revealList() } } }
    /// Once the list has appeared it follows every key, until the field is emptied or the panel closes (Quicksilver's behaviour).
    private var listRevealed = false
    private var revealToken = 0
    private(set) var theme: Theme
    /// Shown under the panes when the chosen theme was unusable.
    var themeWarning: String? { didSet { refresh() } }

    private static let basePaneW: CGFloat = 140
    private static let baseMinW: CGFloat = 340
    /// Panel size from Settings (Compact, Regular, Large) scales the panes' width.
    private(set) var scale: CGFloat = 1
    private var paneW: CGFloat { Self.basePaneW * scale }
    /// Wide enough for the whole mode tab strip.
    private var minW: CGFloat { max(Self.baseMinW * scale, modeBar.fittingSize.width + 24) }
    private var paneWidths: [NSLayoutConstraint] = []
    /// Where the panel opens: on the screen with the pointer, or always on the main display.
    var opensOnMainDisplay = false
    private static let gap: CGFloat = 16
    /// Height the mode tabs add above the panes.
    private static let barH: CGFloat = 30

    init(core: Core, plugins: Plugins, theme: Theme) {
        self.core = core
        self.plugins = plugins
        pluginWarnings = plugins.warnings
        self.theme = theme
        panes = [PaneView(frame: .zero), PaneView(frame: .zero), PaneView(frame: .zero)]
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: Self.baseMinW, height: 196), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.delegate = self
        panel.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }
        panel.hidesOnDeactivate = false

        panel.contentView = backdrop
        let fx = backdrop.content
        highlight.wantsLayer = true
        highlight.isHidden = true
        listStack.addSubview(highlight)

        for f in [field, aliasField] {
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.alignment = .center
            // A plain NSTextField wraps: a query wider than the pane, such as "100 usd to eur" in Menlo, went onto a second line of the
            // one-line field and the field scrolled up to the caret, slicing the first line in half. It scrolls sideways on one line instead,
            // and ends in "…" where the cell draws it without the editor.
            f.usesSingleLineMode = true
            f.cell?.isScrollable = true
            f.lineBreakMode = .byTruncatingTail
            f.delegate = self
        }
        setPlaceholder(field, "Type…")
        setPlaceholder(aliasField, "alias")

        let row = NSStackView(views: panes)
        rowView = row
        row.spacing = Self.gap
        row.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(row)
        fx.addSubview(listStack)
        modeBar.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(modeBar)
        modeBar.onPick = { [weak self] m in self?.setMode(m) }
        emojiGrid.translatesAutoresizingMaskIntoConstraints = false
        listConstraints = [
            listStack.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 12),
            listStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 20),
            listStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -20),
        ]
        previewStack.orientation = .vertical
        previewStack.alignment = .leading
        previewStack.spacing = 8
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        listMinHeight = listStack.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        listMinHeight?.isActive = true
        paneWidths = panes.map { $0.widthAnchor.constraint(equalToConstant: Self.basePaneW) }
        NSLayoutConstraint.activate(paneWidths)
        panes[0].setField(field)
        panes[2].setField(aliasField)
        panes[1].isHidden = true
        panes[2].isHidden = true
        NSLayoutConstraint.activate([
            modeBar.topAnchor.constraint(equalTo: fx.topAnchor, constant: 10),
            modeBar.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
            row.topAnchor.constraint(equalTo: fx.topAnchor, constant: 18 + Self.barH),
            row.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
        ] + listConstraints)
        apply(theme)
    }

    /// Warnings from loading plugins again, after one was installed.
    func reloadPluginWarnings() {
        pluginWarnings = plugins.warnings
        refresh(animated: false)
    }

    func setScale(_ s: CGFloat) {
        scale = s
        paneWidths.forEach { $0.constant = paneW }
        refresh(animated: false)
    }

    private var swapToken = 0

    /// Restyles the open or hidden panel; rows are rebuilt by `refresh`. A swap that changes the window's margin cannot crossfade, since the old theme's picture would sit off its place by the window's growth; the panel fades out, takes the new theme and size at once while it is out, and fades in. `done` runs once the theme is applied.
    func apply(_ t: Theme, done: @escaping @MainActor () -> Void = {}) {
        swapToken += 1
        let token = swapToken
        guard isVisible && animates && Backdrop.margin(for: t) != backdrop.margin else {
            // A fade-out left unfinished by an earlier swap would leave the panel clear.
            if panel.alphaValue < 1 && !self.hiding { NSAnimationContext.runAnimationGroup { c in c.duration = 0.08; panel.animator().alphaValue = 1 } }
            applyNow(t); done(); return
        }
        NSAnimationContext.runAnimationGroup({ c in c.duration = 0.1; panel.animator().alphaValue = 0 }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Only a newer swap drops this one, so a hide or show that came meanwhile never leaves the old theme. The fade-out still running would end at 0, so the panel fades back in unless it is being hidden.
                guard let self, token == self.swapToken else { return }
                self.applyNow(t); done()
                if self.isVisible && !self.hiding { NSAnimationContext.runAnimationGroup { c in c.duration = 0.1; self.panel.animator().alphaValue = 1 } }
            }
        })
    }

    private func applyNow(_ t: Theme) {
        theme = t
        panel.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
        if isVisible && animates && Backdrop.margin(for: t) == backdrop.margin {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            backdrop.layer?.add(fade, forKey: "theme")
        }
        backdrop.configure(t)
        // Glass shapes shadow themselves; a window shadow would outline the union of their shapes. A theme that fills the window keeps the window's.
        panel.hasShadow = backdrop.margin == 0
        // Moving the list between the panel and its glass shape drops its constraints, so they are made again.
        NSLayoutConstraint.deactivate(listConstraints)
        NSLayoutConstraint.deactivate(previewConstraints)
        Backdrop.release(listGlass)
        if previewIsGlass { Backdrop.release(previewHost) } else { previewHost?.removeFromSuperview() }
        previewHost = nil
        listGlass = nil
        listStack.removeFromSuperview()
        previewStack.removeFromSuperview()
        if Backdrop.usesShapes(t), let g = Backdrop.glassShape(radius: 18, theme: t) {
            g.translatesAutoresizingMaskIntoConstraints = false
            backdrop.content.addSubview(g)
            let body = NSView()
            Backdrop.fill(g, with: body)
            body.addSubview(listStack)
            let trailing = g.trailingAnchor.constraint(equalTo: backdrop.content.trailingAnchor, constant: -12)
            listTrailing = trailing
            listTrailingBase = -12
            NSLayoutConstraint.activate([
                g.topAnchor.constraint(equalTo: rowView.bottomAnchor, constant: 6),
                g.leadingAnchor.constraint(equalTo: backdrop.content.leadingAnchor, constant: 12),
                trailing,
                g.bottomAnchor.constraint(equalTo: listStack.bottomAnchor, constant: 6),
                listStack.topAnchor.constraint(equalTo: body.topAnchor, constant: 6),
                listStack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 8),
                listStack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
            ])
            listGlass = g
        } else {
            backdrop.content.addSubview(listStack)
            NSLayoutConstraint.activate(listConstraints)
            listTrailing = listConstraints[2]
            listTrailingBase = -20
        }
        // The preview pane has the same surface as the list, and the height of the list beside it.
        let host: NSView, inner: NSView
        if Backdrop.usesShapes(t), let g = Backdrop.glassShape(radius: 18, theme: t) {
            g.translatesAutoresizingMaskIntoConstraints = false
            backdrop.content.addSubview(g)
            let body = NSView()
            Backdrop.fill(g, with: body)
            host = g; inner = body; previewIsGlass = true
        } else {
            let v = NSView()
            v.wantsLayer = true
            v.layer?.cornerRadius = 14
            v.layer?.backgroundColor = t.text.withAlphaComponent(0.06).cgColor
            backdrop.content.addSubview(v)
            host = v; inner = v; previewIsGlass = false
        }
        host.translatesAutoresizingMaskIntoConstraints = false
        inner.addSubview(previewStack)
        previewConstraints = [
            host.topAnchor.constraint(equalTo: rowView.bottomAnchor, constant: listGlass != nil ? 6 : 12),
            host.trailingAnchor.constraint(equalTo: backdrop.content.trailingAnchor, constant: -12),
            host.widthAnchor.constraint(equalToConstant: Self.previewW),
            host.bottomAnchor.constraint(equalTo: (listGlass ?? listStack).bottomAnchor),
            previewStack.topAnchor.constraint(equalTo: inner.topAnchor, constant: 12),
            previewStack.leadingAnchor.constraint(equalTo: inner.leadingAnchor, constant: 12),
            previewStack.trailingAnchor.constraint(equalTo: inner.trailingAnchor, constant: -12),
        ]
        NSLayoutConstraint.activate(previewConstraints)
        host.isHidden = true
        previewHost = host
        highlight.layer?.backgroundColor = t.selection.fill.cgColor
        highlight.layer?.cornerRadius = min(CGFloat(t.corner_radius), 7)
        for f in [field, aliasField] {
            f.font = t.font(2, weight: .medium)
            f.textColor = t.text
            setPlaceholder(f, f.placeholderAttributedString?.string ?? "")
        }
        for p in panes { p.apply(t) }
        modeBar.apply(t)
        emojiGrid.theme = t
        // A theme change resizes the window at once: the window's clear margin changes with the theme, and a glide would draw the glass that many points off its place meanwhile.
        refresh(animated: false)
    }

    // MARK: show / hide

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let opening = !(isVisible && !hiding && !previewing)
        if opening { show() } else { hide() }
        if opening { Metrics.shared.record(.show, since: t0) }
    }

    /// `mode` opens the panel in that mode instead of the default one, so the first layout is the right one.
    func show(takeKey: Bool = true, beside: NSRect? = nil, mode openMode: Mode? = nil) {
        applyPending()
        let mouse = NSEvent.mouseLocation
        let screen = beside.flatMap { r in NSScreen.screens.first { $0.frame.intersects(r) } }
            ?? (opensOnMainDisplay ? NSScreen.screens.first : NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        generation += 1
        latest.set(generation)
        hideToken += 1
        let fading = hiding
        hiding = false
        field.stringValue = ""
        resetReveal()
        mode = openMode ?? defaultMode
        modeBar.select(mode)
        setPlaceholder(field, mode.placeholder)
        leaderPath = []
        emojiSel = 0
        if mode == .leader { loadLeader() }
        if mode == .emoji { emojiItems = EmojiCatalog.search("") }
        levels = []
        pendingAlias = nil
        menu = nil
        recording = false
        openWithPath = ""
        pendingAnswers = 0
        scroll = 0
        aliasField.stringValue = ""
        focus = 0
        actionIdx = 0
        sel = 0
        highlightShown = false
        coreHits = suggestions()
        pluginHits = []
        results = coreHits
        if mode == .clipboard { loadClipboard(query: "") }
        if mode == .search, reopensLastCommand, let last = lastCommand { restore(last) }
        let wasVisible = panel.isVisible
        refresh(animated: false)
        if let f = screen?.visibleFrame, !wasVisible, let r = beside {
            placeBeside(r, in: f)
        } else if let f = screen?.visibleFrame, !wasVisible {
            setDrawnTopLeft(NSPoint(x: f.midX - drawnFrame.width / 2, y: f.minY + f.height * 0.78))
        }
        // A show during the closing shrink brings the face back to full size with the fade.
        backdrop.resetScale()
        if takeKey {
            previewing = false
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
        } else {
            panel.orderFrontRegardless()
        }
        if fading {
            // A direct alphaValue set would not stop the running fade-out; an animator group replaces it.
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.08; panel.animator().alphaValue = 1 }
        } else if !wasVisible && animates {
            // Readable from the first frame: only the face's size moves, so no fade from transparent delays the text.
            panel.alphaValue = 1
            if !Motion.reduced { backdrop.scaleIn(from: 0.97, duration: 0.1) }
        } else {
            panel.alphaValue = 1
        }
    }

    /// Shows `last` ready to run: its text typed and selected in the field (the next key replaces it), its row chosen. A row that is gone
    /// (an app uninstalled, a file deleted) leaves the usual empty opening rather than a different result under the old text.
    private func restore(_ last: (typed: String, path: String)) {
        if last.typed.isEmpty {
            guard let i = results.firstIndex(where: { $0.path == last.path }) else { return }
            sel = i
            return
        }
        let hits = shape(core.searchAll(last.typed))
        guard let i = hits.firstIndex(where: { $0.path == last.path }) else { return }
        field.stringValue = last.typed
        coreHits = hits
        results = hits
        sel = i
        // The query was not typed just now, so there is nothing to pause for.
        listRevealed = true
    }

    func hide() {
        guard panel.isVisible else { return }
        hideToken += 1
        let mine = hideToken
        guard animates else { panel.orderOut(nil); return }
        hiding = true
        if !Motion.reduced { backdrop.scaleOut(to: 0.97, duration: 0.12) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A show during the fade owns the panel again.
                guard let self, self.hideToken == mine else { return }
                self.hiding = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.backdrop.resetScale()
            }
        })
    }

    /// The four most used apps, shown under the empty field. Nothing has been used yet: nothing is suggested.
    private func suggestions() -> [Hit] { mode != .search ? [] : Array(shape(core.search("", limit: 4 + items.hidden.count).filter { $0.score > 0 }).prefix(4)) }

    /// Sets `f`'s placeholder. On the macOS 15 blur, under the theme's tint, the system placeholder colour drew as the same dark grey over
    /// any window and measured 1.3:1 over a dark window and 1.1:1 over a white one, so there it takes the theme's text colour at a fixed
    /// strength: at 0.28 it measures 2.5 to 2.7:1, near the 2.3 to 2.5:1 of the system colour on glass. `--contrast-proof --no-glass` measures it.
    /// The field editor draws the placeholder of the field being typed in and ignores the field's own truncation, so a placeholder wider than
    /// the field, such as Text mode's, ends in "…" only through its own paragraph style; without it the editor cuts it off mid-letter.
    private func setPlaceholder(_ f: NSTextField, _ s: String) {
        let p = NSMutableParagraphStyle()
        p.alignment = f.alignment
        p.lineBreakMode = .byTruncatingTail
        let blur = theme.material == "glass" && !Backdrop.usesShapes(theme)
        f.placeholderAttributedString = NSAttributedString(string: s, attributes: [.foregroundColor: blur ? theme.text.withAlphaComponent(0.28) : .placeholderTextColor, .font: f.font ?? .systemFont(ofSize: NSFont.systemFontSize), .paragraphStyle: p])
    }

    func windowDidResignKey(_ notification: Notification) { if !previewing && !staysOpen { hide() } }

    /// A theme picked in Settings shows on the open panel, so its crossfade can be watched; the panel does not take focus from Settings.
    func preview(_ t: Theme, beside settings: NSRect?) {
        if panel.isVisible && !hiding { pendingTheme = nil; apply(t); return }
        previewing = true
        show(takeKey: false, beside: settings)
        pendingTheme = t
        DispatchQueue.main.asyncAfter(deadline: .now() + (animates ? 0.25 : 0)) { [weak self] in
            MainActor.assumeIsolated { self?.applyPending() }
        }
    }

    /// The newest picked theme must reach the panel whatever ends the preview first: the timer, Settings closing or the shortcut.
    private func applyPending() {
        guard let t = pendingTheme else { return }
        pendingTheme = nil
        apply(t)
    }

    /// To the right of `r`, else to its left, else above or below it; never over it, so the theme picker stays clickable.
    private func placeBeside(_ r: NSRect, in f: NSRect) {
        let w = drawnFrame.width, h = drawnFrame.height, gap: CGFloat = 12
        var x = r.maxX + gap
        var top = min(r.maxY, f.maxY)
        if x + w > f.maxX { x = r.minX - gap - w }
        if x < f.minX {
            x = min(max(r.minX, f.minX), f.maxX - w)
            top = r.maxY + gap + h <= f.maxY ? r.maxY + gap + h : r.minY - gap
        }
        setDrawnTopLeft(NSPoint(x: x, y: top))
    }

    /// What the panel draws: the window less the clear margin its glass shadows live in. Placement, gaps and overlap checks use this, never the window.
    var drawnFrame: NSRect { panel.frame.insetBy(dx: windowMargin, dy: windowMargin) }
    /// The margin the window's current frame was sized with; `backdrop.margin` changes first when the theme does.
    private var windowMargin: CGFloat = 0

    private func setDrawnTopLeft(_ p: NSPoint) {
        panel.setFrameTopLeftPoint(NSPoint(x: p.x - windowMargin, y: p.y + windowMargin))
    }

    /// Settings closed or lost focus: the preview panel goes away.
    func endPreview() {
        applyPending()
        guard previewing else { return }
        previewing = false
        hide()
    }

    /// Re-runs the current query, for example after the app list changed.
    /// The highlight stays on the same item, since the index can change while someone is choosing; a folder being browsed is read again off the main thread.
    func reload() {
        guard isVisible else { return }
        if !levels.isEmpty {
            readListing(keeping: results.indices.contains(sel) ? results[sel].path : nil, reload: true)
            return
        }
        update(query: field.stringValue, keeping: results.indices.contains(sel) ? results[sel].path : nil)
    }

    // MARK: state

    /// Core results show at once; plugin results are appended when they arrive, never holding the list up.
    /// `waitForPlugins` makes that arrival synchronous, for snapshots.
    func update(query: String, waitForPlugins: Bool = false, keeping: String? = nil) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { if !waitForPlugins { Metrics.shared.record(.key, since: t0) } }
        self.keeping = keeping
        generation += 1
        let gen = generation
        latest.set(gen)
        pendingAnswers = 0
        scroll = 0
        pluginHits = []
        if query.isEmpty { resetReveal() }
        switch mode {
        case .text: updateText(query, generation: gen, waitForPlugins: waitForPlugins); return
        case .emoji: emojiItems = EmojiCatalog.search(query); emojiSel = 0; refresh(); return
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
            coreHits = shape(core.searchAll(query))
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
        coreHits = shape(apps + coreHits.filter { $0.kind != "app" && !appPaths.contains($0.path) && Self.matches(query, $0.name) })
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

    /// Text mode: currency and time zones answer at once; sums and units come from the plugins a moment later.
    private func updateText(_ query: String, generation gen: Int, waitForPlugins: Bool) {
        let q = query.trimmingCharacters(in: .whitespaces)
        coreHits = q.isEmpty ? [] : TextEngine.quick(q).map { Hit(name: $0.title, path: "", score: 0, reason: "text", subtitle: $0.detail, copy: $0.copy) }
        results = coreHits
        sel = 0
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

    /// Whether the letters of `query` appear in order in `name`, ignoring case: the loosest test a file row can pass and still be the answer to the next key.
    private static func matches(_ query: String, _ name: String) -> Bool {
        var rest = name.lowercased()[...]
        for c in query.lowercased() where c != " " {
            guard let i = rest.firstIndex(of: c) else { return false }
            rest = rest[rest.index(after: i)...]
        }
        return true
    }

    private func selection(in list: [Hit]) -> Int {
        keeping.flatMap { p in list.firstIndex { $0.path == p } } ?? 0
    }

    /// The file search answered: its list replaces the apps-only one, and the highlight stays on the row the person moved to.
    private func appendFiles(_ hits: [Hit], generation gen: Int) {
        guard gen == generation else { return }
        pendingAnswers -= 1
        let keep = (sel > 0 && results.indices.contains(sel) ? results[sel].path : nil) ?? keeping
        coreHits = shape(hits)
        results = coreHits + pluginHits
        sel = keep.flatMap { p in results.firstIndex { $0.path == p } } ?? 0
        refresh()
    }

    private func append(_ answer: PluginAnswer, generation gen: Int) {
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
        }
        refresh()
    }

    /// Apps show their own icon. Files and folders show their type's icon, one per extension, so a long list of results stays light.
    private func icon(_ h: Hit) -> NSImage {
        let key: String
        let make: () -> NSImage
        switch h.kind {
        case "file":
            let ext = (h.path as NSString).pathExtension.lowercased()
            key = "ext:" + ext
            make = { NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data) }
        case "folder":
            key = "folder"
            make = { NSWorkspace.shared.icon(for: .folder) }
        default:
            key = h.path
            make = { NSWorkspace.shared.icon(forFile: h.path) }
        }
        if let i = iconCache[key] { return i }
        let i = Self.small(make())
        iconCache[key] = i
        return i
    }

    /// Keeps one 128-pixel picture of an icon instead of every size the system can draw it at; a cache of full icons grew by tens of megabytes.
    private static func small(_ icon: NSImage) -> NSImage {
        var rect = NSRect(x: 0, y: 0, width: 128, height: 128)
        guard let cg = icon.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return icon }
        return NSImage(cgImage: cg, size: NSSize(width: 64, height: 64))
    }

    private var subject: String { field.stringValue }
    private var subjectHint: String { field.placeholderAttributedString?.string ?? "" }
    /// Search with a query typed and the pause not over: the panes show, the list waits. Folders, aliases and the empty-result rows are never held.
    private var listHeld: Bool { mode == .search && listPause > 0 && !listRevealed && !field.stringValue.isEmpty && levels.isEmpty && pendingAlias == nil }

    /// Draws the list now (↓, ↑, Tab, or the pause ending) and keeps it drawn for the rest of this query session.
    private func revealList() {
        revealToken += 1
        guard !listRevealed else { return }
        listRevealed = true
        refresh(animated: false)
        if panel.isVisible && listPause > 0 { fadeListIn() }
    }

    /// Restarts the wait after a key; the list appears `listPause` after the last one.
    private func scheduleReveal() {
        revealToken += 1
        guard listHeld else { return }
        let mine = revealToken
        DispatchQueue.main.asyncAfter(deadline: .now() + listPause) { [weak self] in
            MainActor.assumeIsolated { if let self, self.revealToken == mine { self.revealList() } }
        }
    }

    private func resetReveal() { revealToken += 1; listRevealed = false }

    /// The list settles in over 90 ms; Reduce Motion and snapshots draw it at once.
    private func fadeListIn() {
        guard moves else { return }
        for v in [listStack as NSView] + (listGlass.map { [$0] } ?? []) {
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

    private func refresh(animated: Bool = true) {
        let hasQuery = !field.stringValue.isEmpty
        let browsing = !levels.isEmpty
        let leading = mode == .leader || mode == .emoji || mode == .clipboard
        let hit = !leading && (hasQuery || browsing) && results.indices.contains(sel) ? results[sel] : nil
        let pluginHit = hit?.isPlugin == true
        let actionVisible = hit != nil
        let acts = actionList(for: pluginHit ? nil : hit)
        actionIdx = max(0, min(actionIdx, acts.count - 1))
        let act = acts[actionIdx].act
        let targetVisible = actionVisible && !pluginHit && Self.needsTarget(act)
        if focus == 2 && !targetVisible { focus = actionVisible ? 1 : 0 }
        if focus == 1 && !actionVisible { focus = 0 }
        if !actionVisible || pluginHit { menu = nil }
        if act == .openWith, let h = hit, openWithPath != h.path { loadOpenWith(h) }
        switch mode {
        case .leader: panes[0].set(icon: nil, text: leaderTrail, showsField: false, symbol: "keyboard")
        case .clipboard: panes[0].set(icon: nil, text: history == nil ? "" : "\(history!.entries.count) copied", query: subject, hint: subjectHint, showsField: true, symbol: "doc.on.clipboard")
        case .emoji: panes[0].set(icon: nil, text: emojiItems.indices.contains(emojiSel) ? emojiItems[emojiSel].glyph + " " + emojiItems[emojiSel].name : "", query: subject, hint: subjectHint, showsField: true, symbol: emojiItems.isEmpty ? "face.smiling" : nil)
        default: panes[0].set(icon: pluginHit || hit?.isText == true ? nil : hit.map { icon($0) }, text: hit?.name ?? "", query: subject, hint: subjectHint, showsField: true, symbol: hit?.isText == true ? "equal.square" : pluginHit ? "puzzlepiece.extension" : hit == nil ? "magnifyingglass" : nil)
        }
        panes[1].set(icon: nil, text: pluginHit ? (hit?.copy == nil ? "—" : "Copy") : acts[actionIdx].title, showsField: false, symbol: pluginHit ? "doc.on.doc" : "bolt.fill")
        switch act {
        case .openWith where targetVisible && openWithApps.indices.contains(owIdx):
            panes[2].set(icon: Self.small(NSWorkspace.shared.icon(forFile: openWithApps[owIdx].path)), text: Self.appName(openWithApps[owIdx]), showsField: false)
        case .openWith where targetVisible:
            panes[2].set(icon: nil, text: "No app", showsField: false, symbol: "questionmark.app")
        case .quit where targetVisible:
            panes[2].set(icon: nil, text: "Quit \(hit?.name ?? "")?", showsField: false, symbol: "power")
        default:
            panes[2].set(icon: nil, text: "", query: aliasField.stringValue, hint: aliasField.placeholderAttributedString?.string ?? "", showsField: true, symbol: "character.cursor.ibeam")
        }
        for (i, p) in panes.enumerated() { p.active = i == focus }
        // Action leaves with its result, so it returns with the default action, never a leftover choice.
        if !actionVisible { actionIdx = 0 }
        let shown = [true, actionVisible, targetVisible]
        let animateIn = animated && moves && panel.isVisible
        for (p, on) in zip(panes, shown) where p.isHidden == on {
            p.isHidden = !on
            if on && animateIn { p.slideIn() }
        }

        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        var selectedRow: RowView?
        func add(icon: NSImage? = nil, title: String, badge: String? = nil, twoLines: Bool = false, selected: Bool) {
            let row = RowView(theme: theme, icon: icon, title: title, badge: badge, twoLines: twoLines, selected: selected)
            listStack.addArrangedSubview(row)
            if selected { selectedRow = row }
        }
        let warning = ([themeWarning] + pluginWarnings.suffix(3).map { Optional($0) }).compactMap { $0 }.joined(separator: "\n")
        if !warning.isEmpty, focus != 1 {
            let l = NSTextField(wrappingLabelWithString: warning)
            l.font = theme.font(-2)
            l.textColor = theme.accent
            l.preferredMaxLayoutWidth = minW - 40
            listStack.addArrangedSubview(l)
        }
        // The result list drops under the active pane; with the action pane focused it lists actions.
        if mode == .leader {
            let level = leaderLevel
            if !leaderProblems.isEmpty {
                let l = NSTextField(wrappingLabelWithString: leaderProblems.prefix(2).joined(separator: "\n") + " Edit leader.txt in the data folder.")
                l.font = theme.font(-2)
                l.textColor = theme.accent
                l.preferredMaxLayoutWidth = minW - 40
                listStack.addArrangedSubview(l)
            }
            if level.isEmpty { add(title: "No leader keys. Add some to leader.txt.", selected: false) }
            for n in level { add(title: "\(n.key)   \(n.label)", badge: n.isGroup ? RowView.groupChevron : n.target, selected: false) }
        } else if mode == .emoji {
            emojiGrid.set(emojiItems, selected: emojiSel)
            listStack.addArrangedSubview(emojiGrid)
        } else if let rows = menu, let h = hit {
            let c = NSTextField(labelWithString: "Actions for “\(h.name)”")
            c.font = theme.font(-3, weight: .semibold)
            c.textColor = theme.secondary
            listStack.addArrangedSubview(c)
            for (i, r) in rows.enumerated() { add(title: r.title, badge: r.badge, selected: i == menuIdx) }
        } else if recording {
            let c = NSTextField(wrappingLabelWithString: "Press the shortcut for “\(recordingFor?.name ?? "")” (it needs ⌘, ⌃ or ⌥). Esc cancels.")
            c.font = theme.font(-1)
            c.textColor = theme.text
            c.preferredMaxLayoutWidth = minW - 40
            listStack.addArrangedSubview(c)
        } else if focus == 1 && pluginHit {
            add(title: "Copy", selected: true)
        } else if focus == 1 {
            for (i, a) in acts.enumerated() { add(title: a.title, badge: a.keys, selected: i == actionIdx) }
        } else if focus == 2 && act == .openWith {
            for (i, u) in openWithApps.enumerated() { add(icon: Self.small(NSWorkspace.shared.icon(forFile: u.path)), title: Self.appName(u), badge: i == 0 ? "default" : nil, selected: i == owIdx) }
            if openWithApps.isEmpty { add(title: "No app can open this file", selected: false) }
        } else if focus == 2 && act == .quit, let h = hit {
            let c = NSTextField(labelWithString: quitQuestion(h))
            c.font = theme.font(-1)
            c.textColor = theme.text
            listStack.addArrangedSubview(c)
            add(title: "Quit \(h.name)", badge: "↵ confirm · esc cancel", selected: true)
        } else {
            func caption(_ text: String) {
                let c = NSTextField(labelWithString: text)
                c.font = theme.font(-3, weight: .semibold)
                c.textColor = theme.secondary
                c.lineBreakMode = .byTruncatingHead
                c.preferredMaxLayoutWidth = minW - 40
                c.setContentCompressionResistancePriority(RowView.titleResistance, for: .horizontal)
                listStack.addArrangedSubview(c)
            }
            func emptyState(_ title: String, _ detail: String, symbol: String = "magnifyingglass") {
                let v = EmptyStateView(theme: theme, symbol: symbol, title: title, detail: detail, width: minW - 40)
                listStack.addArrangedSubview(v)
                v.leadingAnchor.constraint(equalTo: listStack.leadingAnchor).isActive = true
                v.trailingAnchor.constraint(equalTo: listStack.trailingAnchor).isActive = true
            }
            if mode == .clipboard {
                let status = history?.access ?? .off
                let notice: String? = switch status {
                case .off: "Clipboard history is off. Turn it on in Settings › Privacy."
                case .waiting: "Waiting for you to allow Launcher under Privacy & Security › Paste from Other Apps."
                case .denied: "macOS is blocking Launcher from reading the clipboard. Change it under Privacy & Security › Paste from Other Apps."
                case .ok: nil
                }
                if let notice { caption(notice) }
                else if results.isEmpty {
                    if hasQuery { emptyState("No results", "Nothing copied matches “\(field.stringValue)”") }
                    else { caption("Nothing copied yet. What you copy appears here.") }
                }
            } else if browsing {
                caption(trail())
            } else if let a = pendingAlias {
                caption("Alias “\(a)” · choose what it opens")
            } else if !hasQuery && !results.isEmpty {
                caption("Suggestions · by use")
            } else if mode == .search && hasQuery && !results.isEmpty {
                caption("\(results.count) \(results.count == 1 ? "result" : "results") · “\(field.stringValue)”")
            } else if mode == .text && !hasQuery {
                caption("12*3 · 5 km to mi · 100 usd to eur · time in tokyo · 3pm london to tokyo")
            }
            if mode == .text && results.isEmpty && hasQuery && pendingAnswers == 0 {
                caption("No answer for “\(field.stringValue)”")
            } else if mode != .clipboard && results.isEmpty && !browsing && hasQuery && pendingAnswers > 0 {
                // The searches have not answered yet. A blank line keeps the list's surface drawn at the height the caption will have,
                // instead of hiding it for the frame or two before "Nothing found" appears.
                caption(" ")
            } else if mode != .clipboard && results.isEmpty && (browsing && browseReady || !browsing && hasQuery && pendingAnswers == 0) {
                if browsing { emptyState("Empty folder", "Nothing inside to show", symbol: "folder") }
                else { emptyState("No results", "Nothing matches “\(field.stringValue)”") }
                if !browsing && pendingAlias == nil {
                    add(title: "Create alias “\(field.stringValue)”…", selected: true)
                }
            }
            // A long list (a folder's children) shows a window of rows that follows the selection.
            if sel < scroll { scroll = sel } else if sel >= scroll + Self.maxRows { scroll = sel - Self.maxRows + 1 }
            scroll = max(0, min(scroll, results.count - Self.maxRows))
            for (i, h) in results.enumerated() where i >= scroll && i < scroll + Self.maxRows && !listHeld {
                if h.isClip {
                    let thumb = clipEntry(h).flatMap { history?.thumbPath($0) }.flatMap { Self.picture($0) }
                    // Every row has an icon, so titles line up: the thumbnail of a picture, a symbol for text and a link.
                    let symbol = clipEntry(h).map { ClipboardHistory.kind($0) == "link" ? "link" : "doc.text" } ?? "doc.text"
                    add(icon: thumb ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil), title: h.name, badge: h.subtitle, twoLines: true, selected: i == sel)
                    continue
                }
                if h.isPlugin || h.isText {
                    add(title: h.name, badge: h.subtitle, selected: i == sel)
                    continue
                }
                add(icon: icon(h), title: h.name, badge: badge(h, browsing: browsing), twoLines: true, selected: i == sel)
            }
        }
        let previewEntry = mode == .clipboard && results.indices.contains(sel) ? clipEntry(results[sel]) : nil
        fillPreview(previewEntry)
        // One result or six, a result list or an action list, the list keeps the height of six rows so the window does not resize between keys.
        if previewEntry == nil && mode != .emoji && !listStack.arrangedSubviews.isEmpty {
            let caption = NSTextField(labelWithString: " ")
            caption.font = theme.font(-3, weight: .semibold)
            listMinHeight?.constant = caption.fittingSize.height + Self.sixRowsBelowCaption
        }
        listGlass?.isHidden = listStack.arrangedSubviews.isEmpty
        listStack.layoutSubtreeIfNeeded()

        let panesW = paneW * CGFloat(shown.filter { $0 }.count) + Self.gap * CGFloat(shown.filter { $0 }.count - 1) + 40
        let h: CGFloat = 18 + Self.barH + 150 + 12 + listStack.fittingSize.height + 16
        var f = panel.frame
        let top = f.maxY - windowMargin, mid = f.midX
        let m2 = 2 * backdrop.margin
        windowMargin = backdrop.margin
        f.size.height = max(h, 190 + Self.barH) + m2
        f.size.width = max(panesW, minW + (previewEntry == nil ? 0 : Self.previewW + 12)) + m2
        f.origin = NSPoint(x: mid - f.width / 2, y: top + windowMargin - f.height)
        let chosen = selectedRow
        // The window takes its new size at once: gliding it for 200 ms drew overlapping panes and cut labels at every keystroke.
        panel.setFrame(f, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        moveHighlight(to: chosen, animated: animated && moves && panel.isVisible)
    }

    /// The second line of a result: its kind, "alias" or "learned" when that is why it ranks, and where it lives
    /// ("Application · /Applications", "File · ~/Downloads", "Application · “sfi” used 3×"). Inside a folder the place is the trail above, so it is left out.
    private func badge(_ h: Hit, browsing: Bool) -> String? {
        var parts: [String] = [h.kind == "file" ? "File" : h.isFolder ? "Folder" : "Application"]
        if h.reason == "alias" { parts.append("alias") } else if h.reason == "learned" {
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
            let n = typed.isEmpty ? 0 : core.uses(typed, path: h.path)
            parts.append(n > 0 ? "“\(typed)” used \(n)×" : "learned")
        }
        if !browsing && !h.path.isEmpty { parts.append(Self.shortPath((h.path as NSString).deletingLastPathComponent)) }
        return parts.joined(separator: " · ")
    }

    private static func shortPath(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }

    /// "~/Downloads › Viagem": the first folder entered in full, then each level's name.
    private func trail() -> String {
        guard let first = levels.first else { return "" }
        return ([Self.shortPath(first.dir)] + levels.dropFirst().map { ($0.dir as NSString).lastPathComponent }).joined(separator: " › ")
    }

    private func moveHighlight(to row: RowView?, animated: Bool) {
        guard let row else { highlight.isHidden = true; highlightShown = false; return }
        let target = row.frame
        highlight.isHidden = false
        // Reverse-video ink (such as dark text on Retro Phosphor's amber bar) blends into the unselected background while a gliding highlight is still on its way.
        if animated && highlightShown && !theme.selection.inverts {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                highlight.animator().frame = target
            }
        } else {
            highlight.frame = target
        }
        highlightShown = true
    }

    /// Drives the panel to a state without keyboard input; used by --snapshot.
    func debugState(query: String, focus: Int = 0, action: Int = 0, alias: String = "") {
        show()
        field.stringValue = query
        update(query: query, waitForPlugins: true)
        actionIdx = action
        aliasField.stringValue = alias
        self.focus = focus
        refresh()
    }

    /// Types a query through the real asynchronous path (core rows now, plugin rows when they arrive); used by --async-proof.
    func debugTypeAsync(_ query: String) {
        field.stringValue = query
        update(query: query)
    }

    /// Which panes show, the chosen action and the focused pane, for proof output.
    var debugSummary: String { "panes=" + zip(["subject", "action", "target"], panes).filter { !$0.1.isHidden }.map { $0.0 }.joined(separator: "+") + " action=\(actionNow.title) focus=\(focus) rows=\(debugRows.count) frame=\(panel.frame)" }
    /// Delivers a key to the panel window through its own event dispatch, as the system would.
    func debugKey(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { panel.sendEvent(e) }
        }
    }
    var debugMode: Mode { mode }
    var debugDrawn: NSRect { drawnFrame }
    var debugListHidden: Bool { listGlass?.isHidden == true }
    var debugEmoji: (count: Int, selected: String) { (emojiItems.count, emojiItems.indices.contains(emojiSel) ? emojiItems[emojiSel].name : "") }
    var debugTrail: String { leaderTrail }
    var debugSubject: String { field.stringValue }
    var debugCaretSelection: NSRange { fieldEditor?.selectedRange ?? NSRange(location: -1, length: 0) }
    var debugContentSize: CGSize { backdrop.content.frame.size }
    var debugRows: [String] { results.map { ($0.isPlugin ? "plugin: " : "core: ") + $0.name + ($0.kind.map { " [\($0)]" } ?? "") } }
    private var fieldEditor: NSTextView? { panel.fieldEditor(false, for: field) as? NSTextView }
    var debugCaret: Int { fieldEditor?.selectedRange.location ?? -1 }
    func debugSetCaret(_ n: Int) { fieldEditor?.setSelectedRange(NSRange(location: n, length: 0)) }
    var debugSelected: String { results.indices.contains(sel) ? results[sel].name : "" }
    /// What the list shows, in order, for proof output: the trail or empty-state lines and the visible rows.
    var debugListWithBadges: [String] { listStack.arrangedSubviews.compactMap { v in (v as? NSTextField)?.stringValue ?? (v as? EmptyStateView).map { $0.title + " | " + $0.detail } ?? (v as? RowView).map { $0.title + ($0.badge.map { " | " + $0 } ?? "") } } }
    /// The preview pane's copy (its text, or "[picture WxH]" as drawn) and the line saying where and when it was copied.
    var debugPreview: String {
        guard previewHost?.isHidden == false else { return "" }
        return previewStack.arrangedSubviews.dropFirst().prefix(2).map { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSImageView).map { "[picture \(Int($0.frame.width))x\(Int($0.frame.height))]" } ?? "" }.joined(separator: " | ")
    }
    var debugPreviewHeading: String { (previewStack.arrangedSubviews.first as? NSTextField)?.stringValue ?? "" }
    /// Points between the last key row and the bottom of the preview's surface.
    var debugPreviewBottomGap: CGFloat {
        guard let host = previewHost, host.isHidden == false, let last = previewStack.arrangedSubviews.last else { return -1 }
        panel.contentView?.layoutSubtreeIfNeeded()
        return last.convert(last.bounds, to: host).minY
    }
    /// The keys listed under the preview, as "key title".
    var debugPreviewKeys: [String] {
        guard let k = previewStack.arrangedSubviews.first(where: { $0.identifier?.rawValue == "clip-keys" }) as? NSStackView else { return [] }
        return k.arrangedSubviews.map { ($0 as? NSStackView)?.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: " ") ?? "" }
    }
    /// Whether every clipboard row draws its "type · age" whole.
    var debugSubtitlesWhole: Bool {
        panel.contentView?.layoutSubtreeIfNeeded()
        let fields = listStack.arrangedSubviews.compactMap { ($0 as? RowView)?.subtitleField }
        return !fields.isEmpty && fields.allSatisfy { $0.frame.width >= $0.fittingSize.width - 0.5 }
    }
    /// Points by which the chosen row's right edge passes the highlight's.
    var debugHighlightShort: CGFloat {
        guard let row = listStack.arrangedSubviews.compactMap({ $0 as? RowView }).first(where: { $0.frame.contains(CGPoint(x: highlight.frame.midX, y: highlight.frame.midY)) }) else { return .infinity }
        return row.frame.maxX - highlight.frame.maxX
    }
    /// Every visible text the panel draws in `t`'s secondary colour, every row's badge/subtitle (selected rows may take another colour),
    /// and the keycaps' letters in its text colour (the red Delete keycap is destructive red by design, not a secondary label), with its box in window coordinates.
    func debugSecondaryLabels(_ t: Theme) -> [(text: String, rect: NSRect)] {
        panel.contentView?.layoutSubtreeIfNeeded()
        func same(_ c: NSColor?, _ want: NSColor) -> Bool {
            guard let a = c?.usingColorSpace(.sRGB), let b = want.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) < 0.002 && abs(a.greenComponent - b.greenComponent) < 0.002 && abs(a.blueComponent - b.blueComponent) < 0.002 && abs(a.alphaComponent - b.alphaComponent) < 0.002
        }
        var out: [(text: String, rect: NSRect)] = []
        func walk(_ v: NSView) {
            guard !v.isHidden, v.alphaValue > 0 else { return }
            if let f = v as? NSTextField, !f.stringValue.isEmpty,
               same(f.textColor, t.secondary) || f.identifier?.rawValue == "row-badge" || (f.identifier?.rawValue == "keycap" && same(f.textColor, t.text)) { out.append((f.stringValue, f.convert(f.bounds, to: nil))) }
            if let g = v as? EmojiGrid { let f = g.debugFoot; if !f.text.isEmpty { out.append((f.text, g.convert(f.rect, to: nil))) } }
            v.subviews.forEach(walk)
        }
        if let c = panel.contentView { walk(c) }
        return out
    }
    /// What the Subject pane shows of the query typed (the text field is not drawn): its line count and whether its end, where the caret is, is in view.
    /// Nil while nothing is typed.
    var debugSubjectText: (lines: Int, whole: Bool, endShown: Bool)? {
        panel.contentView?.layoutSubtreeIfNeeded()
        let q = panes[0].debugQuery
        guard !q.isHint, !field.stringValue.isEmpty else { return nil }
        return (1, q.text == field.stringValue, q.text.hasSuffix(String(field.stringValue.suffix(1))))
    }
    /// The Subject pane's hint while nothing is typed.
    var debugSubjectHint: String? { let q = panes[0].debugQuery; return q.isHint ? q.text : nil }
    /// Whether any pane draws a text field, and the pane captions it shows (none: the panes carry only an icon, a name and what was typed).
    var debugPaneChrome: (fieldDrawn: Bool, captions: [String]) {
        panel.contentView?.layoutSubtreeIfNeeded()
        let names = ["SUBJECT", "ACTION", "TARGET"]
        func texts(_ v: NSView) -> [String] { (v as? NSTextField).map { [$0.stringValue] } ?? [] + v.subviews.flatMap(texts) }
        return (panes.contains { $0.debugFieldDrawn }, panes.flatMap { p in texts(p).filter { names.contains($0.uppercased()) } })
    }
    var debugSubjectUnderlined: String { panes[0].debugUnderlined }
    /// The selected row's title and its box in window coordinates, while a row is selected.
    var debugSelectedTitle: (text: String, rect: NSRect)? {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard highlightShown, !highlight.isHidden,
              let row = listStack.arrangedSubviews.compactMap({ $0 as? RowView }).first(where: { $0.frame.contains(CGPoint(x: highlight.frame.midX, y: highlight.frame.midY)) }),
              let t = row.titleField, !t.stringValue.isEmpty else { return nil }
        return (t.stringValue, t.convert(t.bounds, to: nil))
    }
    /// Where the highlight is drawn right now, mid-glide included; its frame property already holds the glide's end.
    var debugSelectionDrawn: NSRect? { highlightShown && !highlight.isHidden ? highlight.layer?.presentation().map { highlight.superview?.convert($0.frame, to: nil) ?? $0.frame } : nil }
    /// The selection highlight's box in window coordinates, while it shows.
    var debugSelectionFrame: NSRect? { highlightShown && !highlight.isHidden ? highlight.convert(highlight.bounds, to: nil) : nil }
    /// True when glass shapes float inside the window with their own shadows' room and the window adds none; `glass` says whether this theme must use shapes.
    func debugShadowOnlyFromShapes(glass: Bool) -> Bool {
        let room = backdrop.frame.width - backdrop.glassFrame.width
        return glass ? (backdrop.margin == Backdrop.glassMargin && !panel.hasShadow && abs(room - 2 * Backdrop.glassMargin) < 0.5)
                     : (backdrop.margin == 0 && panel.hasShadow && abs(room) < 0.5)
    }
    /// Whether the content layer is crossfading between two themes; Core Animation keys a transition by its own name.
    var debugCrossfading: Bool { backdrop.layer?.animation(forKey: kCATransition) != nil }
    /// Top edge of the glass as it is on screen, from the window and the glass view, not from this controller's bookkeeping.
    var debugGlassTop: CGFloat { panel.frame.minY + backdrop.glassFrame.maxY }
    /// Whether the first clipboard row's title is cut: drawn narrower than its text.
    var debugFirstTitleCut: Bool {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let t = listStack.arrangedSubviews.compactMap({ ($0 as? RowView)?.titleField }).first else { return false }
        return t.frame.width < t.fittingSize.width - 0.5
    }
    var debugList: [String] { listStack.arrangedSubviews.compactMap { v in (v as? NSTextField)?.stringValue ?? (v as? EmptyStateView)?.title ?? (v as? RowView)?.title } }

    /// The panel's alpha as the window has it now.
    var debugAlpha: CGFloat { panel.alphaValue }
    /// The panel face's scale as drawn right now, which a running shrink or grow shows and the model value would not.
    var debugScale: CGFloat { backdrop.layer?.presentation()?.transform.m11 ?? 1 }
    var debugWindowNumber: Int { panel.windowNumber }

    /// A capture of the window as the screen shows it; `snapshot` redraws the layers into a bitmap, which shows faded layers twice.
    func captureScreen(to path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-l", "\(panel.windowNumber)", "-o", path]
        try? p.run(); p.waitUntilExit()
    }

    func snapshot(to path: String) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        // cacheDisplay draws a hidden pane's contents at the stack's origin, over the pane beside it; a real window does not. The next
        // `debugState` fills them again.
        panes.filter { $0.isHidden }.forEach { $0.set(icon: nil, text: "", showsField: false) }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// → on a folder lists its children; ← goes back to the query and row it was entered from.
    private func enterFolder() {
        guard focus == 0, results.indices.contains(sel), results[sel].isFolder else { return }
        levels.append(Level(dir: results[sel].path, backQuery: field.stringValue))
        field.stringValue = ""
        readListing()
    }

    /// Reads the browsed folder off the main thread; keys then narrow it in memory. The shown rows stay until it answers.
    /// A `reload` keeps narrowing the listing already held; entering or leaving a folder waits for the new one.
    private func readListing(keeping: String? = nil, reload: Bool = false) {
        guard let dir = levels.last?.dir else { return }
        if !reload { browseReady = false }
        let core = self.core
        fileQueue.async { [weak self] in
            core.browseRead(dir)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.levels.last?.dir == dir else { return }
                self.browseReady = true
                self.update(query: self.field.stringValue, keeping: keeping)
            } }
        }
    }

    private func leaveFolder() {
        guard let l = levels.popLast() else { return }
        field.stringValue = l.backQuery
        // Setting the text leaves the caret at the start; typing and → must continue from the end.
        field.currentEditor()?.selectedRange = NSRange(location: (l.backQuery as NSString).length, length: 0)
        // The row it was entered from is found again by its path; the list may have changed meanwhile.
        if levels.isEmpty { update(query: l.backQuery, keeping: l.dir) } else { readListing(keeping: l.dir) }
    }

    private func setFocus(_ n: Int) {
        focus = n
        refresh(animated: false)
        panel.makeFirstResponder(n == 2 ? aliasField : field)
    }

    // MARK: modes

    /// Switches the panel to another mode with an empty field; each mode keeps nothing of the one before.
    func setMode(_ m: Mode) {
        mode = m
        resetReveal()
        modeBar.select(m)
        field.stringValue = ""
        setPlaceholder(field, m.placeholder)
        levels = []
        pendingAlias = nil
        menu = nil
        recording = false
        focus = 0
        actionIdx = 0
        sel = 0
        leaderPath = []
        emojiSel = 0
        coreHits = suggestions()
        pluginHits = []
        results = coreHits
        if m == .leader { loadLeader() }
        update(query: "")
        panel.makeFirstResponder(m == .leader ? nil : field)
    }

    /// Clipboard mode: what was copied, pinned first, narrowed to the entries holding every word typed; the row `keeping` stays chosen.
    private func loadClipboard(query: String, keeping: String? = nil) {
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

    private func pinClipboard() {
        guard results.indices.contains(sel), let h = history else { return }
        let text = results[sel].path
        h.togglePin(text)
        update(query: field.stringValue, keeping: text)
    }

    private func deleteClipboard() {
        guard results.indices.contains(sel), let h = history else { return }
        h.delete(results[sel].path)
        // The next entry takes the place, so a second ⌘⌫ deletes the one after, not the top one.
        let at = sel
        update(query: field.stringValue)
        sel = max(0, min(at, results.count - 1))
        refresh()
    }

    private func runClipboard() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]), let h = history else { return }
        paste(what: e.image == nil ? "“\(ClipboardHistory.preview(e.text).prefix(24))”" : "the picture") { h.put(e, on: $0) }
        h.markSeen()
    }

    /// ⌘C: puts the chosen entry back on the clipboard without pasting it.
    private func copyAgain() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]), let h = history else { return }
        h.put(e, on: pasteboard)
        h.markSeen()
        notify(e.image == nil ? "Copied “\(ClipboardHistory.preview(e.text).prefix(24))” again" : "Copied the picture again", typed: "", path: "")
        hide()
    }

    private func clipEntry(_ h: Hit) -> ClipEntry? { h.isClip ? history?.entries.first { $0.key == h.path } : nil }

    private static let pictures: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 64; return c }()
    /// A kept picture's small file, loaded once; the cache is bounded, so deleted entries do not pile up.
    private static func picture(_ path: String) -> NSImage? {
        if let c = pictures.object(forKey: path as NSString) { return c }
        guard let i = NSImage(contentsOfFile: path) else { return nil }
        pictures.setObject(i, forKey: path as NSString)
        return i
    }

    /// Fills the preview pane for the chosen entry, or hides it. The list beside it is made at least as tall, so both surfaces end together.
    private func fillPreview(_ e: ClipEntry?) {
        previewStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        previewHost?.isHidden = e == nil
        listTrailing?.constant = listTrailingBase - (e == nil ? 0 : Self.previewW + 12)
        guard let e else { listMinHeight?.constant = 0; return }
        let inner = Self.previewW - 24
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
            t.lineBreakMode = .byTruncatingTail
            t.preferredMaxLayoutWidth = inner
            body = t
        }
        let keys = NSStackView(views: [("↵", "Paste", false), ("⌘C", "Copy again", false), ("⌘P", e.pinned ? "Unpin" : "Pin", false), ("⌘⌫", "Delete item", true)].map { key, title, danger in
            // The key is drawn as a small keycap before its title, as the prototype does.
            let cap = NSTextField(labelWithString: key)
            cap.font = theme.font(-3, weight: .medium)
            // The cap's own fill sits behind the letters and lightens the glass, so they take the text colour.
            cap.textColor = danger ? .systemRed : theme.text
            cap.identifier = NSUserInterfaceItemIdentifier("keycap")
            cap.alignment = .center
            cap.wantsLayer = true
            cap.layer?.cornerRadius = 4
            cap.layer?.backgroundColor = (danger ? NSColor.systemRed : theme.text).withAlphaComponent(0.12).cgColor
            cap.widthAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
            let l = NSTextField(labelWithString: title)
            l.font = theme.font(-2)
            l.textColor = danger ? .systemRed : theme.text
            let r = NSStackView(views: [cap, l])
            r.spacing = 8
            return r
        })
        keys.orientation = .vertical
        keys.alignment = .leading
        keys.spacing = 4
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
        // 12 above and 12 below the content. The glass list surface is 12 taller than the list inside it (6 each side); a plain one is as tall.
        listMinHeight?.constant = max(0, previewStack.fittingSize.height + 24 - (listGlass != nil ? 12 : 0))
    }

    private func loadLeader() {
        guard let dir = leaderDir else { leaderRoots = []; leaderProblems = []; return }
        (leaderRoots, leaderProblems) = Leader.load(dir: dir)
    }

    /// The keys pressed so far, as the Subject pane shows them: "Leader" or "Leader › g".
    private var leaderTrail: String { (["Leader"] + leaderPath.map { String($0) }).joined(separator: " › ") }

    private var leaderLevel: [LeaderNode] {
        var level = leaderRoots
        for k in leaderPath { level = level.first { $0.key == k }?.children ?? [] }
        return level
    }

    /// A key in Leader mode: a group opens its keys, a leaf opens its place and closes the panel, Backspace goes up one level.
    private func leaderKey(_ e: NSEvent) -> Bool {
        if e.keyCode == 53 { hide(); return true }
        if e.keyCode == 51 {
            if !leaderPath.isEmpty { leaderPath.removeLast(); refresh() }
            return true
        }
        guard let c = e.charactersIgnoringModifiers?.lowercased().first, e.charactersIgnoringModifiers?.count == 1 else { return true }
        guard let node = leaderLevel.first(where: { $0.key == c }) else {
            notify("No key “\(c)” here", typed: "", path: "")
            return true
        }
        if node.isGroup { leaderPath.append(c); refresh(); return true }
        let opened = node.target.map { leaderOpen($0) } ?? false
        notify(opened ? "Opened \(node.label)" : "Could not open \(node.label)", typed: "", path: "")
        if opened { hide() }
        return true
    }

    /// Emoji mode: arrows move over the grid, ↵ copies and ⌘↵ pastes.
    private func moveEmoji(_ dx: Int, _ dy: Int) {
        guard !emojiItems.isEmpty else { return }
        emojiSel = max(0, min(emojiItems.count - 1, emojiSel + dx + dy * EmojiGrid.columns))
        refresh()
    }

    /// Puts `text` on the clipboard, then types it into the app that was in front. Without the Accessibility permission it only copies, says so, and asks for the permission.
    /// Whether Paste may send keys (asking for the permission when `true` is passed), and the send itself; a proof swaps both so no key reaches another app.
    var pasteGate: @MainActor (Bool) -> Bool = { TextEngine.canPaste(prompt: $0) }
    var sendPaste: @MainActor () -> Void = { TextEngine.sendPaste() }
    var leaderOpen: @MainActor (String) -> Bool = { Leader.open($0) }

    private func paste(_ text: String, what: String) {
        paste(what: what) { $0.clearContents(); $0.setString(text, forType: .string) }
    }

    /// `write` puts what is pasted on the clipboard: text, or for the clipboard history a picture.
    private func paste(what: String, write: (NSPasteboard) -> Void) {
        write(pasteboard)
        guard pasteGate(true) else {
            notify("Copied \(what). Allow Launcher in Privacy & Security › Accessibility to paste", typed: "", path: "")
            hide()
            return
        }
        hide()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { MainActor.assumeIsolated { self.sendPaste() } }
    }

    private func runText() {
        guard results.indices.contains(sel), let text = results[sel].copy else { return }
        let hit = results[sel]
        switch actionNow.act {
        case .paste:
            paste(text, what: text)
            return
        case .useSubject:
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            actionIdx = 0
            focus = 0
            update(query: text)
            return
        case .upper:
            // The answer as shown, unit and all, in capitals ("3.10686 MI"); Copy gives the bare number.
            let shown = (hit.name.hasPrefix("= ") ? String(hit.name.dropFirst(2)) : hit.name).uppercased()
            pasteboard.clearContents()
            pasteboard.setString(shown, forType: .string)
            notify("Copied \(shown)", typed: "", path: "")
        default:
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            notify("Copied \(hit.name.hasPrefix("= ") ? String(hit.name.dropFirst(2)) : hit.name)", typed: "", path: "")
        }
        hide()
    }

    private func runEmoji(paste doPaste: Bool) {
        guard emojiItems.indices.contains(emojiSel) else { return }
        let e = emojiItems[emojiSel]
        if doPaste { paste(e.glyph, what: e.glyph); return }
        pasteboard.clearContents()
        pasteboard.setString(e.glyph, forType: .string)
        notify("Copied \(e.glyph) \(e.name)", typed: "", path: "")
        hide()
    }

    // MARK: actions

    private static func appName(_ u: URL) -> String { FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "") }

    private func loadOpenWith(_ h: Hit) {
        openWithPath = h.path
        owIdx = 0
        openWithApps = Array(NSWorkspace.shared.urlsForApplications(toOpen: URL(fileURLWithPath: h.path)).prefix(Self.maxRows))
    }

    /// "Quit Safari? 3 windows open." Windows are those on screen, counted by the window server; it needs no permission to count them.
    private func quitQuestion(_ h: Hit) -> String {
        guard let app = runningApp(h) else { return "Quit \(h.name)?" }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let n = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0 }.count
        return n == 0 ? "Quit \(h.name)?" : "Quit \(h.name)? \(n) \(n == 1 ? "window" : "windows") open."
    }

    static func openItem(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if path.hasSuffix(".app") { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) } else { NSWorkspace.shared.open(url) }
    }

    /// Chooses `act` for the shown item, as its shortcut does; false when this item has no such action (⌘H on a file).
    @discardableResult private func trigger(_ act: Act) -> Bool {
        guard let i = actionList(for: shownHit).firstIndex(where: { $0.act == act }) else { return false }
        actionIdx = i
        run()
        return true
    }

    /// Keys that act on the shown item whatever pane has focus, and the key capture of "Set global shortcut".
    func handleKey(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown, !hiding else { return false }
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if recording {
            if e.keyCode == 53 { recording = false; refresh(); return true }
            let mods = Hotkey.mask(flags)
            guard mods & UInt32(cmdKey | controlKey | optionKey) != 0, let h = recordingFor else { return true }
            recording = false
            assignShortcut(Hotkey(key: UInt32(e.keyCode), mods: mods), to: h)
            return true
        }
        if flags == .command, let m = Mode.allCases.first(where: { $0.keyCode == e.keyCode }) { setMode(m); return true }
        if mode == .leader && flags.isSubset(of: .shift) { return leaderKey(e) }
        if mode == .emoji && flags == .command && (e.keyCode == 36 || e.keyCode == 76) { runEmoji(paste: true); return true }
        if mode == .clipboard && flags == .command {
            if e.keyCode == 35 { pinClipboard(); return true }
            if e.keyCode == 51 { deleteClipboard(); return true }
            // With words selected in the search field ⌘C still copies them.
            if e.keyCode == 8, (field.currentEditor()?.selectedRange.length ?? 0) == 0 { copyAgain(); return true }
        }
        if mode == .text && flags == .command, shownHit?.isText == true {
            if e.keyCode == 36 || e.keyCode == 76 { return trigger(.paste) }
            if e.keyCode == 32 { return trigger(.upper) }
        }
        guard flags == .command, let hit = current else { return false }
        switch e.keyCode {
        case 40: toggleMenu(hit)
        case 36, 76: return trigger(.show)
        case 8:
            guard (fieldEditor?.selectedRange.length ?? 0) == 0 else { return false }
            return trigger(.copyPath)
        case 4: return trigger(.hide)
        case 12:
            guard actionList(for: hit).contains(where: { $0.act == .quit }) else { return false }
            menu = nil
            actionIdx = actionList(for: hit).firstIndex { $0.act == .quit }!
            setFocus(2)
        default: return false
        }
        return true
    }

    // MARK: ⌘K

    private func toggleMenu(_ h: Hit) {
        if menu != nil { menu = nil; refresh(); return }
        let mine = items.hotkeys.first { $0.path == h.path }
        var rows = [MenuRow(act: .shortcut, title: mine == nil ? "Set global shortcut…" : "Change global shortcut…", badge: mine?.hotkey.text)]
        if mine != nil { rows.append(MenuRow(act: .removeShortcut, title: "Remove global shortcut", badge: nil)) }
        rows.append(MenuRow(act: .alias, title: "Set alias…", badge: nil))
        rows.append(MenuRow(act: .pin, title: items.pinned.contains(h.path) ? "Unpin from top" : "Pin to top", badge: nil))
        rows.append(MenuRow(act: .hide, title: "Hide from results", badge: nil))
        rows.append(MenuRow(act: .forget, title: "Forget what was learned about this item", badge: nil))
        menu = rows
        menuIdx = 0
        refresh()
    }

    private func commit(_ next: ItemPrefs) -> Bool {
        guard onItems?(next) ?? true else { return false }
        items = next
        return true
    }

    private func assignShortcut(_ k: Hotkey, to h: Hit) {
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

    private func runMenu(_ row: MenuRow) {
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
            notify("Shortcut removed from \(h.name)", typed: "", path: h.path)
            refresh()
        case .alias:
            actionIdx = actionList(for: h).firstIndex { $0.act == .alias } ?? 0
            setFocus(2)
        case .pin:
            if let i = next.pinned.firstIndex(of: h.path) { next.pinned.remove(at: i) } else { next.pinned.append(h.path) }
            _ = commit(next)
            update(query: field.stringValue, keeping: h.path)
        case .hide:
            next.hidden.append(h.path)
            _ = commit(next)
            notify("Hidden “\(h.name)”. Show it again in Settings › Shortcuts & aliases", typed: "", path: h.path)
            update(query: field.stringValue)
        case .forget:
            core.forgetItem(h.path)
            notify("Forgot what was learned about \(h.name)", typed: "", path: h.path)
            update(query: field.stringValue, keeping: h.path)
        }
    }

    func run() {
        if let m = menu, m.indices.contains(menuIdx) { runMenu(m[menuIdx]); return }
        if mode == .text { runText(); return }
        if mode == .clipboard { runClipboard(); return }
        if mode == .emoji { runEmoji(paste: false); return }
        if mode == .leader { return }
        let typed = field.stringValue
        if results.isEmpty, !typed.isEmpty, levels.isEmpty, pendingAnswers == 0, pendingAlias == nil {
            // Empty state: the alias is made once the person picks what it opens.
            pendingAlias = typed
            field.stringValue = ""
            setPlaceholder(field, "What does “\(typed)” open?")
            update(query: "")
            return
        }
        guard results.indices.contains(sel) else { return }
        let hit = results[sel]
        if let alias = pendingAlias, !hit.isPlugin {
            core.setAlias(alias, path: hit.path)
            notify("Alias “\(alias)” → \(hit.name)", typed: "", path: hit.path)
            hide()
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
        let act = actionNow.act
        if Self.needsTarget(act) && focus != 2 { setFocus(2); return }
        switch act {
        case .open:
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            Self.openItem(hit.path)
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
            NSWorkspace.shared.activateFileViewerSelecting([url])
            notify("Showed \(hit.name) in Finder", typed: typed, path: hit.path)
        case .copyPath:
            pasteboard.clearContents()
            pasteboard.setString(hit.path, forType: .string)
            notify("Copied the path of \(hit.name)", typed: "", path: hit.path)
        case .alias:
            let alias = aliasField.stringValue.trimmingCharacters(in: .whitespaces)
            guard !alias.isEmpty else { return }
            core.setAlias(alias, path: hit.path)
            notify("Alias “\(alias.lowercased())” → \(hit.name)", typed: "", path: hit.path)
        case .hide:
            runningApp(hit)?.hide()
            notify("Hid \(hit.name)", typed: "", path: hit.path)
        case .quit:
            runningApp(hit)?.terminate()
            notify("Quit \(hit.name)", typed: "", path: hit.path)
        case .copyText, .paste, .useSubject, .upper:
            return
        }
        hide()
    }

    /// Only a command run from the main list is repeated at the next opening; one run inside a folder would reopen without that folder.
    private func remember(_ typed: String, _ hit: Hit) {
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

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !hiding else { return }
        if (obj.object as? NSTextField) === field { menu = nil; actionIdx = 0; update(query: field.stringValue); scheduleReveal() }
        else if (obj.object as? NSTextField) === aliasField { refresh(animated: false) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if hiding { return true }
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)):
            if menu != nil { menu = nil; refresh() }
            else if focus == 2 && (actionNow.act == .quit || actionNow.act == .openWith) { setFocus(1) }
            else { hide() }
        case #selector(NSResponder.insertNewline(_:)):
            run()
        case #selector(NSResponder.insertTab(_:)):
            if mode == .clipboard { return true }
            let hasQuery = (!field.stringValue.isEmpty || !levels.isEmpty) && !results.isEmpty
            if focus == 0 && hasQuery && results[self.sel].isPlugin { return true }
            if menu != nil { return true }
            if focus == 0 && hasQuery && pendingAlias == nil { revealList(); setFocus(1) } else if focus == 1 && Self.needsTarget(actionNow.act) { setFocus(2) }
        case #selector(NSResponder.insertBacktab(_:)):
            if focus > 0 { setFocus(focus - 1) }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let d = sel == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            if mode == .emoji { moveEmoji(0, d); return true }
            // The first arrow only shows the list; it does not also move the highlight.
            if listHeld && focus == 0 && menu == nil && !results.isEmpty { revealList(); return true }
            if let m = menu {
                menuIdx = (menuIdx + d + m.count) % m.count
            } else if focus == 1 {
                let n = actionList(for: shownHit).count
                actionIdx = (actionIdx + d + n) % n
            } else if focus == 2 && actionNow.act == .openWith {
                if !openWithApps.isEmpty { owIdx = (owIdx + d + openWithApps.count) % openWithApps.count }
            } else if focus != 2 && !results.isEmpty {
                self.sel = (self.sel + d + results.count) % results.count
                actionIdx = 0
            }
            // Moving the selection or choice must land in one frame; the highlight glide and window resize lag behind the keys.
            refresh(animated: false)
        case #selector(NSResponder.moveRight(_:)):
            if mode == .emoji, textView.selectedRange.location == (textView.string as NSString).length { moveEmoji(1, 0); return true }
            // Only at the end of the typed text; elsewhere the arrow still moves the caret.
            if mode == .text {
                guard focus == 0, textView.selectedRange.location == (textView.string as NSString).length, results.indices.contains(self.sel) else { return false }
                _ = trigger(.useSubject)
                return true
            }
            guard focus == 0, textView.selectedRange.location == (textView.string as NSString).length, results.indices.contains(self.sel), results[self.sel].isFolder else { return false }
            enterFolder()
        case #selector(NSResponder.moveLeft(_:)):
            if mode == .emoji, textView.selectedRange.location == 0 { moveEmoji(-1, 0); return true }
            guard focus == 0, !levels.isEmpty, textView.selectedRange.location == 0 else { return false }
            leaveFolder()
        default:
            return false
        }
        return true
    }
}

final class LatestGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func set(_ v: Int) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}

final class LauncherPanel: NSPanel {
    /// Sees every key press first; true means the panel's controller used it.
    var keyHandler: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, MainActor.assumeIsolated({ keyHandler?(event) }) == true { return }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws but never takes clicks.
final class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class PaneView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    /// What was typed (the field itself is not drawn), or the mode's hint while nothing is typed.
    private let queryLabel = NSTextField(labelWithString: "")
    /// Holds the text field that takes the typing. It stays in the window, so the field editor, caret and input methods work, but draws nothing.
    private let fieldHolder = NSView()
    private var hintShown = false
    private var field: NSTextField?

    private var theme: Theme?
    private var glass: NSView?
    /// Everything the pane draws; it moves into the pane's glass shape when there is one.
    private let body = NSView()
    /// The focused pane is shown by a tint of the theme's accent filling it, never an outline. It lives inside `body`, under the labels, so it
    /// draws above the glass shape with the glass's own corner radius. At 0.08 the name and the saved-text line keep their contrast in every built-in theme.
    private let focusFill = PassthroughView()
    private static let focusAlpha: CGFloat = 0.08
    private var bodyPins: [NSLayoutConstraint] = []
    var active = false { didSet { paintFocus() } }

    private func paintFocus() {
        focusFill.layer?.backgroundColor = active ? theme?.accent.withAlphaComponent(Self.focusAlpha).cgColor : nil
    }

    /// Enters from the left over about 200 ms while fading in.
    func slideIn() {
        guard let layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = -24
        slide.toValue = 0
        slide.isAdditive = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = 0.2
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "enter")
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        focusFill.wantsLayer = true
        body.frame = bounds
        body.autoresizingMask = [.width, .height]
        addSubview(body)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        // One clipped point: the editor and caret still work for typing, but nothing of the field reaches the pane.
        fieldHolder.clipsToBounds = true
        fieldHolder.alphaValue = 0
        queryLabel.alignment = .center
        queryLabel.maximumNumberOfLines = 1
        queryLabel.lineBreakMode = .byTruncatingHead
        iconView.imageScaling = .scaleProportionallyUpOrDown
        focusFill.frame = body.bounds
        focusFill.autoresizingMask = [.width, .height]
        body.addSubview(focusFill)
        for v in [fieldHolder, iconView, nameLabel, queryLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 150),
            fieldHolder.topAnchor.constraint(equalTo: body.topAnchor),
            fieldHolder.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            fieldHolder.widthAnchor.constraint(equalToConstant: 1),
            fieldHolder.heightAnchor.constraint(equalToConstant: 1),
            iconView.topAnchor.constraint(equalTo: body.topAnchor, constant: 14),
            iconView.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 72),
            iconView.heightAnchor.constraint(equalToConstant: 72),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -6),
            queryLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 3),
            queryLabel.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 8),
            queryLabel.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
            queryLabel.heightAnchor.constraint(equalToConstant: 30),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ t: Theme) {
        theme = t
        layer?.cornerRadius = min(CGFloat(t.corner_radius), 12)
        Backdrop.release(glass)
        glass = nil
        NSLayoutConstraint.deactivate(bodyPins)
        bodyPins = []
        body.translatesAutoresizingMaskIntoConstraints = true
        body.removeFromSuperview()
        if Backdrop.usesShapes(t), let g = Backdrop.glassShape(radius: min(CGFloat(t.corner_radius), 18), theme: t) {
            g.frame = bounds
            g.autoresizingMask = [.width, .height]
            addSubview(g)
            Backdrop.fill(g, with: body)
            glass = g
            layer?.backgroundColor = nil
        } else {
            addSubview(body, positioned: .below, relativeTo: nil)
            bodyPins = Backdrop.pin(body, to: self)
            layer?.backgroundColor = t.pane.cgColor
        }
        queryLabel.font = t.font(-3, weight: .medium)
        queryLabel.textColor = t.secondary
        nameLabel.font = t.font(-1, weight: .medium)
        nameLabel.textColor = t.text
        iconView.contentTintColor = t.secondary
        paintFocus()
        focusFill.layer?.cornerRadius = Backdrop.usesShapes(t) ? min(CGFloat(t.corner_radius), 18) : min(CGFloat(t.corner_radius), 12)
    }

    func setField(_ f: NSTextField) {
        field = f
        f.translatesAutoresizingMaskIntoConstraints = false
        fieldHolder.addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: fieldHolder.leadingAnchor),
            f.trailingAnchor.constraint(equalTo: fieldHolder.trailingAnchor),
            f.centerYAnchor.constraint(equalTo: fieldHolder.centerYAnchor),
        ])
    }

    /// `query` is what the pane's text field holds and `hint` what to say while it is empty; both only when `showsField`.
    /// The letters of `query` that the name contains, in order, are underlined in it.
    func set(icon: NSImage?, text: String, query: String = "", hint: String = "", showsField: Bool, symbol: String? = nil) {
        field?.isHidden = !showsField
        if let icon { iconView.image = icon } else if let symbol { iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) } else { iconView.image = nil }
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.lineBreakMode = .byTruncatingTail
        let name = NSMutableAttributedString(string: text, attributes: [.font: nameLabel.font as Any, .foregroundColor: nameLabel.textColor as Any, .paragraphStyle: centered])
        if showsField && !query.isEmpty { Self.underline(query, in: name) }
        nameLabel.attributedStringValue = name
        hintShown = showsField && query.isEmpty && !hint.isEmpty
        queryLabel.maximumNumberOfLines = hintShown ? 2 : 1
        queryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        queryLabel.stringValue = !showsField ? "" : hintShown ? hint : query
    }

    var debugQuery: (text: String, isHint: Bool) { (queryLabel.stringValue, hintShown) }
    var debugFieldDrawn: Bool { fieldHolder.alphaValue > 0 && field?.isHidden == false }
    var debugUnderlined: String {
        let a = nameLabel.attributedStringValue
        var out = ""
        a.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            if (v as? Int ?? 0) != 0 { out += (a.string as NSString).substring(with: r) }
        }
        return out
    }

    private static func underline(_ query: String, in name: NSMutableAttributedString) {
        let n = name.string as NSString
        var hits: [NSRange] = []
        var from = 0
        for ch in query where !ch.isWhitespace {
            let r = n.range(of: String(ch), options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: n.length - from))
            if r.location == NSNotFound { return }
            hits.append(r)
            from = r.location + r.length
        }
        for r in hits { name.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
    }
}

@MainActor
/// A search or folder with nothing to show: a symbol over a title and one line saying what was looked for, centred in the list.
/// Its height is fixed so the list does not jump between the first keys and the empty answer.
final class EmptyStateView: NSView {
    static let height: CGFloat = 96
    let title: String
    let detail: String
    init(theme: Theme, symbol: String, title: String, detail: String, width: CGFloat) {
        self.title = title
        self.detail = detail
        super.init(frame: .zero)
        let img = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 26, weight: .light)) ?? NSImage())
        img.contentTintColor = theme.secondary
        let t = NSTextField(labelWithString: title)
        t.font = theme.font(1, weight: .semibold)
        t.textColor = theme.text
        let d = NSTextField(labelWithString: detail)
        d.font = theme.font(-2)
        d.textColor = theme.secondary
        // A long query is cut in its middle, and gives way before the window widens (same rule as a row title).
        d.lineBreakMode = .byTruncatingMiddle
        d.preferredMaxLayoutWidth = width
        d.setContentCompressionResistancePriority(RowView.titleResistance, for: .horizontal)
        let s = NSStackView(views: [img, t, d])
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = 4
        s.setCustomSpacing(8, after: img)
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: RowView.minWidth),
            s.centerXAnchor.constraint(equalTo: centerXAnchor),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
            s.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class RowView: NSView {
    /// Below the window's own size priority (500) and above a badge's (.defaultLow, 250), so a badge is cut before a title.
    static let titleResistance = NSLayoutConstraint.Priority(490)
    let title: String
    let badge: String?
    /// Set on two-line rows, to check the type and age is drawn whole.
    private(set) var subtitleField: NSTextField?
    private(set) var titleField: NSTextField?
    static let minWidth: CGFloat = 300
    /// The badge of a leader key that opens a group of keys.
    static let groupChevron = "›"
    init(theme: Theme, icon: NSImage?, title: String, badge: String?, twoLines: Bool = false, selected: Bool = false) {
        self.title = title
        self.badge = badge
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = min(CGFloat(theme.corner_radius), 7)
        let style = selected ? theme.selection : nil
        let side: CGFloat = twoLines ? 26 : 22
        let img = NSImageView(image: icon ?? NSImage())
        // Template symbols (Clipboard's text and link icons) follow the selected row's ink so they stay readable on reverse-video highlights.
        if let style, icon?.isTemplate == true { img.contentTintColor = style.secondary }
        img.widthAnchor.constraint(equalToConstant: side).isActive = true
        img.heightAnchor.constraint(equalToConstant: side).isActive = true
        let t = NSTextField(labelWithString: title)
        t.font = theme.font()
        t.textColor = style?.text ?? theme.text
        // A title longer than the row gives way (its end is cut). At the default 750 it would outrank the window's own size (500), and
        // AppKit would widen the window to fit it, to the right of its fixed left edge.
        t.lineBreakMode = .byTruncatingTail
        t.setContentCompressionResistancePriority(Self.titleResistance, for: .horizontal)
        titleField = t
        var views: [NSView] = icon == nil ? [t] : [img, t]
        if twoLines {
            // Prototype rows: the title is cut at its end over a "type · age" line that always shows.
            t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let b = NSTextField(labelWithString: badge ?? "")
            b.font = theme.font(-3, weight: .medium)
            b.textColor = style?.secondary ?? theme.secondary
            b.identifier = NSUserInterfaceItemIdentifier("row-badge")
            // A long path gives way (its middle is cut) so the line never widens the window.
            b.lineBreakMode = .byTruncatingMiddle
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            subtitleField = b
            let col = NSStackView(views: [t, b])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 1
            views = icon == nil ? [col] : [img, col]
        } else if let badge {
            let b = NSTextField(labelWithString: badge)
            // The chevron is one thin stroke: at the badges' small size its antialiased stem never darkens to the grey (3.8:1 over a white
            // window under Daylight), so it takes the title's size, as a disclosure chevron does.
            b.font = badge == Self.groupChevron ? theme.font(weight: .medium) : theme.font(-3, weight: .medium)
            b.textColor = style?.secondary ?? theme.secondary
            b.identifier = NSUserInterfaceItemIdentifier("row-badge")
            // A long path gives way (its middle is cut) before the title does.
            b.lineBreakMode = .byTruncatingMiddle
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views.append(b)
        }
        let s = NSStackView(views: views)
        s.spacing = 8
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: twoLines ? 48 : 28),
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minWidth),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
