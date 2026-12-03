import AppKit

/// Panes (Quicksilver-style) launcher. It opens with the subject pane alone; the action pane joins when there is a result and the target pane only when the action needs one.
@MainActor
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let core: Core
    private let plugins: Plugins
    private let pluginQueue = DispatchQueue(label: "launcher.plugins")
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
    private var results: [Hit] = []
    private var sel = 0
    private var focus = 0
    private var actionIdx = 0
    private let actions = ["Open", "Show in Finder", "Set alias…"]
    private var iconCache: [String: NSImage] = [:]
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
    private var pendingTheme: Theme?
    /// True during the 120 ms fade-out: the panel still shows, but it is closing, so the shortcut reopens it and keys are ignored.
    private var hiding = false
    private let toast = Toast()
    var debugToast: String { toast.debugState }
    /// False for snapshots, which capture a settled panel.
    var animates = true
    private var moves: Bool { animates && !Motion.reduced }
    private(set) var theme: Theme
    /// Shown under the panes when the chosen theme was unusable.
    var themeWarning: String? { didSet { refresh() } }

    private static let paneW: CGFloat = 140
    private static let minW: CGFloat = 340
    private static let gap: CGFloat = 16

    init(core: Core, plugins: Plugins, theme: Theme) {
        self.core = core
        self.plugins = plugins
        pluginWarnings = plugins.warnings
        self.theme = theme
        panes = [PaneView(caption: "SUBJECT"), PaneView(caption: "ACTION"), PaneView(caption: "TARGET")]
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: Self.minW, height: 196), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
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
            f.delegate = self
        }
        field.placeholderString = "Type…"
        aliasField.placeholderString = "alias"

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
        listConstraints = [
            listStack.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 12),
            listStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 20),
            listStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -20),
        ]
        for p in panes { p.widthAnchor.constraint(equalToConstant: Self.paneW).isActive = true }
        panes[0].setField(field)
        panes[2].setField(aliasField)
        panes[1].isHidden = true
        panes[2].isHidden = true
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: fx.topAnchor, constant: 18),
            row.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
        ] + listConstraints)
        apply(theme)
    }

    /// Restyles the open or hidden panel at once; rows are rebuilt by `refresh`.
    func apply(_ t: Theme) {
        theme = t
        panel.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
        if isVisible && animates {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            backdrop.layer?.add(fade, forKey: "theme")
        }
        backdrop.configure(t, shapes: true)
        // Moving the list between the panel and its glass shape drops its constraints, so they are made again.
        NSLayoutConstraint.deactivate(listConstraints)
        Backdrop.release(listGlass)
        listGlass = nil
        listStack.removeFromSuperview()
        if Backdrop.usesShapes(t), let g = Backdrop.glassShape(radius: 18) {
            g.translatesAutoresizingMaskIntoConstraints = false
            backdrop.content.addSubview(g)
            let body = NSView()
            Backdrop.fill(g, with: body)
            body.addSubview(listStack)
            NSLayoutConstraint.activate([
                g.topAnchor.constraint(equalTo: rowView.bottomAnchor, constant: 6),
                g.leadingAnchor.constraint(equalTo: backdrop.content.leadingAnchor, constant: 12),
                g.trailingAnchor.constraint(equalTo: backdrop.content.trailingAnchor, constant: -12),
                g.bottomAnchor.constraint(equalTo: listStack.bottomAnchor, constant: 6),
                listStack.topAnchor.constraint(equalTo: body.topAnchor, constant: 6),
                listStack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 8),
                listStack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -8),
            ])
            listGlass = g
        } else {
            backdrop.content.addSubview(listStack)
            NSLayoutConstraint.activate(listConstraints)
        }
        highlight.layer?.backgroundColor = t.accent.withAlphaComponent(0.55).cgColor
        highlight.layer?.cornerRadius = min(CGFloat(t.corner_radius), 7)
        for f in [field, aliasField] {
            f.font = t.font(2, weight: .medium)
            f.textColor = t.text
        }
        for p in panes { p.apply(t) }
        refresh()
    }

    // MARK: show / hide

    var isVisible: Bool { panel.isVisible }

    func toggle() { isVisible && !hiding && !previewing ? hide() : show() }

    func show(takeKey: Bool = true, beside: NSRect? = nil) {
        applyPending()
        let mouse = NSEvent.mouseLocation
        let screen = beside.flatMap { r in NSScreen.screens.first { $0.frame.intersects(r) } }
            ?? NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        generation += 1
        latest.set(generation)
        hideToken += 1
        let fading = hiding
        hiding = false
        field.stringValue = ""
        aliasField.stringValue = ""
        focus = 0
        actionIdx = 0
        sel = 0
        highlightShown = false
        results = suggestions()
        let wasVisible = panel.isVisible
        refresh(animated: false)
        if let f = screen?.visibleFrame, !wasVisible, let r = beside {
            placeBeside(r, in: f)
        } else if let f = screen?.visibleFrame, !wasVisible {
            panel.setFrameTopLeftPoint(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + f.height * 0.78))
        }
        if !wasVisible && animates { panel.alphaValue = 0 }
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
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.18
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1
            }
            if !Motion.reduced { backdrop.scaleIn(from: 0.96, duration: 0.18) }
        } else {
            panel.alphaValue = 1
        }
    }

    func hide() {
        guard panel.isVisible else { return }
        hideToken += 1
        let mine = hideToken
        guard animates else { panel.orderOut(nil); return }
        hiding = true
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
            }
        })
    }

    /// The four most used apps, shown under the empty field. Nothing has been used yet: nothing is suggested.
    private func suggestions() -> [Hit] { core.search("", limit: 4).filter { $0.score > 0 } }

    func windowDidResignKey(_ notification: Notification) { if !previewing { hide() } }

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
        let w = panel.frame.width, h = panel.frame.height, gap: CGFloat = 12
        var x = r.maxX + gap
        var top = min(r.maxY, f.maxY)
        if x + w > f.maxX { x = r.minX - gap - w }
        if x < f.minX {
            x = min(max(r.minX, f.minX), f.maxX - w)
            top = r.maxY + gap + h <= f.maxY ? r.maxY + gap + h : r.minY - gap
        }
        panel.setFrameTopLeftPoint(NSPoint(x: x, y: top))
    }

    /// Settings closed or lost focus: the preview panel goes away.
    func endPreview() {
        applyPending()
        guard previewing else { return }
        previewing = false
        hide()
    }

    /// Re-runs the current query, for example after the app list changed.
    func reload() { if isVisible { update(query: field.stringValue) } }

    // MARK: state

    /// Core results show at once; plugin results are appended when they arrive, never holding the list up.
    /// `waitForPlugins` makes that arrival synchronous, for snapshots.
    func update(query: String, waitForPlugins: Bool = false) {
        generation += 1
        let gen = generation
        latest.set(gen)
        results = query.isEmpty ? suggestions() : core.search(query)
        sel = 0
        refresh()
        guard !query.isEmpty else { return }
        if waitForPlugins {
            append(plugins.search(query), generation: gen)
            return
        }
        let plugins = self.plugins
        let latest = self.latest
        pluginQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let answer = plugins.search(query)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(answer, generation: gen) } }
        }
    }

    private func append(_ answer: PluginAnswer, generation gen: Int) {
        // A plugin turned off by a superseded search must still be reported, but its rows are stale.
        pluginWarnings.append(contentsOf: answer.warnings)
        let current = gen == generation
        guard current && !answer.hits.isEmpty || !answer.warnings.isEmpty else { return }
        if current { results.append(contentsOf: answer.hits) }
        refresh()
    }

    private func icon(_ path: String) -> NSImage {
        if let i = iconCache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        iconCache[path] = i
        return i
    }

    private func refresh(animated: Bool = true) {
        let hasQuery = !field.stringValue.isEmpty
        let hit = hasQuery && results.indices.contains(sel) ? results[sel] : nil
        let pluginHit = hit?.isPlugin == true
        let actionVisible = hit != nil
        let targetVisible = actionVisible && !pluginHit && actionIdx == 2
        if focus == 2 && !targetVisible { focus = actionVisible ? 1 : 0 }
        if focus == 1 && !actionVisible { focus = 0 }
        panes[0].set(icon: pluginHit ? nil : hit.map { icon($0.path) }, text: hit?.name ?? "", showsField: true, symbol: pluginHit ? "puzzlepiece.extension" : nil)
        panes[1].set(icon: nil, text: pluginHit ? (hit?.copy == nil ? "—" : "Copy") : actions[actionIdx], showsField: false, symbol: pluginHit ? "doc.on.doc" : "bolt.fill")
        panes[2].set(icon: nil, text: "", showsField: true, symbol: "character.cursor.ibeam")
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
        func add(_ row: RowView, selected: Bool) {
            listStack.addArrangedSubview(row)
            if selected { selectedRow = row }
        }
        let warning = ([themeWarning] + pluginWarnings.suffix(3).map { Optional($0) }).compactMap { $0 }.joined(separator: "\n")
        if !warning.isEmpty, focus != 1 {
            let l = NSTextField(wrappingLabelWithString: warning)
            l.font = theme.font(-2)
            l.textColor = theme.accent
            l.preferredMaxLayoutWidth = Self.minW - 40
            listStack.addArrangedSubview(l)
        }
        // The result list drops under the active pane; with the action pane focused it lists actions.
        if focus == 1 && pluginHit {
            add(RowView(theme: theme, icon: nil, title: "Copy", badge: nil), selected: true)
        } else if focus == 1 {
            for (i, a) in actions.enumerated() { add(RowView(theme: theme, icon: nil, title: a, badge: nil), selected: i == actionIdx) }
        } else {
            if !hasQuery && !results.isEmpty {
                let c = NSTextField(labelWithString: "Suggestions · by use")
                c.font = theme.font(-3, weight: .semibold)
                c.textColor = theme.secondary
                listStack.addArrangedSubview(c)
            }
            for (i, h) in results.enumerated() {
                if h.isPlugin {
                    add(RowView(theme: theme, icon: nil, title: h.name, badge: h.subtitle), selected: i == sel)
                    continue
                }
                let badge = h.reason == "match" ? nil : (h.reason == "alias" ? "alias" : "learned")
                add(RowView(theme: theme, icon: icon(h.path), title: h.name, badge: badge), selected: i == sel)
            }
        }
        listGlass?.isHidden = listStack.arrangedSubviews.isEmpty
        listStack.layoutSubtreeIfNeeded()
        moveHighlight(to: selectedRow, animated: animated && moves && panel.isVisible)

        let panesW = Self.paneW * CGFloat(shown.filter { $0 }.count) + Self.gap * CGFloat(shown.filter { $0 }.count - 1) + 40
        let h: CGFloat = 18 + 150 + 12 + listStack.fittingSize.height + 16
        var f = panel.frame
        let top = f.maxY, mid = f.midX
        f.size.height = max(h, 190)
        f.size.width = max(panesW, Self.minW)
        f.origin = NSPoint(x: mid - f.width / 2, y: top - f.height)
        if animated && moves && panel.isVisible {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.2
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                // Implicit animation lets the centred pane row glide to its new place instead of jumping.
                ctx.allowsImplicitAnimation = true
                panel.animator().setFrame(f, display: true)
                panel.contentView?.layoutSubtreeIfNeeded()
            }
        } else {
            panel.setFrame(f, display: false)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
    }

    private func moveHighlight(to row: RowView?, animated: Bool) {
        guard let row else { highlight.isHidden = true; highlightShown = false; return }
        let target = row.frame
        highlight.isHidden = false
        if animated && highlightShown {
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
    var debugSummary: String { "panes=" + zip(["subject", "action", "target"], panes).filter { !$0.1.isHidden }.map { $0.0 }.joined(separator: "+") + " action=\(actions[actionIdx]) focus=\(focus) rows=\(debugRows.count) frame=\(panel.frame)" }
    /// Delivers a key to the panel window through its own event dispatch, as the system would.
    func debugKey(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { panel.sendEvent(e) }
        }
    }
    var debugContentSize: CGSize { backdrop.content.frame.size }
    var debugRows: [String] { results.map { ($0.isPlugin ? "plugin: " : "core: ") + $0.name } }

    func snapshot(to path: String) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private func setFocus(_ n: Int) {
        focus = n
        refresh()
        panel.makeFirstResponder(n == 2 ? aliasField : field)
    }

    func run() {
        guard results.indices.contains(sel) else { return }
        let hit = results[sel]
        if hit.isPlugin {
            guard let text = hit.copy else { return }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            hide()
            return
        }
        let url = URL(fileURLWithPath: hit.path)
        let typed = field.stringValue
        switch actionIdx {
        case 2:
            let alias = aliasField.stringValue
            guard !alias.isEmpty else { return }
            core.setAlias(alias, path: hit.path)
        case 1:
            core.learn(typed, path: hit.path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            notify("Showed \(hit.name) in Finder", typed: typed, path: hit.path)
        default:
            core.learn(typed, path: hit.path)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            notify("Opened \(hit.name)", typed: typed, path: hit.path)
        }
        hide()
    }

    /// "Opened Safari · “sfi” learned (3 uses)"; the learned part appears only when something was typed.
    func notify(_ text: String, typed: String, path: String) {
        var line = text
        if !typed.isEmpty {
            let n = core.uses(typed, path: path)
            line += " · “\(typed)” learned (\(n) \(n == 1 ? "use" : "uses"))"
        }
        toast.show(line, theme: theme, topCenter: NSPoint(x: panel.frame.midX, y: panel.frame.maxY))
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !hiding else { return }
        if (obj.object as? NSTextField) === field { update(query: field.stringValue) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if hiding { return true }
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
        case #selector(NSResponder.insertNewline(_:)):
            run()
        case #selector(NSResponder.insertTab(_:)):
            let hasQuery = !field.stringValue.isEmpty && !results.isEmpty
            if focus == 0 && hasQuery && results[self.sel].isPlugin { return true }
            if focus == 0 && hasQuery { setFocus(1) } else if focus == 1 && actionIdx == 2 { setFocus(2) }
        case #selector(NSResponder.insertBacktab(_:)):
            if focus > 0 { setFocus(focus - 1) }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let d = sel == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            if focus == 1 {
                actionIdx = (actionIdx + d + actions.count) % actions.count
            } else if !results.isEmpty {
                self.sel = (self.sel + d + results.count) % results.count
            }
            refresh()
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
    private let captionLabel: NSTextField
    private let fieldHolder = NSView()
    private var field: NSTextField?

    private var theme: Theme?
    private var glass: NSView?
    /// Everything the pane draws; it moves into the pane's glass shape when there is one.
    private let body = NSView()
    /// The focus outline lives inside `body` so it draws above the glass shape, with the glass's own corner radius.
    private let outline = PassthroughView()
    private var bodyPins: [NSLayoutConstraint] = []
    var active = false { didSet { outline.layer?.borderColor = (active ? theme?.accent : theme?.border)?.cgColor } }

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

    init(caption: String) {
        captionLabel = NSTextField(labelWithString: caption)
        super.init(frame: .zero)
        wantsLayer = true
        outline.wantsLayer = true
        outline.layer?.borderWidth = 1.5
        body.frame = bounds
        body.autoresizingMask = [.width, .height]
        addSubview(body)
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        iconView.imageScaling = .scaleProportionallyUpOrDown
        for v in [captionLabel, fieldHolder, iconView, nameLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        outline.frame = body.bounds
        outline.autoresizingMask = [.width, .height]
        body.addSubview(outline)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 150),
            captionLabel.topAnchor.constraint(equalTo: body.topAnchor, constant: 8),
            captionLabel.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            fieldHolder.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 4),
            fieldHolder.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 6),
            fieldHolder.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -6),
            fieldHolder.heightAnchor.constraint(equalToConstant: 22),
            iconView.topAnchor.constraint(equalTo: fieldHolder.bottomAnchor, constant: 6),
            iconView.centerXAnchor.constraint(equalTo: body.centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 64),
            iconView.heightAnchor.constraint(equalToConstant: 64),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -6),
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
        if Backdrop.usesShapes(t), let g = Backdrop.glassShape(radius: min(CGFloat(t.corner_radius), 18)) {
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
        captionLabel.font = t.font(-4, weight: .semibold)
        captionLabel.textColor = t.secondary
        nameLabel.font = t.font(-1, weight: .medium)
        nameLabel.textColor = t.text
        iconView.contentTintColor = t.secondary
        outline.layer?.borderColor = (active ? t.accent : t.border).cgColor
        outline.layer?.cornerRadius = Backdrop.usesShapes(t) ? min(CGFloat(t.corner_radius), 18) : min(CGFloat(t.corner_radius), 12)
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

    func set(icon: NSImage?, text: String, showsField: Bool, symbol: String? = nil) {
        field?.isHidden = !showsField
        if let icon { iconView.image = icon } else if let symbol { iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) } else { iconView.image = nil }
        nameLabel.stringValue = text
    }
}

@MainActor
final class RowView: NSView {
    init(theme: Theme, icon: NSImage?, title: String, badge: String?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = min(CGFloat(theme.corner_radius), 7)
        let img = NSImageView(image: icon ?? NSImage())
        img.widthAnchor.constraint(equalToConstant: 22).isActive = true
        img.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let t = NSTextField(labelWithString: title)
        t.font = theme.font()
        t.textColor = theme.text
        var views: [NSView] = icon == nil ? [t] : [img, t]
        if let badge {
            let b = NSTextField(labelWithString: badge)
            b.font = theme.font(-3, weight: .medium)
            b.textColor = theme.secondary
            views.append(b)
        }
        let s = NSStackView(views: views)
        s.spacing = 8
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 300),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
