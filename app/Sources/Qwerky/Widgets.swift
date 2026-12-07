import AppKit

extension NSColor {
    /// A dynamic alpha-tinted color that resolves against the active drawing appearance instead of flattening at init time.
    static func dynamicTint(_ base: NSColor, alpha: CGFloat) -> NSColor {
        NSColor(name: nil) { appearance in
            var resolved = base
            appearance.performAsCurrentDrawingAppearance {
                resolved = base.withAlphaComponent(alpha)
            }
            return resolved
        }
    }
}

extension NSView {
    /// Rounds a border width up to a whole backing pixel so top and left edges never drop at 1x scale.
    func alignedBorderWidth(_ width: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1
        return ceil(width * scale) / scale
    }
}

/// A view whose fill and border follow the appearance of the window it is in, also when the appearance changes while it is shown.
/// A colour resolved once, outside the window, would stay the one it had then (a light-mode fill that is invisible on a dark window).
/// The colours given must themselves be dynamic: `withAlphaComponent` on a system colour outside drawing returns a flat colour
/// for the appearance current then, so a tinted fill goes through `NSColor.dynamicTint`.
final class FillView: NSView {
    var fill: NSColor { didSet { needsDisplay = true } }
    var border: NSColor? { didSet { needsDisplay = true } }
    var borderWidth: CGFloat { didSet { needsDisplay = true } }
    init(fill: NSColor, radius: CGFloat, border: NSColor? = nil, borderWidth: CGFloat = 0.5) {
        self.fill = fill
        self.border = border
        self.borderWidth = borderWidth
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
    }
    required init?(coder: NSCoder) { fatalError() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fill.cgColor
            layer?.borderColor = border?.cgColor
            layer?.borderWidth = border == nil ? 0 : alignedBorderWidth(borderWidth)
        }
    }
}

/// Controls both windows that build their own pages draw the same way.
@MainActor
enum Widgets {
    static let spotlightHelp = "Spotlight owns ⌘ Space by default. Record another shortcut, or turn off Spotlight's in System Settings › Keyboard › Keyboard Shortcuts."

    static func openKeyboardSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }

    static func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, wrap: Bool = false, width: CGFloat = 0) -> NSTextField {
        let l = wrap ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        if wrap && width > 0 { l.preferredMaxLayoutWidth = width }
        return l
    }

    /// `keep` receives the handler the button's target needs, so the page that owns the button keeps it alive.
    static func button(_ title: String, danger: Bool = false, keep: (Handler) -> Void, _ f: @escaping () -> Void) -> NSButton {
        let h = Handler { _ in f() }
        keep(h)
        let b = NSButton(title: title, target: h, action: #selector(Handler.fire(_:)))
        b.bezelStyle = .rounded
        if danger {
            b.contentTintColor = .systemRed
            b.attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.systemRed, .font: NSFont.systemFont(ofSize: 13)])
        }
        return b
    }

    /// Keys of a shortcut drawn as small caps, one per symbol.
    static func keycaps(_ symbols: [String], large: Bool = false) -> NSView {
        let caps: [NSView] = symbols.map { s in
            let l = label(s, size: large ? 15 : 12, weight: .medium, color: .secondaryLabelColor)
            let box = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.08), radius: 5)
            l.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(l)
            let h: CGFloat = large ? 10 : 7, v: CGFloat = large ? 4 : 2
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: h), l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -h), l.topAnchor.constraint(equalTo: box.topAnchor, constant: v), l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -v)])
            return box
        }
        let s = NSStackView(views: caps)
        s.spacing = 4
        return s
    }
}
