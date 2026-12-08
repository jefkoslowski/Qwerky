import AppKit

/// The small Support window: GitHub Sponsors, Ko-fi, and, on a Mac whose region is Brazil, a Pix QR drawn here.
/// One grouped list, laid out after the Support window design: 420 points wide, 22-point margins, rows of 12 by 14.
@MainActor
final class SupportWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var handlers: [Handler] = []
    private var content = SupportContent(sponsors: SupportOffer.sponsors, kofi: SupportOffer.kofi, pix: nil)
    /// Where Copy writes. The app uses the general pasteboard; a proof points this at its own.
    var pasteboard: NSPasteboard = .general
    private weak var copyButton: NSButton?
    private var copyReset: DispatchWorkItem?

    private static let width: CGFloat = 420
    private static let margin: CGFloat = 22
    private static let copyTitle = "Copy Pix code"
    /// How long Copy Pix code reads Copied before it returns.
    static let copiedFor: TimeInterval = 1.5

    func show(_ content: SupportContent) {
        self.content = content
        if window == nil { build() }
        rebuild()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func close() { window?.orderOut(nil) }

    var isVisible: Bool { window?.isVisible ?? false }
    var frame: NSRect { window?.frame ?? .zero }
    var title: String { window?.title ?? "" }

    func captureScreen(to path: String) {
        guard let w = window else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", path]
        try? p.run()
        p.waitUntilExit()
    }

    var debugText: String {
        var out: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField, !t.stringValue.isEmpty { out.append(t.stringValue) }
            else if let b = v as? NSButton, !b.title.isEmpty { out.append("[\(b.title)]") }
            v.subviews.forEach(walk)
        }
        if let root = window?.contentView { walk(root) }
        return out.joined(separator: "\n")
    }

    var debugHasQR: Bool {
        guard let root = window?.contentView else { return false }
        return all(root).contains { $0 is QRView && ($0 as? QRView)?.image != nil }
    }

    /// The groups of rows drawn with a fill: one list holds every way to give.
    var debugGroupCount: Int {
        guard let root = window?.contentView else { return 0 }
        return all(root).filter { ($0 as? FillView)?.identifier == Self.listID }.count
    }

    @discardableResult func debugClick(_ title: String) -> Bool {
        guard let root = window?.contentView,
              let b = all(root).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
        b.performClick(nil)
        return true
    }

    private static let listID = NSUserInterfaceItemIdentifier("support.list")

    private func build() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "Support Qwerky"
        // One surface from the title to the bottom edge, as in the design: no darker title bar and no line under it.
        w.titlebarAppearsTransparent = true
        w.titlebarSeparatorStyle = .none
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
    }

    private func rebuild() {
        handlers.removeAll()
        copyReset?.cancel()
        copyReset = nil
        guard let w = window else { return }
        let inner = Self.width - 2 * Self.margin
        let root = NSView()
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 0
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            // 2 points past the margins on each side: a wrapping label lays its text out 4 points narrower than itself,
            // so the centred lines get the design's full 376 points. The list keeps the margins.
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: Self.margin - 2),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -(Self.margin - 2)),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -20),
            root.widthAnchor.constraint(equalToConstant: Self.width),
        ])

        let heart = heart()
        column.addArrangedSubview(heart)
        column.setCustomSpacing(8, after: heart)
        let intro = text(
            "Qwerky is free and open source. If it saves you time, you can support its development.",
            font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor, lineHeight: 18, align: .center, width: inner
        )
        column.addArrangedSubview(intro)
        column.setCustomSpacing(4, after: intro)
        let note = text(
            "Links open in your browser. Qwerky sends nothing.",
            font: .systemFont(ofSize: 12), color: .secondaryLabelColor, lineHeight: 16, align: .center, width: inner
        )
        column.addArrangedSubview(note)
        column.setCustomSpacing(14, after: note)

        var rows: [NSView] = [
            row(rowTitle("GitHub Sponsors"), "Any amount, monthly or one-time, by card.", button("Sponsor on GitHub") { [url = content.sponsors] in SupportOffer.open(url) }),
            row(rowTitle("Ko-fi"), "Any amount, monthly or one-time, by card or PayPal.", button("Give on Ko-fi") { [url = content.kofi] in SupportOffer.open(url) }),
        ]
        if let pix = content.pix { rows.append(pixRow(pix)) }
        let list = group(rows)
        column.addArrangedSubview(list)
        list.widthAnchor.constraint(equalToConstant: inner).isActive = true

        w.contentView = root
        root.layoutSubtreeIfNeeded()
        let height = ceil(column.fittingSize.height + 18 + 20)
        w.setContentSize(NSSize(width: Self.width, height: height))
        if w.isVisible == false { w.center() }
    }

    /// The list's rows, one hairline apart, inset 14 points from the leading edge like a grouped list in System Settings.
    private func group(_ rows: [NSView]) -> NSView {
        let box = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.05), radius: 10, border: .separatorColor)
        box.identifier = Self.listID
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let line = FillView(fill: .separatorColor, radius: 0)
                let holder = NSView()
                line.translatesAutoresizingMaskIntoConstraints = false
                holder.addSubview(line)
                NSLayoutConstraint.activate([
                    line.leadingAnchor.constraint(equalTo: holder.leadingAnchor, constant: 14),
                    line.trailingAnchor.constraint(equalTo: holder.trailingAnchor),
                    line.topAnchor.constraint(equalTo: holder.topAnchor),
                    line.bottomAnchor.constraint(equalTo: holder.bottomAnchor),
                    line.heightAnchor.constraint(equalToConstant: hairline),
                ])
                stack.addArrangedSubview(holder)
                holder.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        // The rows sit inside the border, as the design's do, so text and dividers start the same distance from the edge.
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor, constant: hairline),
            stack.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -hairline),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: hairline),
            stack.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -hairline),
        ])
        return box
    }

    /// One backing pixel: the width of the list's border and of the lines between its rows.
    private var hairline: CGFloat { 1 / (window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1) }

    private func rowTitle(_ s: String) -> NSTextField {
        text(s, font: .systemFont(ofSize: 13, weight: .medium), color: .labelColor)
    }

    /// A title and a detail on the leading side, the row's button on the trailing side, both centred on the row.
    /// Plain constraints rather than a horizontal stack: the stack let the button's insets set the row's height and
    /// laid a two-line detail over the dividers.
    private func line(_ title: NSView, _ detail: String, _ button: NSButton, insets: NSEdgeInsets) -> NSView {
        let rowInner = Self.width - 2 * Self.margin - 2 * hairline - 28
        let detailL = text(
            detail, font: .systemFont(ofSize: 11), color: .secondaryLabelColor, lineHeight: 14,
            width: rowInner - 12 - button.fittingSize.width
        )
        let texts = NSStackView(views: [title, detailL])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        let line = NSView()
        for v in [texts, button] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            line.addSubview(v)
            NSLayoutConstraint.activate([
                v.centerYAnchor.constraint(equalTo: line.centerYAnchor, constant: (insets.top - insets.bottom) / 2),
                v.topAnchor.constraint(greaterThanOrEqualTo: line.topAnchor, constant: insets.top),
                v.bottomAnchor.constraint(lessThanOrEqualTo: line.bottomAnchor, constant: -insets.bottom),
            ])
        }
        let hug = line.heightAnchor.constraint(equalToConstant: 0)
        hug.priority = .defaultLow
        NSLayoutConstraint.activate([
            texts.leadingAnchor.constraint(equalTo: line.leadingAnchor, constant: insets.left),
            button.trailingAnchor.constraint(equalTo: line.trailingAnchor, constant: -insets.right),
            texts.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -12),
            hug,
        ])
        return line
    }

    private func row(_ title: NSView, _ detail: String, _ button: NSButton) -> NSView {
        line(title, detail, button, insets: NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14))
    }

    private func pixRow(_ pix: PixOffer) -> NSView {
        let name = rowTitle("Pix")
        let heading = NSStackView(views: [name, badge("BRAZIL")])
        heading.orientation = .horizontal
        heading.alignment = .centerY
        heading.spacing = 6
        let copy = button(Self.copyTitle) { [weak self] in self?.copy(pix.payload) }
        copyButton = copy
        let top = line(heading, "Any amount, from any Brazilian bank.", copy, insets: NSEdgeInsets())

        let qr = QRView()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        qr.image = PixCode.image(payload: pix.payload, points: 150, scale: scale)
        qr.setAccessibilityLabel("Pix QR code")
        qr.setAccessibilityElement(true)
        qr.translatesAutoresizingMaskIntoConstraints = false
        // White in both appearances: a bank app cannot scan a code whose modules follow the dark window.
        // The border is drawn inside the white square, so the QR sits 13 points in: 12 of padding and 1 of border.
        let pad = FillView(fill: .white, radius: 12, border: NSColor.black.withAlphaComponent(0.12), borderWidth: 1)
        pad.addSubview(qr)
        NSLayoutConstraint.activate([
            qr.widthAnchor.constraint(equalToConstant: 150),
            qr.heightAnchor.constraint(equalToConstant: 150),
            qr.topAnchor.constraint(equalTo: pad.topAnchor, constant: 13),
            qr.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -13),
            qr.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 13),
            qr.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -13),
        ])
        let key = text(pix.key, font: .monospacedSystemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor, lineHeight: 13, align: .center)
        key.isSelectable = true
        key.setAccessibilityLabel("Pix key")
        let code = NSStackView(views: [pad, key])
        code.orientation = .vertical
        code.alignment = .centerX
        code.spacing = 8

        let stack = NSStackView(views: [top, code])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 16, right: 14)
        top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        return stack
    }

    /// Writes the static code and reads Copied for a moment; a second click starts the moment again.
    private func copy(_ payload: String) {
        pasteboard.clearContents()
        pasteboard.setString(payload, forType: .string)
        copyButton?.title = "Copied"
        copyReset?.cancel()
        let reset = DispatchWorkItem { [weak self] in self?.copyButton?.title = Self.copyTitle }
        copyReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.copiedFor, execute: reset)
    }

    private func badge(_ word: String) -> NSView {
        let l = NSTextField(labelWithAttributedString: NSAttributedString(string: word, attributes: [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: Self.badgeText,
            .kern: 0.2,
        ]))
        let box = FillView(fill: Self.badgeFill, radius: 4)
        l.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6),
            l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            l.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            box.heightAnchor.constraint(equalToConstant: 14),
        ])
        return box
    }

    /// Green on a green tint. Dark uses the design's values; light uses the darker green a light window needs to be read.
    private static let badgeText = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x4C / 255, green: 0xD9 / 255, blue: 0x64 / 255, alpha: 1)
            : NSColor(srgbRed: 0x24 / 255, green: 0x8A / 255, blue: 0x3D / 255, alpha: 1)
    }
    private static let badgeFill = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 48 / 255, green: 209 / 255, blue: 88 / 255, alpha: 0.16)
            : NSColor(srgbRed: 52 / 255, green: 199 / 255, blue: 89 / 255, alpha: 0.16)
    }

    /// A 32-point square holding a heart 22 points wide. The design's heart sits 2 points below the square's centre.
    private func heart() -> NSView {
        let cfg = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
            .applying(.init(hierarchicalColor: .systemPink))
        let image = NSImage(systemSymbolName: "heart", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
        let view = NSImageView(image: image)
        view.symbolConfiguration = cfg
        view.setAccessibilityElement(false)
        view.translatesAutoresizingMaskIntoConstraints = false
        let square = NSView()
        square.translatesAutoresizingMaskIntoConstraints = false
        square.addSubview(view)
        NSLayoutConstraint.activate([
            square.widthAnchor.constraint(equalToConstant: 32),
            square.heightAnchor.constraint(equalToConstant: 32),
            view.centerXAnchor.constraint(equalTo: square.centerXAnchor),
            view.centerYAnchor.constraint(equalTo: square.centerYAnchor, constant: 2),
        ])
        return square
    }

    /// A label whose lines are `lineHeight` apart with the extra space split above and below, as the design's CSS lays them.
    /// AppKit puts a taller line's extra space above the text, so the baseline is raised by half of it.
    private func text(_ s: String, font: NSFont, color: NSColor, lineHeight: CGFloat? = nil, align: NSTextAlignment = .natural, width: CGFloat? = nil) -> NSTextField {
        let para = NSMutableParagraphStyle()
        para.alignment = align
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let lineHeight {
            para.minimumLineHeight = lineHeight
            para.maximumLineHeight = lineHeight
            attrs[.baselineOffset] = (lineHeight - NSLayoutManager().defaultLineHeight(for: font)) / 2
        }
        attrs[.paragraphStyle] = para
        let string = NSAttributedString(string: s, attributes: attrs)
        let l = width == nil ? NSTextField(labelWithAttributedString: string) : NSTextField(wrappingLabelWithString: "")
        if let width {
            l.attributedStringValue = string
            // The cell keeps 2 points of padding on each side, so the text itself gets `width`, as the design's does.
            l.preferredMaxLayoutWidth = width + 4
        }
        return l
    }

    private func button(_ title: String, _ f: @escaping () -> Void) -> NSButton {
        let h = Handler { _ in f() }
        handlers.append(h)
        let b = NSButton(title: title, target: h, action: #selector(Handler.fire(_:)))
        b.bezelStyle = .rounded
        return b
    }

    private func all(_ root: NSView) -> [NSView] { [root] + root.subviews.flatMap(all) }
}

/// Draws the QR at its own size, centred on whole pixels and with no interpolation, so every module is the same square.
final class QRView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        guard let image else { return }
        let centred = NSRect(
            x: (bounds.width - image.size.width) / 2,
            y: (bounds.height - image.size.height) / 2,
            width: image.size.width,
            height: image.size.height
        )
        let rect = backingAlignedRect(centred, options: [.alignMinXOutward, .alignMinYOutward, .alignWidthNearest, .alignHeightNearest])
        image.draw(
            in: rect,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.none]
        )
    }
}
