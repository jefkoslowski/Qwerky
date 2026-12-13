import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// One tile of the tray: an icon over a name and, in the Subject tile, what was typed. The tray is the glass; a tile is a flat rounded fill on it,
/// and the focus ring that moves between tiles belongs to the tray.
@MainActor
final class PaneView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    /// What was typed (the field itself is not drawn), or the mode's hint while nothing is typed.
    private let queryLabel = NSTextField(labelWithString: "")
    /// Text mode's top query line, optional detail (rate date / timezone), and 36-pt bottom-right answer.
    private let textQueryLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let answerLabel = NSTextField(labelWithString: "")
    /// Emoji mode's large chosen emoji centred in the Subject tile.
    private let emojiLabel = NSTextField(labelWithString: "")
    private var isTextLayout = false
    /// Holds the text field that takes the typing. It stays in the window, so the field editor, caret and input methods work, but draws nothing.
    private let fieldHolder = NSView()
    private var hintShown = false
    private var field: NSTextField?
    /// The Subject tile names its mode in a chip at the top; the other tiles have none.
    private let chip = NSView()
    private let chipDot = NSView()
    private let chipLabel = NSTextField(labelWithString: "")
    private var hasChip = false
    private var theme: Theme?
    private var widthC: NSLayoutConstraint?
    private var heightC: NSLayoutConstraint?
    private var iconSize: [NSLayoutConstraint] = []
    private var edge: CGFloat = 148

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        // One clipped point: the editor and caret still work for typing, but nothing of the field reaches the tile.
        fieldHolder.clipsToBounds = true
        fieldHolder.alphaValue = 0
        queryLabel.alignment = .center
        queryLabel.maximumNumberOfLines = 1
        queryLabel.lineBreakMode = .byTruncatingHead
        textQueryLabel.alignment = .left
        textQueryLabel.maximumNumberOfLines = 1
        textQueryLabel.lineBreakMode = .byTruncatingHead
        textQueryLabel.isHidden = true
        detailLabel.alignment = .left
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.isHidden = true
        answerLabel.alignment = .right
        answerLabel.maximumNumberOfLines = 1
        answerLabel.lineBreakMode = .byTruncatingTail
        answerLabel.isHidden = true
        emojiLabel.alignment = .center
        emojiLabel.maximumNumberOfLines = 1
        emojiLabel.isHidden = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        chip.wantsLayer = true
        chip.isHidden = true
        chipDot.wantsLayer = true
        chipDot.layer?.cornerRadius = 3
        chipLabel.alignment = .center
        for v in [chipDot, chipLabel] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; chip.addSubview(v) }
        for v in [fieldHolder, iconView, nameLabel, queryLabel, textQueryLabel, detailLabel, answerLabel, emojiLabel, chip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        iconSize = [iconView.widthAnchor.constraint(equalToConstant: 58), iconView.heightAnchor.constraint(equalToConstant: 58)]
        let w = widthAnchor.constraint(equalToConstant: 148)
        let h = heightAnchor.constraint(equalToConstant: 148)
        widthC = w; heightC = h
        NSLayoutConstraint.activate(iconSize + [w, h,
            fieldHolder.topAnchor.constraint(equalTo: topAnchor),
            fieldHolder.leadingAnchor.constraint(equalTo: leadingAnchor),
            fieldHolder.widthAnchor.constraint(equalToConstant: 1),
            fieldHolder.heightAnchor.constraint(equalToConstant: 1),
            chip.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            chip.centerXAnchor.constraint(equalTo: centerXAnchor),
            chip.heightAnchor.constraint(equalToConstant: 18),
            chipDot.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 8),
            chipDot.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            chipDot.widthAnchor.constraint(equalToConstant: 6),
            chipDot.heightAnchor.constraint(equalToConstant: 6),
            chipLabel.leadingAnchor.constraint(equalTo: chipDot.trailingAnchor, constant: 5),
            chipLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -8),
            chipLabel.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            queryLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            queryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            queryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            queryHeight,
            textQueryLabel.topAnchor.constraint(equalTo: chip.bottomAnchor, constant: 8),
            textQueryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textQueryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            detailLabel.topAnchor.constraint(equalTo: textQueryLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            answerLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            answerLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            answerLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            emojiLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emojiLabel.topAnchor.constraint(equalTo: chip.bottomAnchor, constant: 8),
        ])
        iconTop = iconView.topAnchor.constraint(equalTo: topAnchor, constant: 30)
        iconTop?.isActive = true
    }

    private var iconTop: NSLayoutConstraint?
    private lazy var queryHeight = queryLabel.heightAnchor.constraint(equalToConstant: 28)

    required init?(coder: NSCoder) { fatalError() }

    /// The tile's edge in points (128, 148 or 172); the icon follows it.
    func setEdge(_ e: CGFloat) {
        edge = e
        widthC?.constant = e
        heightC?.constant = e
        let k = e / 148
        iconSize.forEach { $0.constant = 58 * k }
        placeIcon()
    }

    /// Sets the tile's width independently of its height (260 pt scaled in Text mode, `edge` elsewhere).
    func setWidth(_ w: CGFloat) {
        widthC?.constant = w
    }

    /// The icon sits under the chip, which does not scale: its bottom is at 26 pt in every tile size. The text line under the name shrinks
    /// with a Compact tile so it ends inside the tile's bottom edge.
    private func placeIcon() {
        iconTop?.constant = hasChip ? 30 : 24 * edge / 148
        queryHeight.constant = edge < 148 ? 20 : 28
    }

    /// Shows the mode chip (the Subject tile only) in `color`.
    func setChip(_ name: String?, color: NSColor) {
        hasChip = name != nil
        chip.isHidden = name == nil
        chip.mouseRole = name == nil ? nil : .chip
        chipLabel.stringValue = name ?? ""
        chipDot.layer?.backgroundColor = color.cgColor
        placeIcon()
        describeForScreenReader()
    }

    /// The tile under the ring reads its secondary text (the typed words, the hint, the chip) in the theme's text colour, a little softer.
    func setFocused(_ on: Bool) {
        setAccessibilitySelected(on)
        guard let t = theme else { return }
        let c = on ? t.text.withAlphaComponent(Shell.focusedSecondaryAlpha) : t.secondary
        queryLabel.textColor = c
        textQueryLabel.textColor = on ? (hintShown ? c : t.text) : t.secondary
        detailLabel.textColor = c
        chipLabel.textColor = c
    }

    /// A light wash while the pointer is over this tile. It never moves the focus ring.
    func setPointerHover(_ on: Bool) {
        guard let t = theme else { return }
        let base = t.pane
        layer?.backgroundColor = (on ? base.blended(withFraction: 0.35, of: Shell.hoverFill(t)) ?? base : base).cgColor
    }

    func chipContains(_ windowPoint: NSPoint) -> Bool {
        guard !chip.isHidden else { return false }
        return chip.convert(chip.bounds, to: nil).insetBy(dx: -4, dy: -6).contains(windowPoint)
    }

    func setChipHovered(_ on: Bool) {
        guard let t = theme, !chip.isHidden else { return }
        let base = t.isDark ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.6)
        chip.layer?.backgroundColor = (on ? Shell.hoverFill(t) : base).cgColor
    }

    func apply(_ t: Theme) {
        theme = t
        layer?.cornerRadius = Shell.tileRadius(t)
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = t.pane.cgColor
        queryLabel.font = t.font(-2, weight: .regular)
        queryLabel.textColor = t.secondary
        textQueryLabel.font = t.font(0, weight: .medium)
        textQueryLabel.textColor = t.text
        detailLabel.font = t.font(-3, weight: .regular)
        detailLabel.textColor = t.secondary
        answerLabel.font = .systemFont(ofSize: 36, weight: .semibold)
        answerLabel.textColor = t.text
        nameLabel.font = t.font(0, weight: .semibold)
        nameLabel.textColor = t.text
        iconView.contentTintColor = t.secondary
        chipLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        chipLabel.textColor = t.secondary
        chip.layer?.cornerRadius = 9
        chip.layer?.backgroundColor = (t.isDark ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.6)).cgColor
    }

    /// Enters from the left over `Shell.tileSlideDuration` while fading in.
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
        group.duration = Shell.tileSlideDuration
        group.timingFunction = Shell.ringCurve
        layer.add(group, forKey: "enter")
    }

    /// A press: the tile shrinks to 96% about its centre over 120 ms, easing out, and stays there until the panel closes.
    func pulse() {
        guard let layer else { return }
        let c = CGPoint(x: bounds.midX - layer.anchorPoint.x * bounds.width, y: bounds.midY - layer.anchorPoint.y * bounds.height)
        var m = CATransform3DMakeTranslation(c.x, c.y, 0)
        m = CATransform3DScale(m, Shell.pulseScale, Shell.pulseScale, 1)
        m = CATransform3DTranslate(m, -c.x, -c.y, 0)
        let press = CABasicAnimation(keyPath: "transform")
        press.fromValue = CATransform3DIdentity
        press.toValue = m
        press.duration = Shell.pulseDuration
        press.timingFunction = CAMediaTimingFunction(name: .easeOut)
        press.fillMode = .forwards
        press.isRemovedOnCompletion = false
        layer.add(press, forKey: "pulse")
    }

    func clearPulse() { layer?.removeAnimation(forKey: "pulse") }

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

    /// What VoiceOver says for the tile: its mode chip, what it holds, and what was typed or hinted, in the order they are drawn.
    /// Hidden labels are skipped, so the Subject tile in Text mode reads "Text, 2+2, 4" and an Emoji tile reads the emoji's name, not its picture.
    private var spokenLabel: String {
        var parts: [String] = []
        if !chip.isHidden, !chipLabel.stringValue.isEmpty { parts.append(chipLabel.stringValue) }
        if let spokenGlyph { parts.append(spokenGlyph) }
        for l in [nameLabel, textQueryLabel, queryLabel, detailLabel, answerLabel] where !l.isHidden && !l.stringValue.isEmpty { parts.append(l.stringValue) }
        return parts.joined(separator: ", ")
    }
    private var spokenGlyph: String?
    /// The tile is one element: its own labels are not read separately.
    func describeForScreenReader() {
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(spokenLabel)
        setAccessibilityChildren([])
    }
    var debugSpoken: String { accessibilityLabel() ?? "" }

    /// Replaces the tile's icon with the real one when it finishes loading; the tile already drew the placeholder.
    func swapIcon(_ icon: NSImage) { iconView.image = icon }

    /// `query` is what the tile's text field holds and `hint` what to say while it is empty; both only when `showsField`.
    /// `subline` shows a quiet line under the name when `showsField` is false (Leader path, Action keycap hint).
    /// The letters of `query` that the name contains, in order, are underlined in it.
    func set(icon: NSImage?, text: String, query: String = "", hint: String = "", subline: String? = nil, showsField: Bool, symbol: String? = nil, underlines: Bool = true) {
        isTextLayout = false
        spokenGlyph = nil
        textQueryLabel.isHidden = true
        detailLabel.isHidden = true
        answerLabel.isHidden = true
        emojiLabel.isHidden = true
        iconView.isHidden = false
        nameLabel.isHidden = false
        queryLabel.isHidden = false
        field?.isHidden = !showsField
        if let icon { iconView.image = icon; iconView.contentTintColor = nil }
        else if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 34 * edge / 148, weight: .light))
            iconView.contentTintColor = theme?.text.withAlphaComponent(0.88)
        } else { iconView.image = nil }
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.lineBreakMode = .byTruncatingTail
        let name = NSMutableAttributedString(string: text, attributes: [.font: nameLabel.font as Any, .foregroundColor: nameLabel.textColor as Any, .paragraphStyle: centered])
        if showsField && underlines && !query.isEmpty { Self.underline(query, in: name) }
        nameLabel.attributedStringValue = name
        hintShown = showsField && query.isEmpty && !hint.isEmpty
        queryLabel.maximumNumberOfLines = hintShown ? 2 : 1
        queryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        let subText = showsField ? (hintShown ? hint : query) : (subline ?? "")
        // A lone Return glyph is one thin stroke whose antialiased stem drops to 4.35:1 on Daylight at 11 pt regular;
        // drawing it at body size semibold keeps it above 4.5:1 on both appearances.
        if let t = theme { queryLabel.font = subText == "↵" ? t.font(0, weight: .semibold) : t.font(-2, weight: .regular) }
        queryLabel.stringValue = subText
        describeForScreenReader()
    }

    /// Text mode Subject tile: 260-pt field with the typed expression at top and the answer at 36 pt in the bottom right.
    func setTextMode(query: String, hint: String, answer: String?, detail: String?) {
        isTextLayout = true
        spokenGlyph = nil
        field?.isHidden = false
        iconView.isHidden = true
        nameLabel.isHidden = true
        queryLabel.isHidden = true
        emojiLabel.isHidden = true
        textQueryLabel.isHidden = false
        hintShown = query.isEmpty && !hint.isEmpty
        textQueryLabel.alignment = hintShown ? .center : .left
        textQueryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        textQueryLabel.stringValue = hintShown ? hint : query
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces).lowercased()
        let trimmedDetail = (detail ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let duplicatesQuery = !trimmedQuery.isEmpty && (trimmedDetail == trimmedQuery || trimmedDetail == "calculator · " + trimmedQuery)
        let showDetail = !trimmedDetail.isEmpty && !duplicatesQuery && answer != nil
        detailLabel.isHidden = !showDetail
        detailLabel.stringValue = showDetail ? fitted(detail ?? "") : ""
        if let answer, !answer.isEmpty {
            answerLabel.isHidden = false
            let maxW = max(120, (widthC?.constant ?? Shell.textTileWidth) - 28)
            var pt: CGFloat = 36 * edge / 148
            for candidate in [36, 28, 22, 18] as [CGFloat] {
                let s = candidate * edge / 148
                let w = (answer as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: s, weight: .semibold)]).width
                pt = s
                if w <= maxW { break }
            }
            answerLabel.font = .systemFont(ofSize: pt, weight: .semibold)
            answerLabel.stringValue = answer
        } else {
            answerLabel.isHidden = true
            answerLabel.stringValue = ""
        }
        describeForScreenReader()
    }

    /// A currency's detail line ("100 USD · today's rate") that does not fit the tile drops the amount and keeps the age.
    private func fitted(_ detail: String) -> String {
        guard let age = TextEngine.rateAge(in: detail), let font = detailLabel.font else { return detail }
        let room = max(120, (widthC?.constant ?? Shell.textTileWidth) - 28)
        return (detail as NSString).size(withAttributes: [.font: font]).width <= room ? detail : age
    }

    /// Emoji mode Subject tile: chosen emoji large in the tile, search hint or typed query below.
    func setEmojiTile(glyph: String?, name: String? = nil, query: String, hint: String) {
        isTextLayout = false
        spokenGlyph = glyph == nil ? nil : (name ?? glyph)
        field?.isHidden = false
        textQueryLabel.isHidden = true
        detailLabel.isHidden = true
        answerLabel.isHidden = true
        nameLabel.isHidden = true
        queryLabel.isHidden = false
        if let glyph {
            iconView.isHidden = true
            emojiLabel.isHidden = false
            emojiLabel.font = NSFont(name: "Apple Color Emoji", size: 54 * edge / 148) ?? .systemFont(ofSize: 54 * edge / 148)
            emojiLabel.stringValue = glyph
            // Dark-ink symbols (™) vanish on a dark theme, so they sit on a light chip, as in the grid.
            emojiLabel.wantsLayer = true
            emojiLabel.layer?.cornerRadius = 12
            emojiLabel.layer?.backgroundColor = theme?.isDark == true && EmojiCatalog.isDarkGlyph(glyph) ? NSColor(white: 0.92, alpha: 1).cgColor : nil
        } else {
            emojiLabel.isHidden = true
            iconView.isHidden = false
            iconView.image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 34 * edge / 148, weight: .light))
            iconView.contentTintColor = theme?.text.withAlphaComponent(0.88)
        }
        hintShown = query.isEmpty && !hint.isEmpty
        queryLabel.maximumNumberOfLines = 1
        queryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        queryLabel.stringValue = hintShown ? hint : query
        describeForScreenReader()
    }

    var debugName: (text: String, rect: NSRect)? { nameLabel.isHidden || nameLabel.stringValue.isEmpty ? nil : (nameLabel.stringValue, nameLabel.convert(nameLabel.bounds, to: nil)) }
    var debugQuery: (text: String, isHint: Bool) { (isTextLayout ? textQueryLabel.stringValue : queryLabel.stringValue, hintShown) }
    var debugQueryFit: (lines: Int, whole: Bool, endShown: Bool)? {
        guard !hintShown else { return nil }
        let label = isTextLayout ? textQueryLabel : queryLabel
        guard !label.stringValue.isEmpty else { return nil }
        layoutSubtreeIfNeeded()
        let whole = label.fittingSize.width <= label.frame.width + 0.5
        let endShown = whole || label.lineBreakMode == .byTruncatingHead
        return (label.maximumNumberOfLines, whole, endShown)
    }
    var debugAnswer: (text: String, fontSize: CGFloat)? { answerLabel.isHidden || answerLabel.stringValue.isEmpty ? nil : (answerLabel.stringValue, answerLabel.font?.pointSize ?? 0) }
    var debugDetail: String? { detailLabel.isHidden || detailLabel.stringValue.isEmpty ? nil : detailLabel.stringValue }
    var debugEmojiGlyph: (glyph: String, fontSize: CGFloat)? { emojiLabel.isHidden || emojiLabel.stringValue.isEmpty ? nil : (emojiLabel.stringValue, emojiLabel.font?.pointSize ?? 0) }
    var debugFieldDrawn: Bool { fieldHolder.alphaValue > 0 && field?.isHidden == false }
    /// Whether the tile's drawn parts all lie inside it and the icon clears the chip above it.
    var debugFits: Bool {
        layoutSubtreeIfNeeded()
        let parts = [iconView, nameLabel, queryLabel, textQueryLabel, detailLabel, answerLabel, emojiLabel, chip].filter { !$0.isHidden }
        let inside = parts.allSatisfy { bounds.contains($0.frame) }
        return inside && (chip.isHidden || iconView.isHidden || iconView.frame.maxY <= chip.frame.minY)
    }
    var debugChip: (text: String, dot: NSColor?)? { chip.isHidden ? nil : (chipLabel.stringValue, chipDot.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }) }
    var debugChipFrame: NSRect? { chip.isHidden ? nil : chip.convert(chip.bounds, to: nil) }
    var debugEdge: CGFloat { edge }
    var debugUnderlined: String {
        let a = nameLabel.attributedStringValue
        var out = ""
        a.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            if (v as? Int ?? 0) != 0 { out += (a.string as NSString).substring(with: r) }
        }
        return out
    }

    /// Underlines the characters at `scalars` (Unicode scalar positions, as the core counts them); positions past the end are ignored.
    static func underline(scalars: [Int], in name: NSMutableAttributedString) {
        let wanted = Set(scalars)
        var at = 0
        var offset = 0
        for u in name.string.unicodeScalars {
            let len = String(u).utf16.count
            if wanted.contains(at) { name.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: offset, length: len)) }
            at += 1
            offset += len
        }
    }

    static func underline(_ query: String, in name: NSMutableAttributedString) {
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
