import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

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
