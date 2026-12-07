import AppKit

/// What a pointer event landed on. One recognizer on the panel reads this and runs the same path the matching key runs.
enum MouseRole: Equatable {
    case result(Int)
    case textAlt(Int)
    case fallback(Int)
    case action(Int)
    case openWith(Int)
    case leader(Character)
    case crumb(Int)
    case leaderCrumb(Int)
    case tile(Int)
    case chip
    case mode(Mode)
    case stripConfirm
    case stripCancel
    case side(Int)
    case previewPaste
    case previewCopy
    case previewPin
    case previewDelete
    case tray
}

extension NSView {
    private static var roleKey: UInt8 = 0
    var mouseRole: MouseRole? {
        get { (objc_getAssociatedObject(self, &Self.roleKey) as? MouseRoleBox)?.role }
        set { objc_setAssociatedObject(self, &Self.roleKey, newValue.map(MouseRoleBox.init), .OBJC_ASSOCIATION_RETAIN_NONATOMIC) }
    }
}

private final class MouseRoleBox: NSObject {
    let role: MouseRole
    init(_ role: MouseRole) { self.role = role }
}

/// A document view whose origin is the top, so rows scroll downward.
final class FlippedDoc: NSView {
    override var isFlipped: Bool { true }
}

/// The folder or Leader header, split into the segments a click goes back to.
final class BreadcrumbView: NSView {
    let text: String
    init(parts: [String], theme: Theme, folder: Bool) {
        text = parts.joined(separator: " › ")
        super.init(frame: .zero)
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 0
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: Shell.captionHeight),
        ])
        for (i, part) in parts.enumerated() {
            if i > 0 {
                let sep = NSTextField(labelWithString: " › ")
                sep.font = theme.font(-2)
                sep.textColor = theme.secondary
                row.addArrangedSubview(sep)
            }
            let b = NSTextField(labelWithString: part)
            b.font = theme.font(-2, weight: .medium)
            b.textColor = theme.secondary
            b.lineBreakMode = .byTruncatingTail
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let hit = NSView()
            hit.translatesAutoresizingMaskIntoConstraints = false
            b.translatesAutoresizingMaskIntoConstraints = false
            hit.addSubview(b)
            NSLayoutConstraint.activate([
                hit.heightAnchor.constraint(greaterThanOrEqualToConstant: 24),
                b.leadingAnchor.constraint(equalTo: hit.leadingAnchor, constant: 2),
                b.trailingAnchor.constraint(equalTo: hit.trailingAnchor, constant: -2),
                b.centerYAnchor.constraint(equalTo: hit.centerYAnchor),
            ])
            hit.mouseRole = folder ? .crumb(i) : .leaderCrumb(i)
            row.addArrangedSubview(hit)
        }
    }
    required init?(coder: NSCoder) { fatalError() }
}

/// Five mode buttons in a glass capsule, shown to the right of the tray while the pointer is over the panel.
final class ModeBar: NSView {
    static let side: CGFloat = 28
    static let pad: CGFloat = 6
    static let gap: CGFloat = 4
    static var barWidth: CGFloat { pad * 2 + side }
    static var barHeight: CGFloat { pad * 2 + CGFloat(Mode.allCases.count) * side + CGFloat(Mode.allCases.count - 1) * gap }

    private var buttons: [ModeButton] = []
    private var current: Mode = .search
    private var theme: Theme?

    override init(frame: NSRect) {
        super.init(frame: frame)
        let col = NSStackView()
        col.orientation = .vertical
        col.spacing = Self.gap
        col.translatesAutoresizingMaskIntoConstraints = false
        addSubview(col)
        NSLayoutConstraint.activate([
            col.topAnchor.constraint(equalTo: topAnchor, constant: Self.pad),
            col.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.pad),
            widthAnchor.constraint(equalToConstant: Self.barWidth),
            heightAnchor.constraint(equalToConstant: Self.barHeight),
        ])
        let symbols = ["magnifyingglass", "textformat", "keyboard", "doc.on.clipboard", "face.smiling"]
        for (m, symbol) in zip(Mode.allCases, symbols) {
            let b = ModeButton(mode: m, symbol: symbol)
            b.mouseRole = .mode(m)
            buttons.append(b)
            col.addArrangedSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    func apply(_ t: Theme, current: Mode, hovered: Mode? = nil) {
        theme = t
        self.current = current
        for b in buttons { b.paint(t, current: b.mode == current, hover: b.mode == hovered && b.mode != current) }
    }
}

private final class ModeButton: NSView {
    let mode: Mode
    private let icon = NSImageView()
    init(mode: Mode, symbol: String) {
        self.mode = mode
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: mode.title)?.withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: ModeBar.side),
            heightAnchor.constraint(equalToConstant: ModeBar.side),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(mode.title)
    }
    required init?(coder: NSCoder) { fatalError() }

    func paint(_ t: Theme, current: Bool, hover: Bool) {
        let fill: NSColor = current ? Shell.rowFill(mode, t) : hover ? Shell.hoverFill(t) : .clear
        layer?.backgroundColor = fill.cgColor
        icon.contentTintColor = current ? .white : t.text
    }
}
