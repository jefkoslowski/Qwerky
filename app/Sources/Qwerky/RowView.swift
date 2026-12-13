import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

final class RowView: NSView {
    /// Below the window's own size priority (500) and above a badge's (.defaultLow, 250), so a badge is cut before a title.
    static let titleResistance = NSLayoutConstraint.Priority(490)
    private(set) var title: String
    private(set) var badge: String?
    /// Optional 24-pt keycap in the first column (Leader mode).
    let leadingKeycap: String?
    /// The right-hand column, such as "alias sf", "0x26" or "›".
    private(set) var trailing: String?
    /// What the row's icon was asked for, so an icon that loads late finds its row; see `IconCache`.
    private(set) var iconKey: String?
    /// Rows with the same structure have the same views and constraints and differ only in text and icon, which is what lets the list reuse them.
    let structure: String
    private var iconView: NSImageView?
    private var badgeField: NSTextField?
    private var titleInk: NSColor = .labelColor
    private var titleFont: NSFont = .systemFont(ofSize: 13)
    /// Whether the trailing text is a key, drawn on a small rounded cap; other trailing text (an alias row's "alias sf") stays plain.
    let keycap: Bool
    /// Set on two-line rows, to check the type and age is drawn whole.
    private(set) var subtitleField: NSTextField?
    private(set) var titleField: NSTextField?
    private(set) var trailingField: NSTextField?
    private(set) var leadingKeycapBox: NSView?
    /// Whether the row does something that cannot be undone: its text is red, and when chosen its fill is.
    let isDanger: Bool
    /// The chosen row. The pointer wash never covers it.
    let isSelected: Bool
    /// The keycaps at the right, one per key.
    let keyCaps: [String]
    /// A selection ink that is light reads best as white on the deepened fill; a dark one (phosphor on amber) stays as the theme has it.
    static func keycapInk(_ c: NSColor) -> NSColor { (c.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.5 ? .white : c }
    static let minWidth: CGFloat = 300
    /// The badge of a leader key that opens a group of keys.
    static let groupChevron = "›"
    /// On a glass theme the selected row is filled with the mode's colour and its text is white, its second line white at 82%;
    /// other themes keep their own selection ink.
    static let selectedSecondaryAlpha: CGFloat = 0.82

    /// Everything that decides which views the row has and how they are coloured, as one string; the title, badge, trailing text and icon image are left out.
    static func structure(icon: NSImage?, leadingKeycap: String?, badge: String?, trailing: String?, keycap: Bool, keys: [String], danger: Bool, action: Bool, query: String, indices: [Int], twoLines: Bool, selected: Bool) -> String {
        [selected, twoLines, icon != nil, icon?.isTemplate ?? false, badge != nil, badge == groupChevron, trailing != nil, trailing == groupChevron, keycap, danger, action, !query.isEmpty || !indices.isEmpty]
            .map { $0 ? "1" : "0" }.joined() + "|" + (leadingKeycap ?? "") + "|" + keys.joined(separator: ",")
    }

    /// Gives a row of the same `structure` new content: only strings and the icon change, so no view is built and no constraint added.
    func recycle(title: String, badge: String?, trailing: String?, icon: NSImage?, iconKey: String?, query: String, indices: [Int]) {
        self.title = title
        self.badge = badge
        self.trailing = trailing
        self.iconKey = iconKey
        if let titleField {
            if query.isEmpty && indices.isEmpty {
                titleField.stringValue = title
            } else {
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                let a = NSMutableAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: titleInk, .paragraphStyle: para])
                if indices.isEmpty { PaneView.underline(query, in: a) } else { PaneView.underline(scalars: indices, in: a) }
                titleField.attributedStringValue = a
            }
        }
        badgeField?.stringValue = badge ?? ""
        trailingField?.stringValue = trailing ?? ""
        if let icon { iconView?.image = icon }
        describeForScreenReader()
    }

    /// One spoken line per row, so VoiceOver reads "Safari, Application, selected" instead of walking the row's separate text fields.
    /// A group's chevron is spoken as what it does; a keycap's text (the Return glyph) is left out because the selection already says it.
    var spokenLabel: String {
        var parts: [String] = []
        if let key = leadingKeycap { parts.append("Key \(key)") }
        parts.append(title)
        if let badge, !badge.isEmpty { parts.append(badge == Self.groupChevron ? "opens a group" : badge) }
        if let trailing, !trailing.isEmpty, !keycap { parts.append(trailing == Self.groupChevron ? "opens a group" : trailing) }
        if isDanger { parts.append("cannot be undone") }
        return parts.joined(separator: ", ")
    }

    private func describeForScreenReader() {
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel(spokenLabel)
        setAccessibilitySelected(isSelected)
        setAccessibilityHelp(keyCaps.isEmpty ? nil : "Shortcut " + keyCaps.joined(separator: " "))
        setAccessibilityChildren([])
    }

    func setIcon(_ image: NSImage) { iconView?.image = image }
    var currentIcon: NSImage? { iconView?.image }
    /// Rows built since launch (not recycled); a proof reads it to show a refresh reuses rows.
    static var built = 0

    /// `indices` (from the core's ranking) underline exactly the characters it matched; without them `query` underlines its letters in order.
    init(theme: Theme, icon: NSImage?, iconKey: String? = nil, leadingKeycap: String? = nil, title: String, badge: String?, trailing: String? = nil, keycap: Bool = false, keys: [String] = [], danger: Bool = false, action: Bool = false, query: String = "", indices: [Int] = [], twoLines: Bool = false, selected: Bool = false) {
        Self.built += 1
        self.title = title
        self.badge = badge
        self.iconKey = iconKey
        self.structure = Self.structure(icon: icon, leadingKeycap: leadingKeycap, badge: badge, trailing: trailing, keycap: keycap, keys: keys, danger: danger, action: action, query: query, indices: indices, twoLines: twoLines, selected: selected)
        self.leadingKeycap = leadingKeycap
        self.trailing = trailing
        self.isSelected = selected
        self.keycap = keycap
        self.isDanger = danger
        self.keyCaps = keys
        super.init(frame: .zero)
        wantsLayer = true
        let glass = theme.material == "glass"
        let ink: (text: NSColor, secondary: NSColor)? = selected
            ? (glass || danger ? (NSColor.white, NSColor.white.withAlphaComponent(Self.selectedSecondaryAlpha)) : (theme.selection.text, theme.selection.secondary))
            : nil
        let leadingView: NSView?
        if let key = leadingKeycap {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 6
            box.layer?.cornerCurve = .continuous
            box.layer?.backgroundColor = (theme.isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.07)).cgColor
            let kl = NSTextField(labelWithString: key)
            kl.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
            kl.alignment = .center
            kl.textColor = theme.text
            kl.identifier = NSUserInterfaceItemIdentifier("keycap")
            kl.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(kl)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalToConstant: Shell.leaderKeycapSide),
                box.heightAnchor.constraint(equalToConstant: Shell.leaderKeycapSide),
                kl.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                kl.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            leadingKeycapBox = box
            leadingView = box
        } else if let icon {
            let side: CGFloat = twoLines ? 24 : 22
            let img = NSImageView(image: icon)
            // Template symbols (Clipboard's text and link icons, the fallbacks', Text alternatives') take the row's secondary ink, so they stay readable on reverse-video
            // highlights and follow the theme's grey elsewhere instead of AppKit's default.
            if icon.isTemplate { img.contentTintColor = ink?.secondary ?? theme.secondary }
            // An action's symbol takes the title's ink: white when chosen, red for what cannot be undone.
            if action || !keys.isEmpty || danger { img.contentTintColor = ink?.text ?? (danger ? Shell.destructiveInk(theme) : theme.text) }
            img.widthAnchor.constraint(equalToConstant: side).isActive = true
            img.heightAnchor.constraint(equalToConstant: side).isActive = true
            iconView = img
            leadingView = img
        } else {
            leadingView = nil
        }
        let t = NSTextField(labelWithString: title)
        t.font = theme.font()
        t.textColor = ink?.text ?? (danger ? Shell.destructiveInk(theme) : theme.text)
        titleInk = t.textColor ?? theme.text
        titleFont = t.font ?? theme.font()
        if danger && ink == nil { t.identifier = NSUserInterfaceItemIdentifier("danger") }
        if !query.isEmpty || !indices.isEmpty {
            // An attributed value replaces the label's own paragraph style, whose default clips at a word; the break mode has to ride in the string.
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let a = NSMutableAttributedString(string: title, attributes: [.font: t.font as Any, .foregroundColor: t.textColor as Any, .paragraphStyle: para])
            if indices.isEmpty { PaneView.underline(query, in: a) } else { PaneView.underline(scalars: indices, in: a) }
            t.attributedStringValue = a
        }
        // A title longer than the row gives way (its end is cut). At the default 750 it would outrank the window's own size (500), and
        // AppKit would widen the window to fit it, to the right of its fixed left edge.
        // A label cut by a truncating break mode still wraps while its line limit is 0, and with a limit of 1 alone it is cut at a word with no ellipsis;
        // single-line mode is what draws "…" at the end instead of a second line over the next row.
        t.lineBreakMode = .byTruncatingTail
        t.maximumNumberOfLines = 1
        t.usesSingleLineMode = true
        t.setContentCompressionResistancePriority(Self.titleResistance, for: .horizontal)
        titleField = t
        var views: [NSView] = leadingView.map { [$0, t] } ?? [t]
        if twoLines {
            // Prototype rows: the title is cut at its end over a "type · age" line that always shows.
            t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let b = NSTextField(labelWithString: badge ?? "")
            b.font = theme.font(-2, weight: .regular)
            b.textColor = ink?.secondary ?? theme.secondary
            b.identifier = NSUserInterfaceItemIdentifier("row-badge")
            // A long path gives way (its middle is cut) so the line never widens the window.
            b.lineBreakMode = .byTruncatingMiddle
            b.maximumNumberOfLines = 1
            b.usesSingleLineMode = true
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            subtitleField = b
            badgeField = b
            let col = NSStackView(views: [t, b])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 1
            views = leadingView.map { [$0, col] } ?? [col]
        } else if let badge {
            let b = NSTextField(labelWithString: badge)
            // The chevron is one thin stroke: at the badges' small size its antialiased stem never darkens to the grey (3.8:1 over a white
            // window under Daylight), so it takes the title's size, as a disclosure chevron does.
            b.font = badge == Self.groupChevron ? theme.font(weight: .medium) : theme.font(-2, weight: .regular)
            b.textColor = ink?.secondary ?? theme.secondary
            b.identifier = NSUserInterfaceItemIdentifier("row-badge")
            // A long path gives way (its middle is cut) before the title does.
            b.lineBreakMode = .byTruncatingMiddle
            b.maximumNumberOfLines = 1
            b.usesSingleLineMode = true
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            badgeField = b
            views.append(b)
        }
        let s = NSStackView(views: views)
        s.spacing = 10
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        var pins = [
            heightAnchor.constraint(equalToConstant: twoLines ? Shell.rowHeight : 34),
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minWidth),
        ]
        if !keys.isEmpty {
            let k = KeycapStack(keys: keys, theme: theme, selected: selected && (glass || danger), ink: selected && !glass && !danger ? Self.keycapInk(theme.selection.text) : nil)
            k.translatesAutoresizingMaskIntoConstraints = false
            addSubview(k)
            pins += [k.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), k.centerYAnchor.constraint(equalTo: centerYAnchor),
                     s.trailingAnchor.constraint(lessThanOrEqualTo: k.leadingAnchor, constant: -10)]
        } else if let trailing {
            let r = NSTextField(labelWithString: trailing)
            r.font = trailing == Self.groupChevron ? theme.font(weight: .medium) : .systemFont(ofSize: 11.5, weight: .regular)
            r.textColor = ink?.secondary ?? theme.secondary
            r.identifier = NSUserInterfaceItemIdentifier("row-badge")
            r.lineBreakMode = .byTruncatingTail
            r.maximumNumberOfLines = 1
            r.usesSingleLineMode = true
            // Keycaps and chevrons stay whole; value text (Also understood, aliases) yields to the row title before crushing it.
            r.setContentCompressionResistancePriority(keycap || trailing == Self.groupChevron ? .defaultHigh : NSLayoutConstraint.Priority(400), for: .horizontal)
            r.translatesAutoresizingMaskIntoConstraints = false
            trailingField = r
            if keycap {
                // The canvas draws the key as a small rounded keycap behind the glyph.
                let cap = NSView()
                cap.wantsLayer = true
                cap.layer?.cornerRadius = 5
                cap.layer?.cornerCurve = .continuous
                // Light text sits on a darker cap and dark text on a lighter one, so the cap never lowers the glyph's contrast.
                let light = ((ink?.text ?? theme.text).usingColorSpace(.sRGB)?.brightnessComponent ?? 1) > 0.5
                cap.layer?.backgroundColor = (light ? NSColor.black : NSColor.white).withAlphaComponent(0.16).cgColor
                cap.translatesAutoresizingMaskIntoConstraints = false
                cap.addSubview(r)
                addSubview(cap)
                pins += [r.centerXAnchor.constraint(equalTo: cap.centerXAnchor), r.centerYAnchor.constraint(equalTo: cap.centerYAnchor),
                         cap.widthAnchor.constraint(equalTo: r.widthAnchor, constant: 12), cap.heightAnchor.constraint(equalToConstant: 18),
                         cap.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), cap.centerYAnchor.constraint(equalTo: centerYAnchor),
                         s.trailingAnchor.constraint(lessThanOrEqualTo: cap.leadingAnchor, constant: -10)]
            } else {
                addSubview(r)
                pins += [r.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), r.centerYAnchor.constraint(equalTo: centerYAnchor),
                         s.trailingAnchor.constraint(lessThanOrEqualTo: r.leadingAnchor, constant: -10)]
            }
        } else {
            pins.append(s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9))
        }
        NSLayoutConstraint.activate(pins)
        describeForScreenReader()
    }

    required init?(coder: NSCoder) { fatalError() }
}
