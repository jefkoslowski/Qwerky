import AppKit

/// The panel's measures, colours and timings: the canvas's Version B tokens (tray, tiles, list, motion), kept in one place so the layout,
/// the proofs and the README read the same numbers.
@MainActor
enum Shell {
    /// Concentric radii: the tray's is the tile's plus the inset around it. Glass themes use the canvas's; a solid theme keeps its own corner
    /// radius for the tile so Quicksilver Classic stays soft and Retro Phosphor stays square.
    static func tileRadius(_ t: Theme) -> CGFloat { t.material == "glass" ? 18 : min(CGFloat(t.corner_radius), 18) }
    /// Concentric with the tiles (their radius plus the inset), except that a nearly square theme such as Retro Phosphor keeps square corners all round.
    static func trayRadius(_ t: Theme) -> CGFloat { tileRadius(t) <= 4 ? tileRadius(t) : tileRadius(t) + inset }
    static func listRadius(_ t: Theme) -> CGFloat { t.material == "glass" ? 18 : trayRadius(t) }
    static let inset: CGFloat = 8
    static let gap: CGFloat = 8
    /// Space between the tray and the list (or the shortcut sheet) under it.
    static let listGap: CGFloat = 10
    static let rowHeight: CGFloat = 40
    static let captionHeight: CGFloat = 30
    static let listPadBottom: CGFloat = 6
    static let listMinWidth: CGFloat = 380
    /// Subject tile width in Text mode (260 pt at Regular size, scaled with PanelSize).
    static let textTileWidth: CGFloat = 260
    /// Clipboard Preview loose side panel width (matches ⌘K side panel).
    static let previewWidth: CGFloat = 290
    /// Leader first-column keycap side in points.
    static let leaderKeycapSide: CGFloat = 24
    /// Leader wrong-key horizontal tray shake (260 ms, −6, +5, −2 pt).
    static let leaderShakeDuration: CFTimeInterval = 0.26
    static let leaderShakeOffsets: [CGFloat] = [0, -6, 5, -2, 0]
    /// Rows the list shows at most; the window is sized for them so it never changes height between keys.
    static let maxRows = 8
    static let ringWidth: CGFloat = 1.5

    /// Height of a full list: the caption, eight rows and the padding under them.
    static var listMaxHeight: CGFloat { captionHeight + CGFloat(maxRows) * rowHeight + listPadBottom }

    // MARK: motion (seconds)

    static let openDuration: CFTimeInterval = 0.34
    static let openScale: CGFloat = 0.92
    static let closeDuration: CFTimeInterval = 0.14
    static let closeScale: CGFloat = 0.96
    static let closeBlur: Double = 6
    static let listDuration: CFTimeInterval = 0.24
    static let ringDuration: CFTimeInterval = 0.18
    /// The tray narrowing to the Subject tile when nothing matches.
    static let trayShrinkDuration: CFTimeInterval = 0.22
    static let sheetDelay: TimeInterval = 0.35
    static let sheetDuration: CFTimeInterval = 0.15
    static let reducedDuration: CFTimeInterval = 0.1
    /// cubic-bezier(.22, 1.18, .36, 1): the only curve that overshoots, so the open reads as a spring.
    static let springCurve = CAMediaTimingFunction(controlPoints: 0.22, 1.18, 0.36, 1)
    static let settleCurve = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
    static let ringCurve = CAMediaTimingFunction(controlPoints: 0.3, 0.9, 0.3, 1)

    // MARK: colour

    /// Settings > Appearance > Ring follows the mode's color (glass themes only).
    static var ringFollowsMode = true

    /// The colour a mode wears on glass themes: the ring, the chip's dot and the selected row. Search takes the theme's accent (the system
    /// blue in Liquid and Daylight). Quicksilver Classic and Retro Phosphor keep their own accent in every mode so their look stays whole.
    static func color(_ m: Mode, _ t: Theme) -> NSColor {
        guard t.material == "glass", ringFollowsMode else { return t.accent }
        switch m {
        case .search: return t.accent
        case .text: return Theme.color("#30D158")
        case .leader: return Theme.color("#FF9F0A")
        case .clipboard: return Theme.color("#BF5AF2")
        case .emoji: return Theme.color("#FF375F")
        }
    }

    /// The colour a selected row is filled with: the mode's colour, deepened until white text on it reads at 4.5:1 or better, because the
    /// canvas's own white on #0A84FF measures about 3.6:1 and green or orange rows would be far lower. A solid theme uses its own selection.
    static func rowFill(_ m: Mode, _ t: Theme) -> NSColor {
        guard t.material == "glass" else { return t.selection.fill }
        return deepened(color(m, t))
    }

    /// Deepens `c` until both the row's white title and its 82% white second line read at 4.7:1 or better on it.
    static func deepened(_ c: NSColor) -> NSColor {
        let s = c.usingColorSpace(.sRGB) ?? c
        let base = (Double(s.redComponent), Double(s.greenComponent), Double(s.blueComponent))
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        func lum(_ c: (Double, Double, Double)) -> Double { 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2) }
        let a = Double(RowView.selectedSecondaryAlpha)
        var k = 1.0
        func fill() -> (Double, Double, Double) { (base.0 * k, base.1 * k, base.2 * k) }
        func ratio() -> Double {
            let f = fill()
            let second = (a + (1 - a) * f.0, a + (1 - a) * f.1, a + (1 - a) * f.2)
            return (lum(second) + 0.05) / (lum(f) + 0.05)
        }
        while ratio() < 4.7 && k > 0.05 { k -= 0.01 }
        let f = fill()
        return NSColor(srgbRed: CGFloat(f.0), green: CGFloat(f.1), blue: CGFloat(f.2), alpha: 1)
    }

    /// The tile under the ring is tinted with the mode's colour at the canvas's 0x30 alpha.
    static let ringFillAlpha: CGFloat = 0x30 / 255.0
    /// The theme's text colour at this strength stands in for its secondary colour on the focused tile: the tint lifts the tile, and the
    /// secondary grey no longer reaches 4.5:1 on it over a light window.
    static let focusedSecondaryAlpha: CGFloat = 0.8

    /// A row or tile under the pointer, lighter than the selection so the two never look the same. Text stays the theme's own ink.
    static func hoverFill(_ t: Theme) -> NSColor {
        t.isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.05)
    }
}

extension PanelSize {
    /// Tile edge in points: the canvas's Compact, Regular and Large.
    var tile: CGFloat { self == .compact ? 128 : self == .large ? 172 : 148 }
}

/// A line of small text above the list's rows: 30 pt high, indented to the rows' text.
final class CaptionView: NSView {
    let text: String
    init(_ text: String, theme: Theme, color: NSColor, wraps: Bool, weight: NSFont.Weight, head: Bool, width: CGFloat) {
        self.text = text
        super.init(frame: .zero)
        let l = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        l.font = theme.font(-2, weight: weight)
        l.textColor = color
        if wraps {
            // Without a width to wrap at, the label reports one line's height and the list's surface cuts the rest off.
            l.preferredMaxLayoutWidth = width
        } else {
            l.lineBreakMode = head ? .byTruncatingHead : .byTruncatingTail
            l.setContentCompressionResistancePriority(RowView.titleResistance, for: .horizontal)
        }
        l.translatesAutoresizingMaskIntoConstraints = false
        addSubview(l)
        var c = [l.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), l.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8)]
        if wraps {
            c += [l.topAnchor.constraint(equalTo: topAnchor, constant: 6), l.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6), heightAnchor.constraint(greaterThanOrEqualToConstant: Shell.captionHeight)]
        } else {
            c += [l.centerYAnchor.constraint(equalTo: centerYAnchor), heightAnchor.constraint(equalToConstant: Shell.captionHeight)]
        }
        NSLayoutConstraint.activate(c)
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// The ring's outline: 1.5 pt in the mode's colour with a soft 4 pt halo, as the canvas draws it. It never takes clicks.
final class RingLineView: PassthroughView {
    private let halo = CALayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.borderWidth = Shell.ringWidth
        layer?.cornerCurve = .continuous
        halo.borderWidth = 4
        halo.cornerCurve = .continuous
        layer?.addSublayer(halo)
    }
    required init?(coder: NSCoder) { fatalError() }
    func paint(color: NSColor, radius: CGFloat) {
        layer?.borderColor = color.cgColor
        layer?.cornerRadius = radius
        halo.borderColor = color.withAlphaComponent(0.2).cgColor
        halo.cornerRadius = radius + 4
        needsLayout = true
    }
    override func layout() {
        super.layout()
        halo.frame = bounds.insetBy(dx: -4, dy: -4)
    }
}

/// What holding ⌘ shows: the mode keys and the keys that act on the chosen item, on a surface under the tray.
@MainActor
final class ShortcutSheet: NSView {
    static let modes: [(String, String)] = Mode.allCases.map { ($0.title, "⌘" + $0.digit) }
    static let item: [(String, String)] = [("All actions", "⌘K"), ("Show in Finder", "⌘↵"), ("Copy path", "⌘C"), ("Set alias", "⌘L")]
    private var labels: [NSTextField] = []
    private var heads: [NSTextField] = []
    private var caps: [NSTextField] = []
    private var capBoxes: [NSView] = []

    /// What a screen reader says when the sheet appears.
    static var spoken: String {
        "Keyboard shortcuts. Modes: " + modes.map { "\($0.0), command \($0.1.dropFirst())" }.joined(separator: ", ")
            + ". This item: " + item.map { "\($0.0), \($0.1.replacingOccurrences(of: "⌘", with: "command ").replacingOccurrences(of: "↵", with: "return"))" }.joined(separator: ", ")
    }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Keyboard shortcuts")
        setAccessibilityHelp(Self.spoken)
        let outer = NSStackView()
        outer.orientation = .vertical
        outer.alignment = .leading
        outer.spacing = 5
        outer.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 14, right: 16)
        outer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(outer)
        NSLayoutConstraint.activate([outer.topAnchor.constraint(equalTo: topAnchor), outer.leadingAnchor.constraint(equalTo: leadingAnchor), outer.trailingAnchor.constraint(equalTo: trailingAnchor), outer.bottomAnchor.constraint(equalTo: bottomAnchor)])
        for (i, (title, pairs)) in [("MODES", Self.modes), ("THIS ITEM", Self.item)].enumerated() {
            let h = NSTextField(labelWithString: title)
            h.alignment = .left
            h.setContentHuggingPriority(.defaultLow, for: .horizontal)
            heads.append(h)
            outer.addArrangedSubview(h)
            if i == 1 { outer.setCustomSpacing(10, after: outer.arrangedSubviews[outer.arrangedSubviews.count - 2]) }
            var j = 0
            while j < pairs.count {
                let row = NSStackView(views: [pair(pairs[j])] + (j + 1 < pairs.count ? [pair(pairs[j + 1])] : [NSView()]))
                row.distribution = .fillEqually
                row.spacing = 22
                outer.addArrangedSubview(row)
                j += 2
            }
        }
        for v in outer.arrangedSubviews { v.widthAnchor.constraint(equalTo: outer.widthAnchor, constant: -(outer.edgeInsets.left + outer.edgeInsets.right)).isActive = true }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func pair(_ p: (String, String)) -> NSView {
        let n = NSTextField(labelWithString: p.0)
        let k = NSTextField(labelWithString: p.1)
        k.alignment = .center
        k.identifier = NSUserInterfaceItemIdentifier("keycap")
        labels.append(n); caps.append(k)
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 5
        k.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(k)
        NSLayoutConstraint.activate([k.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 5), k.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -5),
                                     k.centerYAnchor.constraint(equalTo: box.centerYAnchor), box.heightAnchor.constraint(equalToConstant: 18), box.widthAnchor.constraint(greaterThanOrEqualToConstant: 18)])
        capBoxes.append(box)
        let s = NSStackView(views: [n, NSView(), box])
        s.spacing = 6
        s.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return s
    }

    func apply(_ t: Theme) {
        for l in labels { l.font = .systemFont(ofSize: 12.5); l.textColor = t.text }
        for h in heads { h.font = .systemFont(ofSize: 10.5, weight: .semibold); h.textColor = t.secondary }
        for k in caps { k.font = .systemFont(ofSize: 10.5, weight: .medium); k.textColor = t.text }
        for b in capBoxes { b.layer?.backgroundColor = (t.isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.07)).cgColor }
    }

    /// The names and keys the sheet draws, in reading order, for proof output.
    var debugText: [String] { heads.map(\.stringValue) + labels.map(\.stringValue) + caps.map(\.stringValue) }
}
