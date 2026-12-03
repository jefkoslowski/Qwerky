import AppKit
import Carbon

/// The one-time welcome: five steps that explain what the launcher needs and let the person choose the shortcut and the folders.
/// Nothing is changed until a button in a step is pressed; closing the window at any point ends it for good.
@MainActor
final class FirstRunController: NSObject, NSWindowDelegate {
    enum Step: Int, CaseIterable { case welcome, permissions, hotkey, folders, done }

    let core: Core
    unowned let host: SettingsHost
    /// Called once when the window ends, by Try It, by the last step or by closing it; `tryIt` is true for Try It.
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

    var isVisible: Bool { window?.isVisible ?? false }
    var windowNumber: Int { window?.windowNumber ?? 0 }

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
    func windowDidBecomeKey(_ notification: Notification) { if step == .permissions { render() } }

    // MARK: window

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 440), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Welcome to Launcher"
        w.isReleasedWhenClosed = false
        w.delegate = self
        let root = NSView()
        w.contentView = root
        body.translatesAutoresizingMaskIntoConstraints = false
        footer.orientation = .horizontal
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        [body, line, footer].forEach(root.addSubview)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: 520),
            body.topAnchor.constraint(equalTo: root.topAnchor, constant: 36),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 36),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -36),
            line.topAnchor.constraint(equalTo: body.bottomAnchor, constant: 12),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 12),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 36),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -36),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
        ])
        window = w
    }

    // MARK: steps

    private var title: String {
        ["Welcome to Launcher", "Permissions", "Your shortcut", "What should it find?", "You’re all set"][step.rawValue]
    }

    private func render() {
        handlers = []
        body.subviews.forEach { $0.removeFromSuperview() }
        footer.arrangedSubviews.forEach { footer.removeArrangedSubview($0); $0.removeFromSuperview() }

        let heading = label(title, size: 24, weight: .bold)
        var views: [NSView] = [heading]
        switch step {
        case .welcome:
            views += [
                label("Press a shortcut, type a few letters and press Return: Launcher opens apps, files and folders by name, and learns the abbreviations you use.", wrap: true),
                label("Everything stays on this Mac. Launcher reads names only, never what is inside a file, and uses no network.", color: .secondaryLabelColor, wrap: true),
            ]
        case .permissions:
            views += [
                label("Launcher works without either of these. Each one adds one thing.", color: .secondaryLabelColor, wrap: true),
                permissionRow("Accessibility", "Lets Paste send ⌘V to the app in front. Without it Paste only copies.", state: AXIsProcessTrusted() ? "Allowed" : "Not allowed", pane: "Privacy_Accessibility"),
                permissionRow("Full Disk Access", "Lets Launcher search folders macOS protects, such as Mail.", state: FullDiskAccess.state, pane: "Privacy_AllFiles"),
            ]
        case .hotkey:
            let k = host.prefs.hotkey
            views += [
                label("Open Launcher from any app with this shortcut.", color: .secondaryLabelColor, wrap: true),
                hstack([keycaps(k.modifierSymbols + [k.keyName]), button(recording == nil ? "Record…" : "Press the new shortcut…") { [unowned self] in toggleRecording() }]),
                label(host.hotkeyOK ? "Spotlight uses ⌘ Space by default. If it opens instead of Launcher, record another shortcut or turn Spotlight’s off in System Settings › Keyboard › Keyboard Shortcuts. Launcher never changes Spotlight’s settings." : "\(k.text) is in use by another app. Spotlight owns ⌘ Space by default: record another shortcut, or turn Spotlight’s off in System Settings › Keyboard › Keyboard Shortcuts. Launcher never changes Spotlight’s settings.", size: 12, color: host.hotkeyOK ? .secondaryLabelColor : .systemOrange, wrap: true),
                button("Open Keyboard Settings…") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!) },
            ]
        case .folders:
            let roots = core.indexRoots
            var rows: [NSView] = roots.map { r in
                folderRow(r)
            }
            if rows.isEmpty { rows = [label("No folders. Apps are still found.", color: .secondaryLabelColor)] }
            views += [
                label("Launcher finds files and folders by name in these folders. It reads names only, never what is inside a file. macOS may ask your permission for Desktop, Documents and Downloads.", color: .secondaryLabelColor, wrap: true),
            ] + rows + [button("Add folder…") { [unowned self] in addFolder() }]
        case .done:
            let k = host.prefs.hotkey
            views += [
                label("Press \(k.text) from any app to open Launcher. Everything else is in the menu bar icon and in Settings.", wrap: true),
                keycaps(k.modifierSymbols + [k.keyName]),
            ]
        }
        if !note.isEmpty { views.append(label(note, size: 12, color: .secondaryLabelColor, wrap: true)) }

        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: body.topAnchor), stack.leadingAnchor.constraint(equalTo: body.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: body.trailingAnchor), stack.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor),
            body.heightAnchor.constraint(equalToConstant: 300),
        ])
        for v in views.dropFirst() where v is NSTextField { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }

        let dots = label("Step \(step.rawValue + 1) of \(Step.allCases.count)", size: 11, color: .secondaryLabelColor)
        footer.addArrangedSubview(dots)
        footer.addArrangedSubview(NSView())
        if step != .welcome { footer.addArrangedSubview(button("Back") { [unowned self] in go(Step(rawValue: step.rawValue - 1)!) }) }
        let next: NSButton
        if step == .done { next = button("Try It") { [unowned self] in finish(tryIt: true) } } else { next = button("Continue") { [unowned self] in go(Step(rawValue: step.rawValue + 1)!) } }
        next.keyEquivalent = "\r"
        footer.addArrangedSubview(next)
    }

    /// A long path gives way in the middle so Remove always stays in view.
    private func folderRow(_ path: String) -> NSView {
        let name = label((path as NSString).abbreviatingWithTildeInPath, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        name.setContentHuggingPriority(.init(1), for: .horizontal)
        let remove = button("Remove") { [unowned self] in removeFolder(path) }
        remove.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = hstack([name, remove])
        row.widthAnchor.constraint(lessThanOrEqualToConstant: 448).isActive = true
        return row
    }

    private func permissionRow(_ name: String, _ what: String, state: String, pane: String) -> NSView {
        let texts = NSStackView(views: [label(name, weight: .medium), label(what, size: 11, color: .secondaryLabelColor, wrap: true)])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 2
        texts.widthAnchor.constraint(lessThanOrEqualToConstant: 270).isActive = true
        let row = hstack([texts, NSView(), label(state, color: state == "Allowed" ? .systemGreen : .secondaryLabelColor), button("Open System Settings…") {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
        }])
        return row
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

    // MARK: building blocks

    private func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, wrap: Bool = false) -> NSTextField {
        let l = wrap ? NSTextField(wrappingLabelWithString: s) : NSTextField(labelWithString: s)
        l.font = .systemFont(ofSize: size, weight: weight)
        l.textColor = color
        // The window is 520 wide with 36 of margin on each side; a wrapping label that did not know this would widen the window.
        if wrap { l.preferredMaxLayoutWidth = 448 }
        return l
    }

    private func button(_ title: String, _ f: @escaping () -> Void) -> NSButton {
        let h = Handler { _ in f() }
        handlers.append(h)
        let b = NSButton(title: title, target: h, action: #selector(Handler.fire(_:)))
        b.bezelStyle = .rounded
        return b
    }

    private func hstack(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.alignment = .centerY
        s.spacing = 10
        s.distribution = .fill
        if let spacer = views.first(where: { $0.subviews.isEmpty && !($0 is NSControl) && !($0 is NSStackView) }) { spacer.setContentHuggingPriority(.init(1), for: .horizontal) }
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    private func keycaps(_ symbols: [String]) -> NSView {
        let caps: [NSView] = symbols.map { s in
            let l = label(s, size: 13, weight: .medium, color: .secondaryLabelColor)
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 5
            box.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            l.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(l)
            NSLayoutConstraint.activate([l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 8), l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -8), l.topAnchor.constraint(equalTo: box.topAnchor, constant: 3), l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -3)])
            return box
        }
        let s = NSStackView(views: caps)
        s.spacing = 4
        return s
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
