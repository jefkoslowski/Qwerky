import AppKit
import ServiceManagement

/// What the Settings window asks of the app: reading and changing settings, and the actions that reach beyond the window.
@MainActor
protocol SettingsHost: AnyObject {
    var prefs: Prefs { get }
    /// Changes settings, saves them and applies the difference.
    func change(_ mutate: (inout Prefs) -> Void)
    /// Moves the global shortcut; false when another app holds the combination (the old one stays).
    func setHotkey(_ key: Hotkey) -> Bool
    var hotkeyOK: Bool { get }
    /// False when another app holds ⇧⌘V, which opens the clipboard history from anywhere.
    var clipboardHotkeyOK: Bool { get }
    /// Whether the clipboard history is off, waiting for the person's answer to macOS's question, blocked, or reading.
    var clipboardAccess: ClipboardAccess { get }
    /// Saves pins, hidden items and per-item shortcuts; false when a shortcut cannot be registered (the old ones stay).
    func setItems(_ items: ItemPrefs) -> Bool
    func rebuildIndex()
    func resetSettings()
    /// Whether this build knows where to look for updates (set when it was built).
    var updatesAvailable: Bool { get }
    var updateStatus: String { get }
    func checkForUpdatesNow()
    /// Applies settings read from a file; the theme in it, when there is one, is chosen too.
    /// Returns a note for the person when part of the file could not be applied.
    func importPrefs(_ p: Prefs) -> String?
    func deleteAllData()
    var dataDir: String { get }
}

/// Runs a closure when a control is used; the controller keeps these alive for the page they belong to.
@MainActor
final class Handler: NSObject {
    let f: (Any?) -> Void
    init(_ f: @escaping (Any?) -> Void) { self.f = f }
    @objc func fire(_ s: Any?) { f(s) }
}

final class FlippedView: NSView { override var isFlipped: Bool { true } }

enum SettingsTab: Int, CaseIterable {
    case general, shortcuts, learning, themes, plugins, index, privacy, advanced, about

    var title: String {
        ["General", "Shortcuts & aliases", "Learning", "Themes", "Plugins", "Index", "Privacy", "Advanced & diagnostics", "About & updates"][rawValue]
    }
    var subtitle: String {
        [
            "Hotkey, startup and how the launcher looks and behaves.",
            "Abbreviations you chose for items.",
            "What the launcher remembers from what you open, and how long.",
            "How the panel looks.",
            "Small programs that add results to the search.",
            "The folders whose file and folder names Launcher searches.",
            "What Launcher reads, what it stores and what it may use.",
            "The admin screen: speed, memory, logs, and your whole configuration as text.",
            "Version and signature.",
        ][rawValue]
    }
    var symbol: String { ["gearshape", "keyboard", "brain", "paintpalette", "puzzlepiece", "externaldrive", "hand.raised", "terminal", "info.circle"][rawValue] }
    var color: NSColor { [.systemGray, .systemOrange, .systemYellow, .systemPink, .systemPurple, .systemBlue, .systemGreen, .systemGray, .systemGray][rawValue] }
    /// Words the sidebar search also matches.
    var keywords: String {
        ["hotkey shortcut login dock menu bar panel size screen display", "alias abbreviation hotkey item", "learn history forget abbreviation", "theme glass dark light folder reload",
         "plugin calculator emoji unit converter install permission memory", "folder index files hidden rebuild fallback web search duckduckgo google bing nothing", "privacy accessibility full disk access delete data stored clipboard history retention password managers",
         "log level config toml export import reset speed memory diagnostics", "version signature licenses verified apple update"][rawValue]
    }
}

@MainActor
final class SettingsController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    var window: NSWindow?
    let core: Core
    let plugins: Plugins
    let themes: ThemeStore
    let panel: PanelController
    unowned let host: SettingsHost
    var visibleTabs = SettingsTab.allCases
    var tab = SettingsTab.general
    let sidebar = NSTableView()
    let search = NSSearchField()
    let titleLabel = NSTextField(labelWithString: "")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let scroll = NSScrollView()
    let status = NSTextField(wrappingLabelWithString: "")
    /// Controls of the page on screen call these; they are dropped when the page is rebuilt.
    var handlers: [Handler] = []
    var liveTimer: Timer?
    /// Checked after a theme pick, to tell the panel which theme is showing.
    var themeIDs: [String] = []

    init(core: Core, plugins: Plugins, themes: ThemeStore, panel: PanelController, host: SettingsHost) {
        self.core = core
        self.plugins = plugins
        self.themes = themes
        self.panel = panel
        self.host = host
        super.init()
    }

    func windowDidResignKey(_ notification: Notification) { panel.endPreview() }
    /// Privacy shows answers that change in System Settings (Accessibility, Full Disk Access, the clipboard's Paste from Other Apps),
    /// so coming back from there reads them again.
    func windowDidBecomeKey(_ notification: Notification) { if tab == .privacy { rebuildPage() } }
    func debugBecomeKey() { windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
    /// The state label in the row titled `title`, as drawn now.
    func debugRowControlText(_ title: String) -> String {
        guard let s = debugRow(title) as? NSStackView, let c = s.arrangedSubviews.last else { return "" }
        return allViews(c).compactMap { $0 is NSButton ? nil : ($0 as? NSTextField)?.stringValue }.first ?? ""
    }
    func windowWillClose(_ notification: Notification) { panel.endPreview(); liveTimer?.invalidate(); liveTimer = nil }

    var windowFrame: NSRect? { window?.frame }
    var isKey: Bool { window?.isKeyWindow ?? false }
    var windowNumber: Int { window?.windowNumber ?? 0 }
    /// A capture of the window itself (and a sheet on it) as the screen draws it, whatever lies over or beside it; a bitmap redraw of the content view leaves its text out.
    func captureScreen(to path: String) {
        guard let w = window else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", "-o", "-l", "\(w.windowNumber)", path]
        try? p.run(); p.waitUntilExit()
    }
    func debugClose() { window?.performClose(nil) }

    func show(_ t: SettingsTab? = nil) {
        let wasVisible = window?.isVisible == true
        if window == nil { build() }
        if let t { select(t) } else { rebuildPage(keepingScroll: wasVisible) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Redraws the page on screen when something it shows has changed (the index finishing a read).
    func refreshIndex() { if tab == .index, window?.isVisible == true { rebuildPage() } }
    func refreshUpdates() { if tab == .about, window?.isVisible == true { rebuildPage() } }

    func select(_ t: SettingsTab) {
        tab = t
        status.stringValue = ""
        if !visibleTabs.contains(t) { search.stringValue = ""; visibleTabs = SettingsTab.allCases; sidebar.reloadData() }
        if let i = visibleTabs.firstIndex(of: t) { sidebar.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        rebuildPage(keepingScroll: false)
    }

    // MARK: window

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 580), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Launcher Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self
        let root = NSView()
        w.contentView = root

        search.placeholderString = "Search"
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tab"))
        sidebar.addTableColumn(col)
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.rowHeight = 32
        sidebar.dataSource = self
        sidebar.delegate = self
        let side = NSScrollView()
        side.documentView = sidebar
        side.hasVerticalScroller = false
        side.drawsBackground = false
        side.translatesAutoresizingMaskIntoConstraints = false

        let sideBox = NSVisualEffectView()
        sideBox.material = .sidebar
        sideBox.blendingMode = .behindWindow
        sideBox.translatesAutoresizingMaskIntoConstraints = false
        sideBox.addSubview(search)
        sideBox.addSubview(side)

        titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        for v in [titleLabel, subtitleLabel, status, scroll] { v.translatesAutoresizingMaskIntoConstraints = false }
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder
        let content = NSView()
        content.translatesAutoresizingMaskIntoConstraints = false
        [titleLabel, subtitleLabel, scroll, status].forEach(content.addSubview)
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sideBox)
        root.addSubview(divider)
        root.addSubview(content)

        NSLayoutConstraint.activate([
            sideBox.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sideBox.topAnchor.constraint(equalTo: root.topAnchor),
            sideBox.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sideBox.widthAnchor.constraint(equalToConstant: 210),
            search.topAnchor.constraint(equalTo: sideBox.topAnchor, constant: 38),
            search.leadingAnchor.constraint(equalTo: sideBox.leadingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: sideBox.trailingAnchor, constant: -12),
            side.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            side.leadingAnchor.constraint(equalTo: sideBox.leadingAnchor),
            side.trailingAnchor.constraint(equalTo: sideBox.trailingAnchor),
            side.bottomAnchor.constraint(equalTo: sideBox.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: sideBox.trailingAnchor),
            divider.topAnchor.constraint(equalTo: root.topAnchor),
            divider.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            content.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            content.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            content.topAnchor.constraint(equalTo: root.topAnchor),
            content.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 38),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            scroll.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            status.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),
        ])
        w.center()
        window = w
        sidebar.reloadData()
        sidebar.selectRowIndexes(IndexSet(integer: tab.rawValue), byExtendingSelection: false)
        if !host.hotkeyOK { status.stringValue = "\(host.prefs.hotkey.text) is taken by another app." }
    }

    // MARK: sidebar

    func numberOfRows(in tableView: NSTableView) -> Int { visibleTabs.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let t = visibleTabs[row]
        let cfg = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let img = NSImageView(image: NSImage(systemSymbolName: t.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) ?? NSImage())
        img.contentTintColor = .white
        img.imageAlignment = .alignCenter
        let chip = NSView()
        chip.wantsLayer = true
        chip.layer?.backgroundColor = t.color.cgColor
        chip.layer?.cornerRadius = 6
        chip.translatesAutoresizingMaskIntoConstraints = false
        img.translatesAutoresizingMaskIntoConstraints = false
        chip.addSubview(img)
        let label = NSTextField(labelWithString: t.title)
        label.font = .systemFont(ofSize: 13)
        label.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [chip, label])
        stack.spacing = 8
        NSLayoutConstraint.activate([
            chip.widthAnchor.constraint(equalToConstant: 22), chip.heightAnchor.constraint(equalToConstant: 22),
            img.centerXAnchor.constraint(equalTo: chip.centerXAnchor), img.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
        ])
        let cell = NSTableCellView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor), stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4)])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let r = sidebar.selectedRow
        guard visibleTabs.indices.contains(r), visibleTabs[r] != tab || scroll.documentView == nil else { return }
        tab = visibleTabs[r]
        status.stringValue = ""
        rebuildPage(keepingScroll: false)
    }

    func controlTextDidChange(_ obj: Notification) {
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        visibleTabs = q.isEmpty ? SettingsTab.allCases : SettingsTab.allCases.filter { ($0.title + " " + $0.keywords).lowercased().contains(q) }
        sidebar.reloadData()
        if let i = visibleTabs.firstIndex(of: tab) { sidebar.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) } else if let first = visibleTabs.first { select(first) }
    }

    // MARK: page

    /// In-page refreshes keep the scroll offset so editing a lower row does not jump back to the top; switching tabs or reopening passes `false`.
    func rebuildPage(keepingScroll: Bool = true) {
        let y = scroll.contentView.bounds.origin.y
        liveTimer?.invalidate(); liveTimer = nil
        handlers = []
        titleLabel.stringValue = tab.title
        subtitleLabel.stringValue = tab.subtitle
        let stack = NSStackView(views: [])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        let items: [NSView]
        switch tab {
        case .general: items = generalPage()
        case .shortcuts: items = shortcutsPage()
        case .learning: items = learningPage()
        case .themes: items = themesPage()
        case .plugins: items = pluginsPage()
        case .index: items = indexPage()
        case .privacy: items = privacyPage()
        case .advanced: items = advancedPage()
        case .about: items = aboutPage()
        }
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        for v in items {
            stack.addArrangedSubview(v)
            // Section headers keep a small indent; boxes and rows fill the width.
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -12),
        ])
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
        ])
        if keepingScroll {
            scroll.layoutSubtreeIfNeeded()
            let maxY = max(0, doc.frame.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y, maxY))))
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            scroll.contentView.scroll(to: .zero)
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }
    func debugScroll(to y: CGFloat) { scroll.contentView.scroll(to: NSPoint(x: 0, y: y)); scroll.reflectScrolledClipView(scroll.contentView) }
    var debugScrollY: CGFloat { scroll.contentView.bounds.origin.y }
    var debugMaxScrollY: CGFloat { max(0, (scroll.documentView?.frame.height ?? 0) - scroll.contentView.bounds.height) }

    /// Every string on the page on screen, for the proofs.
    var debugPageText: String {
        var out: [String] = []
        func walk(_ v: NSView) {
            if let t = v as? NSTextField, !t.stringValue.isEmpty { out.append(t.stringValue) }
            else if let b = v as? NSButton, !b.title.isEmpty { out.append("[\(b.title)]") }
            v.subviews.forEach(walk)
        }
        if let d = scroll.documentView { walk(d) }
        return out.joined(separator: "\n")
    }

    // MARK: building blocks

    func label(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, wrap: Bool = false, width: CGFloat = 0) -> NSTextField {
        Widgets.label(s, size: size, weight: weight, color: color, wrap: wrap, width: width)
    }

    func header(_ s: String) -> NSView {
        let l = label(s.uppercased(), size: 11, weight: .semibold, color: .secondaryLabelColor)
        let box = NSStackView(views: [l])
        box.edgeInsets = NSEdgeInsets(top: 10, left: 4, bottom: 0, right: 0)
        return box
    }

    /// A rounded block of rows with a line between them.
    func group(_ rows: [NSView]) -> NSView {
        let stack = NSStackView(views: [])
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let line = NSBox()
                line.boxType = .separator
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
            }
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.borderWidth = 0.5
        box.effectiveAppearance.performAsCurrentDrawingAppearance {
            box.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
            box.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }

    /// A title with an optional explanation on the left and a control on the right.
    func row(_ title: String, _ subtitle: String? = nil, control: NSView? = nil, danger: Bool = false) -> NSView {
        var texts: [NSView] = [label(title, weight: .medium, color: danger ? .systemRed : .labelColor, wrap: true)]
        if let subtitle { texts.append(label(subtitle, size: 11, color: .secondaryLabelColor, wrap: true)) }
        let left = NSStackView(views: texts)
        // The text takes what the control leaves and wraps there; the cap keeps a line readable when there is no control.
        left.widthAnchor.constraint(lessThanOrEqualToConstant: control == nil ? 520 : 380).isActive = true
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 2
        left.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [left]
        if let control {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            control.setContentHuggingPriority(.required, for: .horizontal)
            control.setContentCompressionResistancePriority(.required, for: .horizontal)
            views += [spacer, control]
        }
        let r = NSStackView(views: views)
        r.orientation = .horizontal
        r.alignment = .centerY
        r.spacing = 12
        r.edgeInsets = NSEdgeInsets(top: 9, left: 14, bottom: 9, right: 14)
        return r
    }

    func button(_ title: String, danger: Bool = false, _ f: @escaping () -> Void) -> NSButton {
        Widgets.button(title, danger: danger, keep: { [unowned self] in handlers.append($0) }, f)
    }

    func toggle(_ on: Bool, _ f: @escaping (Bool) -> Void) -> NSSwitch {
        let h = Handler { s in f((s as? NSSwitch)?.state == .on) }
        handlers.append(h)
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.target = h
        sw.action = #selector(Handler.fire(_:))
        return sw
    }

    func segmented(_ labels: [String], selected: Int, _ f: @escaping (Int) -> Void) -> NSSegmentedControl {
        let h = Handler { s in f((s as? NSSegmentedControl)?.selectedSegment ?? 0) }
        handlers.append(h)
        let c = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: h, action: #selector(Handler.fire(_:)))
        c.selectedSegment = selected
        return c
    }

    func popup(_ labels: [String], selected: Int, _ f: @escaping (Int) -> Void) -> NSPopUpButton {
        let h = Handler { s in f((s as? NSPopUpButton)?.indexOfSelectedItem ?? 0) }
        handlers.append(h)
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: labels)
        p.selectItem(at: selected)
        p.target = h
        p.action = #selector(Handler.fire(_:))
        return p
    }

    func keycaps(_ symbols: [String]) -> NSView { Widgets.keycaps(symbols) }

    func buttons(_ views: [NSView]) -> NSView {
        let s = NSStackView(views: views)
        s.spacing = 8
        return s
    }

    func tell(_ text: String) { status.stringValue = text }

    /// Names an item the way the panel does: an app without ".app".
    func itemName(_ path: String) -> String {
        let n = (path as NSString).lastPathComponent
        return n.hasSuffix(".app") ? String(n.dropLast(4)) : n
    }

    func count(_ n: Int, _ one: String, _ many: String) -> String { "\(n.formatted()) \(n == 1 ? one : many)" }

    func tilde(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }

    /// Runs an alert as a sheet on the Settings window, or as its own dialog when the window is not there.
    func present(_ alert: NSAlert, _ done: @escaping (NSApplication.ModalResponse) -> Void) {
        if let w = window, w.isVisible { alert.beginSheetModal(for: w, completionHandler: done) } else { done(alert.runModal()) }
    }
}

// Hooks for the proofs: they use the controls the way a person would, through the page on screen and the sheet over it.
extension SettingsController {
    private func allViews(_ root: NSView?) -> [NSView] { guard let root else { return [] }; return [root] + root.subviews.flatMap { allViews($0) } }

    /// Presses the button with this title on the page, or on the sheet when one is open.
    @discardableResult func debugClick(_ title: String) -> Bool {
        let from = window?.attachedSheet?.contentView ?? scroll.documentView
        guard let b = allViews(from).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) else { return false }
        b.performClick(nil)
        return true
    }

    /// The row whose title is `title`, as the horizontal stack that holds its text and its control.
    func debugRow(_ title: String) -> NSView? {
        allViews(scroll.documentView).first { v in
            guard let s = v as? NSStackView, s.orientation == .horizontal else { return false }
            return s.arrangedSubviews.first.map { allViews($0).contains { ($0 as? NSTextField)?.stringValue == title } } ?? false
        }
    }

    /// Presses the button titled `buttonTitle` inside the row titled `title`.
    @discardableResult func debugClick(row title: String, button buttonTitle: String) -> Bool {
        guard let r = debugRow(title),
              let b = allViews(r).compactMap({ $0 as? NSButton }).first(where: { $0.title == buttonTitle }) else { return false }
        b.performClick(nil)
        return true
    }

    /// Flips the switch, or picks segment `index` of the segmented control, in the row titled `title`.
    @discardableResult func debugUse(row title: String, segment index: Int? = nil) -> Bool {
        guard let r = debugRow(title) else { return false }
        let views = allViews(r)
        if let i = index, let seg = views.compactMap({ $0 as? NSSegmentedControl }).first {
            seg.selectedSegment = i
            seg.sendAction(seg.action, to: seg.target)
            return true
        }
        guard let sw = views.compactMap({ $0 as? NSSwitch }).first else { return false }
        sw.state = sw.state == .on ? .off : .on
        sw.sendAction(sw.action, to: sw.target)
        return true
    }

    /// Presses the icon button in the row titled `title` whose accessibility label is `label` (the arrows that move a fallback have no title).
    @discardableResult func debugPress(row title: String, label: String) -> Bool {
        guard let r = debugRow(title), let b = allViews(r).compactMap({ $0 as? NSButton }).first(where: { $0.accessibilityLabel() == label }), b.isEnabled else { return false }
        b.performClick(nil)
        return true
    }

    /// Picks the pop-up item titled `item` in the row titled `title`.
    @discardableResult func debugPick(row title: String, item: String) -> Bool {
        guard let r = debugRow(title), let p = allViews(r).compactMap({ $0 as? NSPopUpButton }).first, p.itemTitles.contains(item) else { return false }
        p.selectItem(withTitle: item)
        p.sendAction(p.action, to: p.target)
        return true
    }

    /// Presses the sheet's button that starts with `prefix` (a title that carries a shortcut cannot be typed exactly).
    @discardableResult func debugClickSheet(startingWith prefix: String) -> Bool {
        guard let b = allViews(window?.attachedSheet?.contentView).compactMap({ $0 as? NSButton }).first(where: { $0.title.hasPrefix(prefix) }) else { return false }
        b.performClick(nil)
        return true
    }

    var debugHasSheet: Bool { window?.attachedSheet != nil }
    var debugSheetText: String { allViews(window?.attachedSheet?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty }.joined(separator: " | ") }
    var debugStatus: String { status.stringValue }

    /// A key press delivered through the application, so a Record shortcut sheet sees it as it would a real one.
    func debugKeyDown(code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let w = window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        NSApp.sendEvent(e)
    }
}
