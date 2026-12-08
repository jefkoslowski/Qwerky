import AppKit

/// Live miniature tray preview drawn at the top of Settings > Appearance, matching the canvas prototype.
/// Transitions smoothly over 250 ms between themes, appearances and materials (respecting Animations / Reduce Motion).
@MainActor
final class AppearancePreviewView: NSView {
    private let backdropLayer = CAGradientLayer()
    private let tray = NSView()
    private let subjectTile = NSView()
    private let subjectIconBg = NSView()
    private let subjectIcon = NSImageView()
    private let actionTile = NSView()
    private let actionIcon = NSImageView()
    private let caption = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.addSublayer(backdropLayer)

        tray.wantsLayer = true
        tray.layer?.cornerCurve = .continuous
        tray.layer?.borderWidth = 1

        subjectTile.wantsLayer = true
        subjectTile.layer?.cornerCurve = .continuous
        subjectTile.layer?.borderWidth = 1.5

        subjectIconBg.wantsLayer = true
        subjectIconBg.layer?.cornerRadius = 9
        subjectIconBg.layer?.cornerCurve = .continuous

        let cfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        subjectIcon.image = NSImage(systemSymbolName: "safari", accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        subjectIcon.contentTintColor = .white

        actionTile.wantsLayer = true
        actionTile.layer?.cornerCurve = .continuous

        let actCfg = NSImage.SymbolConfiguration(pointSize: 16, weight: .medium)
        actionIcon.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)?.withSymbolConfiguration(actCfg)

        caption.font = .systemFont(ofSize: 11, weight: .regular)
        caption.alignment = .right

        for v in [tray, caption] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [subjectTile, actionTile] { v.translatesAutoresizingMaskIntoConstraints = false; tray.addSubview(v) }
        subjectIconBg.translatesAutoresizingMaskIntoConstraints = false
        subjectTile.addSubview(subjectIconBg)
        subjectIcon.translatesAutoresizingMaskIntoConstraints = false
        subjectIconBg.addSubview(subjectIcon)
        actionIcon.translatesAutoresizingMaskIntoConstraints = false
        actionTile.addSubview(actionIcon)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 140),
            tray.centerXAnchor.constraint(equalTo: centerXAnchor),
            tray.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -2),
            tray.widthAnchor.constraint(equalToConstant: 164),
            tray.heightAnchor.constraint(equalToConstant: 88),
            subjectTile.leadingAnchor.constraint(equalTo: tray.leadingAnchor, constant: 6),
            subjectTile.topAnchor.constraint(equalTo: tray.topAnchor, constant: 6),
            subjectTile.bottomAnchor.constraint(equalTo: tray.bottomAnchor, constant: -6),
            subjectTile.widthAnchor.constraint(equalToConstant: 73),
            actionTile.trailingAnchor.constraint(equalTo: tray.trailingAnchor, constant: -6),
            actionTile.topAnchor.constraint(equalTo: tray.topAnchor, constant: 6),
            actionTile.bottomAnchor.constraint(equalTo: tray.bottomAnchor, constant: -6),
            actionTile.widthAnchor.constraint(equalToConstant: 73),
            subjectIconBg.centerXAnchor.constraint(equalTo: subjectTile.centerXAnchor),
            subjectIconBg.centerYAnchor.constraint(equalTo: subjectTile.centerYAnchor),
            subjectIconBg.widthAnchor.constraint(equalToConstant: 36),
            subjectIconBg.heightAnchor.constraint(equalToConstant: 36),
            subjectIcon.centerXAnchor.constraint(equalTo: subjectIconBg.centerXAnchor),
            subjectIcon.centerYAnchor.constraint(equalTo: subjectIconBg.centerYAnchor),
            actionIcon.centerXAnchor.constraint(equalTo: actionTile.centerXAnchor),
            actionIcon.centerYAnchor.constraint(equalTo: actionTile.centerYAnchor),
            caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            caption.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])

        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        backdropLayer.frame = bounds
        CATransaction.commit()
    }

    func apply(theme: Theme, ringFollowsMode: Bool, animate: Bool) {
        let doAnimate = animate && !Motion.off
        let duration: CFTimeInterval = Motion.reduced ? 0.10 : 0.25
        if doAnimate {
            let t = CATransition()
            t.type = .fade
            t.duration = duration
            t.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer?.add(t, forKey: "themePreviewFade")
        }

        let isDark = theme.isDark
        let bg = Theme.color(theme.colors.background)
        let accent = theme.accent
        let trayR: CGFloat = theme.material == "glass" ? 16 : min(CGFloat(theme.corner_radius), 14)
        let tileR: CGFloat = theme.material == "glass" ? 11 : max(2, trayR - 4)

        backdropLayer.startPoint = CGPoint(x: 0, y: 0.5)
        backdropLayer.endPoint = CGPoint(x: 1, y: 0.5)
        if isDark {
            backdropLayer.colors = [
                bg.blended(withFraction: 0.35, of: .black)?.cgColor ?? bg.cgColor,
                bg.blended(withFraction: 0.22, of: accent)?.cgColor ?? bg.cgColor,
            ]
        } else {
            backdropLayer.colors = [
                NSColor(srgbRed: 0.89, green: 0.92, blue: 0.97, alpha: 1).cgColor,
                NSColor(srgbRed: 0.83, green: 0.88, blue: 0.96, alpha: 1).cgColor,
            ]
        }

        layer?.borderColor = (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08)).cgColor

        let useGlass = theme.material == "glass" && !theme.opaque
        tray.layer?.cornerRadius = trayR
        tray.layer?.backgroundColor = (useGlass ? bg.withAlphaComponent(isDark ? 0.62 : 0.85) : bg.withAlphaComponent(theme.opaque ? 0.96 : CGFloat(theme.opacity))).cgColor
        tray.layer?.borderColor = (ringFollowsMode && theme.material == "glass" ? accent.withAlphaComponent(0.45) : theme.border).cgColor
        tray.layer?.shadowColor = accent.cgColor
        tray.layer?.shadowOpacity = useGlass ? 0.28 : 0.10
        tray.layer?.shadowRadius = 14
        tray.layer?.shadowOffset = .zero

        subjectTile.layer?.cornerRadius = tileR
        subjectTile.layer?.backgroundColor = accent.withAlphaComponent(isDark ? 0.24 : 0.16).cgColor
        subjectTile.layer?.borderColor = accent.cgColor

        subjectIconBg.layer?.backgroundColor = accent.cgColor
        subjectIcon.contentTintColor = .white

        actionTile.layer?.cornerRadius = tileR
        actionTile.layer?.backgroundColor = Theme.color(theme.colors.pane).withAlphaComponent(isDark ? 0.22 : 0.10).cgColor
        actionIcon.contentTintColor = theme.text.withAlphaComponent(0.85)

        caption.stringValue = "Live preview · \(theme.name)"
        caption.textColor = isDark ? NSColor.white.withAlphaComponent(0.58) : NSColor.black.withAlphaComponent(0.55)
        setAccessibilityLabel("Live preview of \(theme.name) theme")
    }
}

/// Miniature theme card matching the canvas's Appearance page: a swatch drawing the theme's two-tile tray,
/// followed by the theme name and kind caption.
@MainActor
final class ThemeCardView: NSView {
    private let swatch = NSView()
    private let leftTile = NSView()
    private let rightTile = NSView()
    private let nameLabel: NSTextField
    private let kindLabel: NSTextField
    private let selected: Bool

    init(theme: Theme, kindText: String, selected: Bool, target: AnyObject, action: Selector) {
        self.selected = selected
        self.nameLabel = Widgets.label(theme.name, size: 12, weight: .semibold, color: .labelColor)
        self.kindLabel = Widgets.label(kindText, size: 10.5, color: .secondaryLabelColor)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = selected ? 2 : 0.5

        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 7
        swatch.layer?.cornerCurve = .continuous
        swatch.layer?.backgroundColor = Theme.color(theme.colors.background).withAlphaComponent(1).cgColor

        let tileR: CGFloat = theme.material == "glass" ? 6 : min(CGFloat(theme.corner_radius), 6)
        leftTile.wantsLayer = true
        leftTile.layer?.cornerRadius = tileR
        leftTile.layer?.cornerCurve = .continuous
        leftTile.layer?.backgroundColor = theme.accent.withAlphaComponent(0.28).cgColor
        leftTile.layer?.borderWidth = 1.25
        leftTile.layer?.borderColor = theme.accent.cgColor

        rightTile.wantsLayer = true
        rightTile.layer?.cornerRadius = tileR
        rightTile.layer?.cornerCurve = .continuous
        rightTile.layer?.backgroundColor = Theme.color(theme.colors.pane).withAlphaComponent(theme.isDark ? 0.25 : 0.12).cgColor
        rightTile.layer?.borderWidth = 0.5
        rightTile.layer?.borderColor = theme.border.cgColor

        nameLabel.lineBreakMode = .byTruncatingTail
        kindLabel.lineBreakMode = .byTruncatingTail

        for v in [swatch, nameLabel, kindLabel] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        for v in [leftTile, rightTile] { v.translatesAutoresizingMaskIntoConstraints = false; swatch.addSubview(v) }

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 108),
            swatch.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            swatch.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            swatch.heightAnchor.constraint(equalToConstant: 56),
            leftTile.centerYAnchor.constraint(equalTo: swatch.centerYAnchor),
            leftTile.trailingAnchor.constraint(equalTo: swatch.centerXAnchor, constant: -2),
            leftTile.widthAnchor.constraint(equalToConstant: 26),
            leftTile.heightAnchor.constraint(equalToConstant: 28),
            rightTile.centerYAnchor.constraint(equalTo: swatch.centerYAnchor),
            rightTile.leadingAnchor.constraint(equalTo: swatch.centerXAnchor, constant: 2),
            rightTile.widthAnchor.constraint(equalToConstant: 26),
            rightTile.heightAnchor.constraint(equalToConstant: 28),
            nameLabel.topAnchor.constraint(equalTo: swatch.bottomAnchor, constant: 7),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            kindLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 1),
            kindLabel.leadingAnchor.constraint(equalTo: nameLabel.leadingAnchor),
            kindLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])

        let click = NSClickGestureRecognizer(target: target, action: action)
        addGestureRecognizer(click)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(theme.name) theme, \(kindText)\(selected ? ", selected" : "")")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
            layer?.borderColor = (selected ? NSColor.controlAccentColor : NSColor.separatorColor).cgColor
        }
    }
}

/// Interactive row in the visual Leader editor: supports click selection, drag-and-drop sibling reordering,
/// and Backspace (⌫) deletion.
@MainActor
final class LeaderRowView: NSView, NSDraggingSource {
    static let pasteboardType = NSPasteboard.PasteboardType("io.github.jefkoslowski.qwerky.leader-row")

    let path: [Character]
    let parentKeys: [Character]
    let siblingIndex: Int
    let isGroup: Bool
    private let selected: Bool
    private let onSelect: () -> Void
    private let onRemove: () -> Void
    private let onReorder: ([Character], Int, Int) -> Void
    private var dragOrigin: NSPoint?
    private var didDrag = false

    init(path: [Character], parentKeys: [Character], siblingIndex: Int, isGroup: Bool, selected: Bool, content: NSView, onSelect: @escaping () -> Void, onRemove: @escaping () -> Void, onReorder: @escaping ([Character], Int, Int) -> Void) {
        self.path = path
        self.parentKeys = parentKeys
        self.siblingIndex = siblingIndex
        self.isGroup = isGroup
        self.selected = selected
        self.onSelect = onSelect
        self.onRemove = onRemove
        self.onReorder = onReorder
        super.init(frame: .zero)
        wantsLayer = true
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        registerForDraggedTypes([Self.pasteboardType])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.14).cgColor : NSColor.clear.cgColor
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragOrigin = convert(event.locationInWindow, from: nil)
        didDrag = false
        window?.makeFirstResponder(self)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin else { return }
        let now = convert(event.locationInWindow, from: nil)
        guard hypot(now.x - origin.x, now.y - origin.y) >= 4 else { return }
        dragOrigin = nil
        didDrag = true
        let payload = "\(String(parentKeys))|\(siblingIndex)"
        let pbItem = NSPasteboardItem()
        pbItem.setString(payload, forType: Self.pasteboardType)
        let item = NSDraggingItem(pasteboardWriter: pbItem)
        item.setDraggingFrame(bounds, contents: nil)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        if !didDrag { onSelect() }
        didDrag = false
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 {
            onRemove()
        } else {
            super.keyDown(with: event)
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let payload = sender.draggingPasteboard.string(forType: Self.pasteboardType) else { return [] }
        let parts = payload.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, String(parts[0]) == String(parentKeys) else { return [] }
        return .move
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let payload = sender.draggingPasteboard.string(forType: Self.pasteboardType) else { return false }
        let parts = payload.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 2, String(parts[0]) == String(parentKeys), let from = Int(parts[1]), from != siblingIndex else { return false }
        onReorder(parentKeys, from, siblingIndex)
        return true
    }
}
