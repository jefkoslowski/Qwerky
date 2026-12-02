import AppKit

/// Painéis (Quicksilver-style) launcher: subject, action and target panes, dark theme.
@MainActor
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let core: Core
    let panel: LauncherPanel
    private let field = NSTextField()
    private let aliasField = NSTextField()
    private let panes: [PaneView]
    private let listStack = NSStackView()
    private var results: [Hit] = []
    private var sel = 0
    private var focus = 0
    private var actionIdx = 0
    private let actions = [L("Abrir", "Open"), L("Mostrar no Finder", "Show in Finder"), L("Definir apelido…", "Set alias…")]
    private var iconCache: [String: NSImage] = [:]
    private let bg = NSView()
    private(set) var theme: Theme
    /// Shown under the panes when the chosen theme was unusable.
    var themeWarning: String? { didSet { refresh() } }

    private static let paneW: CGFloat = 140
    private static let gap: CGFloat = 16

    init(core: Core, theme: Theme) {
        self.core = core
        self.theme = theme
        panes = [PaneView(caption: L("SUJEITO", "SUBJECT")), PaneView(caption: L("AÇÃO", "ACTION")), PaneView(caption: L("ALVO", "TARGET"))]
        let w = Self.paneW * 3 + Self.gap * 2 + 40
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: w, height: 330), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.delegate = self
        panel.hidesOnDeactivate = false

        let fx = bg
        fx.frame = panel.contentView!.bounds
        fx.autoresizingMask = [.width, .height]
        fx.wantsLayer = true
        fx.layer?.masksToBounds = true
        panel.contentView = fx

        for f in [field, aliasField] {
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.alignment = .center
            f.delegate = self
        }
        field.placeholderString = L("Digite…", "Type…")
        aliasField.placeholderString = L("apelido", "alias")

        let row = NSStackView(views: panes)
        row.spacing = Self.gap
        row.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(row)
        fx.addSubview(listStack)
        for p in panes { p.widthAnchor.constraint(equalToConstant: Self.paneW).isActive = true }
        panes[0].setField(field)
        panes[2].setField(aliasField)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: fx.topAnchor, constant: 18),
            row.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
            listStack.topAnchor.constraint(equalTo: row.bottomAnchor, constant: 12),
            listStack.leadingAnchor.constraint(equalTo: fx.leadingAnchor, constant: 20),
            listStack.trailingAnchor.constraint(equalTo: fx.trailingAnchor, constant: -20),
        ])
        apply(theme)
    }

    /// Restyles the open or hidden panel at once; rows are rebuilt by `refresh`.
    func apply(_ t: Theme) {
        theme = t
        panel.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
        bg.layer?.backgroundColor = t.background.cgColor
        bg.layer?.cornerRadius = CGFloat(t.corner_radius)
        for f in [field, aliasField] {
            f.font = t.font(2, weight: .medium)
            f.textColor = t.text
        }
        for p in panes { p.apply(t) }
        refresh()
    }

    // MARK: show / hide

    var isVisible: Bool { panel.isVisible }

    func toggle() { isVisible ? hide() : show() }

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        field.stringValue = ""
        aliasField.stringValue = ""
        focus = 0
        actionIdx = 0
        sel = 0
        results = []
        refresh()
        if let f = screen?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: f.midX - panel.frame.width / 2, y: f.minY + f.height * 0.78))
        }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
    }

    func hide() { panel.orderOut(nil) }

    func windowDidResignKey(_ notification: Notification) { hide() }

    /// Re-runs the current query, for example after the app list changed.
    func reload() { if isVisible { update(query: field.stringValue) } }

    // MARK: state

    func update(query: String) {
        results = query.isEmpty ? [] : core.search(query)
        sel = 0
        refresh()
    }

    private func icon(_ path: String) -> NSImage {
        if let i = iconCache[path] { return i }
        let i = NSWorkspace.shared.icon(forFile: path)
        iconCache[path] = i
        return i
    }

    private func refresh() {
        let hit = results.indices.contains(sel) ? results[sel] : nil
        panes[0].set(icon: hit.map { icon($0.path) }, text: hit?.name ?? "", showsField: true)
        panes[1].set(icon: nil, text: actions[actionIdx], showsField: false, symbol: "bolt.fill")
        let aliasMode = actionIdx == 2
        panes[2].set(icon: nil, text: aliasMode ? "" : "—", showsField: aliasMode, symbol: aliasMode ? "character.cursor.ibeam" : nil)
        for (i, p) in panes.enumerated() { p.active = i == focus }
        panes[2].dimmed = !aliasMode

        listStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if let w = themeWarning, focus != 1 {
            let l = NSTextField(wrappingLabelWithString: w)
            l.font = theme.font(-2)
            l.textColor = theme.accent
            l.preferredMaxLayoutWidth = 380
            listStack.addArrangedSubview(l)
        }
        // The result list drops under the active pane; with the action pane focused it lists actions.
        if focus == 1 {
            for (i, a) in actions.enumerated() { listStack.addArrangedSubview(RowView(theme: theme, icon: nil, title: a, badge: nil, selected: i == actionIdx)) }
        } else {
            for (i, h) in results.enumerated() {
                let badge = h.reason == "match" ? nil : (h.reason == "alias" ? L("apelido", "alias") : L("aprendido", "learned"))
                listStack.addArrangedSubview(RowView(theme: theme, icon: icon(h.path), title: h.name, badge: badge, selected: i == sel))
            }
        }
        let rows = listStack.arrangedSubviews.count
        let h: CGFloat = 18 + 150 + 12 + CGFloat(rows) * 30 + 16 + (themeWarning != nil && focus != 1 ? 30 : 0)
        var f = panel.frame
        let top = f.maxY
        f.size.height = max(h, 190)
        f.origin.y = top - f.size.height
        panel.setFrame(f, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
    }

    /// Drives the panel to a state without keyboard input; used by --snapshot.
    func debugState(query: String, focus: Int = 0, action: Int = 0, alias: String = "") {
        show()
        field.stringValue = query
        update(query: query)
        actionIdx = action
        aliasField.stringValue = alias
        self.focus = focus
        refresh()
    }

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

    private func run() {
        guard results.indices.contains(sel) else { return }
        let hit = results[sel]
        let url = URL(fileURLWithPath: hit.path)
        switch actionIdx {
        case 2:
            let alias = aliasField.stringValue
            guard !alias.isEmpty else { return }
            core.setAlias(alias, path: hit.path)
        case 1:
            core.learn(field.stringValue, path: hit.path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
        default:
            core.learn(field.stringValue, path: hit.path)
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        hide()
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        if (obj.object as? NSTextField) === field { update(query: field.stringValue) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)):
            hide()
        case #selector(NSResponder.insertNewline(_:)):
            run()
        case #selector(NSResponder.insertTab(_:)):
            if focus == 0 && !results.isEmpty { setFocus(1) } else if focus == 1 && actionIdx == 2 { setFocus(2) }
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

final class LauncherPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PaneView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let captionLabel: NSTextField
    private let fieldHolder = NSView()
    private var field: NSTextField?

    private var theme: Theme?
    var active = false { didSet { layer?.borderColor = (active ? theme?.accent : theme?.border)?.cgColor } }
    var dimmed = false { didSet { alphaValue = dimmed ? 0.45 : 1 } }

    init(caption: String) {
        captionLabel = NSTextField(labelWithString: caption)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.borderWidth = 1.5
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        iconView.imageScaling = .scaleProportionallyUpOrDown
        for v in [captionLabel, fieldHolder, iconView, nameLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 150),
            captionLabel.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            captionLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            fieldHolder.topAnchor.constraint(equalTo: captionLabel.bottomAnchor, constant: 4),
            fieldHolder.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            fieldHolder.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            fieldHolder.heightAnchor.constraint(equalToConstant: 22),
            iconView.topAnchor.constraint(equalTo: fieldHolder.bottomAnchor, constant: 6),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 64),
            iconView.heightAnchor.constraint(equalToConstant: 64),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func apply(_ t: Theme) {
        theme = t
        layer?.cornerRadius = min(CGFloat(t.corner_radius), 12)
        layer?.backgroundColor = t.pane.cgColor
        captionLabel.font = t.font(-4, weight: .semibold)
        captionLabel.textColor = t.secondary
        nameLabel.font = t.font(-1, weight: .medium)
        nameLabel.textColor = t.text
        iconView.contentTintColor = t.secondary
        layer?.borderColor = (active ? t.accent : t.border).cgColor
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
    init(theme: Theme, icon: NSImage?, title: String, badge: String?, selected: Bool) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = min(CGFloat(theme.corner_radius), 7)
        if selected { layer?.backgroundColor = theme.accent.withAlphaComponent(0.55).cgColor }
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
            widthAnchor.constraint(greaterThanOrEqualToConstant: 380),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
