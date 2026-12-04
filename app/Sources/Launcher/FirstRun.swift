import AppKit
import Carbon

/// The one-time welcome, drawn after the prototype's First run frames: no title text, the app icon and a centred heading on the first and last step,
/// page dots, and a Continue that is the window's default button. Nothing is changed until a button in a step is pressed;
/// closing the window at any point ends it for good.
@MainActor
final class FirstRunController: NSObject, NSWindowDelegate {
    enum Step: Int, CaseIterable { case welcome, permissions, hotkey, folders, done }

    private static let columnWidth: CGFloat = 464

    let core: Core
    unowned let host: SettingsHost
    /// Called once when the window ends, by Try It or by closing it; `tryIt` is true for Try It.
    var onFinish: (_ tryIt: Bool) -> Void = { _ in }
    private(set) var window: NSWindow?
    private(set) var step = Step.welcome
    private let body = NSView()
    private let footer = NSStackView()
    private var handlers: [Handler] = []
    private var finished = false
    /// Words under the controls of the step on screen: the outcome of the last Record or Add.
    private(set) var note = ""
    private var recording: Any?

    init(core: Core, host: SettingsHost) {
        self.core = core
        self.host = host
        super.init()
    }

    func show() {
        if window == nil { build() }
        go(.welcome)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func go(_ s: Step) {
        stopRecording()
        step = s
        note = ""
        render()
    }

    func finish(tryIt: Bool) {
        guard !finished else { return }
        finished = true
        stopRecording()
        window?.delegate = nil
        window?.close()
        onFinish(tryIt)
    }

    func windowWillClose(_ notification: Notification) { finish(tryIt: false) }
    /// Permissions can change in System Settings while this window waits.
    func windowDidBecomeKey(_ notification: Notification) { if step == .permissions { render() } }

    // MARK: window

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        let root = NSView()
        w.contentView = root
        body.translatesAutoresizingMaskIntoConstraints = false
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        [body, footer].forEach(root.addSubview)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 560),
            root.heightAnchor.constraint(equalToConstant: 560),
            body.topAnchor.constraint(equalTo: root.topAnchor, constant: 52),
            body.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            body.widthAnchor.constraint(equalToConstant: Self.columnWidth),
            body.heightAnchor.constraint(equalToConstant: 400),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 48),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -48),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -32),
        ])
        window = w
    }

    // MARK: steps

    private func render() {
        handlers = []
        body.subviews.forEach { $0.removeFromSuperview() }
        footer.arrangedSubviews.forEach { footer.removeArrangedSubview($0); $0.removeFromSuperview() }
        let w = Self.columnWidth

        func centred(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
            let l = Widgets.label(s, size: size, weight: weight, color: color, wrap: true, width: w)
            l.alignment = .center
            return l
        }
        func heading(_ t: String, _ sub: String) -> [NSView] { [centred(t, size: 26, weight: .bold), centred(sub, size: 13, color: .secondaryLabelColor)] }

        var views: [NSView] = []
        switch step {
        case .welcome:
            views = [appIcon()] + heading("Welcome to Launcher", "Open anything with a few keystrokes. It runs only on your Mac.") + [
                feature("magnifyingglass", .systemGray, "Fast and fuzzy", "Type a few letters of an app, file or folder."),
                feature("brain", .systemOrange, "Learns from you", "Remembers the abbreviations you use. Stored only on this Mac."),
                feature("lock.shield", .systemGreen, "Private by design", "No account and no data collection. It only looks for new versions of itself."),
            ]
        case .permissions:
            views = heading("Two permissions", "Both are optional. Nothing leaves your Mac.") + [
                permissionRow("accessibility", .systemBlue, "Accessibility", "Lets Paste send ⌘V to the app in front. Without it Paste only copies.", state: AXIsProcessTrusted() ? "Allowed" : "Not allowed", pane: "Privacy_Accessibility"),
                permissionRow("externaldrive", .systemGray, "Full Disk Access", "Lets Launcher search folders macOS protects, such as Mail.", state: FullDiskAccess.state, pane: "Privacy_AllFiles"),
            ]
        case .hotkey:
            let k = host.prefs.hotkey
            let box = FillView(fill: NSColor.labelColor.withAlphaComponent(0.05), radius: 12, border: recording == nil ? .separatorColor : .controlAccentColor)
            let caps = Widgets.keycaps(k.modifierSymbols + [k.keyName], large: true)
            caps.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(caps)
            NSLayoutConstraint.activate([caps.centerXAnchor.constraint(equalTo: box.centerXAnchor), caps.centerYAnchor.constraint(equalTo: box.centerYAnchor), box.widthAnchor.constraint(equalToConstant: w), box.heightAnchor.constraint(equalToConstant: 84)])
            views = heading("Pick your hotkey", "Open Launcher from any app with this shortcut.") + [
                box,
                button(recording == nil ? "Record…" : "Press the new shortcut…") { [unowned self] in toggleRecording() },
                centred(host.hotkeyOK ? Widgets.spotlightHelp : "\(k.text) is in use by another app. " + Widgets.spotlightHelp, size: 12, color: host.hotkeyOK ? .secondaryLabelColor : .systemOrange),
                button("Open Keyboard Settings…") { Widgets.openKeyboardSettings() },
            ]
        case .folders:
            let roots = core.indexRoots
            var rows: [NSView] = roots.map(folderRow)
            if rows.isEmpty { rows = [centred("No folders. Apps are still found.", size: 13, color: .secondaryLabelColor)] }
            views = heading("What should it find?", "Launcher finds files and folders by name in these folders. It reads names only, never what is inside a file. macOS may ask your permission for Desktop, Documents and Downloads.") + rows + [button("Add folder…") { [unowned self] in addFolder() }]
        case .done:
            let k = host.prefs.hotkey
            views = [appIcon()] + heading("You’re all set", host.hotkeyOK ? "Press \(k.text) from any app to open Launcher. Everything else is in the menu bar icon and in Settings." : "\(k.text) is in use by another app, so choose another shortcut in Settings. Everything else is in the menu bar icon.")
            if host.hotkeyOK { views.append(Widgets.keycaps(k.modifierSymbols + [k.keyName], large: true)) }
        }
        if !note.isEmpty { views.append(centred(note, size: 12, color: .secondaryLabelColor)) }

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.setCustomSpacing(6, after: views[step == .welcome || step == .done ? 1 : 0])
        body.addSubview(stack)
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: body.topAnchor), stack.centerXAnchor.constraint(equalTo: body.centerXAnchor), stack.widthAnchor.constraint(equalToConstant: w)])

        footer.addArrangedSubview(dots())
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        footer.addArrangedSubview(spacer)
        if step != .welcome { footer.addArrangedSubview(button("Back") { [unowned self] in go(Step(rawValue: step.rawValue - 1)!) }) }
        let next = step == .done ? button("Try It") { [unowned self] in finish(tryIt: true) } : button("Continue") { [unowned self] in go(Step(rawValue: step.rawValue + 1)!) }
        next.keyEquivalent = "\r"
        footer.addArrangedSubview(next)
    }

    private func appIcon() -> NSView {
        let icon = FillView(fill: .systemPurple, radius: 19)
        let img = NSImageView(image: NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Launcher")?.withSymbolConfiguration(.init(pointSize: 40, weight: .semibold)) ?? NSImage())
        img.contentTintColor = .white
        img.translatesAutoresizingMaskIntoConstraints = false
        icon.addSubview(img)
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 84), icon.heightAnchor.constraint(equalToConstant: 84), img.centerXAnchor.constraint(equalTo: icon.centerXAnchor), img.centerYAnchor.constraint(equalTo: icon.centerYAnchor)])
        return icon
    }

    private func chip(_ symbol: String, _ color: NSColor, size: CGFloat) -> NSView {
        let c = FillView(fill: color, radius: size * 0.26)
        let img = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: size * 0.46, weight: .semibold)) ?? NSImage())
        img.contentTintColor = .white
        img.translatesAutoresizingMaskIntoConstraints = false
        c.addSubview(img)
        NSLayoutConstraint.activate([c.widthAnchor.constraint(equalToConstant: size), c.heightAnchor.constraint(equalToConstant: size), img.centerXAnchor.constraint(equalTo: c.centerXAnchor), img.centerYAnchor.constraint(equalTo: c.centerYAnchor)])
        return c
    }

    private func texts(_ title: String, _ detail: String, width: CGFloat) -> NSStackView {
        let s = NSStackView(views: [Widgets.label(title, weight: .semibold), Widgets.label(detail, size: 12, color: .secondaryLabelColor, wrap: true, width: width)])
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 2
        return s
    }

    private func feature(_ symbol: String, _ color: NSColor, _ title: String, _ detail: String) -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [chip(symbol, color, size: 40), texts(title, detail, width: Self.columnWidth - 56), spacer])
        row.alignment = .centerY
        row.spacing = 16
        // Every row spans the column, so the icons share one left edge instead of each row centring on its own text.
        row.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
        return row
    }

    /// A long path gives way in the middle so Remove always stays in view.
    private func folderRow(_ path: String) -> NSView {
        let name = Widgets.label((path as NSString).abbreviatingWithTildeInPath, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        name.setContentHuggingPriority(.init(1), for: .horizontal)
        let remove = button("Remove") { [unowned self] in removeFolder(path) }
        remove.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [name, remove])
        row.spacing = 10
        row.widthAnchor.constraint(equalToConstant: Self.columnWidth).isActive = true
        return row
    }

    private func permissionRow(_ symbol: String, _ color: NSColor, _ name: String, _ what: String, state: String, pane: String) -> NSView {
        let card = FillView(fill: NSColor.labelColor.withAlphaComponent(0.05), radius: 12, border: .separatorColor)
        let status = Widgets.label(state, size: 12, weight: .medium, color: state == "Allowed" ? .systemGreen : .secondaryLabelColor)
        let open = button("Open Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!) }
        let right = NSStackView(views: [status, open])
        right.orientation = .vertical
        right.alignment = .trailing
        right.spacing = 6
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [chip(symbol, color, size: 36), texts(name, what, width: 200), spacer, right])
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 14), row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14),
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 12), row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -12),
            card.widthAnchor.constraint(equalToConstant: Self.columnWidth),
        ])
        return card
    }

    /// One dot per step, the current one in the label colour.
    private func dots() -> NSView {
        let s = NSStackView(views: Step.allCases.map { st in
            let d = FillView(fill: st == step ? .labelColor : .tertiaryLabelColor, radius: 3.5)
            d.widthAnchor.constraint(equalToConstant: 7).isActive = true
            d.heightAnchor.constraint(equalToConstant: 7).isActive = true
            return d
        })
        s.spacing = 7
        return s
    }

    // MARK: actions

    /// Listens for the next combination with ⌘, ⌃ or ⌥ in it, as Settings' Record shortcut does.
    private func toggleRecording() {
        if recording != nil { stopRecording(); render(); return }
        recording = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask), code = e.keyCode
            let used: Bool = MainActor.assumeIsolated {
                guard let self else { return false }
                if code == UInt16(kVK_Escape) { self.stopRecording(); self.render(); return true }
                let mods = Hotkey.mask(flags)
                guard mods & UInt32(cmdKey | controlKey | optionKey) != 0 else { return false }
                self.stopRecording()
                self.use(Hotkey(key: UInt32(code), mods: mods))
                return true
            }
            return used ? nil : e
        }
        render()
    }

    private func stopRecording() {
        if let m = recording { NSEvent.removeMonitor(m); recording = nil }
    }

    /// Sets the shortcut; when another app holds it, says so and keeps the old one.
    func use(_ k: Hotkey) {
        if k == host.prefs.hotkey && host.hotkeyOK { note = "\(k.text) is already your shortcut." }
        else if host.setHotkey(k) { note = "Shortcut set to \(k.text)." }
        else { note = "\(k.text) is already used by another app" + (host.hotkeyOK ? ", so your shortcut stays \(host.prefs.hotkey.text). Try \(k.alternative.text)." : ". Record another shortcut.") }
        render()
    }

    func removeFolder(_ r: String) {
        host.change { $0.indexFolders = (($0.indexFolders ?? core.indexRoots).filter { $0 != r }) }
        render()
    }

    func add(folders chosen: [String]) {
        host.change { p in
            var list = p.indexFolders ?? core.indexRoots
            for c in chosen where !list.contains(c) { list.append(c) }
            p.indexFolders = list
        }
        render()
    }

    private func addFolder() {
        guard let w = window else { return }
        let open = NSOpenPanel()
        open.canChooseFiles = false
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.message = "Choose folders whose file and folder names Launcher should search"
        open.beginSheetModal(for: w) { [unowned self] r in
            guard r == .OK else { return }
            add(folders: open.urls.map(\.path))
        }
    }

    private func button(_ title: String, _ f: @escaping () -> Void) -> NSButton {
        Widgets.button(title, keep: { handlers.append($0) }, f)
    }
}

/// Whether macOS gave Launcher Full Disk Access, read by opening a file only that permission lets through.
enum FullDiskAccess {
    static var state: String {
        for f in ["/Library/Preferences/com.apple.TimeMachine.plist", NSHomeDirectory() + "/Library/Safari/Bookmarks.plist"] {
            let fd = open(f, O_RDONLY)
            if fd >= 0 { close(fd); return "Allowed" }
            if errno == EPERM || errno == EACCES { return "Not allowed" }
        }
        return "Unknown"
    }
}

// Hooks for the proof: they use the buttons as a person would.
extension FirstRunController {
    private func allViews(_ root: NSView?) -> [NSView] { guard let root else { return [] }; return [root] + root.subviews.flatMap { allViews($0) } }
    @discardableResult func debugClick(_ title: String) -> Bool {
        guard let b = allViews(window?.contentView).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
        b.performClick(nil)
        return true
    }
    var debugTexts: [String] { allViews(window?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty } }
    func captureScreen(to path: String) {
        guard let w = window else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", path]
        try? p.run(); p.waitUntilExit()
    }
    func debugSetAppearance(_ a: NSAppearance.Name?) { window?.appearance = a.flatMap { NSAppearance(named: $0) } }
}
