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
    /// Moves the clipboard history shortcut; false when another app holds the combination.
    func setClipboardHotkey(_ key: Hotkey) -> Bool
    /// False when another app holds the clipboard shortcut, which opens the clipboard history from anywhere.
    var clipboardHotkeyOK: Bool { get }
    /// Whether the clipboard history is off, waiting for the person's answer to macOS's question, blocked, or reading.
    var clipboardAccess: ClipboardAccess { get }
    /// Erases stored clipboard entries and images.
    func clearClipboardHistory()
    /// Saves pins, hidden items and per-item shortcuts; false when a shortcut cannot be registered (the old ones stay).
    func setItems(_ items: ItemPrefs) -> Bool
    func rebuildIndex()
    var isRebuildingIndex: Bool { get }
    func resetSettings()
    /// Forgets a dragged panel position and puts the open panel back in the centre.
    func resetPanelPosition()
    /// Whether this build knows where to look for updates (set when it was built).
    var updatesAvailable: Bool { get }
    /// What the Currency row says about the rates in use: their day and where they come from.
    var ratesNote: String { get }
    var updateStatus: String { get }
    func checkForUpdatesNow()
    /// Resolves the chosen theme with Appearance and Material settings applied.
    func effectiveTheme(_ id: String?) -> (id: String, theme: Theme, warning: String?)
    /// Applies settings read from a file; the theme in it, when there is one, is chosen too.
    /// Returns a note for the person when part of the file could not be applied.
    func importPrefs(_ p: Prefs) -> String?
    func deleteAllData()
    var dataDir: String { get }
    func showSupport()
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
    case general, appearance, keyboard, search, clipboard, plugins, privacy, advanced, about

    var title: String {
        ["General", "Appearance", "Keyboard", "Search", "Clipboard", "Plugins", "Privacy", "Advanced", "About"][rawValue]
    }
    var subtitle: String {
        [
            "Startup, the panel, currency and updates.",
            "How Qwerky looks and moves.",
            "Shortcuts, aliases and Leader keys, in one place.",
            "What Qwerky searches and what it learns from you.",
            "A history of what you copy, kept only on this Mac.",
            "Small programs that add results to the search.",
            "What Qwerky reads, stores and may use.",
            "Speed, logs and your whole configuration as text.",
            "",
        ][rawValue]
    }
    var symbol: String {
        ["gearshape", "paintpalette", "keyboard", "magnifyingglass", "doc.on.clipboard", "puzzlepiece.extension", "hand.raised", "wrench.and.screwdriver", "info.circle"][rawValue]
    }
    var color: NSColor {
        [.systemGray, .systemPurple, .systemIndigo, .systemBlue, .systemOrange, .systemTeal, .systemGreen, .systemGray, .systemGray][rawValue]
    }
    /// Words the sidebar search also matches.
    var keywords: String {
        [
            "startup login dock menu bar neither panel size screen display default mode reopen pause updates channel stable beta",
            "theme glass solid dark light auto liquid daylight quicksilver retro ring mode color animations reduced folder reload",
            "hotkey shortcut record clipboard leader keys alias abbreviation item pinned hidden",
            "folder index files hidden rebuild learn history forget retention 30 days 1 year forever fallback web search duckduckgo google bing nothing",
            "clipboard history copies retention password managers clear",
            "plugin calculator emoji unit converter switch install permission sandbox limits memory",
            "privacy accessibility full disk access clipboard permission delete data stored",
            "log level config toml export import reset speed memory diagnostics",
            "version signature licenses verified apple update check support sponsor donation pix ko-fi",
        ][rawValue]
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
    let contentArea = NSView()
    let titleLabel = NSTextField(labelWithString: "")
    let subtitleLabel = NSTextField(wrappingLabelWithString: "")
    let scroll = NSScrollView()
    let status = NSTextField(wrappingLabelWithString: "")
    /// Reads and restores Spotlight's ⌘Space shortcut; proofs replace both to use a scratch plist.
    var spotlightIsOff: () -> Bool = { SpotlightShortcut.isDisabled() }
    var giveBackSpotlight: () -> Bool = { SpotlightShortcut.enable() }
    /// Controls of the page on screen call these; they are dropped when the page is rebuilt.
    var handlers: [Handler] = []
    var liveTimer: Timer?
    /// Live preview on Appearance, kept so switching themes crossfades smoothly over 250 ms.
    var previewView: AppearancePreviewView?
    /// Visual Leader editor state on Keyboard.
    var leaderExpanded: Set<String> = ["a"]
    var leaderSelected: [Character]? = nil
    var leaderAdding = false
    var leaderDraftKey = ""
    var leaderDraftParent = ""
    var leaderDraftLabel = ""
    var leaderDraftTarget = ""
    var leaderInlineError: String? = nil

    init(core: Core, plugins: Plugins, themes: ThemeStore, panel: PanelController, host: SettingsHost) {
        self.core = core
        self.plugins = plugins
        self.themes = themes
        self.panel = panel
        self.host = host
        super.init()
    }

    /// Privacy shows answers that change in System Settings (Accessibility, Full Disk Access, the clipboard's Paste from Other Apps),
    /// so coming back from there reads them again.
    func windowDidBecomeKey(_ notification: Notification) { if tab == .privacy { rebuildPage() } }
    func debugBecomeKey() { windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification)) }
    /// The state label in the row titled `title`, as drawn now.
    func debugRowControlText(_ title: String) -> String {
        guard let s = debugRow(title) as? NSStackView, let c = s.arrangedSubviews.last else { return "" }
        return allViews(c).compactMap { $0 is NSButton ? nil : ($0 as? NSTextField)?.stringValue }.first ?? ""
    }
    func windowWillClose(_ notification: Notification) { liveTimer?.invalidate(); liveTimer = nil }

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
        if let t { select(t, animate: false) } else { rebuildPage(keepingScroll: wasVisible, animate: false) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// Redraws the page on screen when something it shows has changed (the index finishing a read).
    func refreshIndex() { if tab == .search, window?.isVisible == true { rebuildPage() } }
    func refreshUpdates() { if (tab == .about || tab == .general), window?.isVisible == true { rebuildPage() } }

    func select(_ t: SettingsTab, animate: Bool = true) {
        let changed = t != tab
        tab = t
        status.stringValue = ""
        if !visibleTabs.contains(t) { search.stringValue = ""; visibleTabs = SettingsTab.allCases; sidebar.reloadData() }
        if let i = visibleTabs.firstIndex(of: t) { sidebar.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) }
        rebuildPage(keepingScroll: false, animate: animate && changed)
    }

    // MARK: window

    private func build() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.title = "Qwerky Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self
        let root = NSView()
        w.contentView = root

        search.placeholderString = "Search"
        search.setAccessibilityLabel("Search settings")
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tab"))
        sidebar.addTableColumn(col)
        sidebar.headerView = nil
        sidebar.style = .sourceList
        sidebar.rowHeight = 32
        sidebar.dataSource = self
        sidebar.delegate = self
        sidebar.setAccessibilityLabel("Settings sections")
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
        contentArea.wantsLayer = true
        contentArea.translatesAutoresizingMaskIntoConstraints = false
        [titleLabel, subtitleLabel, scroll, status].forEach(contentArea.addSubview)
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sideBox)
        root.addSubview(divider)
        root.addSubview(contentArea)

        NSLayoutConstraint.activate([
            sideBox.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sideBox.topAnchor.constraint(equalTo: root.topAnchor),
            sideBox.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sideBox.widthAnchor.constraint(equalToConstant: 204),
            search.topAnchor.constraint(equalTo: sideBox.topAnchor, constant: 18),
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
            contentArea.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
            contentArea.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            contentArea.topAnchor.constraint(equalTo: root.topAnchor),
            contentArea.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            titleLabel.topAnchor.constraint(equalTo: contentArea.topAnchor, constant: 22),
            titleLabel.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: 24),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 3),
            subtitleLabel.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: 24),
            subtitleLabel.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -24),
            scroll.topAnchor.constraint(equalTo: subtitleLabel.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor),
            status.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            status.leadingAnchor.constraint(equalTo: contentArea.leadingAnchor, constant: 24),
            status.trailingAnchor.constraint(equalTo: contentArea.trailingAnchor, constant: -24),
            status.bottomAnchor.constraint(equalTo: contentArea.bottomAnchor, constant: -10),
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
        chip.layer?.cornerCurve = .continuous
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
        cell.setAccessibilityLabel(t.title)
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor), stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4)])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let r = sidebar.selectedRow
        guard visibleTabs.indices.contains(r), visibleTabs[r] != tab || scroll.documentView == nil else { return }
        let changed = visibleTabs[r] != tab
        tab = visibleTabs[r]
        status.stringValue = ""
        rebuildPage(keepingScroll: false, animate: changed)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === search else { return }
        let q = search.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        visibleTabs = q.isEmpty ? SettingsTab.allCases : SettingsTab.allCases.filter { ($0.title + " " + $0.keywords).lowercased().contains(q) }
        sidebar.reloadData()
        if let i = visibleTabs.firstIndex(of: tab) { sidebar.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false) } else if let first = visibleTabs.first { select(first, animate: false) }
    }

    // MARK: page

    /// In-page refreshes keep the scroll offset so editing a lower row does not jump back to the top; switching tabs or reopening passes `false`.
    func rebuildPage(keepingScroll: Bool = true, animate: Bool = false) {
        let y = scroll.contentView.bounds.origin.y
        liveTimer?.invalidate(); liveTimer = nil
        handlers = []
        if tab != .appearance { previewView = nil }

        if animate && !Motion.off {
            let t = CATransition()
            t.type = .fade
            t.duration = Motion.reduced ? 0.10 : 0.16
            t.timingFunction = CAMediaTimingFunction(name: .easeOut)
            contentArea.layer?.add(t, forKey: "settingsPageFade")
        }

        titleLabel.stringValue = tab.title
        subtitleLabel.stringValue = tab.subtitle
        subtitleLabel.isHidden = tab.subtitle.isEmpty
        let stack = NSStackView(views: [])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        let items: [NSView]
        switch tab {
        case .general: items = generalPage()
        case .appearance: items = appearancePage()
        case .keyboard: items = keyboardPage()
        case .search: items = searchPage()
        case .clipboard: items = clipboardPage()
        case .plugins: items = pluginsPage()
        case .privacy: items = privacyPage()
        case .advanced: items = advancedPage()
        case .about: items = aboutPage()
        }
        let doc = FlippedView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        for v in items {
            stack.addArrangedSubview(v)
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 4),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -16),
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
        // Keep keyboard focus on the selected Leader row across rebuilds so Backspace reaches its keyDown.
        if tab == .keyboard, let sel = leaderSelected, !leaderAdding,
           let row = allViews(doc).compactMap({ $0 as? LeaderRowView }).first(where: { $0.path == sel }) {
            window?.makeFirstResponder(row)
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
            else if v is QwerkyLogotypeView, let l = v.accessibilityLabel() { out.append(l) }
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
        box.edgeInsets = NSEdgeInsets(top: 8, left: 4, bottom: -2, right: 0)
        return box
    }

    /// A rounded block of rows with a line between them; FillView updates its colors automatically on appearance changes.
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
        let box = FillView(fill: NSColor.dynamicTint(.labelColor, alpha: 0.05), radius: 10, border: .separatorColor)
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
        left.widthAnchor.constraint(lessThanOrEqualToConstant: control == nil ? 540 : 370).isActive = true
        left.orientation = .vertical
        left.alignment = .leading
        left.spacing = 2
        left.setContentHuggingPriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [left]
        if let control {
            if let c = control as? NSControl, (c.accessibilityLabel()?.isEmpty ?? true) {
                c.setAccessibilityLabel(title)
            }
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
        r.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        return r
    }

    func button(_ title: String, danger: Bool = false, accessibility: String? = nil, _ f: @escaping () -> Void) -> NSButton {
        let b = Widgets.button(title, danger: danger, keep: { [unowned self] in handlers.append($0) }, f)
        b.setAccessibilityLabel(accessibility ?? title)
        return b
    }

    func toggle(_ on: Bool, accessibility: String? = nil, _ f: @escaping (Bool) -> Void) -> NSSwitch {
        let h = Handler { s in f((s as? NSSwitch)?.state == .on) }
        handlers.append(h)
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.target = h
        sw.action = #selector(Handler.fire(_:))
        if let accessibility { sw.setAccessibilityLabel(accessibility) }
        return sw
    }

    func segmented(_ labels: [String], selected: Int, accessibility: String? = nil, _ f: @escaping (Int) -> Void) -> NSSegmentedControl {
        let h = Handler { s in f((s as? NSSegmentedControl)?.selectedSegment ?? 0) }
        handlers.append(h)
        let c = NSSegmentedControl(labels: labels, trackingMode: .selectOne, target: h, action: #selector(Handler.fire(_:)))
        c.selectedSegment = selected
        if let accessibility { c.setAccessibilityLabel(accessibility) }
        return c
    }

    func popup(_ labels: [String], selected: Int, accessibility: String? = nil, _ f: @escaping (Int) -> Void) -> NSPopUpButton {
        let h = Handler { s in f((s as? NSPopUpButton)?.indexOfSelectedItem ?? 0) }
        handlers.append(h)
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        p.addItems(withTitles: labels)
        p.selectItem(at: selected)
        p.target = h
        p.action = #selector(Handler.fire(_:))
        if let accessibility { p.setAccessibilityLabel(accessibility) }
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

    /// Formats a large count with spaces as thousands separator matching the canvas ("9 503 items").
    func spacedCount(_ n: Int, _ one: String, _ many: String) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.groupingSeparator = " "
        let num = f.string(from: NSNumber(value: n)) ?? "\(n)"
        return "\(num) \(n == 1 ? one : many)"
    }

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

    /// Presses the icon button in the row titled `title` whose accessibility label is `label`.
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

    /// Presses the sheet's button that starts with `prefix`.
    @discardableResult func debugClickSheet(startingWith prefix: String) -> Bool {
        guard let b = allViews(window?.attachedSheet?.contentView).compactMap({ $0 as? NSButton }).first(where: { $0.title.hasPrefix(prefix) }) else { return false }
        b.performClick(nil)
        return true
    }

    /// Returns any interactive control on the current page that lacks a VoiceOver accessibility label.
    var debugUnlabeledControls: [String] {
        allViews(scroll.documentView).compactMap { v -> String? in
            guard let c = v as? NSControl, c.isAccessibilityElement(), !(v is NSTextField) || (v as? NSTextField)?.isEditable == true else { return nil }
            let lbl = c.accessibilityLabel() ?? ""
            let title = (c as? NSButton)?.title ?? ""
            if lbl.isEmpty && title.isEmpty { return String(describing: type(of: c)) }
            return nil
        }
    }

    /// The background colour each FillView on the page has drawn, as sRGB components, so a proof can read what an appearance change left on screen.
    var debugFillColors: [[CGFloat]] {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        return allViews(scroll.documentView).compactMap { $0 as? FillView }.map {
            $0.layer?.backgroundColor?.converted(to: srgb, intent: .defaultIntent, options: nil)?.components ?? []
        }
    }

    var debugHasSheet: Bool { window?.attachedSheet != nil }
    /// The text on the sheet a person can see; a hidden view's text is left out.
    var debugSheetText: String {
        allViews(window?.attachedSheet?.contentView).filter { !$0.isHiddenOrHasHiddenAncestor }
            .compactMap { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSTextView)?.string }.filter { !$0.isEmpty }.joined(separator: " | ")
    }
    var debugStatus: String { status.stringValue }

    /// Picks the segment with this label on the sheet, as a click on it would.
    @discardableResult func debugPickSheetSegment(_ label: String) -> Bool {
        guard let c = allViews(window?.attachedSheet?.contentView).compactMap({ $0 as? NSSegmentedControl }).first,
              let i = (0..<c.segmentCount).first(where: { c.label(forSegment: $0) == label }) else { return false }
        c.selectedSegment = i
        return c.sendAction(c.action, to: c.target)
    }

    /// Scrolls the sheet's text box so the line holding `text` sits at its top, as a reader scrolling down to it would.
    @discardableResult func debugScrollSheet(to text: String) -> Bool {
        guard let tv = allViews(window?.attachedSheet?.contentView).compactMap({ $0 as? NSTextView }).first(where: { $0.string.contains(text) }),
              let lm = tv.layoutManager, let tc = tv.textContainer, let sv = tv.enclosingScrollView else { return false }
        let glyphs = lm.glyphRange(forCharacterRange: (tv.string as NSString).range(of: text), actualCharacterRange: nil)
        let top = lm.boundingRect(forGlyphRange: glyphs, in: tc).minY + tv.textContainerOrigin.y
        sv.contentView.scroll(to: NSPoint(x: 0, y: min(top, tv.frame.height - sv.contentView.bounds.height)))
        sv.reflectScrolledClipView(sv.contentView)
        return true
    }

    /// A key press delivered through the application, so a Record shortcut sheet sees it as it would a real one.
    func debugKeyDown(code: UInt16, modifiers: NSEvent.ModifierFlags) {
        guard let w = window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        NSApp.sendEvent(e)
    }

    /// Finds a LeaderRowView in the current Keyboard page by its key path.
    func debugLeaderRow(_ path: [Character]) -> LeaderRowView? {
        allViews(scroll.documentView).compactMap { $0 as? LeaderRowView }.first { $0.path == path }
    }

    /// Sets the value of an editable text field on the current page by its accessibility label.
    @discardableResult func debugSetField(label: String, value: String) -> Bool {
        guard let f = allViews(scroll.documentView).compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable && $0.accessibilityLabel() == label }) else { return false }
        f.stringValue = value
        return true
    }

    /// Picks an item in a popup button on the current page by its accessibility label and item title prefix.
    @discardableResult func debugPickPopup(label: String, prefix: String) -> Bool {
        guard let p = allViews(scroll.documentView).compactMap({ $0 as? NSPopUpButton }).first(where: { $0.accessibilityLabel() == label }),
              let idx = p.itemTitles.firstIndex(where: { $0.hasPrefix(prefix) }) else { return false }
        p.selectItem(at: idx)
        p.sendAction(p.action, to: p.target)
        return true
    }
}
