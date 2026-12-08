import AppKit

/// The small Support window: GitHub Sponsors, Ko-fi, and, on a Mac whose region is Brazil, a Pix QR drawn here.
@MainActor
final class SupportWindow: NSObject, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var handlers: [Handler] = []
    private var content = SupportContent(sponsors: SupportOffer.sponsors, kofi: SupportOffer.kofi, pix: nil)
    /// Where Copy writes. The app uses the general pasteboard; a proof points this at its own.
    var pasteboard: NSPasteboard = .general
    private let copied = NSTextField(labelWithString: "")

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

    @discardableResult func debugClick(_ title: String) -> Bool {
        guard let root = window?.contentView,
              let b = all(root).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
        b.performClick(nil)
        return true
    }

    private func build() {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "Support Qwerky"
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
    }

    private func rebuild() {
        handlers.removeAll()
        guard let w = window else { return }
        let root = NSView()
        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .centerX
        column.spacing = 14
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -18),
            root.widthAnchor.constraint(equalToConstant: 420),
        ])

        column.addArrangedSubview(heart(28))
        column.setCustomSpacing(8, after: column.arrangedSubviews.last!)
        let intro = wrapping(
            "Qwerky is free and open source. If it saves you time, you can support its development.",
            size: 13, color: .labelColor, width: 376
        )
        intro.alignment = .center
        column.addArrangedSubview(intro)
        column.setCustomSpacing(4, after: intro)
        let note = wrapping(
            "Links open in your browser. Qwerky sends nothing.",
            size: 12, color: .secondaryLabelColor, width: 376
        )
        note.alignment = .center
        column.addArrangedSubview(note)

        column.addArrangedSubview(section("Monthly", row(
            "GitHub Sponsors",
            "A monthly amount, through GitHub.",
            "Sponsor on GitHub",
            content.sponsors
        )))
        column.addArrangedSubview(section("One-off", row(
            "Ko-fi",
            "A single gift, any amount.",
            "Give on Ko-fi",
            content.kofi
        )))
        if let pix = content.pix {
            column.addArrangedSubview(section("Pix", pixBlock(pix)))
        }
        for v in column.arrangedSubviews where !(v is NSImageView) && v !== intro && v !== note {
            v.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }
        w.contentView = root
        root.layoutSubtreeIfNeeded()
        let height = ceil(column.fittingSize.height + 36)
        w.setContentSize(NSSize(width: 420, height: height))
        if w.isVisible == false { w.center() }
    }

    private func section(_ title: String, _ body: NSView) -> NSView {
        let header = NSTextField(labelWithString: title.uppercased())
        header.font = .systemFont(ofSize: 11, weight: .semibold)
        header.textColor = .secondaryLabelColor
        let stack = NSStackView(views: [header, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        body.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        return stack
    }

    private func row(_ title: String, _ detail: String, _ buttonTitle: String, _ url: URL) -> NSView {
        let titleL = NSTextField(labelWithString: title)
        titleL.font = .systemFont(ofSize: 13, weight: .medium)
        let detailL = NSTextField(wrappingLabelWithString: detail)
        detailL.font = .systemFont(ofSize: 11)
        detailL.textColor = .secondaryLabelColor
        detailL.preferredMaxLayoutWidth = 220
        let texts = NSStackView(views: [titleL, detailL])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = self.button(buttonTitle) { SupportOffer.open(url) }
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.setAccessibilityLabel(buttonTitle)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let line = NSStackView(views: [texts, spacer, button])
        line.orientation = .horizontal
        line.alignment = .centerY
        line.spacing = 12
        line.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        return group(line)
    }

    private func pixBlock(_ pix: PixOffer) -> NSView {
        let detail = wrapping(
            "A static Pix code. Your bank app sets the amount. It pays Jeferson Koslowski in Sao Paulo.",
            size: 11, color: .secondaryLabelColor, width: 340
        )
        detail.alignment = .center
        let qr = QRView()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        qr.image = PixCode.image(payload: pix.payload, points: 156, scale: scale)
        qr.setAccessibilityLabel("Pix QR code")
        qr.setAccessibilityElement(true)
        qr.translatesAutoresizingMaskIntoConstraints = false
        // White in both appearances: a bank app cannot scan a code whose modules follow the dark window.
        let pad = NSView()
        pad.wantsLayer = true
        pad.layer?.backgroundColor = NSColor.white.cgColor
        pad.layer?.cornerRadius = 12
        pad.layer?.cornerCurve = .continuous
        pad.layer?.borderWidth = 1
        pad.layer?.borderColor = NSColor.black.withAlphaComponent(0.12).cgColor
        pad.addSubview(qr)
        NSLayoutConstraint.activate([
            qr.widthAnchor.constraint(equalToConstant: 156),
            qr.heightAnchor.constraint(equalToConstant: 156),
            qr.topAnchor.constraint(equalTo: pad.topAnchor, constant: 12),
            qr.bottomAnchor.constraint(equalTo: pad.bottomAnchor, constant: -12),
            qr.leadingAnchor.constraint(equalTo: pad.leadingAnchor, constant: 12),
            qr.trailingAnchor.constraint(equalTo: pad.trailingAnchor, constant: -12),
        ])
        let key = NSTextField(labelWithString: pix.key)
        key.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        key.textColor = .secondaryLabelColor
        key.alignment = .center
        key.isSelectable = true
        key.setAccessibilityLabel("Pix key")
        copied.stringValue = ""
        copied.isHidden = true
        copied.font = .systemFont(ofSize: 11)
        copied.textColor = .secondaryLabelColor
        copied.alignment = .center
        let copy = button("Copy Pix code") { [weak self] in
            guard let self else { return }
            self.pasteboard.clearContents()
            self.pasteboard.setString(pix.payload, forType: .string)
            self.copied.stringValue = "Copied"
            self.copied.isHidden = false
        }
        copy.setAccessibilityLabel("Copy Pix code")
        let stack = NSStackView(views: [detail, pad, key, copy, copied])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        detail.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
        return group(stack)
    }

    private func group(_ inner: NSView) -> NSView {
        let box = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.05), radius: 10, border: .separatorColor)
        inner.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: box.topAnchor),
            inner.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            inner.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }

    private func heart(_ size: CGFloat) -> NSImageView {
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .regular)
            .applying(.init(hierarchicalColor: .systemPink))
        let image = NSImage(systemSymbolName: "heart", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage()
        let view = NSImageView(image: image)
        view.symbolConfiguration = cfg
        view.setAccessibilityElement(false)
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: size + 4),
            view.heightAnchor.constraint(equalToConstant: size + 4),
        ])
        return view
    }

    private func wrapping(_ text: String, size: CGFloat, color: NSColor, width: CGFloat) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: size)
        l.textColor = color
        l.preferredMaxLayoutWidth = width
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

/// Draws the QR with no interpolation, so the modules stay square on a retina display.
final class QRView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        dirtyRect.fill()
        image?.draw(
            in: bounds,
            from: .zero,
            operation: .sourceOver,
            fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.none]
        )
    }
}
