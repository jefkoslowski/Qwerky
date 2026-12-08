import AppKit

/// One non-modal notice after 14 days. It does not take the keyboard, so the launcher panel keeps working, and it is not shown again.
@MainActor
final class SupportReminder {
    let dir: String
    var openSupport: () -> Void = {}
    var avoid: () -> NSRect? = { nil }
    var anchor: () -> NSRect? = { nil }
    /// First-run setup is on screen: wait, and do not count the notice as shown.
    var blocked: () -> Bool = { false }
    private let notice = SupportNotice()
    private var timer: Timer?
    var scheduled: Bool { timer?.isValid ?? false }
    var isShowing: Bool { notice.isVisible }
    var frame: NSRect { notice.frame }
    var isKey: Bool { notice.isKey }
    var buttonTitles: [String] { notice.buttonTitles }

    init(dir: String) { self.dir = dir }

    func start(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        let rec = SupportReminderStore.load(dir: dir, now: now)
        guard SupportReminderClock.due(firstUsed: rec.firstUsed, now: now, shown: rec.shown) else {
            if !rec.shown {
                let remaining = rec.firstUsed.addingTimeInterval(SupportReminderClock.wait).timeIntervalSince(now)
                if remaining > 0 { schedule(remaining) }
            }
            return
        }
        present(rec)
    }

    func close() {
        timer?.invalidate()
        timer = nil
        notice.close()
    }

    private func present(_ rec: SupportReminderRecord) {
        guard !blocked() else { schedule(60); return }
        var shown = rec
        shown.shown = true
        // Saved before the notice is ordered front: a second launch must not show it again, even if this one quits at once.
        guard SupportReminderStore.save(shown, dir: dir) else { return }
        notice.onSupport = { [weak self] in
            self?.notice.close()
            self?.openSupport()
        }
        notice.onDismiss = { [weak self] in self?.notice.close() }
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let bar = NSStatusBar.system.thickness
        notice.show(at: SupportPlacement.frame(size: notice.frame.size, screen: screen, menuBar: bar, anchor: anchor(), avoid: avoid()))
    }

    private func schedule(_ seconds: TimeInterval) {
        timer?.invalidate()
        let t = Timer(timeInterval: seconds, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.start() }
        }
        t.tolerance = min(seconds * 0.1, 60 * 60)
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }
}

@MainActor
final class SupportNotice: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private var handlers: [Handler] = []
    var onSupport: () -> Void = {}
    var onDismiss: () -> Void = {}
    var isVisible: Bool { panel.isVisible }
    var frame: NSRect { panel.frame }
    var isKey: Bool { panel.isKeyWindow }
    var buttonTitles: [String] {
        all(panel.contentView).compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty }
    }
    /// Content size, before the title bar. Placement uses the frame after show, which includes it.
    var preferredSize: NSSize { NSSize(width: 360, height: 132) }

    override init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 132),
            styleMask: [.titled, .closable, .nonactivatingPanel, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        panel.title = "Qwerky"
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        super.init()
        panel.delegate = self
        build()
    }

    func show(at origin: NSRect) {
        panel.setFrame(NSRect(origin: origin.origin, size: panel.frame.size), display: false)
        // orderFront, not makeKey: the launcher panel keeps the keyboard.
        panel.orderFrontRegardless()
    }

    func close() { panel.orderOut(nil) }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onDismiss()
        return true
    }

    @discardableResult func debugClick(_ title: String) -> Bool {
        guard let b = all(panel.contentView).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
        b.performClick(nil)
        return true
    }

    func captureScreen(to path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(panel.windowNumber)", path]
        try? p.run()
        p.waitUntilExit()
    }

    private func build() {
        let text = NSTextField(wrappingLabelWithString: "Qwerky is free. If it has been useful, you can support its development.")
        text.font = .systemFont(ofSize: 13)
        text.preferredMaxLayoutWidth = 280
        let cfg = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            .applying(.init(hierarchicalColor: .systemPink))
        let heart = NSImageView(image: NSImage(systemSymbolName: "heart", accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage())
        heart.symbolConfiguration = cfg
        heart.setAccessibilityElement(false)
        heart.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            heart.widthAnchor.constraint(equalToConstant: 22),
            heart.heightAnchor.constraint(equalToConstant: 22),
        ])
        let message = NSStackView(views: [heart, text])
        message.orientation = .horizontal
        message.alignment = .top
        message.spacing = 8
        let later = button("Not Now") { [weak self] in self?.onDismiss() }
        let support = button("Support Qwerky…") { [weak self] in self?.onSupport() }
        let buttons = NSStackView(views: [later, support])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let column = NSStackView(views: [message, buttons])
        column.orientation = .vertical
        column.alignment = .trailing
        column.spacing = 14
        column.edgeInsets = NSEdgeInsets(top: 4, left: 16, bottom: 14, right: 16)
        column.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            message.leadingAnchor.constraint(equalTo: column.leadingAnchor, constant: 16),
            message.trailingAnchor.constraint(equalTo: column.trailingAnchor, constant: -16),
        ])
        panel.contentView = root
    }

    private func button(_ title: String, _ f: @escaping () -> Void) -> NSButton {
        let h = Handler { _ in f() }
        handlers.append(h)
        let b = NSButton(title: title, target: h, action: #selector(Handler.fire(_:)))
        b.bezelStyle = .rounded
        b.setAccessibilityLabel(title)
        return b
    }

    private func all(_ root: NSView?) -> [NSView] {
        guard let root else { return [] }
        return [root] + root.subviews.flatMap { all($0) }
    }
}
