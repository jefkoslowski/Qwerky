import AppKit

/// What the canvas's Actions pages add to the panel: keycaps, group headers, the confirmation strip and the ⌘K side panel.
/// The measures and timings are the canvas's Version B tokens (290-pt side panel 10 pt from the list, 340-pt strip, 160 ms and 200 ms entrances).
extension Shell {
    static let sideWidth: CGFloat = 290
    static let sideGap: CGFloat = 10
    static let sideRowHeight: CGFloat = 32
    static let sideHeaderHeight: CGFloat = 30
    static let sideFooterHeight: CGFloat = 34
    /// Title block 60 + rule 1 + footer 36.
    static let stripHeight: CGFloat = 97
    static let stripWidth: CGFloat = 340
    static let sectionHeight: CGFloat = 26
    /// The tile pulses to this scale for this long before the panel closes.
    static let pulseDuration: CFTimeInterval = 0.12
    static let pulseScale: CGFloat = 0.96
    /// Both entrances start slightly out of place and settle on the canvas's curve.
    static let sideDuration: CFTimeInterval = 0.2
    static let stripDuration: CFTimeInterval = 0.16
    static let tileSlideDuration: CFTimeInterval = 0.22

    /// systemRed: the ring, the tile's tint and the confirmation's glyph box.
    static let destructive = Theme.color("#FF453A")
    /// Red text and glyphs on a surface: a lighter red on a dark theme and a deeper one on a light theme, so both read at 4.5:1 or better.
    static func destructiveInk(_ t: Theme) -> NSColor { t.isDark ? Theme.color("#FF6961") : Theme.color("#C4271C") }
    /// The selected destructive row's fill, deepened until its white text reaches the same contrast as every other selected row.
    static func destructiveFill(_ t: Theme) -> NSColor { deepened(destructive) }
}

/// Typing in an action list or the ⌘K filter keeps every action whose name holds the typed letters in order.
enum ActionFilter {
    /// Whether the letters of `query` appear in order in `name`, ignoring case and the spaces typed; also the loosest test a file row can pass.
    static func matches(_ query: String, _ name: String) -> Bool {
        var rest = name.lowercased()[...]
        for c in query.lowercased() where c != " " {
            guard let i = rest.firstIndex(of: c) else { return false }
            rest = rest[rest.index(after: i)...]
        }
        return true
    }
}

/// A row of keycaps, one per key: "⌘↵" is two. 18 pt tall, at least 18 wide, 5-pt corners.
@MainActor
final class KeycapStack: NSStackView {
    init(keys: [String], theme: Theme, selected: Bool, ink: NSColor? = nil) {
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 3
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        for k in keys {
            let l = NSTextField(labelWithString: k)
            l.font = .systemFont(ofSize: 11, weight: .semibold)
            l.alignment = .center
            l.textColor = selected ? .white : ink ?? theme.text
            l.identifier = NSUserInterfaceItemIdentifier(selected ? "keycap-selected" : "keycap")
            l.translatesAutoresizingMaskIntoConstraints = false
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 5
            box.layer?.cornerCurve = .continuous
            // On a chosen row the key sits on a darker chip: a lighter one raised the fill under the white letters to 3.7:1.
            box.layer?.backgroundColor = (selected ? NSColor.black.withAlphaComponent(0.16) : theme.isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.07)).cgColor
            box.addSubview(l)
            NSLayoutConstraint.activate([
                l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5), l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
                l.centerYAnchor.constraint(equalTo: box.centerYAnchor),
                box.heightAnchor.constraint(equalToConstant: 18), box.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
            ])
            addArrangedSubview(box)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    static func split(_ keys: String) -> [String] { keys.map(String.init) }
    /// The concatenated keycap glyphs, for proof inspection.
    var debugText: String { arrangedSubviews.compactMap { ($0.subviews.first as? NSTextField)?.stringValue }.joined() }
}

/// A group's name above its actions ("Suggested", the item's name, "Can't be undone" in red).
final class SectionView: NSView {
    let text: String
    init(_ text: String, theme: Theme, danger: Bool) {
        self.text = text
        super.init(frame: .zero)
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 10.5, weight: .semibold)
        l.textColor = danger ? Shell.destructiveInk(theme) : theme.secondary
        l.lineBreakMode = .byTruncatingTail
        l.identifier = NSUserInterfaceItemIdentifier("row-badge")
        l.setContentCompressionResistancePriority(RowView.titleResistance, for: .horizontal)
        l.translatesAutoresizingMaskIntoConstraints = false
        addSubview(l)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Shell.sectionHeight),
            l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), l.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9),
            l.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// What stands between a person and something they cannot undo: a glass strip under the tray with the reason, "Press again ↵" and "Cancel esc".
@MainActor
final class ConfirmStrip: NSView {
    private let title = NSTextField(labelWithString: "")
    private let reason = NSTextField(labelWithString: "")
    private let glyphBox = NSView()
    private let glyph = NSImageView()
    private let rule = NSView()
    private var footLabels: [NSTextField] = []
    private var caps: [KeycapStack] = []
    private let foot = NSStackView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.group)
        title.lineBreakMode = .byTruncatingTail
        reason.lineBreakMode = .byTruncatingTail
        for l in [title, reason] { l.setContentCompressionResistancePriority(RowView.titleResistance, for: .horizontal) }
        glyphBox.wantsLayer = true
        glyphBox.layer?.cornerRadius = 9
        glyphBox.layer?.cornerCurve = .continuous
        glyph.imageScaling = .scaleProportionallyUpOrDown
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyphBox.addSubview(glyph)
        glyphBox.translatesAutoresizingMaskIntoConstraints = false
        let text = NSStackView(views: [title, reason])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        let top = NSStackView(views: [glyphBox, text])
        top.spacing = 12
        top.alignment = .centerY
        top.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        rule.wantsLayer = true
        foot.orientation = .horizontal
        foot.spacing = 16
        foot.alignment = .centerY
        foot.edgeInsets = NSEdgeInsets(top: 9, left: 16, bottom: 9, right: 16)
        let col = NSStackView(views: [top, rule, foot])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 0
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: topAnchor), col.bottomAnchor.constraint(equalTo: bottomAnchor),
            col.leadingAnchor.constraint(equalTo: leadingAnchor), col.trailingAnchor.constraint(equalTo: trailingAnchor),
            glyphBox.widthAnchor.constraint(equalToConstant: 32), glyphBox.heightAnchor.constraint(equalToConstant: 32),
            glyph.centerXAnchor.constraint(equalTo: glyphBox.centerXAnchor), glyph.centerYAnchor.constraint(equalTo: glyphBox.centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 18), glyph.heightAnchor.constraint(equalToConstant: 18),
            rule.heightAnchor.constraint(equalToConstant: 1), rule.widthAnchor.constraint(equalTo: col.widthAnchor),
            top.widthAnchor.constraint(equalTo: col.widthAnchor), foot.widthAnchor.constraint(equalTo: col.widthAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The reason is also the screen reader's help text, with the two keys the strip answers to.
    func set(title t: String, reason r: String, theme: Theme) {
        title.stringValue = t
        title.font = theme.font(0.5, weight: .semibold)
        title.textColor = theme.text
        reason.stringValue = r
        reason.font = theme.font(-2)
        reason.textColor = theme.secondary
        reason.identifier = NSUserInterfaceItemIdentifier("row-badge")
        glyphBox.layer?.backgroundColor = Shell.destructive.withAlphaComponent(0.24).cgColor
        glyph.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        glyph.contentTintColor = theme.isDark ? .white : Shell.destructiveInk(theme)
        rule.layer?.backgroundColor = (theme.isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.1)).cgColor
        foot.arrangedSubviews.forEach { $0.removeFromSuperview() }
        footLabels = []
        caps = []
        for (label, key) in [("Press again", "↵"), ("Cancel", "esc")] {
            let l = NSTextField(labelWithString: label)
            l.font = .systemFont(ofSize: 11.5)
            l.textColor = theme.secondary
            l.identifier = NSUserInterfaceItemIdentifier("row-badge")
            footLabels.append(l)
            let c = KeycapStack(keys: [key], theme: theme, selected: false)
            caps.append(c)
            let pair = NSStackView(views: [l, c])
            pair.spacing = 5
            pair.setHuggingPriority(.defaultHigh, for: .horizontal)
            let hit = NSView()
            hit.translatesAutoresizingMaskIntoConstraints = false
            pair.translatesAutoresizingMaskIntoConstraints = false
            hit.addSubview(pair)
            NSLayoutConstraint.activate([
                hit.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
                pair.leadingAnchor.constraint(equalTo: hit.leadingAnchor, constant: 4),
                pair.trailingAnchor.constraint(equalTo: hit.trailingAnchor, constant: -4),
                pair.centerYAnchor.constraint(equalTo: hit.centerYAnchor),
            ])
            hit.mouseRole = label == "Press again" ? .stripConfirm : .stripCancel
            hit.setAccessibilityElement(true)
            hit.setAccessibilityRole(.button)
            hit.setAccessibilityLabel(label)
            foot.addArrangedSubview(hit)
        }
        // Without a flexible tail the stack spreads its two pairs across the strip's width, which sends Cancel to the right edge.
        let tail = NSView()
        tail.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        foot.addArrangedSubview(tail)
        setAccessibilityLabel(t)
        setAccessibilityHelp(r + ". Press return to confirm or escape to cancel.")
    }

    var debugText: (title: String, reason: String, foot: [String]) {
        (title.stringValue, reason.stringValue, footLabels.map(\.stringValue) + caps.flatMap { $0.arrangedSubviews.compactMap { ($0.subviews.first as? NSTextField)?.stringValue } })
    }
}

/// One line of the ⌘K side panel: the verb's symbol, its name and, on the right, what it is now ("sf", "off", a shortcut).
final class SideRow: NSView {
    let title: String
    let value: String
    let danger: Bool
    init(symbol: String, title: String, value: String, danger: Bool, selected: Bool, theme: Theme, mode: Mode) {
        self.title = title
        self.value = value
        self.danger = danger
        super.init(frame: .zero)
        wantsLayer = true
        let glass = theme.material == "glass"
        layer?.cornerRadius = glass ? 8 : min(CGFloat(theme.corner_radius), 7)
        layer?.cornerCurve = .continuous
        if selected { layer?.backgroundColor = (danger ? Shell.destructiveFill(theme) : Shell.rowFill(mode, theme)).cgColor }
        // A destructive row is always filled with the deepened red, whatever the theme's own selection colours are, so its ink is white.
        let whiteInk = glass || danger
        let inkText: NSColor = selected ? (whiteInk ? .white : theme.selection.text) : danger ? Shell.destructiveInk(theme) : theme.text
        let inkSecondary: NSColor = selected ? (whiteInk ? NSColor.white.withAlphaComponent(RowView.selectedSecondaryAlpha) : theme.selection.secondary) : theme.secondary
        let img = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular)) ?? NSImage())
        img.contentTintColor = inkText
        img.widthAnchor.constraint(equalToConstant: 16).isActive = true
        let t = NSTextField(labelWithString: title)
        t.font = theme.font()
        t.textColor = inkText
        if danger { t.identifier = NSUserInterfaceItemIdentifier("danger") }
        t.lineBreakMode = .byTruncatingTail
        t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let v = NSTextField(labelWithString: value)
        v.font = .systemFont(ofSize: 11.5)
        v.textColor = inkSecondary
        v.identifier = NSUserInterfaceItemIdentifier("row-badge")
        v.lineBreakMode = .byTruncatingMiddle
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let s = NSStackView(views: [img, t, spacer, v])
        s.spacing = 9
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Shell.sideRowHeight),
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), s.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The ⌘K panel: the item's name, the things that can be set on it with what they are now, and a field that filters them.
@MainActor
final class SidePanelView: NSView {
    let filter = NSTextField()
    private let heading = NSTextField(labelWithString: "")
    private let sub = NSTextField(labelWithString: "configure")
    private let rows = NSStackView()
    private let rule = NSView()
    private let glyph = NSImageView()
    private(set) var lines: [(title: String, value: String)] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Actions for this item")
        let head = NSView()
        head.translatesAutoresizingMaskIntoConstraints = false
        for l in [heading, sub] { l.translatesAutoresizingMaskIntoConstraints = false; head.addSubview(l) }
        heading.lineBreakMode = .byTruncatingTail
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 6, right: 6)
        glyph.translatesAutoresizingMaskIntoConstraints = false
        filter.isBordered = false
        filter.drawsBackground = false
        filter.focusRingType = .none
        filter.usesSingleLineMode = true
        filter.cell?.isScrollable = true
        filter.translatesAutoresizingMaskIntoConstraints = false
        filter.setAccessibilityLabel("Filter actions")
        let foot = NSView()
        foot.translatesAutoresizingMaskIntoConstraints = false
        foot.addSubview(glyph); foot.addSubview(filter)
        rule.wantsLayer = true
        rule.translatesAutoresizingMaskIntoConstraints = false
        let col = NSStackView(views: [head, rows, rule, foot])
        col.orientation = .vertical
        col.alignment = .leading
        col.spacing = 0
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: topAnchor), col.bottomAnchor.constraint(equalTo: bottomAnchor),
            col.leadingAnchor.constraint(equalTo: leadingAnchor), col.trailingAnchor.constraint(equalTo: trailingAnchor),
            head.widthAnchor.constraint(equalTo: col.widthAnchor), head.heightAnchor.constraint(equalToConstant: Shell.sideHeaderHeight),
            rows.widthAnchor.constraint(equalTo: col.widthAnchor),
            rule.widthAnchor.constraint(equalTo: col.widthAnchor), rule.heightAnchor.constraint(equalToConstant: 1),
            foot.widthAnchor.constraint(equalTo: col.widthAnchor), foot.heightAnchor.constraint(equalToConstant: Shell.sideFooterHeight),
            heading.leadingAnchor.constraint(equalTo: head.leadingAnchor, constant: 14), heading.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            sub.trailingAnchor.constraint(equalTo: head.trailingAnchor, constant: -14), sub.centerYAnchor.constraint(equalTo: head.centerYAnchor),
            heading.trailingAnchor.constraint(lessThanOrEqualTo: sub.leadingAnchor, constant: -8),
            glyph.leadingAnchor.constraint(equalTo: foot.leadingAnchor, constant: 13), glyph.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 14), glyph.heightAnchor.constraint(equalToConstant: 14),
            filter.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 7), filter.trailingAnchor.constraint(equalTo: foot.trailingAnchor, constant: -13),
            filter.centerYAnchor.constraint(equalTo: foot.centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    struct Line { let symbol: String; let title: String; let value: String; let danger: Bool; let separated: Bool }

    func set(name: String, lines: [Line], selected: Int, theme: Theme, mode: Mode) {
        heading.stringValue = name
        heading.font = theme.font(0, weight: .semibold)
        heading.textColor = theme.text
        sub.font = .systemFont(ofSize: 11)
        sub.textColor = theme.secondary
        sub.identifier = NSUserInterfaceItemIdentifier("row-badge")
        glyph.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular))
        glyph.contentTintColor = theme.secondary
        filter.font = theme.font(-0.5)
        filter.textColor = theme.text
        filter.placeholderAttributedString = NSAttributedString(string: "Filter actions…", attributes: [.font: theme.font(-0.5), .foregroundColor: theme.secondary])
        rule.layer?.backgroundColor = (theme.isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.1)).cgColor
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        self.lines = lines.map { ($0.title, $0.value) }
        for (i, l) in lines.enumerated() {
            // The rule above Forget separates it from the rows before it; with nothing before it there is nothing to separate.
            if l.separated && i > 0 {
                let sep = NSView()
                sep.wantsLayer = true
                sep.layer?.backgroundColor = (theme.isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.1)).cgColor
                sep.translatesAutoresizingMaskIntoConstraints = false
                let wrap = NSView()
                wrap.translatesAutoresizingMaskIntoConstraints = false
                wrap.addSubview(sep)
                NSLayoutConstraint.activate([wrap.heightAnchor.constraint(equalToConstant: 11), sep.heightAnchor.constraint(equalToConstant: 1), sep.centerYAnchor.constraint(equalTo: wrap.centerYAnchor),
                                             sep.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 8), sep.trailingAnchor.constraint(equalTo: wrap.trailingAnchor, constant: -8)])
                rows.addArrangedSubview(wrap)
                wrap.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -12).isActive = true
            }
            let r = SideRow(symbol: l.symbol, title: l.title, value: l.value, danger: l.danger, selected: i == selected, theme: theme, mode: mode)
            r.mouseRole = .side(i)
            rows.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -12).isActive = true
        }
        if lines.isEmpty {
            let none = NSTextField(labelWithString: "No actions match")
            none.font = theme.font(-1)
            none.textColor = theme.secondary
            none.identifier = NSUserInterfaceItemIdentifier("row-badge")
            let wrap = NSView()
            wrap.translatesAutoresizingMaskIntoConstraints = false
            none.translatesAutoresizingMaskIntoConstraints = false
            wrap.addSubview(none)
            NSLayoutConstraint.activate([wrap.heightAnchor.constraint(equalToConstant: Shell.sideRowHeight), none.leadingAnchor.constraint(equalTo: wrap.leadingAnchor, constant: 9), none.centerYAnchor.constraint(equalTo: wrap.centerYAnchor)])
            rows.addArrangedSubview(wrap)
            wrap.widthAnchor.constraint(equalTo: rows.widthAnchor, constant: -12).isActive = true
        }
    }
}

/// A short hint in the middle of the list, one line per sentence (the alias tile's "↵ saves · esc goes back to the action").
final class CenteredHint: NSView {
    static let height: CGFloat = 64
    let lines: [String]
    init(theme: Theme, lines: [String], width: CGFloat) {
        self.lines = lines
        super.init(frame: .zero)
        let labels = lines.map { text -> NSTextField in
            let l = NSTextField(labelWithString: text)
            l.font = theme.font(-2)
            l.textColor = theme.secondary
            l.alignment = .center
            l.lineBreakMode = .byTruncatingMiddle
            l.identifier = NSUserInterfaceItemIdentifier("row-badge")
            l.preferredMaxLayoutWidth = width
            l.setContentCompressionResistancePriority(RowView.titleResistance, for: .horizontal)
            return l
        }
        let s = NSStackView(views: labels)
        s.orientation = .vertical
        s.alignment = .centerX
        s.spacing = 3
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            widthAnchor.constraint(greaterThanOrEqualToConstant: RowView.minWidth),
            s.centerXAnchor.constraint(equalTo: centerXAnchor), s.centerYAnchor.constraint(equalTo: centerYAnchor),
            s.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8), s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }
}
