import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Panes (Quicksilver-style) launcher. It opens with the subject pane alone; the action pane joins when there is a result and the target pane only when the action needs one.
@MainActor
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private let core: Core
    private let plugins: Plugins
    private let pluginQueue = DispatchQueue(label: "qwerky.plugins")
    private let fileQueue = DispatchQueue(label: "qwerky.files", qos: .userInitiated)
    /// Changes with each query and each show; a late plugin answer for an older number keeps its warnings but its rows are dropped.
    private var generation = 0
    /// Newest query number, readable from the plugin queue so superseded searches skip themselves.
    private let latest = LatestGeneration()
    /// Where a plugin's copy action writes; a test can point it at a private pasteboard.
    var pasteboard: NSPasteboard = .general
    private var pluginWarnings: [String] = []
    let panel: LauncherPanel
    private let field = NSTextField()
    private let aliasField = NSTextField()
    private let panes: [PaneView]
    private let listStack = NSStackView()
    /// The list scrolls inside a fixed height; the window stays the height it had when eight rows showed.
    private let listScroll = NSScrollView()
    private let listDoc = FlippedDoc()
    /// A wash behind the row under the pointer. It is not the selection.
    private let hover = NSView()
    private let modeBar = ModeBar()
    private var modeBarHost: NSView?
    private var modeButtonsShown = false
    private var press: (point: NSPoint, role: MouseRole?, event: NSEvent)?
    private var dragStarted = false
    private var draggingOut = false
    private let quickLook = QuickLookPreview()
    private var lastScrolledSel = -1
    private var lastScrolledCount = -1
    /// A glass side panel opened by a right-click on a clipboard entry, an emoji or a text answer.
    private var extraSide: (title: String, lines: [SidePanelView.Line], run: (Int) -> Void)?
    /// Saved drawn top-left per screen. Empty until the panel is dragged.
    var panelPlaces: [PanelPlace] = []
    var onPlaces: (([PanelPlace]) -> Void)?
    /// Proofs replace these so a click never opens a real file or a Finder window.
    var openPath: (String) -> Void = { PanelController.openItem($0) }
    var revealPath: (String) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: $0)]) }
    /// The proof moves the window itself: a synthetic drag does not drive `performDrag`.
    var usesSyntheticDrag = false
    var debugLastDrag: String?
    var debugPointerRole = ""
    var debugChipMenuShown = false
    /// Set by the proof. Menu tracking does not run the main queue, so the chip menu closes itself from a timer on the tracking run loop.
    var debugDismissMenus = false
    private var chipMenu: NSMenu?
    /// Clipboard mode's loose glass preview side panel, 10 pt to the right of the list.
    private let previewStack = NSStackView()
    private var previewHost: NSView?
    /// The tray (one surface holding the tiles), the list under it, and the shortcut sheet that takes the list's place while ⌘ is held.
    private var trayHost: NSView?
    private var listHost: NSView?
    private var sheetHost: NSView?
    private var surfaceConstraints: [NSLayoutConstraint] = []
    private var trayWidthC: NSLayoutConstraint?
    private var listWidthC: NSLayoutConstraint?
    private var listHeightC: NSLayoutConstraint?
    private var trayHeightC: NSLayoutConstraint?
    private let ringFill = PassthroughView()
    private let ringLine = RingLineView()
    private let sheet = ShortcutSheet()
    private var sheetToken = 0
    /// Whether the list surface's height, the tray's width or the ring is mid-glide, so a key that moves them at once knows to replace the glide.
    private var listGliding = false
    private var trayGliding = false
    /// The width the running tray glide ends at, and which glide that is, so a refresh that asks for the same width leaves it running and a
    /// replaced glide's completion cannot mark the new one finished.
    private var trayTarget: CGFloat?
    private var trayGlideToken = 0
    private var ringGliding = false
    private(set) var sheetVisible = false
    /// Set by Tab and Shift-Tab: the ring glides to the next tile; every other change puts it where it belongs at once.
    private var ringGlides = false
    /// Whether the list had rows at the last layout, so its first rows grow in and later changes only resize it.
    private var listWasShown = false
    /// What the list shows: `coreHits` (apps now; apps, files and folders once the file search answers) then `pluginHits`.
    private var results: [Hit] = []
    private var coreHits: [Hit] = []
    private var pluginHits: [Hit] = []
    private var sel = 0
    private var focus = 0
    private var actionIdx = 0
    /// Folders entered with → (the last one is shown); each remembers the query and row to return to with ←.
    private struct Level { let dir: String; let backQuery: String }
    private var levels: [Level] = []
    /// The browsed folder's children are in memory (read off the main thread after → or ←); until then the list is empty.
    private var browseReady = false
    /// Set after "Create alias" on the empty state: the next result chosen gets this alias.
    private var pendingAlias: String?
    /// Searches (files, plugins) that have not answered the newest keystroke yet; "Nothing found" waits for none.
    private var pendingAnswers = 0
    private var scroll = 0
    /// Set by `reload`: the path to keep highlighted when the list is rebuilt.
    private var keeping: String?
    private static let maxRows = Shell.maxRows
    /// What the Action pane offers depends on the item: apps, files and folders each get their own list (`actionList`).
    private enum Act { case open, openWith, browse, show, copyPath, alias, hide, quit, trash, copyText, paste, useSubject, upper, parent, contents }
    /// The canvas groups actions as Suggested, the item's own, and what cannot be undone (shown in red).
    private enum Group { case suggested, item, danger }
    private struct ActionRow {
        let act: Act; let title: String; let keys: String?; let symbol: String; let group: Group?
        var destructive: Bool { act == .quit || act == .trash }
    }
    /// Actions that ask for something in the Target pane before they run. Quit and Move to Trash ask for a confirmation instead.
    private static func needsTarget(_ a: Act) -> Bool { a == .alias || a == .openWith }
    /// What was typed in the Action tile: only the actions whose name holds those letters in order are listed.
    private var actionFilter = ""
    /// Whether the Action tile is on Quit or Move to Trash, so the ring and its fill are red; the tile's own text keeps the theme's ink.
    private var tileRed = false
    /// Whether the ⌘K panel's filter holds the keyboard, so closing the panel hands it back to the tile that had it.
    private var sideHoldsKeys = false
    private let actionField = NSTextField()
    /// The strip under the tray that asks before something that cannot be undone; nil when nothing waits for a second Return.
    private enum Confirm {
        case quit([Hit]), trash([Hit]), forget(Hit), clip(key: String, label: String)
    }
    private var confirming: Confirm?
    private let strip = ConfirmStrip()
    private var stripHost: NSView?
    /// The ⌘K panel, its glass, and the letters typed in its filter.
    private let side = SidePanelView()
    private var sideHost: NSView?
    private var menuFilter = ""
    /// True during the 120 ms pulse before the panel closes: keys are ignored, as in the close itself.
    private var pulsing = false
    /// Apps that can open the chosen file, default first, for "Open with…"; read when that action is chosen.
    private var openWithApps: [URL] = []
    private var openWithPath = ""
    private var owIdx = 0
    /// The ⌘K menu: nil while closed.
    private enum MenuAct { case shortcut, removeShortcut, alias, pin, hide, forget }
    private struct MenuRow { let act: MenuAct; let title: String; let value: String; let symbol: String; var danger = false; var separated = false }
    private var menu: [MenuRow]?
    private var menuIdx = 0
    /// Every ⌘K row before the filter in the side panel narrows `menu`.
    private var menuAll: [MenuRow] = []
    /// While true the next key combination becomes the chosen item's global shortcut.
    private(set) var recording = false
    private var recordingFor: Hit?
    /// Pins, hidden items and per-item shortcuts. `onItems` saves a change and answers false when it cannot be kept (a shortcut another app holds).
    var items = ItemPrefs()
    var onItems: ((ItemPrefs) -> Bool)?
    /// App, file-type and folder icons, drawn in the background and kept to `IconCache.defaultLimit`.
    private(set) lazy var icons: IconCache = {
        let c = IconCache()
        c.onLoaded = { [weak self] keys in self?.iconsArrived(keys) }
        return c
    }()
    /// Rows the list drew before and can draw again, by `RowView.structure`; a refresh reconfigures one instead of building a view tree per row.
    private var rowPool: [String: [RowView]] = [:]
    static let rowPoolLimit = 64
    /// Keeps a row that left the list for the next refresh. A row's `mouseRole` is cleared with it so the pointer never lands on a stale one.
    private func shelve(_ row: RowView) {
        row.mouseRole = nil
        var spares = rowPool[row.structure, default: []]
        if spares.count < Self.rowPoolLimit { spares.append(row) }
        rowPool[row.structure] = spares
    }
    /// The icon key each of the three tiles shows, so a late icon lands on the tile that asked for it.
    private var tileIconKeys: [String?] = [nil, nil, nil]
    /// Items collected with the comma (or returned by an action); the next action runs on them and the item under the cursor.
    private var held = HeldItems()
    /// What each proxy object turned into at this opening, and the ones still being read; both start empty at every show.
    private var proxyCache: [String: [Hit]] = [:]
    private var proxyLoading = Set<String>()
    var proxyResolver = ProxyResolver.live
    /// Proofs replace this so a reveal never opens a Finder window.
    var revealPaths: ([String]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0.map { URL(fileURLWithPath: $0) }) }
    /// The mode the panel is in; each open starts in `defaultMode`.
    private(set) var mode = Mode.search
    var defaultMode = Mode.search
    /// Whether a Search opening shows the last command run again; kept in memory only, so a restart starts clean.
    var reopensLastCommand = true
    /// The rows a search with no result offers, in order, and the site "Search the web" opens (Settings).
    var fallbacks: [Fallback] = Fallback.allCases {
        didSet { if fallbacks != oldValue, panel.isVisible { refresh() } }
    }
    var webEngine = WebEngine.duckDuckGo
    /// How the two outward fallbacks leave the app; the proofs replace them so no browser or Finder window opens.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var searchInsideFiles: (String) -> Void = { _ = InsideFilesSearch.open(words: $0) }
    /// The chosen fallback row of the empty state.
    private var fallbackIdx = 0
    private var lastCommand: (typed: String, path: String)?
    /// Leader mode: the keys pressed so far and the tree they walk (read again at each open, so an edit to leader.txt shows at once).
    private var leaderPath: [Character] = []
    private var leaderRoots: [LeaderNode] = []
    private var leaderProblems: [String] = []
    /// Where leader.txt lives; nil leaves the tree empty.
    var leaderDir: String?
    /// Clipboard mode reads this; nil shows an empty list.
    var history: ClipboardHistory?
    private let emojiGrid = EmojiGrid()
    private var emojiItems: [EmojiItem] = []
    private var emojiSel = 0
    /// Text mode's "Also understood" rows (hex, in words, rounded, text changes) and which one is highlighted, if any (nil = primary answer).
    private var textAlso: [TextAlternative] = []
    private var textAlsoSel: Int?
    /// Number of wrong-key tray shakes in Leader mode, for proof verification.
    private(set) var debugShakeCount = 0
    /// What the shown row is, whether or not it takes the item actions: the row a person sees chosen.
    private var shownHit: Hit? {
        mode != .clipboard && (!field.stringValue.isEmpty || !levels.isEmpty) && results.indices.contains(sel) && !results[sel].isPlugin ? results[sel] : nil
    }
    /// The shown item when it is an app, file or folder; Text answers have their own actions.
    private var current: Hit? { shownHit.flatMap { $0.isText ? nil : $0 } }
    private func runningApp(_ h: Hit) -> NSRunningApplication? {
        guard h.kind == "app" || h.kind == nil else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == h.path }
    }
    /// Every action the shown item has; `actionList` is what is left after the Action tile's filter.
    private func allActions(for h: Hit?) -> [ActionRow] {
        if collecting { return sharedActions(subjectItems) }
        if h?.isText == true {
            return [ActionRow(act: .copyText, title: "Copy answer", keys: "↵", symbol: "doc.on.doc", group: nil), ActionRow(act: .paste, title: "Paste", keys: "⌘↵", symbol: "doc.on.clipboard", group: nil),
                    ActionRow(act: .useSubject, title: "Use as subject", keys: "→", symbol: "arrow.right", group: nil), ActionRow(act: .upper, title: "UPPERCASE", keys: "⌘U", symbol: "textformat", group: nil)]
        }
        guard let h, !h.isPlugin else { return [ActionRow(act: .open, title: "Open", keys: "↵", symbol: "arrow.up.forward.app", group: .suggested)] }
        return allActionsForOne(h)
    }
    private func allActionsForOne(_ h: Hit) -> [ActionRow] {
        var r = [ActionRow(act: .open, title: "Open", keys: "↵", symbol: "arrow.up.forward.app", group: .suggested)]
        let isFile = h.kind == "file"
        if h.isFolder { r.append(ActionRow(act: .browse, title: "Browse contents", keys: "→", symbol: "chevron.right", group: .suggested)) }
        if isFile { r.append(ActionRow(act: .openWith, title: "Open with…", keys: nil, symbol: "square.grid.2x2", group: .suggested)) }
        r.append(ActionRow(act: .show, title: "Show in Finder", keys: "⌘↵", symbol: "folder", group: isFile ? .item : .suggested))
        r.append(ActionRow(act: .copyPath, title: "Copy path", keys: "⌘C", symbol: "doc.on.doc", group: h.kind == nil || h.kind == "app" ? .suggested : .item))
        r.append(ActionRow(act: .alias, title: "Set alias…", keys: "⌘L", symbol: "tag", group: .item))
        if runningApp(h) != nil {
            r.append(ActionRow(act: .hide, title: "Hide", keys: "⌘H", symbol: "eye.slash", group: .item))
            r.append(ActionRow(act: .quit, title: "Quit", keys: "⌘Q", symbol: "power", group: .danger))
        }
        r.append(ActionRow(act: .parent, title: "Go to parent folder", keys: nil, symbol: "arrow.turn.left.up", group: .item))
        if h.isFolder { r.append(ActionRow(act: .contents, title: "Get contents", keys: nil, symbol: "list.bullet", group: .item)) }
        if isFile || h.isFolder { r.append(ActionRow(act: .trash, title: "Move to Trash", keys: "⌘⌫", symbol: "trash", group: .danger)) }
        // Suggested first, then the item's own, then what cannot be undone; each keeps the order it was added in.
        func rank(_ g: Group?) -> Int { g == .suggested ? 0 : g == .item ? 1 : 2 }
        return r.enumerated().sorted { (rank($0.element.group), $0.offset) < (rank($1.element.group), $1.offset) }.map(\.element)
    }
    /// Whether the next action runs on a set: items were held with the comma, or the item under the cursor is a proxy object.
    private var collecting: Bool { mode == .search && (!held.isEmpty || shownHit?.isProxy == true) }
    /// The held items and what is under the cursor; a proxy object stands for the items it resolved to.
    private var subjectItems: [Hit] {
        let shown: [Hit]
        if let h = shownHit, !h.isText { shown = h.isProxy ? (proxyCache[h.path] ?? []) : [h] } else { shown = [] }
        return held.combined(with: shown)
    }
    /// What every item in the set offers, in the first item's order; what needs a Target pane or a single item (Open with…, Set alias…, Browse) is left out.
    private func sharedActions(_ items: [Hit]) -> [ActionRow] {
        guard !items.isEmpty else { return [] }
        let lists = items.map { allActionsForOne($0) }
        let common = Set(Chain.common(lists.map { $0.map(\.act) }))
        return lists[0].filter { common.contains($0.act) && ![.openWith, .browse, .alias].contains($0.act) }
    }
    private func actionList(for h: Hit?) -> [ActionRow] {
        let all = allActions(for: h)
        return actionFilter.isEmpty ? all : all.filter { ActionFilter.matches(actionFilter, $0.title) }
    }
    /// The chosen action; while the filter leaves none, a stand-in that is never run (`run` returns first).
    private var actionNow: ActionRow {
        let l = actionList(for: shownHit)
        return l.indices.contains(actionIdx) ? l[actionIdx] : ActionRow(act: .open, title: "No action", keys: nil, symbol: "magnifyingglass", group: nil)
    }
    /// Pinned items first, hidden items gone; each keeps the order it had.
    private func shape(_ hits: [Hit]) -> [Hit] {
        guard !items.hidden.isEmpty || !items.pinned.isEmpty else { return hits }
        let kept = hits.filter { !items.hidden.contains($0.path) }
        return kept.filter { items.pinned.contains($0.path) } + kept.filter { !items.pinned.contains($0.path) }
    }
    private let backdrop = Backdrop()
    /// The selected row's fill; it lands on the row within one frame.
    private let highlight = NSView()
    private var highlightShown = false
    private var hideToken = 0
    private var rowView = NSView()
    /// True while the panel is open only to show a theme change made in Settings; it closes with that window.
    private var previewing = false
    /// Set by the contrast proof: the panel stays up when another app takes the keyboard, so a capture never finds it gone.
    var staysOpen = false
    private var pendingTheme: Theme?
    /// True during the 140 ms close: the panel still shows, but it is closing, so the shortcut reopens it and keys are ignored.
    private var hiding = false
    private let toast = Toast()
    var debugToast: String { toast.debugState }
    var debugToastFace: (text: String, label: NSRect, capsule: NSRect, radius: CGFloat, window: Int, visible: Bool) { toast.debugFace }
    /// False for snapshots, which capture a settled panel.
    var animates = true
    private var moves: Bool { animates && !Motion.reduced && !Motion.off }
    /// Opens Settings when the person presses ⌘, inside the panel (keeps Settings reachable even when Show Qwerky in is Neither).
    var onSettings: (() -> Void)?
    /// Seconds after the last key before Search draws its result list; 0 draws it with every key. Only the real app and `--pause-proof` set it,
    /// so every other proof and snapshot sees the list at once.
    var listPause: TimeInterval = 0 { didSet { if listPause == 0 { revealList() } } }
    /// Once the list has appeared it follows every key, until the field is emptied or the panel closes (Quicksilver's behaviour).
    private var listRevealed = false
    private var revealToken = 0
    /// A new theme changes every row's colours and font, so the spare rows go with the old one.
    private(set) var theme: Theme { didSet { rowPool.removeAll() } }
    /// Shown under the panes when the chosen theme was unusable.
    var themeWarning: String? { didSet { refresh() } }

    /// Panel size from Settings (Compact, Regular, Large) is the tile's edge, 128, 148 or 172 pt, relative to Regular's 148.
    private(set) var scale: CGFloat = 1
    private var tile: CGFloat { 148 * scale }
    /// Tiles showing at the last layout.
    private var shownTiles = 1
    /// Width of the Subject tile: 260 pt (scaled) in Text mode, `tile` in every other mode.
    private var subjectWidth: CGFloat { mode == .text ? Shell.textTileWidth * scale : tile }
    private var trayWidth: CGFloat { Shell.inset * 2 + subjectWidth + (shownTiles > 1 ? CGFloat(shownTiles - 1) * (tile + Shell.gap) : 0) }
    private var trayHeight: CGFloat { tile + Shell.inset * 2 }
    /// The list is as wide as the tray, and never narrower than 380 pt.
    private var listWidth: CGFloat { max(Shell.listMinWidth, trayWidth) }
    /// Where the panel opens: on the screen with the pointer, or always on the main display.
    var opensOnMainDisplay = false

    init(core: Core, plugins: Plugins, theme: Theme) {
        self.core = core
        self.plugins = plugins
        pluginWarnings = plugins.warnings
        self.theme = theme
        panes = [PaneView(frame: .zero), PaneView(frame: .zero), PaneView(frame: .zero)]
        panel = LauncherPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 300), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.delegate = self
        panel.keyHandler = { [weak self] e in self?.handleKey(e) ?? false }
        panel.pointerHandler = { [weak self] e in self?.handlePointer(e) ?? false }
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        listScroll.drawsBackground = false
        listScroll.hasVerticalScroller = true
        listScroll.scrollerStyle = .overlay
        listScroll.autohidesScrollers = true
        listScroll.verticalScrollElasticity = .automatic
        listScroll.horizontalScrollElasticity = .none
        listScroll.borderType = .noBorder
        listScroll.contentView.drawsBackground = false
        listScroll.translatesAutoresizingMaskIntoConstraints = false
        listDoc.translatesAutoresizingMaskIntoConstraints = false
        listScroll.documentView = listDoc
        hover.wantsLayer = true
        hover.isHidden = true

        panel.contentView = backdrop
        highlight.wantsLayer = true
        highlight.isHidden = true
        listStack.addSubview(hover)
        listStack.addSubview(highlight)

        for f in [field, aliasField, actionField] {
            f.isBordered = false
            f.drawsBackground = false
            f.focusRingType = .none
            f.alignment = .center
            // A plain NSTextField wraps: a query wider than the pane, such as "100 usd to eur" in Menlo, went onto a second line of the
            // one-line field and the field scrolled up to the caret, slicing the first line in half. It scrolls sideways on one line instead,
            // and ends in "…" where the cell draws it without the editor.
            f.usesSingleLineMode = true
            f.cell?.isScrollable = true
            f.lineBreakMode = .byTruncatingTail
            f.delegate = self
        }
        setPlaceholder(field, "Type…")
        setPlaceholder(aliasField, "type an alias")
        setPlaceholder(actionField, "type to filter")

        let row = NSStackView(views: panes)
        rowView = row
        row.spacing = Shell.gap
        row.translatesAutoresizingMaskIntoConstraints = false
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 0
        listStack.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: Shell.listPadBottom, right: 6)
        listStack.translatesAutoresizingMaskIntoConstraints = false
        emojiGrid.translatesAutoresizingMaskIntoConstraints = false
        previewStack.orientation = .vertical
        previewStack.alignment = .leading
        previewStack.spacing = 8
        previewStack.translatesAutoresizingMaskIntoConstraints = false
        panes[0].setField(field)
        panes[1].setField(actionField)
        panes[2].setField(aliasField)
        panes[0].setChip(mode.title, color: Shell.color(mode, theme))
        panes[1].isHidden = true
        panes[2].isHidden = true
        for p in [ringFill, ringLine] { p.wantsLayer = true }
        sheet.translatesAutoresizingMaskIntoConstraints = false
        panel.flagsHandler = { [weak self] e in self?.flagsChanged(e) }
        apply(theme)
    }

    /// Warnings from loading plugins again, after one was installed.
    func reloadPluginWarnings() {
        pluginWarnings = plugins.warnings
        refresh(animated: false)
    }

    func setScale(_ s: CGFloat) {
        scale = s
        panes.forEach { $0.setEdge(tile) }
        refresh(animated: false)
    }

    /// Restyles the open or hidden panel; rows are rebuilt by `refresh`. Every theme has the same clear margin, so the swap crossfades in place.
    /// `done` runs once the theme is applied.
    func apply(_ t: Theme, done: @escaping @MainActor () -> Void = {}) {
        // A fade-out left unfinished by an earlier swap or a hide would leave the panel clear.
        if panel.alphaValue < 1 && !hiding && isVisible {
            if Motion.off { panel.alphaValue = 1 }
            else { NSAnimationContext.runAnimationGroup { c in c.duration = Motion.reduced ? Shell.reducedDuration : 0.08; panel.animator().alphaValue = 1 } }
        }
        applyNow(t); done()
    }

    private func applyNow(_ t: Theme) {
        theme = t
        panel.appearance = NSAppearance(named: t.isDark ? .darkAqua : .aqua)
        if isVisible && animates && !Motion.off {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = Motion.reduced ? Shell.reducedDuration : 0.2
            backdrop.layer?.add(fade, forKey: "theme")
        }
        backdrop.configure(t)
        // Every surface shadows itself inside the window's clear margin; a window shadow would outline the union of the surfaces.
        panel.hasShadow = backdrop.margin == 0
        buildSurfaces(t)
        highlight.layer?.backgroundColor = Shell.rowFill(mode, t).cgColor
        highlight.layer?.cornerRadius = t.material == "glass" ? 10 : min(CGFloat(t.corner_radius), 7)
        for f in [field, aliasField, actionField] {
            f.font = t.font(2, weight: .medium)
            f.textColor = t.text
            setPlaceholder(f, f.placeholderAttributedString?.string ?? "")
        }
        for p in panes { p.apply(t) }
        paintRing(animated: false)
        sheet.apply(t)
        side.filter.delegate = self
        emojiGrid.theme = t
        // A theme change resizes the window at once: the window's clear margin changes with the theme, and a glide would draw the glass that many points off its place meanwhile.
        refresh(animated: false)
    }

    /// Makes the tray, the list, the preview and the shortcut sheet as surfaces of the theme (glass shapes, the macOS 15 blur or its own colour)
    /// and puts the tiles, the ring, the rows and the sheet into them. Their sizes are set by `refresh`.
    private func buildSurfaces(_ t: Theme) {
        NSLayoutConstraint.deactivate(surfaceConstraints)
        listScroll.removeFromSuperview()
        modeBar.removeFromSuperview()
        Backdrop.release(modeBarHost)
        for v in [rowView, ringFill, ringLine, listStack, previewStack, sheet, strip, side] { v.removeFromSuperview() }
        for h in [trayHost, listHost, previewHost, sheetHost, stripHost, sideHost] { Backdrop.release(h) }
        let fx = backdrop.content
        let tray = Backdrop.surface(radius: Shell.trayRadius(t), theme: t)
        let list = Backdrop.surface(radius: Shell.listRadius(t), theme: t)
        let preview = Backdrop.surface(radius: Shell.listRadius(t), theme: t)
        let sheetSurface = Backdrop.surface(radius: Shell.listRadius(t), theme: t)
        let stripSurface = Backdrop.surface(radius: Shell.listRadius(t), theme: t)
        let sideSurface = Backdrop.surface(radius: Shell.listRadius(t), theme: t)
        for h in [tray.host, list.host, preview.host, sheetSurface.host, stripSurface.host, sideSurface.host] { fx.addSubview(h) }
        trayHost = tray.host; listHost = list.host; previewHost = preview.host; sheetHost = sheetSurface.host; stripHost = stripSurface.host; sideHost = sideSurface.host
        // The list's rows sit on its surface; a surface smaller than its rows (while it grows or shrinks) cuts them off at its edge.
        list.body.clipsToBounds = true
        tray.body.addSubview(ringFill)
        tray.body.addSubview(rowView)
        tray.body.addSubview(ringLine)
        list.body.addSubview(listScroll)
        listDoc.addSubview(listStack)
        let bar = Backdrop.surface(radius: ModeBar.barWidth / 2, theme: t)
        modeBarHost = bar.host
        bar.body.addSubview(modeBar)
        modeBar.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(bar.host)
        bar.host.isHidden = !modeButtonsShown
        preview.body.addSubview(previewStack)
        sheetSurface.body.addSubview(sheet)
        stripSurface.body.addSubview(strip)
        sideSurface.body.addSubview(side)
        strip.translatesAutoresizingMaskIntoConstraints = false
        side.translatesAutoresizingMaskIntoConstraints = false
        let tw = tray.host.widthAnchor.constraint(equalToConstant: trayWidth)
        let lw = list.host.widthAnchor.constraint(equalToConstant: listWidth)
        let lh = list.host.heightAnchor.constraint(equalToConstant: 0)
        let th = tray.host.heightAnchor.constraint(equalToConstant: trayHeight)
        trayWidthC = tw; trayHeightC = th; listWidthC = lw; listHeightC = lh
        surfaceConstraints = [
            tray.host.topAnchor.constraint(equalTo: fx.topAnchor), tray.host.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
            tw, th,
            rowView.leadingAnchor.constraint(equalTo: tray.body.leadingAnchor, constant: Shell.inset),
            rowView.topAnchor.constraint(equalTo: tray.body.topAnchor, constant: Shell.inset),
            list.host.topAnchor.constraint(equalTo: tray.host.bottomAnchor, constant: Shell.listGap), list.host.centerXAnchor.constraint(equalTo: fx.centerXAnchor), lw, lh,
            listScroll.topAnchor.constraint(equalTo: list.body.topAnchor), listScroll.leadingAnchor.constraint(equalTo: list.body.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: list.body.trailingAnchor), listScroll.bottomAnchor.constraint(equalTo: list.body.bottomAnchor),
            listDoc.widthAnchor.constraint(equalTo: listScroll.contentView.widthAnchor),
            listStack.topAnchor.constraint(equalTo: listDoc.topAnchor), listStack.leadingAnchor.constraint(equalTo: listDoc.leadingAnchor),
            listStack.trailingAnchor.constraint(equalTo: listDoc.trailingAnchor), listStack.bottomAnchor.constraint(equalTo: listDoc.bottomAnchor),
            modeBar.topAnchor.constraint(equalTo: bar.body.topAnchor), modeBar.leadingAnchor.constraint(equalTo: bar.body.leadingAnchor),
            modeBar.trailingAnchor.constraint(equalTo: bar.body.trailingAnchor), modeBar.bottomAnchor.constraint(equalTo: bar.body.bottomAnchor),
            bar.host.widthAnchor.constraint(equalToConstant: ModeBar.barWidth), bar.host.heightAnchor.constraint(equalToConstant: ModeBar.barHeight),
            bar.host.leadingAnchor.constraint(equalTo: tray.host.trailingAnchor, constant: 8), bar.host.centerYAnchor.constraint(equalTo: tray.host.centerYAnchor),
            preview.host.topAnchor.constraint(equalTo: list.host.topAnchor), preview.host.leadingAnchor.constraint(equalTo: list.host.trailingAnchor, constant: Shell.sideGap),
            preview.host.widthAnchor.constraint(equalToConstant: Shell.previewWidth),
            previewStack.topAnchor.constraint(equalTo: preview.body.topAnchor, constant: 12),
            previewStack.leadingAnchor.constraint(equalTo: preview.body.leadingAnchor, constant: 12),
            previewStack.trailingAnchor.constraint(equalTo: preview.body.trailingAnchor, constant: -12),
            previewStack.bottomAnchor.constraint(equalTo: preview.body.bottomAnchor, constant: -12),
            sheetSurface.host.topAnchor.constraint(equalTo: list.host.topAnchor), sheetSurface.host.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
            sheetSurface.host.widthAnchor.constraint(equalToConstant: 380),
            sheet.topAnchor.constraint(equalTo: sheetSurface.body.topAnchor), sheet.leadingAnchor.constraint(equalTo: sheetSurface.body.leadingAnchor),
            sheet.trailingAnchor.constraint(equalTo: sheetSurface.body.trailingAnchor), sheet.bottomAnchor.constraint(equalTo: sheetSurface.body.bottomAnchor),
            stripSurface.host.topAnchor.constraint(equalTo: tray.host.bottomAnchor, constant: Shell.listGap), stripSurface.host.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
            stripSurface.host.widthAnchor.constraint(equalToConstant: Shell.stripWidth),
            stripSurface.host.heightAnchor.constraint(equalToConstant: Shell.stripHeight),
            strip.topAnchor.constraint(equalTo: stripSurface.body.topAnchor), strip.leadingAnchor.constraint(equalTo: stripSurface.body.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: stripSurface.body.trailingAnchor), strip.bottomAnchor.constraint(equalTo: stripSurface.body.bottomAnchor),
            sideSurface.host.topAnchor.constraint(equalTo: list.host.topAnchor), sideSurface.host.leadingAnchor.constraint(equalTo: list.host.trailingAnchor, constant: Shell.sideGap),
            sideSurface.host.widthAnchor.constraint(equalToConstant: Shell.sideWidth),
            side.topAnchor.constraint(equalTo: sideSurface.body.topAnchor), side.leadingAnchor.constraint(equalTo: sideSurface.body.leadingAnchor),
            side.trailingAnchor.constraint(equalTo: sideSurface.body.trailingAnchor), side.bottomAnchor.constraint(equalTo: sideSurface.body.bottomAnchor),
        ]
        NSLayoutConstraint.activate(surfaceConstraints)
        preview.host.isHidden = true
        sheetSurface.host.isHidden = true
        sheetSurface.host.alphaValue = 0
        stripSurface.host.isHidden = true
        sideSurface.host.isHidden = true
        sheetVisible = false
    }

    // MARK: show / hide

    var isVisible: Bool { panel.isVisible }

    func toggle() {
        let t0 = DispatchTime.now().uptimeNanoseconds
        let opening = !(isVisible && !hiding && !previewing)
        if opening { show() } else { hide() }
        if opening { Metrics.shared.record(.show, since: t0) }
    }

    /// `mode` opens the panel in that mode instead of the default one, so the first layout is the right one.
    func show(takeKey: Bool = true, beside: NSRect? = nil, mode openMode: Mode? = nil) {
        applyPending()
        fallbackIdx = 0
        let mouse = NSEvent.mouseLocation
        let screen = beside.flatMap { r in NSScreen.screens.first { $0.frame.intersects(r) } }
            ?? (opensOnMainDisplay ? NSScreen.screens.first : NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        generation += 1
        latest.set(generation)
        hideToken += 1
        let fading = hiding
        hiding = false
        field.stringValue = ""
        resetReveal()
        mode = openMode ?? defaultMode
        highlight.layer?.backgroundColor = Shell.rowFill(mode, theme).cgColor
        endSheet()
        setPlaceholder(field, mode.placeholder)
        leaderPath = []
        emojiSel = 0
        textAlso = []
        textAlsoSel = nil
        if mode == .leader { loadLeader() }
        if mode == .emoji { emojiItems = EmojiCatalog.search("", dir: leaderDir) }
        levels = []
        held.clear()
        proxyCache = [:]
        proxyLoading = []
        pendingAlias = nil
        menu = nil
        confirming = nil
        pulsing = false
        panes.forEach { $0.clearPulse() }
        resetActionFilter()
        recording = false
        openWithPath = ""
        pendingAnswers = 0
        scroll = 0
        modeButtonsShown = false
        extraSide = nil
        aliasField.stringValue = ""
        focus = 0
        actionIdx = 0
        sel = 0
        highlightShown = false
        coreHits = suggestions()
        pluginHits = []
        results = coreHits
        if mode == .clipboard { loadClipboard(query: "") }
        if mode == .search, reopensLastCommand, let last = lastCommand { restore(last) }
        let wasVisible = panel.isVisible
        refresh(animated: false)
        if let f = screen?.visibleFrame, !wasVisible, let r = beside {
            placeBeside(r, in: f)
        } else if let f = screen?.visibleFrame, !wasVisible {
            if let saved = place(on: screen) {
                setDrawnTopLeft(clampedTopLeft(NSPoint(x: saved.x, y: saved.y), in: f))
            } else {
                setDrawnTopLeft(NSPoint(x: f.midX - drawnFrame.width / 2, y: f.minY + f.height * 0.78))
            }
        }
        // A show during the closing shrink brings the face back to full size with the fade.
        backdrop.resetScale()
        backdrop.clearBlur()
        if takeKey {
            previewing = false
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(field)
        } else {
            panel.orderFrontRegardless()
        }
        if fading {
            // A direct alphaValue set would not stop the running fade-out; an animator group replaces it.
            NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.08; panel.animator().alphaValue = 1 }
        } else if !wasVisible && animates && !Motion.off {
            // Opaque and sharp from the first frame, so the text is readable at once: only the face's size moves, in the canvas's 340 ms
            // spring from 92%. Reduce Motion fades over 100 ms instead and never scales.
            if Motion.reduced {
                panel.alphaValue = 0
                NSAnimationContext.runAnimationGroup { ctx in ctx.duration = Shell.reducedDuration; ctx.timingFunction = CAMediaTimingFunction(name: .linear); panel.animator().alphaValue = 1 }
            } else {
                panel.alphaValue = 1
                backdrop.scaleIn(from: Shell.openScale, duration: Shell.openDuration)
            }
        } else {
            panel.alphaValue = 1
        }
    }

    /// Shows `last` ready to run: its text typed and selected in the field (the next key replaces it), its row chosen. A row that is gone
    /// (an app uninstalled, a file deleted) leaves the usual empty opening rather than a different result under the old text.
    private func restore(_ last: (typed: String, path: String)) {
        if last.typed.isEmpty {
            guard let i = results.firstIndex(where: { $0.path == last.path }) else { return }
            sel = i
            return
        }
        let hits = shape(core.searchAll(last.typed))
        guard let i = hits.firstIndex(where: { $0.path == last.path }) else { return }
        field.stringValue = last.typed
        coreHits = hits
        results = hits
        sel = i
        // The query was not typed just now, so there is nothing to pause for.
        listRevealed = true
    }

    func hide() {
        guard panel.isVisible else { return }
        hideToken += 1
        let mine = hideToken
        endSheet()
        quickLook.close()
        confirming = nil
        pulsing = false
        guard animates && !Motion.off else { panel.orderOut(nil); return }
        hiding = true
        // 140 ms to 96% with a light blur; Reduce Motion fades over 100 ms and does not scale or blur.
        if !Motion.reduced { backdrop.scaleOut(to: Shell.closeScale, duration: Shell.closeDuration); backdrop.blurOut(radius: Shell.closeBlur, duration: Shell.closeDuration) }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.reduced ? Shell.reducedDuration : Shell.closeDuration
            ctx.timingFunction = CAMediaTimingFunction(name: Motion.reduced ? .linear : .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // A show during the fade owns the panel again.
                guard let self, self.hideToken == mine else { return }
                self.hiding = false
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.backdrop.resetScale()
                self.backdrop.clearBlur()
            }
        })
    }

    /// The four most used apps, shown under the empty field. Nothing has been used yet: nothing is suggested.
    private func suggestions() -> [Hit] { mode != .search ? [] : Array(shape(core.search("", limit: 4 + items.hidden.count).filter { $0.score > 0 }).prefix(4)) }

    /// Sets `f`'s placeholder. On the macOS 15 blur, under the theme's tint, the system placeholder colour drew as the same dark grey over
    /// any window and measured 1.3:1 over a dark window and 1.1:1 over a white one, so there it takes the theme's text colour at a fixed
    /// strength: at 0.28 it measures 2.5 to 2.7:1, near the 2.3 to 2.5:1 of the system colour on glass. `--contrast-proof --no-glass` measures it.
    /// The field editor draws the placeholder of the field being typed in and ignores the field's own truncation, so a placeholder wider than
    /// the field, such as Text mode's, ends in "…" only through its own paragraph style; without it the editor cuts it off mid-letter.
    private func setPlaceholder(_ f: NSTextField, _ s: String) {
        let p = NSMutableParagraphStyle()
        p.alignment = f.alignment
        p.lineBreakMode = .byTruncatingTail
        let blur = theme.material == "glass" && !theme.opaque && !Backdrop.usesShapes(theme)
        f.placeholderAttributedString = NSAttributedString(string: s, attributes: [.foregroundColor: blur ? theme.text.withAlphaComponent(0.28) : .placeholderTextColor, .font: f.font ?? .systemFont(ofSize: NSFont.systemFontSize), .paragraphStyle: p])
    }

    /// Opening an app or Finder from a command moves the keyboard away before the tile's press has finished; the panel then closes when it has.
    func windowDidResignKey(_ notification: Notification) {
        guard !previewing && !staysOpen && !pulsing && !draggingOut && !quickLook.isActive else { return }
        // Quick Look hands the keys back a moment after it closes, and that handover reaches here as a resign; the launcher closes only if it stays without them.
        if quickLook.endedRecently {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, !self.panel.isKeyWindow, !self.quickLook.isActive else { return }
                self.hide()
            }
            return
        }
        hide()
    }

    /// A theme picked in Settings shows on the open panel, so its crossfade can be watched; the panel does not take focus from Settings.
    func preview(_ t: Theme, beside settings: NSRect?) {
        if panel.isVisible && !hiding { pendingTheme = nil; apply(t); return }
        previewing = true
        show(takeKey: false, beside: settings)
        pendingTheme = t
        DispatchQueue.main.asyncAfter(deadline: .now() + (animates ? 0.25 : 0)) { [weak self] in
            MainActor.assumeIsolated { self?.applyPending() }
        }
    }

    /// The newest picked theme must reach the panel whatever ends the preview first: the timer, Settings closing or the shortcut.
    private func applyPending() {
        guard let t = pendingTheme else { return }
        pendingTheme = nil
        apply(t)
    }

    /// To the right of `r`, else to its left, else above or below it; never over it, so the theme picker stays clickable.
    private func placeBeside(_ r: NSRect, in f: NSRect) {
        let w = drawnFrame.width, h = drawnFrame.height, gap: CGFloat = 12
        var x = r.maxX + gap
        var top = min(r.maxY, f.maxY)
        if x + w > f.maxX { x = r.minX - gap - w }
        if x < f.minX {
            x = min(max(r.minX, f.minX), f.maxX - w)
            top = r.maxY + gap + h <= f.maxY ? r.maxY + gap + h : r.minY - gap
        }
        setDrawnTopLeft(NSPoint(x: x, y: top))
    }

    /// What the panel draws: the window less the clear margin its glass shadows live in. Placement, gaps and overlap checks use this, never the window.
    var drawnFrame: NSRect { panel.frame.insetBy(dx: windowMargin, dy: windowMargin) }
    /// The margin the window's current frame was sized with; `backdrop.margin` changes first when the theme does.
    private var windowMargin: CGFloat = 0

    private func setDrawnTopLeft(_ p: NSPoint) {
        panel.setFrameTopLeftPoint(NSPoint(x: p.x - windowMargin, y: p.y + windowMargin))
    }

    /// Settings closed or lost focus: the preview panel goes away.
    func endPreview() {
        applyPending()
        guard previewing else { return }
        previewing = false
        hide()
    }

    /// Re-runs the current query, for example after the app list changed.
    /// The highlight stays on the same item, since the index can change while someone is choosing; a folder being browsed is read again off the main thread.
    func reload() {
        guard isVisible else { return }
        if !levels.isEmpty {
            readListing(keeping: results.indices.contains(sel) ? results[sel].path : nil, reload: true)
            return
        }
        update(query: field.stringValue, keeping: results.indices.contains(sel) ? results[sel].path : nil)
    }

    // MARK: state

    /// Core results show at once; plugin results are appended when they arrive, never holding the list up.
    /// `waitForPlugins` makes that arrival synchronous, for snapshots.
    func update(query: String, waitForPlugins: Bool = false, keeping: String? = nil) {
        let t0 = DispatchTime.now().uptimeNanoseconds
        defer { if !waitForPlugins { Metrics.shared.record(.key, since: t0) } }
        self.keeping = keeping
        generation += 1
        let gen = generation
        latest.set(gen)
        // A file search still running for the previous text stops at its next check instead of finishing a list nobody reads.
        core.cancelSearch()
        pendingAnswers = 0
        scroll = 0
        fallbackIdx = 0
        pluginHits = []
        if query.isEmpty { resetReveal() }
        switch mode {
        case .text: updateText(query, generation: gen, waitForPlugins: waitForPlugins); return
        case .emoji: emojiItems = EmojiCatalog.search(query, dir: leaderDir); emojiSel = 0; refresh(); return
        case .leader: refresh(); return
        case .clipboard: loadClipboard(query: query, keeping: keeping); refresh(); return
        case .search: break
        }
        if let dir = levels.last?.dir {
            // Until the folder is read the rows stay as they are, and nothing says the folder is empty.
            if browseReady {
                coreHits = core.browse(dir, query: query)
                results = coreHits
                sel = keeping == nil ? 0 : selection(in: results)
                refresh()
            }
            return
        }
        guard !query.isEmpty else {
            coreHits = suggestions()
            results = coreHits
            sel = 0
            refresh()
            return
        }
        if waitForPlugins {
            coreHits = withProxies(shape(core.searchAll(query)), query)
            results = coreHits
            sel = selection(in: results)
            refresh()
            append(plugins.search(query), generation: gen)
            return
        }
        // Apps answer now; the file search and the plugins join when they are done. File rows already on screen that still match stay until
        // then, so a name no app matches does not empty the list and shrink the panel between two keys.
        let apps = core.search(query)
        let appPaths = Set(apps.map(\.path))
        coreHits = withProxies(shape(apps + coreHits.filter { $0.kind != "app" && !$0.isProxy && !appPaths.contains($0.path) && ActionFilter.matches(query, $0.name) }), query)
        results = coreHits
        sel = selection(in: results)
        pendingAnswers = 2
        refresh()
        let core = self.core
        let plugins = self.plugins
        let latest = self.latest
        fileQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let hits = core.searchAll(query)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.appendFiles(hits, generation: gen) } }
        }
        pluginQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let answer = plugins.search(query)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(answer, generation: gen) } }
        }
    }

    /// Text mode: currency, time zones and text changes answer at once; sums and units come from the plugins a moment later.
    private func updateText(_ query: String, generation gen: Int, waitForPlugins: Bool) {
        let q = query.trimmingCharacters(in: .whitespaces)
        coreHits = q.isEmpty ? [] : TextEngine.quick(q).map { Hit(name: $0.title, path: "", score: 0, reason: "text", subtitle: $0.detail, copy: $0.copy) }
        results = coreHits
        sel = 0
        textAlsoSel = nil
        textAlso = results.first.map { TextEngine.alsoUnderstood(for: $0) } ?? []
        guard !q.isEmpty else { refresh(); return }
        if waitForPlugins {
            refresh()
            append(plugins.search(q), generation: gen)
            return
        }
        pendingAnswers = 1
        refresh()
        let plugins = self.plugins
        let latest = self.latest
        pluginQueue.async { [weak self] in
            guard latest.get() == gen else { return }
            let answer = plugins.search(q)
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.append(answer, generation: gen) } }
        }
    }

    /// Proxy objects whose name the typed words start come after the apps and files.
    private func withProxies(_ hits: [Hit], _ query: String) -> [Hit] {
        hits.filter { !$0.isProxy } + ProxyObject.matching(query).map(\.hit)
    }

    private func selection(in list: [Hit]) -> Int {
        keeping.flatMap { p in list.firstIndex { $0.path == p } } ?? 0
    }

    /// The file search answered: its list replaces the apps-only one, and the highlight stays on the row the person moved to.
    private func appendFiles(_ hits: [Hit], generation gen: Int) {
        guard gen == generation else { return }
        pendingAnswers -= 1
        let keep = (sel > 0 && results.indices.contains(sel) ? results[sel].path : nil) ?? keeping
        coreHits = withProxies(shape(hits), words)
        results = coreHits + pluginHits
        sel = keep.flatMap { p in results.firstIndex { $0.path == p } } ?? 0
        refresh()
    }

    private func append(_ answer: PluginAnswer, generation gen: Int) {
        // A plugin turned off by a superseded search must still be reported, but its rows are stale.
        pluginWarnings.append(contentsOf: answer.warnings)
        let current = gen == generation
        let wasPending = current && pendingAnswers > 0
        if current { pendingAnswers = max(pendingAnswers - 1, 0) }
        guard current && !answer.hits.isEmpty || !answer.warnings.isEmpty || wasPending && results.isEmpty else { return }
        if current {
            // Text mode shows the sum and unit answers as its own rows; the emoji plugin belongs to Search.
            pluginHits = mode == .text
                ? answer.hits.filter { $0.subtitle?.hasPrefix("Emoji") != true }.map { Hit(name: $0.name, path: "", score: 0, reason: "text", subtitle: $0.subtitle, copy: $0.copy) }
                : answer.hits
            results = coreHits + pluginHits
            if mode == .text { textAlso = results.first.map { TextEngine.alsoUnderstood(for: $0) } ?? [] }
        }
        refresh()
    }

    /// Apps show their own icon. Files and folders show their type's icon, one per extension, so a long list of results stays light.
    /// An icon that is not cached yet comes back as a blank of the same size and arrives through `iconsArrived`.
    private func icon(_ h: Hit) -> (image: NSImage, key: String) {
        let key: String
        let render: IconCache.Render
        switch h.kind {
        case "file":
            let ext = (h.path as NSString).pathExtension.lowercased()
            key = "ext:" + ext
            render = { IconCache.small(NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data)) }
        case "folder":
            key = "folder"
            render = { IconCache.small(NSWorkspace.shared.icon(for: .folder)) }
        default:
            let path = h.path
            key = path
            render = { IconCache.small(NSWorkspace.shared.icon(forFile: path)) }
        }
        return (icons.icon(key, render: render), key)
    }

    /// The icon of the app or file at `path`, for the Open with list and its Target tile.
    private func pathIcon(_ path: String) -> (image: NSImage, key: String) {
        (icons.icon(path) { IconCache.small(NSWorkspace.shared.icon(forFile: path)) }, path)
    }

    /// Puts icons that finished loading into the rows and tiles that asked for them; nothing else in the panel is redrawn.
    private func iconsArrived(_ keys: Set<String>) {
        for case let r as RowView in listStack.arrangedSubviews {
            if let k = r.iconKey, keys.contains(k), let i = icons.image(k) { r.setIcon(i) }
        }
        for (pane, key) in zip(panes, tileIconKeys) {
            if let key, keys.contains(key), let i = icons.image(key) { pane.swapIcon(i) }
        }
    }

    private var subject: String { field.stringValue }
    private var subjectHint: String { field.placeholderAttributedString?.string ?? "" }
    /// Search with a query typed and the pause not over: the panes show, the list waits. Folders, aliases and the empty-result rows are never held.
    private var listHeld: Bool { mode == .search && listPause > 0 && !listRevealed && !field.stringValue.isEmpty && levels.isEmpty && pendingAlias == nil }

    /// Draws the list now (↓, ↑, Tab, or the pause ending) and keeps it drawn for the rest of this query session.
    private func revealList() {
        revealToken += 1
        guard !listRevealed else { return }
        listRevealed = true
        // No results is never held, so its rows may already be on screen when the pause ends. Fading them in from 0 would blink them out, and
        // refreshing without animation would snap a tray glide still running; only a list the pause kept hidden fades in.
        let drawn = listWasShown
        refresh(animated: drawn)
        if panel.isVisible && listPause > 0 && !drawn { fadeListIn() }
    }

    /// Restarts the wait after a key; the list appears `listPause` after the last one.
    private func scheduleReveal() {
        revealToken += 1
        guard listHeld else { return }
        let mine = revealToken
        DispatchQueue.main.asyncAfter(deadline: .now() + listPause) { [weak self] in
            MainActor.assumeIsolated { if let self, self.revealToken == mine { self.revealList() } }
        }
    }

    private func resetReveal() { revealToken += 1; listRevealed = false }

    /// The list settles in over 90 ms; Reduce Motion and snapshots draw it at once.
    private func fadeListIn() {
        guard moves else { return }
        for v in [listStack as NSView] + (listHost.map { [$0] } ?? []) {
            v.wantsLayer = true
            guard let layer = v.layer else { continue }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.09
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(fade, forKey: "reveal")
        }
    }

    private func refresh(animated: Bool = true) {
        let hasQuery = !field.stringValue.isEmpty
        let browsing = !levels.isEmpty
        let leading = mode == .leader || mode == .emoji || mode == .clipboard
        let hit = !leading && (hasQuery || browsing) && results.indices.contains(sel) ? results[sel] : nil
        if let h = hit, h.isProxy { loadProxy(h) }
        let collecting = self.collecting
        let items = subjectItems
        let pluginHit = hit?.isPlugin == true && !collecting
        let clipHasEntry = mode == .clipboard && confirming == nil && !results.isEmpty
        let emojiHasEntry = mode == .emoji && emojiItems.indices.contains(emojiSel)
        let actionVisible = (hit != nil && !(collecting && items.isEmpty)) || (collecting && !items.isEmpty) || clipHasEntry || emojiHasEntry
        let acts = actionList(for: pluginHit ? nil : hit)
        actionIdx = max(0, min(actionIdx, acts.count - 1))
        // A filter that matches nothing leaves no action; the tile then says so and Return does nothing.
        let row = acts.indices.contains(actionIdx) ? acts[actionIdx] : ActionRow(act: .open, title: "No action", keys: nil, symbol: "magnifyingglass", group: nil)
        let act = row.act
        let targetVisible = hit != nil && !pluginHit && Self.needsTarget(act)
        if focus == 2 && !targetVisible { focus = actionVisible ? 1 : 0 }
        if focus == 1 && hit == nil && !collecting { focus = 0 }
        if focus == 1 && collecting && items.isEmpty { focus = 0 }
        if (hit == nil && !collecting) || pluginHit {
            menu = nil
            // A clipboard entry is asked about while no item Action tile shows.
            if case .clip = confirming {} else { confirming = nil }
        }
        if act == .openWith, let h = hit, openWithPath != h.path { loadOpenWith(h) }
        tileIconKeys = [nil, nil, nil]
        panes[0].setWidth(subjectWidth)
        switch mode {
        case .text:
            let primary = hit.map { $0.name.hasPrefix("= ") ? String($0.name.dropFirst(2)) : $0.name }
            panes[0].setTextMode(query: subject, hint: subjectHint, answer: primary, detail: hit?.subtitle)
        case .leader:
            let g = leaderCurrentGroup
            let sub = leaderPath.isEmpty ? "Press a key" : leaderPath.map(String.init).joined(separator: " › ")
            panes[0].set(icon: nil, text: g.map { $0.label + "…" } ?? "Leader", subline: sub, showsField: false, symbol: "keyboard")
        case .clipboard:
            panes[0].set(icon: nil, text: history == nil ? "" : "\(history!.entries.count) copied", query: subject, hint: subjectHint, showsField: true, symbol: "doc.on.clipboard")
        case .emoji:
            panes[0].setEmojiTile(glyph: emojiHasEntry ? emojiItems[emojiSel].glyph : nil, query: subject, hint: subjectHint)
        default:
            if collecting {
                // A set: held items with the one under the cursor, or a proxy object that has not answered yet.
                let proxy = hit?.isProxy == true ? ProxyObject(path: hit!.path) : nil
                let text = items.count > 1 || (!held.isEmpty && !items.isEmpty) ? Chain.items(items.count) : items.first?.name ?? proxy?.title ?? ""
                let single = items.count == 1 && held.isEmpty && proxy == nil ? items.first.map { icon($0) } : nil
                tileIconKeys[0] = single?.key
                panes[0].set(icon: single?.image, text: text, query: subject, hint: subjectHint, showsField: true, symbol: single != nil ? nil : items.count > 1 ? "square.on.square" : proxy?.symbol ?? "square.on.square")
            } else {
                let subjectIcon = pluginHit ? nil : hit.map { icon($0) }
                tileIconKeys[0] = subjectIcon?.key
                panes[0].set(icon: subjectIcon?.image, text: hit?.name ?? "", query: subject, hint: subjectHint, showsField: true, symbol: pluginHit ? "puzzlepiece.extension" : hit == nil ? "magnifyingglass" : nil)
            }
        }
        // Quit and Move to Trash turn the Action tile and its ring red from the moment they are chosen, and while they wait for a second Return.
        var waiting = false
        switch confirming { case .quit, .trash: waiting = true; default: break }
        tileRed = (hit != nil || collecting) && !pluginHit && row.destructive && (focus == 1 || waiting)
        if clipHasEntry {
            panes[1].set(icon: nil, text: "Paste", subline: "↵", showsField: false, symbol: "arrow.up.forward")
        } else if emojiHasEntry {
            panes[1].set(icon: nil, text: "Copy", subline: "↵", showsField: false, symbol: "doc.on.doc")
        } else {
            panes[1].set(icon: nil, text: pluginHit ? (hit?.copy == nil ? "—" : "Copy") : acts.isEmpty ? "No match" : row.title, query: actionField.stringValue,
                         hint: focus == 1 ? "type to filter" : (row.keys.map { mode == .text ? $0 : $0 + " to run" } ?? ""), showsField: !pluginHit, symbol: pluginHit ? "doc.on.doc" : acts.isEmpty ? "magnifyingglass" : row.symbol)
        }
        switch act {
        case .openWith where targetVisible && openWithApps.indices.contains(owIdx):
            let targetIcon = pathIcon(openWithApps[owIdx].path)
            tileIconKeys[2] = targetIcon.key
            panes[2].set(icon: targetIcon.image, text: Self.appName(openWithApps[owIdx]), showsField: false)
        case .openWith where targetVisible:
            panes[2].set(icon: nil, text: "No app", showsField: false, symbol: "questionmark.app")
        default:
            panes[2].set(icon: nil, text: "Alias", query: aliasField.stringValue, hint: "↵ to save", showsField: true, symbol: "character.cursor.ibeam", underlines: false)
        }
        // Action leaves with its result, so it returns with the default action, never a leftover choice.
        if hit == nil && !collecting { actionIdx = 0 }
        let shown = [true, actionVisible, targetVisible]
        shownTiles = shown.filter { $0 }.count
        panes[0].setChip(mode.title, color: Shell.color(mode, theme))
        let animateIn = moves && panel.isVisible
        for (p, on) in zip(panes, shown) where p.isHidden == on {
            p.isHidden = !on
            if on && animateIn { p.slideIn() }
        }

        hover.isHidden = true
        for v in listStack.arrangedSubviews {
            v.removeFromSuperview()
            if let r = v as? RowView { shelve(r) }
        }
        var selectedRow: RowView?
        func add(icon: NSImage? = nil, iconKey: String? = nil, leadingKeycap: String? = nil, title: String, badge: String? = nil, trailing: String? = nil, keycap: Bool = false, keys: [String] = [], danger: Bool = false, action: Bool = false, query: String = "", indices: [Int] = [], twoLines: Bool = false, selected: Bool, role: MouseRole? = nil) {
            let structure = RowView.structure(icon: icon, leadingKeycap: leadingKeycap, badge: badge, trailing: trailing, keycap: keycap, keys: keys, danger: danger, action: action, query: query, indices: indices, twoLines: twoLines, selected: selected)
            let row: RowView
            if let spare = rowPool[structure]?.popLast() {
                spare.recycle(title: title, badge: badge, trailing: trailing, icon: icon, iconKey: iconKey, query: query, indices: indices)
                row = spare
            } else {
                row = RowView(theme: theme, icon: icon, iconKey: iconKey, leadingKeycap: leadingKeycap, title: title, badge: badge, trailing: trailing, keycap: keycap, keys: keys, danger: danger, action: action, query: query, indices: indices, twoLines: twoLines, selected: selected)
            }
            row.mouseRole = role
            listStack.addArrangedSubview(row)
            if selected { selectedRow = row }
        }
        /// A line of small text above the rows: the count, the trail, a warning.
        func note(_ text: String, color: NSColor, wraps: Bool = false, weight: NSFont.Weight = .regular, head: Bool = false) {
            let c = CaptionView(text, theme: theme, color: color, wraps: wraps, weight: weight, head: head, width: listWidth - 28)
            listStack.addArrangedSubview(c)
        }
        let warning = confirming != nil ? "" : ([themeWarning] + pluginWarnings.suffix(3).map { Optional($0) }).compactMap { $0 }.joined(separator: "\n")
        if !warning.isEmpty, focus != 1 {
            note(warning, color: theme.accent, wraps: true)
        }
        // The result list drops under the active pane; with the action pane focused it lists actions.
        if confirming != nil {
            // The strip takes the list's place until Return or Esc.
        } else if mode == .leader {
            listStack.addArrangedSubview(BreadcrumbView(parts: ["Leader"] + leaderPath.map { String($0) }, theme: theme, folder: false, width: listWidth))
            let level = leaderLevel
            if !leaderProblems.isEmpty {
                note(leaderProblems.prefix(2).joined(separator: "\n") + " Edit leader.txt in the data folder.", color: theme.accent, wraps: true)
            }
            if level.isEmpty { add(title: "No leader keys. Add some to leader.txt.", selected: false) }
            for n in level { add(leadingKeycap: String(n.key), title: n.label, badge: n.subtitle, trailing: n.isGroup ? RowView.groupChevron : nil, twoLines: true, selected: false, role: .leader(n.key)) }
        } else if mode == .emoji {
            let head = !hasQuery ? "Frequently used" : emojiItems.isEmpty ? "No emoji for “\(field.stringValue)”" : "\(emojiItems.count) \(emojiItems.count == 1 ? "emoji" : "emojis") · “\(field.stringValue)”"
            note(head, color: theme.secondary)
            if !emojiItems.isEmpty {
                emojiGrid.set(emojiItems, selected: emojiSel)
                listStack.addArrangedSubview(emojiGrid)
            }
        } else if recording {
            note("Press the shortcut for “\(recordingFor?.name ?? "")” (it needs ⌘, ⌃ or ⌥). Esc cancels.", color: theme.text, wraps: true)
        } else if focus == 1 && pluginHit {
            add(title: "Copy", selected: true)
        } else if focus == 1 {
            if collecting { note("Actions for \(Chain.items(items.count))", color: theme.secondary) }
            else if let h = hit, !h.isText { note("Actions for “\(h.name)”", color: theme.secondary) }
            if acts.isEmpty { note("No actions match “\(actionFilter)”", color: theme.secondary) }
            var last: Group?
            for (i, a) in acts.enumerated() {
                if let g = a.group, g != last {
                    listStack.addArrangedSubview(SectionView(g == .suggested ? "Suggested" : g == .item ? (collecting ? "These items" : hit?.name ?? "This item") : "Can’t be undone", theme: theme, danger: g == .danger))
                }
                last = a.group
                let glyph = NSImage(systemSymbolName: a.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
                add(icon: glyph, title: a.title, keys: a.keys.map(KeycapStack.split) ?? [], danger: a.destructive, action: true, query: actionFilter, selected: i == actionIdx, role: .action(i))
            }
        } else if focus == 2 && act == .openWith {
            if let h = hit { note("Open “\(h.name)” with", color: theme.secondary) }
            for (i, u) in openWithApps.enumerated() {
                let appIcon = pathIcon(u.path)
                add(icon: appIcon.image, iconKey: appIcon.key, title: Self.appName(u), badge: i == 0 ? "Default for this file" : Self.shortPath(u.path), twoLines: true, selected: i == owIdx, role: .openWith(i))
            }
            if openWithApps.isEmpty { add(title: "No app can open this file", selected: false) }
        } else if focus == 2 && act == .alias, hit != nil {
            let typed = aliasField.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
            listStack.addArrangedSubview(CenteredHint(theme: theme, lines: [typed.isEmpty ? "Type the word that should open this item." : "Typing “\(typed)” in Search will open this item first.", "↵ saves · esc goes back to the action"], width: listWidth - 28))
        } else {
            func caption(_ text: String, wraps: Bool = false, head: Bool = false) { note(text, color: theme.secondary, wraps: wraps, head: head) }
            if !held.isEmpty {
                let names = held.items.map(\.name).joined(separator: ", ")
                caption("Holding \(Chain.items(held.count)) · \(names)")
            }
            func emptyState(_ title: String, _ detail: String, symbol: String = "magnifyingglass") {
                listStack.addArrangedSubview(EmptyStateView(theme: theme, symbol: symbol, title: title, detail: detail, width: listWidth - 28))
            }
            if mode == .clipboard {
                let status = history?.access ?? .off
                let notice: String? = switch status {
                case .off: "Clipboard history is off. Turn it on in Settings › Clipboard."
                case .waiting: "Waiting for you to allow Qwerky under Privacy & Security › Paste from Other Apps."
                case .denied: "macOS is blocking Qwerky from reading the clipboard. Change it under Privacy & Security › Paste from Other Apps."
                case .ok: nil
                }
                if let notice { caption(notice, wraps: true) }
                else if results.isEmpty {
                    if hasQuery { emptyState("No results", "Nothing copied matches “\(field.stringValue)”") }
                    else { caption("Nothing copied yet. What you copy appears here.", wraps: true) }
                } else {
                    caption(hasQuery ? "\(results.count) \(results.count == 1 ? "result" : "results") · “\(field.stringValue)”" : "\(results.count) \(results.count == 1 ? "copy" : "copies") · newest first")
                }
            } else if browsing {
                let parts = trailParts()
                if parts.isEmpty { caption(trail(), head: true) } else { listStack.addArrangedSubview(BreadcrumbView(parts: parts, theme: theme, folder: true, width: listWidth)) }
            } else if let a = pendingAlias {
                caption("Alias “\(a)” · choose what it opens")
            } else if !hasQuery && !results.isEmpty {
                caption("Suggestions · by use")
            } else if mode == .search && hasQuery && !results.isEmpty && !listHeld {
                caption("\(results.count) \(results.count == 1 ? "result" : "results") · “\(field.stringValue)”")
            } else if mode == .text && !hasQuery {
                caption("12*3 · 5 km to mi · 100 usd to eur · time in tokyo · 3pm london to tokyo", wraps: true)
            }
            if mode == .text && results.isEmpty && hasQuery && pendingAnswers == 0 {
                caption("No answer for “\(field.stringValue)”")
            } else if mode == .text && !results.isEmpty {
                if !textAlso.isEmpty {
                    caption("Also understood")
                    for (i, alt) in textAlso.enumerated() {
                        let glyph = NSImage(systemSymbolName: alt.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
                        glyph?.isTemplate = true
                        add(icon: glyph, title: alt.label, trailing: alt.value, selected: textAlsoSel == i, role: .textAlt(i))
                    }
                }
            } else if mode != .clipboard && results.isEmpty && !browsing && hasQuery && pendingAnswers > 0 {
                // The searches have not answered yet. A blank line keeps the list's surface drawn at the height the caption will have,
                // instead of hiding it for the frame or two before "Nothing found" appears.
                caption(" ")
            } else if mode != .clipboard && results.isEmpty && (browsing && browseReady || !browsing && hasQuery && pendingAnswers == 0) {
                if browsing {
                    if hasQuery { emptyState("No results", "Nothing in this folder matches “\(field.stringValue)”", symbol: "folder") }
                    else { emptyState("Empty folder", "Nothing inside to show", symbol: "folder") }
                } else {
                    emptyState("No results", "Nothing matches “\(field.stringValue)”")
                }
                let rows = fallbackRows
                fallbackIdx = min(fallbackIdx, max(rows.count - 1, 0))
                if !rows.isEmpty {
                    note("USE “\(words)” WITH", color: theme.secondary, weight: .semibold)
                    for (i, f) in rows.enumerated() {
                        add(icon: Self.fallbackIcon(f), title: f.title(words), trailing: i == fallbackIdx ? "↵" : nil, keycap: true, selected: i == fallbackIdx, role: .fallback(i))
                    }
                }
            }
            // Every row is in the list; the surface shows eight and the rest scroll.
            if mode != .text {
                for (i, h) in results.enumerated() where !listHeld {
                    if h.isClip {
                        let thumb = clipEntry(h).flatMap { history?.thumbPath($0) }.flatMap { Self.picture($0) }
                        // Every row has an icon, so titles line up: the thumbnail of a picture, a symbol for text and a link.
                        let symbol = clipEntry(h).map { ClipboardHistory.kind($0) == "link" ? "link" : "doc.text" } ?? "doc.text"
                        add(icon: thumb ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil), title: h.name, badge: h.subtitle, twoLines: true, selected: i == sel, role: .result(i))
                        continue
                    }
                    if h.isPlugin {
                        add(title: h.name, badge: h.subtitle, selected: i == sel, role: .result(i))
                        continue
                    }
                    if h.isProxy {
                        let state = proxyCache[h.path].map { $0.isEmpty ? "nothing found" : $0.count == 1 ? $0[0].name : Chain.items($0.count) } ?? "reading…"
                        let glyph = ProxyObject(path: h.path).flatMap { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) }
                        add(icon: glyph, title: h.name, badge: "Proxy object · \(state)", twoLines: true, selected: i == sel, role: .result(i))
                        continue
                    }
                    let trailText = h.reason == "alias" ? "alias \(field.stringValue.trimmingCharacters(in: .whitespaces))" : h.isFolder ? RowView.groupChevron : nil
                    let resultIcon = icon(h)
                    add(icon: resultIcon.image, iconKey: resultIcon.key, title: h.name, badge: badge(h, browsing: browsing), trailing: trailText,
                        query: browsing ? field.stringValue : field.stringValue.trimmingCharacters(in: .whitespaces), indices: h.indices ?? [], twoLines: true, selected: i == sel, role: .result(i))
                }
            }
        }
        let previewEntry = confirming == nil && mode == .clipboard && results.indices.contains(sel) ? clipEntry(results[sel]) : nil
        fillPreview(previewEntry)
        let hasRows = !listStack.arrangedSubviews.isEmpty
        // Full-width rows by constraint: an NSStackView has no width alignment for a vertical stack.
        let inner = listStack.edgeInsets.left + listStack.edgeInsets.right
        for v in listStack.arrangedSubviews { v.widthAnchor.constraint(equalTo: listStack.widthAnchor, constant: -inner).isActive = true }
        listStack.edgeInsets.top = (listStack.arrangedSubviews.first is CaptionView || listStack.arrangedSubviews.first is BreadcrumbView) ? 0 : Shell.listPadBottom
        setTrayWidth(trayWidth, animated: animated && moves && panel.isVisible && max(trayWidth, listWidth) >= (trayWidthC?.constant ?? 0))
        trayHeightC?.constant = trayHeight
        listWidthC?.constant = listWidth
        listHost?.isHidden = !hasRows
        setShown(previewHost, previewEntry != nil, slide: CGPoint(x: -10, y: 0), duration: Shell.sideDuration)
        if let c = confirming { fillStrip(c) }
        setShown(stripHost, confirming != nil, slide: CGPoint(x: 0, y: 8), duration: Shell.stripDuration)
        if let extra = extraSide {
            side.set(name: extra.title, lines: extra.lines, selected: -1, theme: theme, mode: mode)
        } else if let rows = menu, let h = hit {
            side.set(name: h.name, lines: rows.map { SidePanelView.Line(symbol: $0.symbol, title: $0.title, value: $0.value, danger: $0.danger, separated: $0.separated) }, selected: menuIdx, theme: theme, mode: mode)
        }
        let sideOn = extraSide != nil || (menu != nil && hit != nil)
        setShown(sideHost, sideOn, slide: CGPoint(x: -10, y: 0), duration: Shell.sideDuration)
        listStack.layoutSubtreeIfNeeded()
        // The surface shows at most eight rows; a longer list scrolls inside it, and the window keeps today's height.
        let contentH = hasRows ? listStack.fittingSize.height : 0
        let listH = hasRows ? min(contentH, Shell.listMaxHeight) : 0
        let previewH = previewEntry == nil ? 0 : previewStack.fittingSize.height + 24
        let grows = animated && moves && panel.isVisible
        setListHeight(listH, animated: grows, appearing: hasRows && !listWasShown)
        listWasShown = hasRows

        var f = panel.frame
        let top = f.maxY - windowMargin, mid = f.midX
        let m2 = 2 * backdrop.margin
        windowMargin = backdrop.margin
        f.size.height = trayHeight + Shell.listGap + max(Shell.listMaxHeight, listH, previewH) + m2
        // A side panel (⌘K or Clipboard Preview) hangs off the list's right edge; the window grows symmetrically so the tray and list stay centred.
        // Mode buttons do the same, so a pointer move does not shove the tray sideways.
        let sideW = sideOn ? (Shell.sideWidth + Shell.sideGap) : previewEntry != nil ? (Shell.previewWidth + Shell.sideGap) : 0
        let barExtra: CGFloat = modeButtonsShown ? ModeBar.barWidth + 8 : 0
        f.size.width = max(trayWidth, listWidth) + m2 + 2 * sideW + 2 * barExtra
        f.origin = NSPoint(x: mid - f.width / 2, y: top + windowMargin - f.height)
        let chosen = selectedRow
        // The window takes its new size at once; only the tray's width, the list's own surface and the ring glide.
        panel.setFrame(f, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        backdrop.pivot = CGPoint(x: backdrop.bounds.midX, y: backdrop.bounds.maxY - backdrop.margin - trayHeight / 2)
        paintRing(animated: ringGlides && moves && panel.isVisible)
        ringGlides = false
        for (i, p) in panes.enumerated() {
            p.setFocused(i == focus)
            p.mouseRole = .tile(i)
        }
        panes[0].setChipHovered(false)
        modeBar.apply(theme, current: mode)
        modeBarHost?.isHidden = !modeButtonsShown
        moveHighlight(to: chosen)
        if sel != lastScrolledSel || results.count != lastScrolledCount, let chosen {
            let r = chosen.convert(chosen.bounds, to: listDoc)
            listScroll.contentView.scrollToVisible(r)
            lastScrolledSel = sel
            lastScrolledCount = results.count
        }
        highlight.layer?.backgroundColor = ((chosen?.isDanger ?? false) ? Shell.destructiveFill(theme) : Shell.rowFill(mode, theme)).cgColor
        // The ⌘K filter holds the keyboard only while the side panel shows; when it goes, the typing returns to the tile that had it.
        // Hiding the panel above has already taken the keyboard from its filter, so the flag, not the field editor, says it was held.
        if menu == nil, sideHoldsKeys { sideHoldsKeys = false; panel.makeFirstResponder(focus == 2 ? aliasField : focus == 1 ? actionField : field) }
    }

    /// Shows or hides one of the surfaces that come and go (the confirmation strip, the ⌘K panel); a first showing slides in from `slide` while fading.
    private func setShown(_ host: NSView?, _ on: Bool, slide: CGPoint, duration: CFTimeInterval) {
        guard let host else { return }
        let was = !host.isHidden
        host.isHidden = !on
        guard on, !was, animates, !Motion.off, panel.isVisible, let layer = host.layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        if Motion.reduced {
            group.animations = [fade]
            group.duration = Shell.reducedDuration
            group.timingFunction = CAMediaTimingFunction(name: .linear)
        } else {
            let move = CABasicAnimation(keyPath: "transform.translation")
            move.fromValue = NSValue(size: NSSize(width: slide.x, height: slide.y))
            move.toValue = NSValue(size: .zero)
            move.isAdditive = true
            group.animations = [fade, move]
            group.duration = duration
            group.timingFunction = Shell.settleCurve
        }
        layer.add(group, forKey: "enter")
    }

    /// The strip's words for what is waiting for a second Return.
    private func fillStrip(_ c: Confirm) {
        switch c {
        case .quit(let hs):
            strip.set(title: hs.count == 1 ? "Quit \(hs[0].name)?" : "Quit \(hs.count) apps?", reason: hs.count == 1 ? quitReason(hs[0]) : "Unsaved changes may be lost", theme: theme)
        case .trash(let hs):
            strip.set(title: hs.count == 1 ? "Move \(hs[0].name) to the Trash?" : "Move \(hs.count) items to the Trash?", reason: "You can restore \(hs.count == 1 ? "it" : "them") from the Trash", theme: theme)
        case .forget(let h):
            strip.set(title: "Forget \(h.name)?", reason: "Typed shortcuts stop ranking it first. Aliases stay.", theme: theme)
        case .clip(_, let label):
            strip.set(title: "Delete \(label)?", reason: "It leaves the clipboard history for good", theme: theme)
        }
    }

    /// Narrows the tray when tiles leave (a search with nothing to act on shows the Subject tile alone) over 220 ms; it never glides wider,
    /// because a tile that arrives slides in by itself.
    private func setTrayWidth(_ w: CGFloat, animated: Bool) {
        guard let c = trayWidthC else { return }
        if animated && trayGliding && trayTarget == w { return }
        guard animated, w < c.constant - 0.5 else {
            trayGlideToken += 1
            if trayGliding { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0; c.animator().constant = w } }
            trayGliding = false
            trayTarget = nil
            c.constant = w
            return
        }
        trayGlideToken += 1
        let token = trayGlideToken
        trayGliding = true
        trayTarget = w
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Shell.trayShrinkDuration
            ctx.timingFunction = Shell.settleCurve
            ctx.allowsImplicitAnimation = true
            c.animator().constant = w
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.trayGlideToken == token else { return }
                self.trayGliding = false
                self.trayTarget = nil
            }
        })
    }

    /// Sizes the list's surface to its rows. With `animated` it grows or shrinks over 240 ms; its first rows also fade in from slightly shorter.
    private func setListHeight(_ h: CGFloat, animated: Bool, appearing: Bool) {
        guard let c = listHeightC else { return }
        guard animated, abs(c.constant - h) > 0.5 || appearing else {
            // A glide still running would carry on past this value, so it is replaced by a zero-length one.
            if listGliding { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0; c.animator().constant = h } }
            c.constant = h
            if !sheetVisible { listHost?.layer?.removeAllAnimations(); listHost?.alphaValue = 1 }
            return
        }
        if appearing { c.constant = h * 0.72 }
        listGliding = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Shell.listDuration
            ctx.timingFunction = Shell.settleCurve
            ctx.allowsImplicitAnimation = true
            c.animator().constant = h
            if appearing && !sheetVisible { listHost?.alphaValue = 0; listHost?.animator().alphaValue = 1 }
        }, completionHandler: { [weak self] in MainActor.assumeIsolated { self?.listGliding = false } })
    }

    /// The ring and its tint sit on the focused tile, in the mode's colour (a glass theme) or the theme's own accent.
    private func paintRing(animated: Bool) {
        let c = tileRed ? Shell.destructive : Shell.color(mode, theme)
        let r = Shell.tileRadius(theme)
        let x: CGFloat = focus == 0 ? Shell.inset : Shell.inset + subjectWidth + Shell.gap + CGFloat(focus - 1) * (tile + Shell.gap)
        let w: CGFloat = focus == 0 ? subjectWidth : tile
        let frame = NSRect(x: x, y: Shell.inset, width: w, height: tile)
        ringFill.layer?.backgroundColor = c.withAlphaComponent(Shell.ringFillAlpha).cgColor
        ringFill.layer?.cornerRadius = r
        ringFill.layer?.cornerCurve = .continuous
        ringLine.paint(color: c, radius: r)
        guard animated else {
            if ringGliding { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0; ringFill.animator().frame = frame; ringLine.animator().frame = frame } }
            ringFill.frame = frame; ringLine.frame = frame
            return
        }
        ringGliding = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Shell.ringDuration
            ctx.timingFunction = Shell.ringCurve
            ringFill.animator().frame = frame
            ringLine.animator().frame = frame
        } completionHandler: { [weak self] in MainActor.assumeIsolated { self?.ringGliding = false } }
    }

    /// The second line of a result: its kind, "learned" when that is why it ranks, and where it lives
    /// ("Application · /Applications", "File · ~/Downloads", "Application · “sfi” used 3×"). Inside a folder the place is the trail above, so it is left out.
    private func badge(_ h: Hit, browsing: Bool) -> String? {
        var parts: [String] = [h.kind == "file" ? "File" : h.isFolder ? "Folder" : "Application"]
        if h.reason == "learned" {
            let typed = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
            let n = typed.isEmpty ? 0 : core.uses(typed, path: h.path)
            parts.append(n > 0 ? "“\(typed)” used \(n)×" : "learned")
        }
        if !browsing && !h.path.isEmpty { parts.append(Self.shortPath((h.path as NSString).deletingLastPathComponent)) }
        return parts.joined(separator: " · ")
    }

    private static func shortPath(_ p: String) -> String { (p as NSString).abbreviatingWithTildeInPath }

    /// "Documents › Projects › launcher": path components separated by › (dropping a leading ~/ or /).
    private func trail() -> String {
        let parts = trailParts()
        return parts.isEmpty ? (levels.last.map { Self.shortPath($0.dir) } ?? "") : parts.joined(separator: " › ")
    }

    private func trailParts() -> [String] {
        guard let dir = levels.last?.dir else { return [] }
        let short = Self.shortPath(dir)
        let trimmed = short.hasPrefix("~/") ? String(short.dropFirst(2)) : short.hasPrefix("/") ? String(short.dropFirst()) : short
        let parts = trimmed.split(separator: "/").map(String.init)
        return parts.isEmpty ? [short] : parts
    }

    /// The highlight lands on the chosen row within one frame: it glides for no key, so a held arrow never trails behind.
    private func moveHighlight(to row: RowView?) {
        guard let row else { highlight.isHidden = true; highlightShown = false; return }
        highlight.isHidden = false
        highlight.frame = row.frame
        highlightShown = true
    }

    /// Drives the panel to a state without keyboard input; used by --snapshot.
    func debugState(query: String, focus: Int = 0, action: Int = 0, alias: String = "") {
        show()
        field.stringValue = query
        update(query: query, waitForPlugins: true)
        actionIdx = action
        aliasField.stringValue = alias
        self.focus = focus
        refresh()
    }

    /// Types a query through the real asynchronous path (core rows now, plugin rows when they arrive); used by --async-proof.
    func debugTypeAsync(_ query: String) {
        field.stringValue = query
        update(query: query)
    }

    /// Which panes show, the chosen action and the focused pane, for proof output.
    var debugSummary: String { "panes=" + zip(["subject", "action", "target"], panes).filter { !$0.1.isHidden }.map { $0.0 }.joined(separator: "+") + " action=\(actionNow.title) focus=\(focus) rows=\(debugRows.count) frame=\(panel.frame)" }
    /// Delivers a key to the panel window through its own event dispatch, as the system would.
    func debugKey(_ chars: String, code: UInt16, modifiers: NSEvent.ModifierFlags = []) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            if let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) { panel.sendEvent(e) }
        }
    }
    /// A modifier change as the window receives it, for the ⌘ sheet's proof.
    func debugFlags(_ flags: NSEvent.ModifierFlags) {
        if let e = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 55) { panel.sendEvent(e) }
    }
    var debugQuickLookURL: URL? { quickLook.shownURL }
    /// An arrow key as Quick Look hands it to its delegate while it has the keys.
    func debugQuickLookArrow(_ code: UInt16) -> Bool {
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return false }
        return quickLook.previewPanel(QLPreviewPanel.shared(), handle: e)
    }
    var debugSheetShown: Bool { sheetVisible && sheetHost?.isHidden == false }
    var debugSheetAlpha: CGFloat { sheetHost?.isHidden == false ? (sheetHost?.layer?.presentation()?.opacity).map { CGFloat($0) } ?? sheetHost?.alphaValue ?? 0 : 0 }
    var debugSheetText: [String] { sheet.debugText }
    var debugSheetSpoken: String { sheet.accessibilityHelp() ?? "" }
    var debugSheetLabel: String { sheet.accessibilityLabel() ?? "" }
    var debugListDrawn: Bool { listHost?.isHidden == false && listHost?.alphaValue ?? 0 > 0 }
    /// The list's opacity on screen this moment, mid-fade included (the surface's opacity times its rows'); 0 while it is hidden.
    var debugListOpacity: Float {
        guard let host = listHost, !host.isHidden else { return 0 }
        return [host, listStack].reduce(1) { $0 * ($1.layer.map { $0.presentation()?.opacity ?? $0.opacity } ?? Float($1.alphaValue)) }
    }
    var debugMode: Mode { mode }
    /// The Subject tile's edge and whether its content fits inside it, for the tile-size proof.
    var debugTile: (edge: CGFloat, fits: Bool) { (panes[0].frame.width, panes[0].frame.height == panes[0].frame.width && panes[0].debugFits) }
    var debugDrawn: NSRect { drawnFrame }
    var debugPlaceholder: String { field.placeholderAttributedString?.string ?? "" }
    /// The tray's width now (it glides to the Subject tile's width when nothing matches) and the fallback row Return would run.
    var debugTrayWidth: CGFloat { trayWidthC?.constant ?? 0 }
    var debugFallback: Fallback? { fallbackRows.indices.contains(fallbackIdx) ? fallbackRows[fallbackIdx] : nil }
    var debugListHidden: Bool { listHost?.isHidden == true }
    var debugEmoji: (count: Int, selected: String) { (emojiItems.count, emojiItems.indices.contains(emojiSel) ? emojiItems[emojiSel].name : "") }
    var debugTrail: String { leaderTrail }
    var debugSubject: String { field.stringValue }
    var debugCaretSelection: NSRange { fieldEditor?.selectedRange ?? NSRange(location: -1, length: 0) }
    var debugContentSize: CGSize { backdrop.content.frame.size }
    var debugRows: [String] { results.map { ($0.isPlugin ? "plugin: " : "core: ") + $0.name + ($0.kind.map { " [\($0)]" } ?? "") } }
    private var fieldEditor: NSTextView? { panel.fieldEditor(false, for: field) as? NSTextView }
    var debugCaret: Int { fieldEditor?.selectedRange.location ?? -1 }
    func debugSetCaret(_ n: Int) { fieldEditor?.setSelectedRange(NSRange(location: n, length: 0)) }
    var debugSelected: String { results.indices.contains(sel) ? results[sel].name : "" }
    /// Rows whose title or second line is drawn taller than one line of its font, or past the row's own bounds (the text wrapped and
    /// would overlap its neighbours), as "title: reason".
    var debugWrappedRows: [String] {
        listHost?.layoutSubtreeIfNeeded()
        var bad: [String] = []
        for case let r as RowView in listStack.arrangedSubviews {
            r.layoutSubtreeIfNeeded()
            for case let f? in [r.titleField, r.subtitleField] {
                let line = ceil(NSLayoutManager().defaultLineHeight(for: f.font ?? .systemFont(ofSize: 13)))
                let frame = f.convert(f.bounds, to: r)
                if f.attributedStringValue.size().width > f.frame.width + 1, !f.drawsEllipsis {
                    bad.append("\(r.title): \(f.stringValue.prefix(24))… is cut with no ellipsis at its end")
                }
                if f.frame.height > line + 1 || frame.minY < -0.5 || frame.maxY > r.bounds.height + 0.5 {
                    bad.append("\(r.title): \(f.stringValue.prefix(24))… is \(f.frame.height) pt tall (one line \(line)), spans \(frame.minY)…\(frame.maxY) of \(r.bounds.height)")
                }
            }
        }
        return bad
    }
    /// What the list shows, in order, for proof output: the trail or empty-state lines and the visible rows.
    var debugListWithBadges: [String] {
        listStack.arrangedSubviews.compactMap { v -> String? in
            if let f = v as? NSTextField { return f.stringValue }
            if let c = v as? CaptionView { return c.text }
            if let b = v as? BreadcrumbView { return b.text }
            if let e = v as? EmptyStateView { return e.title + " | " + e.detail }
            if let h = v as? CenteredHint { return h.lines.joined(separator: " | ") }
            if let g = v as? SectionView { return "# " + g.text }
            guard let r = v as? RowView else { return nil }
            var line = (r.leadingKeycap.map { "[\($0)] " } ?? "") + r.title
            if let b = r.badge { line += " | " + b }
            if let tr = r.trailing, !r.keycap { line += " | " + tr }
            if !r.keyCaps.isEmpty { line += " | " + r.keyCaps.joined() }
            return line
        }
    }
    /// The preview pane's copy (its text, or "[picture WxH]" as drawn) and the line saying where and when it was copied.
    var debugPreview: String {
        guard previewHost?.isHidden == false else { return "" }
        return previewStack.arrangedSubviews.dropFirst().prefix(2).map { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSImageView).map { "[picture \(Int($0.frame.width))x\(Int($0.frame.height))]" } ?? "" }.joined(separator: " | ")
    }
    var debugPreviewHeading: String { (previewStack.arrangedSubviews.first as? NSTextField)?.stringValue ?? "" }
    /// The preview's text as laid out: how many lines it takes (its height over its font's line height) and the width its lines may fill
    /// (its alignment rectangle; a label's frame adds 2 points of padding each side); zero when it shows a picture or nothing.
    var debugPreviewText: (lines: Int, width: CGFloat) {
        guard previewHost?.isHidden == false,
              let t = previewStack.arrangedSubviews.first(where: { $0.identifier?.rawValue == "clip-text" }) as? NSTextField, let font = t.font else { return (0, 0) }
        panel.contentView?.layoutSubtreeIfNeeded()
        let r = t.alignmentRect(forFrame: t.frame)
        return (Int((r.height / NSLayoutManager().defaultLineHeight(for: font)).rounded()), r.width)
    }
    /// Points between the last key row and the bottom of the preview's surface.
    var debugPreviewBottomGap: CGFloat {
        guard let host = previewHost, host.isHidden == false, let last = previewStack.arrangedSubviews.last else { return -1 }
        panel.contentView?.layoutSubtreeIfNeeded()
        return last.convert(last.bounds, to: host).minY
    }
    /// The keys listed under the preview, as "title key".
    var debugPreviewKeys: [String] {
        guard let k = previewStack.arrangedSubviews.first(where: { $0.identifier?.rawValue == "clip-keys" }) as? NSStackView else { return [] }
        return k.arrangedSubviews.map { row in
            guard let s = row as? NSStackView else { return "" }
            let title = s.arrangedSubviews.compactMap { ($0 as? NSTextField)?.stringValue }.first ?? ""
            let caps = s.arrangedSubviews.compactMap { ($0 as? KeycapStack)?.debugText }.first ?? ""
            return title + (caps.isEmpty ? "" : " " + caps)
        }
    }
    /// Preview and list frames in window coordinates, for verifying the loose side panel geometry.
    var debugPreviewFrame: NSRect? { previewHost?.isHidden == false ? previewHost.map { $0.convert($0.bounds, to: nil) } : nil }
    var debugListFrame: NSRect? { listHost?.isHidden == false ? listHost.map { $0.convert($0.bounds, to: nil) } : nil }
    /// Whether the Leader wrong-key shake animation is currently running on the tray.
    var debugShaking: Bool { trayHost?.layer?.animation(forKey: "shake") != nil }
    /// Subject tile's 36-pt Text mode answer text and font size, detail line, Subject tile title/subline, and large Emoji tile glyph.
    var debugTextAnswer: (text: String, fontSize: CGFloat)? { panes[0].debugAnswer }
    var debugTextDetail: String? { panes[0].debugDetail }
    var debugSubjectTileText: (title: String, subline: String) { (panes[0].debugName?.text ?? "", panes[0].debugQuery.text) }
    var debugEmojiTile: (glyph: String, fontSize: CGFloat)? { panes[0].debugEmojiGlyph }
    var debugSubjectTileWidth: CGFloat { panes[0].frame.width }
    var debugActionTitle: String { panes[1].debugName?.text ?? "" }
    /// Size of the first Leader row's leading keycap box, if any.
    var debugLeadingKeycapSize: CGSize? {
        panel.contentView?.layoutSubtreeIfNeeded()
        return listStack.arrangedSubviews.compactMap { ($0 as? RowView)?.leadingKeycapBox?.frame.size }.first
    }
    /// Whether every clipboard row draws its "type · age" whole.
    var debugSubtitlesWhole: Bool {
        panel.contentView?.layoutSubtreeIfNeeded()
        let fields = listStack.arrangedSubviews.compactMap { ($0 as? RowView)?.subtitleField }
        return !fields.isEmpty && fields.allSatisfy { $0.frame.width >= $0.fittingSize.width - 0.5 }
    }
    /// Points by which the chosen row's right edge passes the highlight's.
    var debugHighlightShort: CGFloat {
        guard let row = listStack.arrangedSubviews.compactMap({ $0 as? RowView }).first(where: { $0.frame.contains(CGPoint(x: highlight.frame.midX, y: highlight.frame.midY)) }) else { return .infinity }
        return row.frame.maxX - highlight.frame.maxX
    }
    /// Every visible text the panel draws in `t`'s secondary colour, every row's badge/subtitle (selected rows may take another colour),
    /// and the keycaps' letters in its text colour (the red Delete keycap is destructive red by design, not a secondary label), with its box in window coordinates.
    func debugSecondaryLabels(_ t: Theme) -> [(text: String, rect: NSRect)] {
        panel.contentView?.layoutSubtreeIfNeeded()
        func same(_ c: NSColor?, _ want: NSColor) -> Bool {
            guard let a = c?.usingColorSpace(.sRGB), let b = want.usingColorSpace(.sRGB) else { return false }
            return abs(a.redComponent - b.redComponent) < 0.002 && abs(a.greenComponent - b.greenComponent) < 0.002 && abs(a.blueComponent - b.blueComponent) < 0.002 && abs(a.alphaComponent - b.alphaComponent) < 0.002
        }
        var out: [(text: String, rect: NSRect)] = []
        func walk(_ v: NSView) {
            guard !v.isHidden, v.alphaValue > 0 else { return }
            if let f = v as? NSTextField, !f.stringValue.isEmpty,
               same(f.textColor, t.secondary) || same(f.textColor, t.text.withAlphaComponent(Shell.focusedSecondaryAlpha)) || f.identifier?.rawValue == "row-badge" || f.identifier?.rawValue == "danger" || (f.identifier?.rawValue == "keycap" && same(f.textColor, t.text)) || f.identifier?.rawValue == "keycap-selected" { out.append((f.stringValue, f.convert(f.bounds, to: nil))) }
            // The Action tile's name while it is red: its text keeps the theme's ink over the red-tinted tile.
            if let p = v as? PaneView, p === panes[1], tileRed, let n = p.debugName { out.append(n) }
            if let g = v as? EmojiGrid { let f = g.debugFoot; if !f.text.isEmpty { out.append((f.text, g.convert(f.rect, to: nil))) } }
            v.subviews.forEach(walk)
        }
        if let c = panel.contentView { walk(c) }
        return out
    }
    /// What the Subject pane shows of the query typed (the text field is not drawn): its line limit, whether it fits whole inside its frame,
    /// and whether its end, where the caret is, stays in view (either fitting whole or truncating from the head). Nil while nothing is typed.
    var debugSubjectText: (lines: Int, whole: Bool, endShown: Bool)? {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard !field.stringValue.isEmpty else { return nil }
        return panes[0].debugQueryFit
    }
    /// The Subject pane's hint while nothing is typed.
    var debugSubjectHint: String? { let q = panes[0].debugQuery; return q.isHint ? q.text : nil }
    /// Whether any pane draws a text field, and the pane captions it shows (none: the panes carry only an icon, a name and what was typed).
    var debugPaneChrome: (fieldDrawn: Bool, captions: [String]) {
        panel.contentView?.layoutSubtreeIfNeeded()
        let names = ["SUBJECT", "ACTION", "TARGET"]
        func texts(_ v: NSView) -> [String] { (v as? NSTextField).map { [$0.stringValue] } ?? [] + v.subviews.flatMap(texts) }
        return (panes.contains { $0.debugFieldDrawn }, panes.flatMap { p in texts(p).filter { names.contains($0.uppercased()) } })
    }
    var debugSubjectUnderlined: String { panes[0].debugUnderlined }
    /// The selected row's title and its box in window coordinates, while a row is selected.
    var debugSelectedTitle: (text: String, rect: NSRect)? {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard highlightShown, !highlight.isHidden,
              let row = listStack.arrangedSubviews.compactMap({ $0 as? RowView }).first(where: { $0.frame.contains(CGPoint(x: highlight.frame.midX, y: highlight.frame.midY)) }),
              let t = row.titleField, !t.stringValue.isEmpty else { return nil }
        return (t.stringValue, t.convert(t.bounds, to: nil))
    }
    /// Where the highlight is drawn right now, mid-glide included; its frame property already holds the glide's end.
    var debugSelectionDrawn: NSRect? { highlightShown && !highlight.isHidden ? highlight.layer?.presentation().map { highlight.superview?.convert($0.frame, to: nil) ?? $0.frame } : nil }
    /// The selection highlight's box in window coordinates, while it shows.
    var debugSelectionFrame: NSRect? { highlightShown && !highlight.isHidden ? highlight.convert(highlight.bounds, to: nil) : nil }
    /// True when the surfaces float inside the window with room for their own shadows and the window adds none.
    func debugNoWindowShadow() -> Bool {
        let room = backdrop.frame.width - backdrop.glassFrame.width
        return backdrop.margin == Backdrop.glassMargin && !panel.hasShadow && abs(room - 2 * Backdrop.glassMargin) < 0.5
    }
    /// Whether the content layer is crossfading between two themes; Core Animation keys a transition by its own name.
    var debugCrossfading: Bool { backdrop.layer?.animation(forKey: kCATransition) != nil }
    /// Top edge of the glass as it is on screen, from the window and the glass view, not from this controller's bookkeeping.
    var debugGlassTop: CGFloat { panel.frame.minY + backdrop.glassFrame.maxY }
    /// Whether the first clipboard row's title is cut: drawn narrower than its text.
    var debugFirstTitleCut: Bool {
        panel.contentView?.layoutSubtreeIfNeeded()
        guard let t = listStack.arrangedSubviews.compactMap({ ($0 as? RowView)?.titleField }).first else { return false }
        return t.frame.width < t.fittingSize.width - 0.5
    }
    /// The strip's words and keys while it shows, nil otherwise.
    var debugConfirm: (title: String, reason: String, foot: [String])? { confirming != nil && stripHost?.isHidden == false ? strip.debugText : nil }
    /// The ⌘K panel: its rows with their values, its box and the list's box in window coordinates, and whether the filter holds the keyboard.
    var debugSide: (rows: [(title: String, value: String)], frame: NSRect, list: NSRect, filterFocused: Bool)? {
        guard menu != nil, let host = sideHost, !host.isHidden, let list = listHost else { return nil }
        panel.contentView?.layoutSubtreeIfNeeded()
        return (side.lines, host.convert(host.bounds, to: nil), list.convert(list.bounds, to: nil), side.filter.currentEditor() != nil)
    }
    var debugStripFrame: NSRect? { stripHost?.isHidden == false ? stripHost.map { $0.convert($0.bounds, to: nil) } : nil }
    var debugTrayFrame: NSRect? { trayHost.map { $0.convert($0.bounds, to: nil) } }
    var debugConfirmOpen: Bool { confirming != nil }
    /// The ring's outline colour, as drawn.
    var debugRingColor: NSColor? { ringLine.layer?.borderColor.flatMap { NSColor(cgColor: $0) } }
    var debugActionFilter: String { actionFilter }
    var debugAliasText: String { aliasField.stringValue }
    /// Whether the third tile says "↵ to save" while the alias is empty.
    var debugAliasHint: Bool { let q = panes[2].debugQuery; return q.isHint && q.text == "↵ to save" }
    /// Whether the third tile's slide-in is running now.
    var debugTileSliding: Bool { panes[2].layer?.animation(forKey: "enter") != nil }
    /// Whether the ⌘K panel's or confirmation strip's enter animation is running now.
    var debugSideEntering: Bool { sideHost?.layer?.animation(forKey: "enter") != nil }
    var debugStripEntering: Bool { stripHost?.layer?.animation(forKey: "enter") != nil }
    /// Another app taking the keyboard, as the window hears it.
    func debugResignKey() { windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification)) }
    var debugPulsing: Bool { pulsing }
    var debugList: [String] { listStack.arrangedSubviews.compactMap { v in (v as? NSTextField)?.stringValue ?? (v as? CaptionView)?.text ?? (v as? BreadcrumbView)?.text ?? (v as? EmptyStateView)?.title ?? (v as? CenteredHint)?.lines.first ?? (v as? RowView)?.title } }

    /// The panel's alpha as the window has it now.
    var debugAlpha: CGFloat { panel.alphaValue }
    /// Where the focus ring is drawn right now (its x in the tray), and the list surface's current height, for the motion proof.
    var debugRingX: CGFloat { ringLine.layer?.presentation()?.frame.minX ?? ringLine.frame.minX }
    var debugListHeight: CGFloat { listHost?.frame.height ?? 0 }
    var debugChip: (text: String, dot: NSColor?)? { panes[0].debugChip }
    /// What is drawn for the mode now, read from the views' layers: the chip's dot, the ring's outline and the selected row's fill.
    var debugRendered: (dot: NSColor?, ring: NSColor?, row: NSColor?) {
        (panes[0].debugChip?.dot, ringLine.layer?.borderColor.flatMap { NSColor(cgColor: $0) }, highlight.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) })
    }
    var debugExpectedRowFill: NSColor { Shell.rowFill(mode, theme) }
    var debugModeColor: NSColor { Shell.color(mode, theme) }
    /// The panel face's scale as drawn right now, which a running shrink or grow shows and the model value would not.
    var debugScale: CGFloat { backdrop.layer?.presentation()?.transform.m11 ?? 1 }
    var debugWindowNumber: Int { panel.windowNumber }

    /// A capture of the window as the screen shows it; `snapshot` redraws the layers into a bitmap, which shows faded layers twice.
    func captureScreen(to path: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-l", "\(panel.windowNumber)", "-o", path]
        try? p.run(); p.waitUntilExit()
    }

    func snapshot(to path: String) {
        guard let v = panel.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        // cacheDisplay draws a hidden pane's contents at the stack's origin, over the pane beside it; a real window does not. The next
        // `debugState` fills them again.
        panes.filter { $0.isHidden }.forEach { $0.set(icon: nil, text: "", showsField: false) }
        // The same holds for a hidden surface: cacheDisplay draws it. Taking it out for the capture and building the surfaces again afterwards keeps it out of the picture.
        let hiddenHosts = [trayHost, listHost, previewHost, sheetHost, stripHost, sideHost].compactMap { $0 }.filter { $0.isHidden }
        hiddenHosts.forEach { $0.removeFromSuperview() }
        v.cacheDisplay(in: v.bounds, to: rep)
        if !hiddenHosts.isEmpty { buildSurfaces(theme); refresh(animated: false) }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// → on a folder lists its children; ← goes back to the query and row it was entered from.
    private func enterFolder() {
        guard focus == 0, results.indices.contains(sel), results[sel].isFolder else { return }
        levels.append(Level(dir: results[sel].path, backQuery: field.stringValue))
        field.stringValue = ""
        setPlaceholder(field, "filter this folder")
        readListing()
    }

    /// Reads the browsed folder off the main thread; keys then narrow it in memory. The shown rows stay until it answers.
    /// A `reload` keeps narrowing the listing already held; entering or leaving a folder waits for the new one.
    private func readListing(keeping: String? = nil, reload: Bool = false) {
        guard let dir = levels.last?.dir else { return }
        if !reload { browseReady = false }
        let core = self.core
        fileQueue.async { [weak self] in
            core.browseRead(dir)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self, self.levels.last?.dir == dir else { return }
                self.browseReady = true
                self.update(query: self.field.stringValue, keeping: keeping)
            } }
        }
    }

    /// Esc goes back one layer at a time: a confirmation, the ⌘K panel, the Action tile's typed filter, a chosen alias target, one tile
    /// (Target to Action to Subject), to the Leader root, the typed words, a folder, then any mode but Search; only then it closes the panel.
    private func stepBack() {
        if confirming != nil { confirming = nil; refresh() }
        else if menu != nil { menu = nil; refresh() }
        else if focus == 1 && !actionFilter.isEmpty { resetActionFilter(); actionIdx = 0; refresh(animated: false) }
        else if pendingAlias != nil { pendingAlias = nil; setPlaceholder(field, mode.placeholder); refresh() }
        else if focus > 0 { setFocus(focus - 1) }
        else if mode == .leader && !leaderPath.isEmpty { leaderPath.removeAll(); refresh() }
        else if !field.stringValue.isEmpty {
            field.stringValue = ""
            actionIdx = 0
            update(query: "")
            scheduleReveal()
        }
        else if !held.isEmpty { held.clear(); heldChanged(); update(query: "") }
        else if !levels.isEmpty { leaveFolder() }
        else if mode != .search { setMode(.search) }
        else { hide() }
    }

    private func leaveFolder() {
        guard let l = levels.popLast() else { return }
        field.stringValue = l.backQuery
        if levels.isEmpty { setPlaceholder(field, mode.placeholder) }
        // Setting the text leaves the caret at the start; typing and → must continue from the end.
        field.currentEditor()?.selectedRange = NSRange(location: (l.backQuery as NSString).length, length: 0)
        // The row it was entered from is found again by its path; the list may have changed meanwhile.
        if levels.isEmpty { update(query: l.backQuery, keeping: l.dir) } else { readListing(keeping: l.dir) }
    }

    private func setFocus(_ n: Int) {
        focus = n
        if n == 0 { resetActionFilter() } else { textAlsoSel = nil }
        // Words typed for an alias and left with Esc or Shift-Tab are not carried to the next item.
        if n != 2 { aliasField.stringValue = "" }
        ringGlides = true
        refresh(animated: false)
        panel.makeFirstResponder(n == 2 ? aliasField : n == 1 ? actionField : field)
    }

    private func resetActionFilter() {
        actionFilter = ""
        actionField.stringValue = ""
    }

    // MARK: modes

    /// Switches the panel to another mode with an empty field; each mode keeps nothing of the one before.
    func setMode(_ m: Mode) {
        mode = m
        resetReveal()
        highlight.layer?.backgroundColor = Shell.rowFill(m, theme).cgColor
        field.stringValue = ""
        setPlaceholder(field, m.placeholder)
        levels = []
        held.clear()
        pendingAlias = nil
        menu = nil
        confirming = nil
        resetActionFilter()
        recording = false
        focus = 0
        actionIdx = 0
        sel = 0
        leaderPath = []
        emojiSel = 0
        textAlso = []
        textAlsoSel = nil
        coreHits = suggestions()
        pluginHits = []
        results = coreHits
        if m == .leader { loadLeader() }
        update(query: "")
        panel.makeFirstResponder(m == .leader ? nil : field)
    }

    /// Clipboard mode: what was copied, pinned first, narrowed to the entries holding every word typed; the row `keeping` stays chosen.
    private func loadClipboard(query: String, keeping: String? = nil) {
        let words = query.split(separator: " ").map(String.init)
        let now = Date()
        // Entries past the retention may have aged out while nothing was copied.
        history?.prune()
        // A picture has no text to match, so only its description ("Image", its size, the app) does.
        let list = (history?.listed ?? []).filter { e in
            let hay = e.image == nil ? e.text : "Image \(e.width ?? 0) × \(e.height ?? 0) \(e.app ?? "")"
            return words.allSatisfy { hay.range(of: $0, options: .caseInsensitive) != nil }
        }
        coreHits = list.map { e in
            let parts = (e.pinned ? ["Pinned"] : []) + [ClipboardHistory.kind(e), ClipboardHistory.age(e.date, now: now)]
            let name = e.image == nil ? ClipboardHistory.preview(e.text) : "Image · \(e.width ?? 0) × \(e.height ?? 0)"
            return Hit(name: name, path: e.key, score: 0, reason: "clip", subtitle: parts.joined(separator: " · "), copy: e.image == nil ? e.text : nil)
        }
        pluginHits = []
        results = coreHits
        sel = keeping.flatMap { k in results.firstIndex { $0.path == k } } ?? 0
        scroll = 0
    }

    /// Opens the panel on the clipboard history, as the menu bar item and ⇧⌘V do.
    func showClipboard() { show(mode: .clipboard) }

    private func pinClipboard() {
        guard results.indices.contains(sel), let h = history else { return }
        let text = results[sel].path
        h.togglePin(text)
        update(query: field.stringValue, keeping: text)
    }

    /// ⌘⌫ asks first; the entry goes when Return answers the strip.
    private func deleteClipboard() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]) else { return }
        confirming = .clip(key: e.key, label: e.image == nil ? "“\(ClipboardHistory.preview(e.text).prefix(24))”" : "the picture")
        refresh()
    }

    private func performClipDelete(key: String, label: String) {
        guard let h = history else { return }
        h.delete(key)
        // The next entry takes the place, so a second ⌘⌫ deletes the one after, not the top one.
        let at = sel
        update(query: field.stringValue)
        sel = max(0, min(at, results.count - 1))
        notify("Deleted \(label) from the history", typed: "", path: key)
        refresh()
    }

    private func runClipboard() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]), let h = history else { return }
        paste(what: e.image == nil ? "“\(ClipboardHistory.preview(e.text).prefix(24))”" : "the picture") { h.put(e, on: $0) }
        h.markSeen()
    }

    /// ⌘C: puts the chosen entry back on the clipboard without pasting it.
    private func copyAgain() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]), let h = history else { return }
        h.put(e, on: pasteboard)
        h.markSeen()
        notify(e.image == nil ? "Copied “\(ClipboardHistory.preview(e.text).prefix(24))” again" : "Copied the picture again", typed: "", path: "")
        finish()
    }

    private func clipEntry(_ h: Hit) -> ClipEntry? { h.isClip ? history?.entries.first { $0.key == h.path } : nil }

    private static let pictures: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 64; return c }()
    /// A kept picture's small file, loaded once; the cache is bounded, so deleted entries do not pile up.
    private static func picture(_ path: String) -> NSImage? {
        if let c = pictures.object(forKey: path as NSString) { return c }
        guard let i = NSImage(contentsOfFile: path) else { return nil }
        pictures.setObject(i, forKey: path as NSString)
        return i
    }

    /// Fills the loose glass preview side panel for the chosen entry, sized to its own content.
    private func fillPreview(_ e: ClipEntry?) {
        previewStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let e else { return }
        let inner = Shell.previewWidth - 24
        let heading = NSTextField(labelWithString: "PREVIEW")
        heading.font = theme.font(-4, weight: .semibold)
        heading.textColor = theme.secondary
        heading.identifier = NSUserInterfaceItemIdentifier("clip-heading")
        let copied = NSTextField(labelWithString: "Copied" + (e.app.map { " in \($0)" } ?? "") + " · " + ClipboardHistory.stamp(e.date, now: Date()))
        copied.font = theme.font(-3, weight: .semibold)
        copied.textColor = theme.secondary
        copied.lineBreakMode = .byTruncatingTail
        let body: NSView
        if let p = history?.previewPath(e), let image = Self.picture(p), image.size.width > 0, image.size.height > 0 {
            // Never larger than it is, and never wider than the pane or taller than 180 points.
            let k = min(1, inner / image.size.width, 180 / image.size.height)
            let v = NSImageView(image: image)
            v.imageScaling = .scaleProportionallyDown
            v.widthAnchor.constraint(equalToConstant: image.size.width * k).isActive = true
            v.heightAnchor.constraint(equalToConstant: image.size.height * k).isActive = true
            body = v
        } else {
            let t = NSTextField(wrappingLabelWithString: String(e.text.prefix(1000)))
            t.font = theme.font(-1)
            t.textColor = theme.text
            t.maximumNumberOfLines = 10
            // Tail truncation as the line break mode would cut every paragraph to one line; wrapping with the last visible line
            // truncated shows up to ten lines and ends a longer copy with an ellipsis.
            t.cell?.truncatesLastVisibleLine = true
            t.preferredMaxLayoutWidth = inner
            // As wide as the pane, not only its widest line: AppKit fits the last line's ellipsis inside the label's own width, so a narrower
            // label would cut that line's last letters ("li…" for "list…") to make room.
            t.widthAnchor.constraint(equalToConstant: inner).isActive = true
            t.identifier = NSUserInterfaceItemIdentifier("clip-text")
            body = t
        }
        let roles: [MouseRole] = [.previewPaste, .previewCopy, .previewPin, .previewDelete]
        let keys = NSStackView(views: [("Paste", "↵", false), ("Copy again", "⌘C", false), (e.pinned ? "Unpin" : "Pin", "⌘P", false), ("Delete", "⌘⌫", true)].enumerated().map { i, item in
            let (title, key, danger) = item
            let l = NSTextField(labelWithString: title)
            l.font = theme.font(-2)
            l.textColor = danger ? Shell.destructiveInk(theme) : theme.text
            if danger { l.identifier = NSUserInterfaceItemIdentifier("danger") }
            let cap = KeycapStack(keys: KeycapStack.split(key), theme: theme, selected: false, ink: danger ? Shell.destructiveInk(theme) : nil)
            let spacer = NSView()
            spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let r = NSStackView(views: [l, spacer, cap])
            r.spacing = 8
            r.widthAnchor.constraint(equalToConstant: inner).isActive = true
            r.heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
            r.mouseRole = roles[i]
            r.setAccessibilityElement(true)
            r.setAccessibilityRole(.button)
            r.setAccessibilityLabel(title)
            return r
        })
        keys.orientation = .vertical
        keys.alignment = .leading
        keys.spacing = 6
        keys.identifier = NSUserInterfaceItemIdentifier("clip-keys")
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: inner).isActive = true
        previewStack.addArrangedSubview(heading)
        previewStack.addArrangedSubview(body)
        previewStack.addArrangedSubview(copied)
        previewStack.addArrangedSubview(divider)
        previewStack.addArrangedSubview(keys)
        previewStack.layoutSubtreeIfNeeded()
    }

    private func loadLeader() {
        guard let dir = leaderDir else { leaderRoots = []; leaderProblems = []; return }
        (leaderRoots, leaderProblems) = Leader.load(dir: dir)
    }

    /// The keys pressed so far, as the list header shows them: "Leader" or "Leader › g".
    private var leaderTrail: String { (["Leader"] + leaderPath.map { String($0) }).joined(separator: " › ") }

    private var leaderCurrentGroup: LeaderNode? {
        var level = leaderRoots
        var cur: LeaderNode?
        for k in leaderPath {
            guard let n = level.first(where: { $0.key == k }) else { return cur }
            cur = n
            level = n.children
        }
        return cur
    }

    private var leaderLevel: [LeaderNode] {
        var level = leaderRoots
        for k in leaderPath { level = level.first { $0.key == k }?.children ?? [] }
        return level
    }

    /// Shakes the tray horizontally for 260 ms (−6, +5, −2 pt) on an unbound Leader key; Reduce Motion skips motion.
    private func shakeTray() {
        debugShakeCount += 1
        trayHost?.layer?.removeAnimation(forKey: "shake")
        guard moves, let layer = trayHost?.layer else { return }
        let anim = CAKeyframeAnimation(keyPath: "transform.translation.x")
        anim.values = Shell.leaderShakeOffsets
        anim.keyTimes = [0, 0.25, 0.55, 0.8, 1]
        anim.duration = Shell.leaderShakeDuration
        anim.isAdditive = true
        layer.add(anim, forKey: "shake")
    }

    /// A key in Leader mode: a group opens its keys, a leaf opens its place and closes the panel, Backspace goes up one level, Esc goes to root.
    private func leaderKey(_ e: NSEvent) -> Bool {
        if e.keyCode == 53 { stepBack(); return true }
        if e.keyCode == 51 {
            if !leaderPath.isEmpty { leaderPath.removeLast(); refresh() }
            return true
        }
        guard let c = e.charactersIgnoringModifiers?.lowercased().first, e.charactersIgnoringModifiers?.count == 1 else { return true }
        activateLeader(c)
        return true
    }

    /// Emoji mode: arrows move over the grid, ↵ copies and ⌘↵ pastes.
    private func moveEmoji(_ dx: Int, _ dy: Int) {
        guard !emojiItems.isEmpty else { return }
        emojiSel = max(0, min(emojiItems.count - 1, emojiSel + dx + dy * EmojiGrid.columns))
        refresh()
    }

    /// Puts `text` on the clipboard, then types it into the app that was in front. Without the Accessibility permission it only copies, says so, and asks for the permission.
    /// Whether Paste may send keys (asking for the permission when `true` is passed), and the send itself; a proof swaps both so no key reaches another app.
    var pasteGate: @MainActor (Bool) -> Bool = { TextEngine.canPaste(prompt: $0) }
    var sendPaste: @MainActor () -> Void = { TextEngine.sendPaste() }
    var leaderOpen: @MainActor (String) -> Bool = { Leader.open($0) }

    private func paste(_ text: String, what: String) {
        paste(what: what) { $0.clearContents(); $0.setString(text, forType: .string) }
    }

    /// `write` puts what is pasted on the clipboard: text, or for the clipboard history a picture.
    private func paste(what: String, write: (NSPasteboard) -> Void) {
        write(pasteboard)
        guard pasteGate(true) else {
            notify("Copied \(what). Allow Qwerky in Privacy & Security › Accessibility to paste", typed: "", path: "")
            finish()
            return
        }
        notify("Pasted \(what)", typed: "", path: "")
        finish()
        let delay = (animates && !Motion.reduced ? Shell.pulseDuration : 0) + 0.2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { self.sendPaste() } }
    }

    private func runText() {
        let alt: TextAlternative? = (focus == 0 ? textAlsoSel : nil).flatMap { textAlso.indices.contains($0) ? textAlso[$0] : nil }
        guard alt != nil || (results.indices.contains(sel) && results[sel].copy != nil), !actionList(for: shownHit).isEmpty else { return }
        let primary = results.indices.contains(sel) ? results[sel] : nil
        let primaryShown = primary.map { $0.name.hasPrefix("= ") ? String($0.name.dropFirst(2)) : $0.name } ?? ""
        let text = alt?.copy ?? primary?.copy ?? ""
        let shown = alt?.value ?? primaryShown
        switch actionNow.act {
        case .paste:
            paste(text, what: shown)
            return
        case .useSubject:
            textAlsoSel = nil
            field.stringValue = text
            field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
            actionIdx = 0
            focus = 0
            update(query: text)
            return
        case .upper:
            // The answer as shown, unit and all, in capitals ("3.10686 MI"); Copy gives the bare number.
            let up = shown.uppercased()
            pasteboard.clearContents()
            pasteboard.setString(up, forType: .string)
            notify("Copied \(up)", typed: "", path: "")
        default:
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            notify("Copied \(shown)", typed: "", path: "")
        }
        finish()
    }

    private func runEmoji(paste doPaste: Bool) {
        guard emojiItems.indices.contains(emojiSel) else { return }
        let e = emojiItems[emojiSel]
        EmojiCatalog.recordUse(e.glyph, dir: leaderDir)
        if doPaste { paste(e.glyph, what: e.glyph); return }
        pasteboard.clearContents()
        pasteboard.setString(e.glyph, forType: .string)
        notify("Copied \(e.glyph) \(e.name)", typed: "", path: "")
        finish()
    }

    // MARK: actions

    private static func appName(_ u: URL) -> String { FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "") }

    private func loadOpenWith(_ h: Hit) {
        openWithPath = h.path
        owIdx = 0
        openWithApps = Array(NSWorkspace.shared.urlsForApplications(toOpen: URL(fileURLWithPath: h.path)).prefix(Self.maxRows))
    }

    /// Why Quit asks: "3 windows open". Windows are those on screen, counted by the window server; it needs no permission to count them.
    private func quitReason(_ h: Hit) -> String {
        guard let app = runningApp(h) else { return "Unsaved changes may be lost" }
        let list = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let n = list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0 }.count
        return n == 0 ? "Unsaved changes may be lost" : "\(n) \(n == 1 ? "window" : "windows") open"
    }

    static func openItem(_ path: String) {
        let url = URL(fileURLWithPath: path)
        if path.hasSuffix(".app") { NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) } else { NSWorkspace.shared.open(url) }
    }

    /// Chooses `act` for the shown item, as its shortcut does; false when this item has no such action (⌘H on a file).
    @discardableResult private func trigger(_ act: Act) -> Bool {
        guard let i = allActions(for: shownHit).firstIndex(where: { $0.act == act }) else { return false }
        // A shortcut pressed with the ⌘K panel open acts on the item, not on the panel's highlighted row.
        menu = nil
        resetActionFilter()
        actionIdx = i
        run()
        return true
    }

    // MARK: ⌘ sheet

    /// Holding ⌘ alone for 350 ms shows the shortcut sheet over the list; letting go, another key or another modifier hides it at once.
    /// A quick ⌘ and a digit never gets that far.
    func flagsChanged(_ e: NSEvent) {
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        guard flags == .command, !hiding, !recording else { endSheet(); return }
        guard !sheetVisible else { return }
        sheetToken += 1
        let mine = sheetToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Shell.sheetDelay) { [weak self] in
            // The sheet would draw over the strip or leave the ⌘K panel standing beside nothing, so it waits for them to go.
            MainActor.assumeIsolated { if let self, self.sheetToken == mine, self.panel.isVisible, !self.hiding, self.confirming == nil, self.menu == nil, !self.pulsing { self.showSheet() } }
        }
    }

    private func showSheet() {
        guard let host = sheetHost, !sheetVisible else { return }
        sheetVisible = true
        host.isHidden = false
        listHost?.alphaValue = 0
        previewHost?.alphaValue = 0
        guard animates && !Motion.off else { host.alphaValue = 1; announceSheet(); return }
        host.alphaValue = 0
        // A full-motion sheet also grows from 97%; with Reduce Motion it only fades, in 100 ms.
        if !Motion.reduced, let layer = host.layer {
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.97
            grow.toValue = 1
            grow.duration = Shell.sheetDuration
            grow.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer.add(grow, forKey: "sheetGrow")
        }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = Motion.reduced ? Shell.reducedDuration : Shell.sheetDuration
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            host.animator().alphaValue = 1
        }
        announceSheet()
    }

    private func announceSheet() {
        NSAccessibility.post(element: sheet, notification: .layoutChanged)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: ShortcutSheet.spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Cancels a pending sheet and hides a shown one at once, with no fade.
    private func endSheet() {
        sheetToken += 1
        guard sheetVisible || sheetHost?.isHidden == false else { return }
        sheetVisible = false
        sheetHost?.layer?.removeAllAnimations()
        sheetHost?.alphaValue = 0
        sheetHost?.isHidden = true
        listHost?.alphaValue = 1
        previewHost?.alphaValue = 1
    }

    /// Keys that act on the shown item whatever pane has focus, and the key capture of "Set global shortcut".
    func handleKey(_ e: NSEvent) -> Bool {
        guard e.type == .keyDown, !hiding else { return false }
        endSheet()
        if pulsing { return true }
        let flags = e.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if confirming != nil {
            // The strip answers to Return and Esc alone; any other key waits.
            if e.keyCode == 36 || e.keyCode == 76 { performConfirm() } else if e.keyCode == 53 { confirming = nil; refresh() }
            return true
        }
        if recording {
            if e.keyCode == 53 { recording = false; refresh(); return true }
            let mods = Hotkey.mask(flags)
            guard mods & UInt32(cmdKey | controlKey | optionKey) != 0, let h = recordingFor else { return true }
            recording = false
            assignShortcut(Hotkey(key: UInt32(e.keyCode), mods: mods), to: h)
            return true
        }
        if flags == .command && e.keyCode == 43 { hide(); onSettings?(); return true }
        if flags.isEmpty, e.keyCode == 43, commaTrick() { return true }
        if flags == .command, let m = Mode.allCases.first(where: { $0.keyCode == e.keyCode }) { setMode(m); return true }
        if mode == .leader && flags.isSubset(of: .shift) { return leaderKey(e) }
        if mode == .emoji && flags == .command && (e.keyCode == 36 || e.keyCode == 76) { runEmoji(paste: true); return true }
        if mode == .clipboard && flags == .command {
            if e.keyCode == 35 { pinClipboard(); return true }
            if e.keyCode == 51 { deleteClipboard(); return true }
            // With words selected in the search field ⌘C still copies them.
            if e.keyCode == 8, (field.currentEditor()?.selectedRange.length ?? 0) == 0 { copyAgain(); return true }
        }
        if mode == .text && flags == .command, shownHit?.isText == true {
            if e.keyCode == 36 || e.keyCode == 76 { return trigger(.paste) }
            if e.keyCode == 32 { return trigger(.upper) }
        }

        // Space types a space into the query, so it previews only while nothing is being typed.
        if flags.isEmpty, e.keyCode == 49, field.stringValue.isEmpty, focus == 0, menu == nil, !sideHoldsKeys { return toggleQuickLook() }
        if flags == .command, e.keyCode == 16, menu == nil { return toggleQuickLook() }
        guard flags == .command, let hit = current ?? held.items.last else { return false }
        switch e.keyCode {
        case 40: if !collecting { toggleMenu(hit) }
        case 36, 76: return trigger(.show)
        case 8:
            guard (fieldEditor?.selectedRange.length ?? 0) == 0 else { return false }
            return trigger(.copyPath)
        case 4: return trigger(.hide)
        case 37:
            guard let i = allActions(for: hit).firstIndex(where: { $0.act == .alias }) else { return false }
            menu = nil
            resetActionFilter()
            actionIdx = i
            setFocus(2)
        case 12:
            guard let i = allActions(for: hit).firstIndex(where: { $0.act == .quit }) else { return false }
            menu = nil
            resetActionFilter()
            actionIdx = i
            confirming = .quit(collecting ? subjectItems : [hit])
            setFocus(1)
        case 51:
            guard let i = allActions(for: hit).firstIndex(where: { $0.act == .trash }) else { return false }
            menu = nil
            resetActionFilter()
            actionIdx = i
            confirming = .trash(collecting ? subjectItems : [hit])
            setFocus(1)
        default: return false
        }
        return true
    }


    // MARK: Quick Look

    /// The file Quick Look shows for the selected row: a file, folder or app, or a clipboard picture. Text and plugin rows have none.
    private func quickLookURL() -> URL? {
        guard results.indices.contains(sel) else { return nil }
        let h = results[sel]
        if mode == .clipboard {
            guard let e = clipEntry(h), let path = history?.previewPath(e), FileManager.default.fileExists(atPath: path) else { return nil }
            return URL(fileURLWithPath: path)
        }
        guard let h = shownHit, !h.isText, !h.isClip, !h.path.isEmpty, FileManager.default.fileExists(atPath: h.path) else { return nil }
        return URL(fileURLWithPath: h.path)
    }

    /// Space or ⌘Y: opens Quick Look for the selected row, or closes it. False when there is nothing to show, so the key goes on.
    @discardableResult private func toggleQuickLook() -> Bool {
        if quickLook.isActive { quickLook.close(); panel.makeKey(); return true }
        guard let url = quickLookURL() else { return false }
        quickLook.step = { [weak self] d in
            guard let self, !self.results.isEmpty else { return nil }
            self.sel = (self.sel + d + self.results.count) % self.results.count
            self.actionIdx = 0
            self.refresh(animated: false)
            return self.quickLookURL()
        }
        quickLook.closed = { [weak self] in self?.quickLookClosed() }
        quickLook.lostKeys = { [weak self] in self?.quickLookLostKeys() }
        quickLook.show(url)
        return true
    }

    /// Quick Look closed on its own (Space, Esc): the keys come back to the launcher.
    private func quickLookClosed() {
        guard panel.isVisible, !hiding else { return }
        panel.makeKey()
    }

    /// Quick Look gave up the keys. If the launcher did not take them, the person went to another window, and the launcher closes as it
    /// does when it loses the keys itself; the key window changes after the notification, so this looks one turn later.
    private func quickLookLostKeys() {
        DispatchQueue.main.async { [weak self] in
                guard let self, self.panel.isVisible, !self.hiding, !self.staysOpen, !self.panel.isKeyWindow, !QLPreviewPanel.shared().isKeyWindow else { return }
            self.hide()
        }
    }

    // MARK: ⌘K

    private func toggleMenu(_ h: Hit) {
        if menu != nil { menu = nil; refresh(); return }
        // Under the pause the list may still be held back; the panel opens beside the list, so the list shows first.
        revealList()
        let mine = items.hotkeys.first { $0.path == h.path }
        let alias = core.aliases.first { $0.path == h.path }?.alias
        var rows = [MenuRow(act: .alias, title: "Set alias…", value: alias ?? "none", symbol: "tag")]
        rows.append(MenuRow(act: .shortcut, title: mine == nil ? "Assign hotkey" : "Change hotkey", value: mine?.hotkey.text ?? "none", symbol: "keyboard"))
        if mine != nil { rows.append(MenuRow(act: .removeShortcut, title: "Remove hotkey", value: "", symbol: "xmark.circle")) }
        let pinned = items.pinned.contains(h.path)
        rows.append(MenuRow(act: .pin, title: pinned ? "Unpin from top" : "Pin to top", value: pinned ? "on" : "off", symbol: pinned ? "pin.slash" : "pin"))
        rows.append(MenuRow(act: .hide, title: "Hide from results", value: "", symbol: "eye.slash"))
        rows.append(MenuRow(act: .forget, title: "Forget what was learned", value: field.stringValue, symbol: "trash", danger: true, separated: true))
        menuAll = rows
        menuFilter = ""
        side.filter.stringValue = ""
        menu = rows
        menuIdx = 0
        refresh()
        sideHoldsKeys = true
        panel.makeFirstResponder(side.filter)
    }

    /// The ⌘K rows whose names hold the typed letters in order.
    private func filterMenu() {
        menu = menuFilter.isEmpty ? menuAll : menuAll.filter { ActionFilter.matches(menuFilter, $0.title) }
        menuIdx = 0
        refresh(animated: false)
    }

    private func commit(_ next: ItemPrefs) -> Bool {
        guard onItems?(next) ?? true else { return false }
        items = next
        return true
    }

    private func assignShortcut(_ k: Hotkey, to h: Hit) {
        var next = items
        if let other = next.hotkeys.first(where: { $0.hotkey == k && $0.path != h.path }) {
            notify("\(k.text) already opens \((other.path as NSString).lastPathComponent)", typed: "", path: h.path)
        } else {
            next.hotkeys.removeAll { $0.path == h.path }
            next.hotkeys.append(ItemHotkey(hotkey: k, path: h.path))
            notify(commit(next) ? "\(k.text) now opens \(h.name)" : "\(k.text) is taken by another app", typed: "", path: h.path)
        }
        refresh()
    }

    private func runMenu(_ row: MenuRow) {
        guard let h = current else { return }
        menu = nil
        var next = items
        switch row.act {
        case .shortcut:
            recording = true
            recordingFor = h
            refresh()
        case .removeShortcut:
            next.hotkeys.removeAll { $0.path == h.path }
            _ = commit(next)
            notify("Removed the shortcut from \(h.name)", typed: "", path: h.path)
            refresh()
        case .alias:
            resetActionFilter()
            actionIdx = allActions(for: h).firstIndex { $0.act == .alias } ?? 0
            setFocus(2)
        case .pin:
            let wasPinned = next.pinned.contains(h.path)
            if let i = next.pinned.firstIndex(of: h.path) { next.pinned.remove(at: i) } else { next.pinned.append(h.path) }
            _ = commit(next)
            notify(wasPinned ? "Unpinned \(h.name)" : "Pinned \(h.name) to the top", typed: "", path: h.path)
            update(query: field.stringValue, keeping: h.path)
        case .hide:
            next.hidden.append(h.path)
            _ = commit(next)
            notify("Hid \(h.name) from results. Show it again in Settings › Keyboard", typed: "", path: h.path)
            update(query: field.stringValue)
        case .forget:
            confirming = .forget(h)
            refresh()
        }
    }

    private func performConfirm() {
        guard let c = confirming else { return }
        confirming = nil
        switch c {
        case .quit(let hs):
            for h in hs { runningApp(h)?.terminate() }
            notify(hs.count == 1 ? "Quit \(hs[0].name)" : "Quit \(hs.count) apps", typed: "", path: hs[0].path)
            finish()
        case .trash(let hs):
            let name = hs.count == 1 ? hs[0].name : Chain.items(hs.count)
            // recycle keeps Finder's Put Back; the notice waits for the move so a failure is not reported as done.
            NSWorkspace.shared.recycle(hs.map { URL(fileURLWithPath: $0.path) }) { [weak self] _, error in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    self?.notify(error == nil ? "Moved \(name) to the Trash" : "Couldn’t move \(name) to the Trash", typed: "", path: hs[0].path)
                } }
            }
            finish()
        case .forget(let h):
            core.forgetItem(h.path)
            notify("Forgot what was learned about \(h.name)", typed: "", path: h.path)
            update(query: field.stringValue, keeping: h.path)
        case .clip(let key, let label):
            performClipDelete(key: key, label: label)
        }
    }

    /// The tile that was used gives a short press, then the panel closes; Reduce Motion and Animations Off close at once.
    private func finish() {
        guard moves, panel.isVisible, !hiding else { hide(); return }
        pulsing = true
        panes[min(max(focus, 0), 2)].pulse()
        hideToken += 1
        let mine = hideToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Shell.pulseDuration) { [weak self] in
            MainActor.assumeIsolated {
                // A show during the pulse owns the panel again.
                guard let self, self.hideToken == mine else { return }
                self.pulsing = false
                self.hide()
            }
        }
    }

    /// The typed words without the spaces around them.
    private var words: String { field.stringValue.trimmingCharacters(in: .whitespaces) }

    /// What a search with no result offers: the fallbacks from Settings, in their order, once every search has answered.
    private var fallbackRows: [Fallback] {
        guard mode == .search, results.isEmpty, levels.isEmpty, pendingAnswers == 0, pendingAlias == nil, !words.isEmpty else { return [] }
        return fallbacks
    }

    private static func fallbackIcon(_ f: Fallback) -> NSImage? {
        let img = NSImage(systemSymbolName: f.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        img?.isTemplate = true
        return img
    }

    private func runFallback(_ f: Fallback, words: String) {
        switch f {
        case .alias:
            // The alias is made once the person picks what it opens.
            pendingAlias = words
            field.stringValue = ""
            setPlaceholder(field, "What does “\(words)” open?")
            update(query: "")
        case .files:
            searchInsideFiles(words)
            notify("Searching inside files for “\(words)”", typed: "", path: "")
            hide()
        case .web:
            if let url = webEngine.url(for: words) { openURL(url) }
            notify("Searching the web for “\(words)”", typed: "", path: "")
            hide()
        }
    }

    func run() {
        if let m = menu {
            // A filter that matches nothing leaves Return with nothing to run, not the main panel's action.
            if m.indices.contains(menuIdx) { runMenu(m[menuIdx]) }
            return
        }
        if mode == .text { runText(); return }
        if mode == .clipboard { runClipboard(); return }
        if mode == .emoji { runEmoji(paste: false); return }
        if mode == .leader { return }
        let typed = field.stringValue
        if collecting, words.isEmpty || shownHit != nil { runMany(); return }
        if results.isEmpty, !typed.isEmpty, levels.isEmpty, pendingAnswers == 0, pendingAlias == nil {
            let rows = fallbackRows
            guard rows.indices.contains(fallbackIdx) else { return }
            runFallback(rows[fallbackIdx], words: words)
            return
        }
        guard results.indices.contains(sel) else { return }
        let hit = results[sel]
        if let alias = pendingAlias, !hit.isPlugin {
            core.setAlias(alias, path: hit.path)
            notify("Typing “\(alias.lowercased())” now opens \(hit.name)", typed: "", path: hit.path)
            finish()
            return
        }
        if hit.isPlugin {
            guard let text = hit.copy else { return }
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            hide()
            return
        }
        let url = URL(fileURLWithPath: hit.path)
        guard actionList(for: shownHit).indices.contains(actionIdx) else { return }
        let act = actionNow.act
        if Self.needsTarget(act) && focus != 2 { setFocus(2); return }
        switch act {
        case .open:
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            openPath(hit.path)
            notify("Opened \(hit.name)", typed: typed, path: hit.path)
        case .openWith:
            guard openWithApps.indices.contains(owIdx) else { return }
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            NSWorkspace.shared.open([url], withApplicationAt: openWithApps[owIdx], configuration: NSWorkspace.OpenConfiguration())
            notify("Opened \(hit.name) with \(Self.appName(openWithApps[owIdx]))", typed: typed, path: hit.path)
        case .browse:
            setFocus(0)
            enterFolder()
            return
        case .show:
            core.learn(typed, path: hit.path)
            remember(typed, hit)
            revealPath(hit.path)
            notify("Showed \(hit.name) in Finder", typed: typed, path: hit.path)
        case .copyPath:
            pasteboard.clearContents()
            pasteboard.setString(hit.path, forType: .string)
            notify("Copied the path of \(hit.name)", typed: "", path: hit.path)
        case .alias:
            let alias = aliasField.stringValue.trimmingCharacters(in: .whitespaces)
            guard !alias.isEmpty else { return }
            core.setAlias(alias, path: hit.path)
            notify("Typing “\(alias.lowercased())” now opens \(hit.name)", typed: "", path: hit.path)
        case .hide:
            runningApp(hit)?.hide()
            notify("Hid \(hit.name)", typed: "", path: hit.path)
        case .quit:
            confirming = .quit([hit])
            refresh()
            return
        case .trash:
            confirming = .trash([hit])
            refresh()
            return
        case .parent, .contents:
            chain(act, from: [hit])
            return
        case .copyText, .paste, .useSubject, .upper:
            return
        }
        finish()
    }

    /// Runs the chosen action on every item of the set (the held items and what is under the cursor).
    private func runMany() {
        let items = subjectItems
        guard !items.isEmpty, actionList(for: shownHit).indices.contains(actionIdx) else { return }
        let n = Chain.items(items.count)
        switch actionNow.act {
        case .open:
            for h in items { openPath(h.path) }
            notify("Opened \(n)", typed: "", path: items[0].path)
        case .show:
            revealPaths(items.map(\.path))
            notify("Showed \(n) in Finder", typed: "", path: items[0].path)
        case .copyPath:
            pasteboard.clearContents()
            pasteboard.setString(Chain.pathsText(items), forType: .string)
            notify("Copied \(items.count == 1 ? "the path" : "\(items.count) paths")", typed: "", path: items[0].path)
        case .hide:
            for h in items { runningApp(h)?.hide() }
            notify("Hid \(items.count == 1 ? items[0].name : "\(items.count) apps")", typed: "", path: items[0].path)
        case .quit:
            confirming = .quit(items)
            refresh()
            return
        case .trash:
            confirming = .trash(items)
            refresh()
            return
        case .parent, .contents:
            chain(actionNow.act, from: items)
            return
        default:
            return
        }
        finish()
    }

    /// An action that returns items: they become the held set, the field is empty again and the next action runs on them.
    private func chain(_ act: Act, from items: [Hit]) {
        let paths = act == .parent ? Chain.parents(of: items.map(\.path)) : Chain.contents(of: items.filter(\.isFolder).map(\.path))
        guard !paths.isEmpty else {
            notify(act == .parent ? "Nothing above \(Chain.items(items.count))" : "Nothing inside", typed: "", path: items.first?.path ?? "")
            return
        }
        held.replace(with: paths.map(Hit.item(at:)))
        heldChanged()
        field.stringValue = ""
        resetActionFilter()
        actionIdx = 0
        sel = 0
        setFocus(0)
        update(query: "")
    }

    /// The field's hint says another item is expected while items are held, and goes back to the mode's own words when none are.
    private func heldChanged() {
        setPlaceholder(field, held.isEmpty ? (levels.isEmpty ? mode.placeholder : "filter this folder") : "add another…")
    }

    /// The comma: the item under the cursor (or a proxy's items) joins the held set and the field is ready for the next one.
    private func commaTrick() -> Bool {
        guard mode == .search, focus == 0, menu == nil, confirming == nil, pendingAlias == nil, !recording, let h = shownHit, !h.isText else { return false }
        let add = h.isProxy ? (proxyCache[h.path] ?? []) : [h]
        guard !add.isEmpty else { return false }
        held.add(add)
        heldChanged()
        field.stringValue = ""
        resetActionFilter()
        actionIdx = 0
        update(query: "")
        scheduleReveal()
        return true
    }

    private func loadProxy(_ h: Hit) {
        guard let p = ProxyObject(path: h.path), proxyCache[h.path] == nil, proxyLoading.insert(h.path).inserted else { return }
        let resolver = proxyResolver
        fileQueue.async { [weak self] in
            let found = resolver.items(p)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard let self else { return }
                self.proxyLoading.remove(h.path)
                self.proxyCache[h.path] = found
                self.refresh(animated: false)
            } }
        }
    }

    /// Only a command run from the main list is repeated at the next opening; one run inside a folder would reopen without that folder.
    private func remember(_ typed: String, _ hit: Hit) {
        if levels.isEmpty { lastCommand = (typed, hit.path) }
    }

    /// Stands in for running a command, which would open the app; used by --pause-proof.
    func debugRemember(_ typed: String, path: String) { lastCommand = (typed, path) }

    /// "Opened Safari · “sfi” learned (3 uses)"; the learned part appears only when something was typed.
    func notify(_ text: String, typed: String, path: String) {
        var line = text
        if !typed.isEmpty {
            let n = core.uses(typed, path: path)
            line += " · “\(typed)” learned (\(n) \(n == 1 ? "use" : "uses"))"
        }
        toast.show(line, theme: theme, topCenter: NSPoint(x: drawnFrame.midX, y: drawnFrame.maxY))
    }

    // MARK: NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        guard !hiding else { return }
        let f = obj.object as? NSTextField
        if f === field {
            menu = nil; resetActionFilter(); actionIdx = 0
            if held.replacedByTyping, !field.stringValue.isEmpty { held.clear(); heldChanged() }
            update(query: field.stringValue); scheduleReveal()
        }
        else if f === aliasField { refresh(animated: false) }
        else if f === actionField { actionFilter = actionField.stringValue; actionIdx = 0; refresh(animated: false) }
        else if f === side.filter { menuFilter = side.filter.stringValue; filterMenu() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if hiding { return true }
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)):
            stepBack()
        case #selector(NSResponder.deleteBackward(_:)):
            // On an empty field ⌫ takes back the last held item.
            guard focus == 0, textView.string.isEmpty, !held.isEmpty else { return false }
            held.removeLast()
            heldChanged()
            update(query: "")
        case #selector(NSResponder.insertNewline(_:)):
            run()
        case #selector(NSResponder.insertTab(_:)):
            if mode == .clipboard { return true }
            // A held set has something to act on even when the field is empty.
            let hasQuery = ((!field.stringValue.isEmpty || !levels.isEmpty) && !results.isEmpty) || (collecting && !subjectItems.isEmpty)
            if focus == 0 && hasQuery && !collecting && results.indices.contains(self.sel) && results[self.sel].isPlugin { return true }
            if menu != nil { return true }
            if focus == 0 && hasQuery && pendingAlias == nil { revealList(); setFocus(1) } else if focus == 1 && Self.needsTarget(actionNow.act) { setFocus(2) }
        case #selector(NSResponder.insertBacktab(_:)):
            if focus > 0 && menu == nil { setFocus(focus - 1) }
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let d = sel == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            if mode == .emoji { moveEmoji(0, d); return true }
            // The first arrow only shows the list; it does not also move the highlight.
            if listHeld && focus == 0 && menu == nil && !results.isEmpty { revealList(); return true }
            if let m = menu {
                if !m.isEmpty { menuIdx = (menuIdx + d + m.count) % m.count }
            } else if focus == 1 {
                let n = actionList(for: shownHit).count
                if n > 0 { actionIdx = (actionIdx + d + n) % n }
            } else if focus == 2 && actionNow.act == .openWith {
                if !openWithApps.isEmpty { owIdx = (owIdx + d + openWithApps.count) % openWithApps.count }
            } else if mode == .text && focus == 0 && !textAlso.isEmpty {
                if d > 0 {
                    textAlsoSel = textAlsoSel.map { $0 + 1 < textAlso.count ? $0 + 1 : nil } ?? 0
                } else {
                    textAlsoSel = textAlsoSel.map { $0 > 0 ? $0 - 1 : nil } ?? (textAlso.count - 1)
                }
            } else if focus != 2 && !results.isEmpty {
                self.sel = (self.sel + d + results.count) % results.count
                actionIdx = 0
            } else if focus == 0 && !fallbackRows.isEmpty {
                fallbackIdx = (fallbackIdx + d + fallbackRows.count) % fallbackRows.count
            }
            // Moving the selection or choice must land in one frame; the highlight glide and window resize lag behind the keys.
            refresh(animated: false)
        case #selector(NSResponder.moveRight(_:)):
            // The ⌘K filter is typed in with these arrows; they move its caret only.
            if menu != nil { return false }
            if mode == .emoji, textView.selectedRange.location == (textView.string as NSString).length { moveEmoji(1, 0); return true }
            // Only at the end of the typed text; elsewhere the arrow still moves the caret.
            if mode == .text {
                guard focus == 0, textView.selectedRange.location == (textView.string as NSString).length, results.indices.contains(self.sel) else { return false }
                _ = trigger(.useSubject)
                return true
            }
            guard focus == 0, textView.selectedRange.location == (textView.string as NSString).length, results.indices.contains(self.sel), results[self.sel].isFolder else { return false }
            enterFolder()
        case #selector(NSResponder.moveLeft(_:)):
            if menu != nil { return false }
            if mode == .emoji, textView.selectedRange.location == 0 { moveEmoji(-1, 0); return true }
            guard focus == 0, !levels.isEmpty, textView.selectedRange.location == 0 else { return false }
            leaveFolder()
        default:
            return false
        }
        return true
    }

    // MARK: pointer

    /// One recognizer for every pointer gesture. A click outside an open layer never confirms the strip: it only closes that layer, or the panel when the click is in the clear margin.
    private func handlePointer(_ e: NSEvent) -> Bool {
        if e.type == .scrollWheel { return false }
        if e.type == .leftMouseDown, panel.contentView?.hitTest(e.locationInWindow) is NSScroller { return false }
        let p = e.locationInWindow
        switch e.type {
        case .mouseMoved, .mouseEntered:
            let inside = panel.contentView?.bounds.contains(p) == true
            if inside != modeButtonsShown {
                modeButtonsShown = inside
                refresh(animated: false)
            }
            if inside { paintHover(p) }
            else { clearHover() }
            return true
        case .mouseExited:
            if modeButtonsShown { modeButtonsShown = false; refresh(animated: false) }
            clearHover()
            return true
        case .rightMouseDown:
            rightClick(p)
            return true
        case .leftMouseDown:
            let landed = role(at: p)
            debugPointerRole = String(describing: landed)
            press = (p, landed, e)
            dragStarted = false
            return true
        case .leftMouseDragged:
            guard let press else { return true }
            let delta = NSPoint(x: p.x - press.point.x, y: p.y - press.point.y)
            if !dragStarted, hypot(delta.x, delta.y) > 4 {
                dragStarted = true
                beginDrag(press, event: e)
                // A real drag is modal from here. A synthetic one has only this event, so the window moves on the same one.
                if usesSyntheticDrag, isWindowDrag(press.role) {
                    shiftWindow(by: delta)
                    self.press?.point = p
                }
            } else if dragStarted, usesSyntheticDrag, isWindowDrag(press.role) {
                shiftWindow(by: delta)
                self.press?.point = p
            }
            return true
        case .leftMouseUp:
            let was = press
            let dragged = dragStarted
            press = nil
            dragStarted = false
            if dragged {
                if usesSyntheticDrag, let was, isWindowDrag(was.role) { savePlace() }
                return true
            }
            guard let was else { return true }
            if e.clickCount >= 2 { doubleClick(was.role, at: was.point) } else { singleClick(was.role, at: was.point) }
            return true
        default:
            return false
        }
    }

    private func singleClick(_ role: MouseRole?, at p: NSPoint) {
        if recording { recording = false; refresh(); return }
        if confirming != nil {
            if role == .stripConfirm { performConfirm() }
            else if insideSurface(p) { confirming = nil; refresh() }
            else { hide() }
            return
        }
        if menu != nil || extraSide != nil {
            if case .side(let i) = role { runSide(i) }
            else if insideSurface(p) { closeSide() }
            else { hide() }
            return
        }
        if let i = emojiAt(p) {
            emojiSel = i
            refresh(animated: false)
            return
        }
        if !insideSurface(p) { hide(); return }
        guard let role else { return }
        switch role {
        case .result(let i):
            if isChevron(at: p), results.indices.contains(i), results[i].isFolder {
                sel = i
                enterFolder()
                return
            }
            sel = i
            actionIdx = 0
            textAlsoSel = nil
            revealList()
            refresh(animated: false)
        case .textAlt(let i):
            textAlsoSel = i
            refresh(animated: false)
        case .fallback(let i):
            fallbackIdx = i
            refresh(animated: false)
            run()
        case .action(let i):
            actionIdx = i
            refresh(animated: false)
            run()
        case .openWith(let i):
            owIdx = i
            refresh(animated: false)
            run()
        case .leader(let c):
            activateLeader(c)
        case .crumb(let i):
            jumpCrumb(i)
        case .leaderCrumb(let i):
            guard i < leaderPath.count else { return }
            leaderPath = Array(leaderPath.prefix(i))
            refresh()
        case .tile(let i):
            if i == focus, i == 1 || i == 2 { run() }
            else if i != focus { setFocus(i) }
        case .chip:
            break
        case .mode(let m):
            setMode(m)
        case .stripConfirm, .stripCancel:
            break
        case .side(let i):
            runSide(i)
        case .previewPaste:
            runClipboard()
        case .previewCopy:
            copyAgain()
        case .previewPin:
            pinClipboard()
        case .previewDelete:
            deleteClipboard()
        case .tray:
            break
        }
    }

    private func doubleClick(_ role: MouseRole?, at p: NSPoint) {
        if confirming != nil || menu != nil || extraSide != nil || recording { return }
        if let i = emojiAt(p) {
            emojiSel = i
            runEmoji(paste: false)
            return
        }
        switch role {
        case .result(let i):
            sel = i
            textAlsoSel = nil
            revealList()
            refresh(animated: false)
            run()
        case .textAlt(let i):
            textAlsoSel = i
            refresh(animated: false)
            run()
        default:
            singleClick(role, at: p)
        }
    }

    private func rightClick(_ p: NSPoint) {
        if recording { recording = false; refresh(); return }
        if confirming != nil { confirming = nil; refresh(); return }
        if panes[0].chipContains(p) {
            showChipMenu(at: p)
            return
        }
        if let i = emojiAt(p) {
            emojiSel = i
            openEmojiSide()
            return
        }
        if case .result(let i) = role(at: p), results.indices.contains(i) {
            sel = i
            actionIdx = 0
            textAlsoSel = nil
            revealList()
            let h = results[i]
            if mode == .clipboard { openClipboardSide() }
            else if mode == .text || h.isText { openTextSide() }
            else if !h.isPlugin { refresh(animated: false); toggleMenu(h) }
            else { refresh(animated: false) }
            return
        }
        if menu != nil || extraSide != nil { closeSide(); return }
        if !insideSurface(p) { hide() }
    }

    private func runSide(_ i: Int) {
        if let extra = extraSide {
            extraSide = nil
            extra.run(i)
            return
        }
        if let rows = menu, rows.indices.contains(i) { runMenu(rows[i]) }
    }

    private func closeSide() {
        menu = nil
        extraSide = nil
        refresh()
    }

    private func openClipboardSide() {
        guard results.indices.contains(sel), let e = clipEntry(results[sel]) else { return }
        menu = nil
        extraSide = (e.image == nil ? "Clipboard" : "Picture", [
            SidePanelView.Line(symbol: "doc.on.clipboard", title: "Paste", value: "↵", danger: false, separated: false),
            SidePanelView.Line(symbol: "doc.on.doc", title: "Copy again", value: "⌘C", danger: false, separated: false),
            SidePanelView.Line(symbol: e.pinned ? "pin.slash" : "pin", title: e.pinned ? "Unpin" : "Pin", value: "⌘P", danger: false, separated: false),
            SidePanelView.Line(symbol: "trash", title: "Delete", value: "⌘⌫", danger: true, separated: true),
        ], { [weak self] i in
            switch i {
            case 0: self?.runClipboard()
            case 1: self?.copyAgain()
            case 2: self?.pinClipboard()
            default: self?.deleteClipboard()
            }
        })
        refresh()
    }

    private func openEmojiSide() {
        menu = nil
        extraSide = ("Emoji", [
            SidePanelView.Line(symbol: "doc.on.doc", title: "Copy", value: "↵", danger: false, separated: false),
            SidePanelView.Line(symbol: "doc.on.clipboard", title: "Paste", value: "⌘↵", danger: false, separated: false),
        ], { [weak self] i in self?.runEmoji(paste: i == 1) })
        refresh()
    }

    private func openTextSide() {
        menu = nil
        extraSide = ("Text", [
            SidePanelView.Line(symbol: "doc.on.doc", title: "Copy answer", value: "↵", danger: false, separated: false),
            SidePanelView.Line(symbol: "doc.on.clipboard", title: "Paste", value: "⌘↵", danger: false, separated: false),
            SidePanelView.Line(symbol: "arrow.right", title: "Use as subject", value: "→", danger: false, separated: false),
            SidePanelView.Line(symbol: "textformat", title: "UPPERCASE", value: "⌘U", danger: false, separated: false),
        ], { [weak self] i in
            guard let self else { return }
            self.actionIdx = i
            self.focus = 1
            self.run()
        })
        refresh()
    }

    private func showChipMenu(at p: NSPoint) {
        debugChipMenuShown = true
        let menu = NSMenu()
        let item = NSMenuItem(title: "Settings…", action: #selector(openSettingsFromChip), keyEquivalent: ",")
        item.keyEquivalentModifierMask = .command
        item.target = self
        menu.addItem(item)
        chipMenu = menu
        if debugDismissMenus {
            let timer = Timer(timeInterval: 0.05, repeats: false) { _ in menu.cancelTracking() }
            RunLoop.current.add(timer, forMode: .eventTracking)
        }
        let local = panel.contentView?.convert(p, from: nil) ?? p
        menu.popUp(positioning: nil, at: local, in: panel.contentView)
    }

    func debugCancelChipMenu() { chipMenu?.cancelTracking() }
    var debugChipMenuTitles: [String] { chipMenu?.items.map(\.title) ?? [] }

    @objc private func openSettingsFromChip() { hide(); onSettings?() }

    private func role(at p: NSPoint) -> MouseRole? {
        var v = panel.contentView?.hitTest(p)
        while let cur = v {
            if let r = cur.mouseRole { return r }
            v = cur.superview
        }
        if let tray = trayHost, !tray.isHidden, tray.convert(tray.bounds, to: nil).contains(p) { return .tray }
        return nil
    }

    private func emojiAt(_ p: NSPoint) -> Int? {
        var v = panel.contentView?.hitTest(p)
        while let cur = v {
            if let g = cur as? EmojiGrid { return g.index(at: p) }
            v = cur.superview
        }
        return nil
    }

    private func insideSurface(_ p: NSPoint) -> Bool {
        for host in [trayHost, listHost, previewHost, stripHost, sideHost, sheetHost, modeBarHost] {
            guard let host, !host.isHidden, host.alphaValue > 0.01 else { continue }
            if host.convert(host.bounds, to: nil).contains(p) { return true }
        }
        return false
    }

    private func isChevron(at p: NSPoint) -> Bool {
        var v = panel.contentView?.hitTest(p)
        while let cur = v {
            if let row = cur as? RowView, row.trailing == RowView.groupChevron, let f = row.trailingField {
                return f.convert(f.bounds, to: nil).insetBy(dx: -8, dy: -8).contains(p)
            }
            v = cur.superview
        }
        return false
    }

    private func isWindowDrag(_ role: MouseRole?) -> Bool {
        switch role {
        case .tray, .tile, .chip: return true
        default: return false
        }
    }

    private func beginDrag(_ press: (point: NSPoint, role: MouseRole?, event: NSEvent), event: NSEvent) {
        if isWindowDrag(press.role) {
            if usesSyntheticDrag { return }
            panel.performDrag(with: press.event)
            savePlace()
            self.press = nil
            return
        }
        guard let payload = dragPayload(press.role, at: press.point) else { return }
        debugLastDrag = payload.label
        if usesSyntheticDrag { return }
        draggingOut = true
        let item = NSDraggingItem(pasteboardWriter: payload.writer)
        let row = listStack.arrangedSubviews.compactMap { $0 as? RowView }.first { $0.mouseRole == press.role }
        let frame = row?.convert(row?.bounds ?? .zero, to: nil) ?? NSRect(origin: press.point, size: NSSize(width: 28, height: 28))
        item.setDraggingFrame(listStack.convert(frame, from: nil), contents: nil)
        listStack.beginDraggingSession(with: [item], event: press.event, source: self)
    }

    private func dragPayload(_ role: MouseRole?, at p: NSPoint) -> (label: String, writer: NSPasteboardWriting)? {
        if let i = emojiAt(p), emojiItems.indices.contains(i) {
            return (emojiItems[i].glyph, emojiItems[i].glyph as NSString)
        }
        guard case .result(let i) = role, results.indices.contains(i) else { return nil }
        let h = results[i]
        if h.isClip, let e = clipEntry(h) {
            if let path = history?.previewPath(e) { return ((path as NSString).lastPathComponent, URL(fileURLWithPath: path) as NSURL) }
            return (String(e.text.prefix(24)), e.text as NSString)
        }
        if !h.isPlugin, !h.isText, !h.path.isEmpty {
            return (h.name, URL(fileURLWithPath: h.path) as NSURL)
        }
        return nil
    }

    private func shiftWindow(by delta: NSPoint) {
        var f = panel.frame
        f.origin.x += delta.x
        f.origin.y += delta.y
        panel.setFrame(f, display: true)
    }

    private func paintHover(_ p: NSPoint) {
        clearHover()
        let hit = role(at: p)
        if case .mode(let m) = hit { modeBar.apply(theme, current: mode, hovered: m) }
        else { modeBar.apply(theme, current: mode) }
        panes[0].setChipHovered(panes[0].chipContains(p))
        for (i, pane) in panes.enumerated() { pane.setPointerHover(hit == .tile(i)) }
        guard let row = listStack.arrangedSubviews.compactMap({ $0 as? RowView }).first(where: { $0.mouseRole == hit }), !row.isSelected else { return }
        hover.frame = row.frame.insetBy(dx: 4, dy: 1)
        hover.layer?.backgroundColor = Shell.hoverFill(theme).cgColor
        hover.layer?.cornerRadius = highlight.layer?.cornerRadius ?? 10
        hover.isHidden = false
    }

    private func clearHover() {
        hover.isHidden = true
        panes.forEach { $0.setPointerHover(false) }
        panes[0].setChipHovered(false)
    }

    private func activateLeader(_ c: Character) {
        guard let node = leaderLevel.first(where: { $0.key == c }) else {
            shakeTray()
            notify("No key “\(c)” here", typed: "", path: "")
            return
        }
        if node.isGroup { leaderPath.append(c); refresh(); return }
        let opened = node.target.map { leaderOpen($0) } ?? false
        notify(opened ? "Opened \(node.label)" : "Could not open \(node.label)", typed: "", path: "")
        if opened { finish() }
    }

    /// Pops back to the clicked path segment. Several leaves in one step, so the listing is read once.
    private func jumpCrumb(_ i: Int) {
        let parts = trailParts()
        guard i < parts.count - 1, !levels.isEmpty else { return }
        let backs = min(parts.count - 1 - i, levels.count)
        var landed: Level?
        for _ in 0..<backs { landed = levels.popLast() }
        guard let landed else { return }
        field.stringValue = landed.backQuery
        if levels.isEmpty { setPlaceholder(field, mode.placeholder) }
        field.currentEditor()?.selectedRange = NSRange(location: (landed.backQuery as NSString).length, length: 0)
        if levels.isEmpty { update(query: landed.backQuery, keeping: landed.dir) } else { readListing(keeping: landed.dir) }
    }

    private func place(on screen: NSScreen?) -> PanelPlace? {
        guard let key = screen.map(Self.screenKey) else { return nil }
        return panelPlaces.first { $0.screen == key }
    }

    private func savePlace() {
        guard let screen = panel.screen ?? NSScreen.main else { return }
        let key = Self.screenKey(screen)
        let origin = drawnFrame.origin
        let top = NSPoint(x: origin.x, y: origin.y + drawnFrame.height)
        let clamped = clampedTopLeft(top, in: screen.visibleFrame)
        panelPlaces.removeAll { $0.screen == key }
        panelPlaces.append(PanelPlace(screen: key, x: clamped.x, y: clamped.y))
        onPlaces?(panelPlaces)
    }

    func resetPosition() {
        panelPlaces = []
        onPlaces?([])
        guard panel.isVisible, let f = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        setDrawnTopLeft(NSPoint(x: f.midX - drawnFrame.width / 2, y: f.minY + f.height * 0.78))
    }

    private func clampedTopLeft(_ p: NSPoint, in visible: NSRect) -> NSPoint {
        let size = drawnFrame.size
        let x = min(max(p.x, visible.minX), max(visible.minX, visible.maxX - size.width))
        let top = min(max(p.y, visible.minY + size.height), visible.maxY)
        return NSPoint(x: x, y: top)
    }

    private static func screenKey(_ screen: NSScreen) -> String {
        let f = screen.frame
        return String(format: "%.0f,%.0f,%.0f,%.0f", f.minX, f.minY, f.width, f.height)
    }

    func debugPointer(_ type: NSEvent.EventType, at p: NSPoint, clicks: Int = 1) {
        let pressure: Float = type == .leftMouseUp || type == .rightMouseUp ? 0 : 1
        guard let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: clicks, pressure: pressure) else { return }
        panel.sendEvent(e)
    }

    func debugScroll(at p: NSPoint, deltaY: CGFloat) {
        // A scroll-wheel event has no public constructor that can name this window, so the proof builds one from a CGEvent and asks the list after the recognizer declines it.
        let screen = panel.convertPoint(toScreen: p)
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(deltaY), wheel2: 0, wheel3: 0) else { return }
        cg.location = screen
        guard let e = NSEvent(cgEvent: cg) else { return }
        if handlePointer(e) { return }
        listScroll.scrollWheel(with: e)
    }

    var debugScrollOffset: CGFloat { listScroll.contentView.bounds.origin.y }
    var debugModeButtons: Bool { modeButtonsShown && modeBarHost?.isHidden == false }
    var debugSideOpen: Bool { sideHost?.isHidden == false }
    var debugPlace: NSRect { drawnFrame }
    /// The list's rows by identity and icon, for the rows proof.
    var debugRowViews: [(id: ObjectIdentifier, title: String, icon: NSImage?, underlined: Bool)] {
        listStack.arrangedSubviews.compactMap { v in
            guard let r = v as? RowView else { return nil }
            let a = r.titleField?.attributedStringValue
            var underlined = false
            a?.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: a?.length ?? 0)) { value, _, _ in if value != nil { underlined = true } }
            return (ObjectIdentifier(r), r.title, r.currentIcon, underlined)
        }
    }
    var debugRowFrames: [(title: String, rect: NSRect)] {
        listStack.arrangedSubviews.compactMap { v -> (String, NSRect)? in
            guard let r = v as? RowView else { return nil }
            return (r.title, r.convert(r.bounds, to: nil))
        }
    }
    var debugModeFrames: [(title: String, rect: NSRect)] {
        var out: [(String, NSRect)] = []
        func walk(_ v: NSView) {
            if case .mode(let m) = v.mouseRole { out.append((m.title, v.convert(v.bounds, to: nil))) }
            v.subviews.forEach(walk)
        }
        if let host = modeBarHost { walk(host) }
        return out
    }
    var debugChipFrame: NSRect? { panes[0].debugChipFrame }
    var debugStripButtons: [String: NSRect] {
        var out: [String: NSRect] = [:]
        func walk(_ v: NSView) {
            if v.mouseRole == .stripConfirm { out["Press again"] = v.convert(v.bounds, to: nil) }
            if v.mouseRole == .stripCancel { out["Cancel"] = v.convert(v.bounds, to: nil) }
            v.subviews.forEach(walk)
        }
        walk(strip)
        return out
    }
    var debugEmojiSelected: String { emojiItems.indices.contains(emojiSel) ? emojiItems[emojiSel].glyph : "" }
    var debugEmojiCell: NSPoint? {
        guard emojiGrid.window != nil, !emojiItems.isEmpty else { return nil }
        emojiGrid.layoutSubtreeIfNeeded()
        return emojiGrid.convert(NSPoint(x: emojiGrid.bounds.midX, y: EmojiGrid.cellHeight / 2), to: nil)
    }

    /// Paints the hover wash on the first unselected row and returns its title, so a capture can measure that ink.
    func debugHoverInk() -> (text: String, rect: NSRect, badge: (text: String, rect: NSRect)?)? {
        let rows = listStack.arrangedSubviews.compactMap { $0 as? RowView }
        guard let row = rows.first(where: { !$0.isSelected }) ?? rows.first, let title = row.titleField, !title.stringValue.isEmpty else { return nil }
        hover.frame = row.frame.insetBy(dx: 4, dy: 1)
        hover.layer?.backgroundColor = Shell.hoverFill(theme).cgColor
        hover.layer?.cornerRadius = highlight.layer?.cornerRadius ?? 10
        hover.isHidden = false
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        let badge = row.subtitleField.flatMap { f -> (String, NSRect)? in f.stringValue.isEmpty ? nil : (f.stringValue, f.convert(f.bounds, to: nil)) }
        return (title.stringValue, title.convert(title.bounds, to: nil), badge)
    }
}

extension PanelController: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggingOut = false
        if operation != [] { hide() }
    }
}

final class LatestGeneration: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func set(_ v: Int) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int { lock.lock(); defer { lock.unlock() }; return value }
}

final class LauncherPanel: NSPanel {
    /// Sees every key press first; true means the panel's controller used it.
    var keyHandler: ((NSEvent) -> Bool)?
    /// Sees modifier changes, which are not key presses: holding ⌘ shows the shortcut sheet.
    var flagsHandler: ((NSEvent) -> Void)?
    /// Every pointer event the panel answers. True means it was used, so the view under it does not see a click.
    var pointerHandler: ((NSEvent) -> Bool)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { MainActor.assumeIsolated { flagsHandler?(event) } }
        if event.type == .keyDown, MainActor.assumeIsolated({ keyHandler?(event) }) == true { return }
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged, .otherMouseDown, .otherMouseUp, .mouseMoved, .mouseEntered, .mouseExited:
            if MainActor.assumeIsolated({ pointerHandler?(event) }) == true { return }
        default:
            break
        }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Draws but never takes clicks.
class PassthroughView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// One tile of the tray: an icon over a name and, in the Subject tile, what was typed. The tray is the glass; a tile is a flat rounded fill on it,
/// and the focus ring that moves between tiles belongs to the tray.
@MainActor
final class PaneView: NSView {
    private let iconView = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    /// What was typed (the field itself is not drawn), or the mode's hint while nothing is typed.
    private let queryLabel = NSTextField(labelWithString: "")
    /// Text mode's top query line, optional detail (rate date / timezone), and 36-pt bottom-right answer.
    private let textQueryLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")
    private let answerLabel = NSTextField(labelWithString: "")
    /// Emoji mode's large chosen emoji centred in the Subject tile.
    private let emojiLabel = NSTextField(labelWithString: "")
    private var isTextLayout = false
    /// Holds the text field that takes the typing. It stays in the window, so the field editor, caret and input methods work, but draws nothing.
    private let fieldHolder = NSView()
    private var hintShown = false
    private var field: NSTextField?
    /// The Subject tile names its mode in a chip at the top; the other tiles have none.
    private let chip = NSView()
    private let chipDot = NSView()
    private let chipLabel = NSTextField(labelWithString: "")
    private var hasChip = false
    private var theme: Theme?
    private var widthC: NSLayoutConstraint?
    private var heightC: NSLayoutConstraint?
    private var iconSize: [NSLayoutConstraint] = []
    private var edge: CGFloat = 148

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byTruncatingTail
        // One clipped point: the editor and caret still work for typing, but nothing of the field reaches the tile.
        fieldHolder.clipsToBounds = true
        fieldHolder.alphaValue = 0
        queryLabel.alignment = .center
        queryLabel.maximumNumberOfLines = 1
        queryLabel.lineBreakMode = .byTruncatingHead
        textQueryLabel.alignment = .left
        textQueryLabel.maximumNumberOfLines = 1
        textQueryLabel.lineBreakMode = .byTruncatingHead
        textQueryLabel.isHidden = true
        detailLabel.alignment = .left
        detailLabel.maximumNumberOfLines = 1
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.isHidden = true
        answerLabel.alignment = .right
        answerLabel.maximumNumberOfLines = 1
        answerLabel.lineBreakMode = .byTruncatingTail
        answerLabel.isHidden = true
        emojiLabel.alignment = .center
        emojiLabel.maximumNumberOfLines = 1
        emojiLabel.isHidden = true
        iconView.imageScaling = .scaleProportionallyUpOrDown
        chip.wantsLayer = true
        chip.isHidden = true
        chipDot.wantsLayer = true
        chipDot.layer?.cornerRadius = 3
        chipLabel.alignment = .center
        for v in [chipDot, chipLabel] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; chip.addSubview(v) }
        for v in [fieldHolder, iconView, nameLabel, queryLabel, textQueryLabel, detailLabel, answerLabel, emojiLabel, chip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        iconSize = [iconView.widthAnchor.constraint(equalToConstant: 58), iconView.heightAnchor.constraint(equalToConstant: 58)]
        let w = widthAnchor.constraint(equalToConstant: 148)
        let h = heightAnchor.constraint(equalToConstant: 148)
        widthC = w; heightC = h
        NSLayoutConstraint.activate(iconSize + [w, h,
            fieldHolder.topAnchor.constraint(equalTo: topAnchor),
            fieldHolder.leadingAnchor.constraint(equalTo: leadingAnchor),
            fieldHolder.widthAnchor.constraint(equalToConstant: 1),
            fieldHolder.heightAnchor.constraint(equalToConstant: 1),
            chip.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            chip.centerXAnchor.constraint(equalTo: centerXAnchor),
            chip.heightAnchor.constraint(equalToConstant: 18),
            chipDot.leadingAnchor.constraint(equalTo: chip.leadingAnchor, constant: 8),
            chipDot.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            chipDot.widthAnchor.constraint(equalToConstant: 6),
            chipDot.heightAnchor.constraint(equalToConstant: 6),
            chipLabel.leadingAnchor.constraint(equalTo: chipDot.trailingAnchor, constant: 5),
            chipLabel.trailingAnchor.constraint(equalTo: chip.trailingAnchor, constant: -8),
            chipLabel.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            nameLabel.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 6),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            queryLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            queryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            queryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            queryHeight,
            textQueryLabel.topAnchor.constraint(equalTo: chip.bottomAnchor, constant: 8),
            textQueryLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            textQueryLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            detailLabel.topAnchor.constraint(equalTo: textQueryLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            answerLabel.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            answerLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            answerLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            emojiLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            emojiLabel.topAnchor.constraint(equalTo: chip.bottomAnchor, constant: 8),
        ])
        iconTop = iconView.topAnchor.constraint(equalTo: topAnchor, constant: 30)
        iconTop?.isActive = true
    }

    private var iconTop: NSLayoutConstraint?
    private lazy var queryHeight = queryLabel.heightAnchor.constraint(equalToConstant: 28)

    required init?(coder: NSCoder) { fatalError() }

    /// The tile's edge in points (128, 148 or 172); the icon follows it.
    func setEdge(_ e: CGFloat) {
        edge = e
        widthC?.constant = e
        heightC?.constant = e
        let k = e / 148
        iconSize.forEach { $0.constant = 58 * k }
        placeIcon()
    }

    /// Sets the tile's width independently of its height (260 pt scaled in Text mode, `edge` elsewhere).
    func setWidth(_ w: CGFloat) {
        widthC?.constant = w
    }

    /// The icon sits under the chip, which does not scale: its bottom is at 26 pt in every tile size. The text line under the name shrinks
    /// with a Compact tile so it ends inside the tile's bottom edge.
    private func placeIcon() {
        iconTop?.constant = hasChip ? 30 : 24 * edge / 148
        queryHeight.constant = edge < 148 ? 20 : 28
    }

    /// Shows the mode chip (the Subject tile only) in `color`.
    func setChip(_ name: String?, color: NSColor) {
        hasChip = name != nil
        chip.isHidden = name == nil
        chip.mouseRole = name == nil ? nil : .chip
        chipLabel.stringValue = name ?? ""
        chipDot.layer?.backgroundColor = color.cgColor
        placeIcon()
    }

    /// The tile under the ring reads its secondary text (the typed words, the hint, the chip) in the theme's text colour, a little softer.
    func setFocused(_ on: Bool) {
        guard let t = theme else { return }
        let c = on ? t.text.withAlphaComponent(Shell.focusedSecondaryAlpha) : t.secondary
        queryLabel.textColor = c
        textQueryLabel.textColor = on ? (hintShown ? c : t.text) : t.secondary
        detailLabel.textColor = c
        chipLabel.textColor = c
    }

    /// A light wash while the pointer is over this tile. It never moves the focus ring.
    func setPointerHover(_ on: Bool) {
        guard let t = theme else { return }
        let base = t.pane
        layer?.backgroundColor = (on ? base.blended(withFraction: 0.35, of: Shell.hoverFill(t)) ?? base : base).cgColor
    }

    func chipContains(_ windowPoint: NSPoint) -> Bool {
        guard !chip.isHidden else { return false }
        return chip.convert(chip.bounds, to: nil).insetBy(dx: -4, dy: -6).contains(windowPoint)
    }

    func setChipHovered(_ on: Bool) {
        guard let t = theme, !chip.isHidden else { return }
        let base = t.isDark ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.6)
        chip.layer?.backgroundColor = (on ? Shell.hoverFill(t) : base).cgColor
    }

    func apply(_ t: Theme) {
        theme = t
        layer?.cornerRadius = Shell.tileRadius(t)
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = t.pane.cgColor
        queryLabel.font = t.font(-2, weight: .regular)
        queryLabel.textColor = t.secondary
        textQueryLabel.font = t.font(0, weight: .medium)
        textQueryLabel.textColor = t.text
        detailLabel.font = t.font(-3, weight: .regular)
        detailLabel.textColor = t.secondary
        answerLabel.font = .systemFont(ofSize: 36, weight: .semibold)
        answerLabel.textColor = t.text
        nameLabel.font = t.font(0, weight: .semibold)
        nameLabel.textColor = t.text
        iconView.contentTintColor = t.secondary
        chipLabel.font = .systemFont(ofSize: 10, weight: .semibold)
        chipLabel.textColor = t.secondary
        chip.layer?.cornerRadius = 9
        chip.layer?.backgroundColor = (t.isDark ? NSColor.black.withAlphaComponent(0.22) : NSColor.white.withAlphaComponent(0.6)).cgColor
    }

    /// Enters from the left over `Shell.tileSlideDuration` while fading in.
    func slideIn() {
        guard let layer else { return }
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = -24
        slide.toValue = 0
        slide.isAdditive = true
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [slide, fade]
        group.duration = Shell.tileSlideDuration
        group.timingFunction = Shell.ringCurve
        layer.add(group, forKey: "enter")
    }

    /// A press: the tile shrinks to 96% about its centre over 120 ms, easing out, and stays there until the panel closes.
    func pulse() {
        guard let layer else { return }
        let c = CGPoint(x: bounds.midX - layer.anchorPoint.x * bounds.width, y: bounds.midY - layer.anchorPoint.y * bounds.height)
        var m = CATransform3DMakeTranslation(c.x, c.y, 0)
        m = CATransform3DScale(m, Shell.pulseScale, Shell.pulseScale, 1)
        m = CATransform3DTranslate(m, -c.x, -c.y, 0)
        let press = CABasicAnimation(keyPath: "transform")
        press.fromValue = CATransform3DIdentity
        press.toValue = m
        press.duration = Shell.pulseDuration
        press.timingFunction = CAMediaTimingFunction(name: .easeOut)
        press.fillMode = .forwards
        press.isRemovedOnCompletion = false
        layer.add(press, forKey: "pulse")
    }

    func clearPulse() { layer?.removeAnimation(forKey: "pulse") }

    func setField(_ f: NSTextField) {
        field = f
        f.translatesAutoresizingMaskIntoConstraints = false
        fieldHolder.addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: fieldHolder.leadingAnchor),
            f.trailingAnchor.constraint(equalTo: fieldHolder.trailingAnchor),
            f.centerYAnchor.constraint(equalTo: fieldHolder.centerYAnchor),
        ])
    }

    /// Replaces the tile's icon with the real one when it finishes loading; the tile already drew the placeholder.
    func swapIcon(_ icon: NSImage) { iconView.image = icon }

    /// `query` is what the tile's text field holds and `hint` what to say while it is empty; both only when `showsField`.
    /// `subline` shows a quiet line under the name when `showsField` is false (Leader path, Action keycap hint).
    /// The letters of `query` that the name contains, in order, are underlined in it.
    func set(icon: NSImage?, text: String, query: String = "", hint: String = "", subline: String? = nil, showsField: Bool, symbol: String? = nil, underlines: Bool = true) {
        isTextLayout = false
        textQueryLabel.isHidden = true
        detailLabel.isHidden = true
        answerLabel.isHidden = true
        emojiLabel.isHidden = true
        iconView.isHidden = false
        nameLabel.isHidden = false
        queryLabel.isHidden = false
        field?.isHidden = !showsField
        if let icon { iconView.image = icon; iconView.contentTintColor = nil }
        else if let symbol {
            iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 34 * edge / 148, weight: .light))
            iconView.contentTintColor = theme?.text.withAlphaComponent(0.88)
        } else { iconView.image = nil }
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        centered.lineBreakMode = .byTruncatingTail
        let name = NSMutableAttributedString(string: text, attributes: [.font: nameLabel.font as Any, .foregroundColor: nameLabel.textColor as Any, .paragraphStyle: centered])
        if showsField && underlines && !query.isEmpty { Self.underline(query, in: name) }
        nameLabel.attributedStringValue = name
        hintShown = showsField && query.isEmpty && !hint.isEmpty
        queryLabel.maximumNumberOfLines = hintShown ? 2 : 1
        queryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        let subText = showsField ? (hintShown ? hint : query) : (subline ?? "")
        // A lone Return glyph is one thin stroke whose antialiased stem drops to 4.35:1 on Daylight at 11 pt regular;
        // drawing it at body size semibold keeps it above 4.5:1 on both appearances.
        if let t = theme { queryLabel.font = subText == "↵" ? t.font(0, weight: .semibold) : t.font(-2, weight: .regular) }
        queryLabel.stringValue = subText
    }

    /// Text mode Subject tile: 260-pt field with the typed expression at top and the answer at 36 pt in the bottom right.
    func setTextMode(query: String, hint: String, answer: String?, detail: String?) {
        isTextLayout = true
        field?.isHidden = false
        iconView.isHidden = true
        nameLabel.isHidden = true
        queryLabel.isHidden = true
        emojiLabel.isHidden = true
        textQueryLabel.isHidden = false
        hintShown = query.isEmpty && !hint.isEmpty
        textQueryLabel.alignment = hintShown ? .center : .left
        textQueryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        textQueryLabel.stringValue = hintShown ? hint : query
        let trimmedQuery = query.trimmingCharacters(in: .whitespaces).lowercased()
        let trimmedDetail = (detail ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let duplicatesQuery = !trimmedQuery.isEmpty && (trimmedDetail == trimmedQuery || trimmedDetail == "calculator · " + trimmedQuery)
        let showDetail = !trimmedDetail.isEmpty && !duplicatesQuery && answer != nil
        detailLabel.isHidden = !showDetail
        detailLabel.stringValue = showDetail ? (detail ?? "") : ""
        if let answer, !answer.isEmpty {
            answerLabel.isHidden = false
            let maxW = max(120, (widthC?.constant ?? Shell.textTileWidth) - 28)
            var pt: CGFloat = 36 * edge / 148
            for candidate in [36, 28, 22, 18] as [CGFloat] {
                let s = candidate * edge / 148
                let w = (answer as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: s, weight: .semibold)]).width
                pt = s
                if w <= maxW { break }
            }
            answerLabel.font = .systemFont(ofSize: pt, weight: .semibold)
            answerLabel.stringValue = answer
        } else {
            answerLabel.isHidden = true
            answerLabel.stringValue = ""
        }
    }

    /// Emoji mode Subject tile: chosen emoji large in the tile, search hint or typed query below.
    func setEmojiTile(glyph: String?, query: String, hint: String) {
        isTextLayout = false
        field?.isHidden = false
        textQueryLabel.isHidden = true
        detailLabel.isHidden = true
        answerLabel.isHidden = true
        nameLabel.isHidden = true
        queryLabel.isHidden = false
        if let glyph {
            iconView.isHidden = true
            emojiLabel.isHidden = false
            emojiLabel.font = NSFont(name: "Apple Color Emoji", size: 54 * edge / 148) ?? .systemFont(ofSize: 54 * edge / 148)
            emojiLabel.stringValue = glyph
        } else {
            emojiLabel.isHidden = true
            iconView.isHidden = false
            iconView.image = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 34 * edge / 148, weight: .light))
            iconView.contentTintColor = theme?.text.withAlphaComponent(0.88)
        }
        hintShown = query.isEmpty && !hint.isEmpty
        queryLabel.maximumNumberOfLines = 1
        queryLabel.lineBreakMode = hintShown ? .byTruncatingTail : .byTruncatingHead
        queryLabel.stringValue = hintShown ? hint : query
    }

    var debugName: (text: String, rect: NSRect)? { nameLabel.isHidden || nameLabel.stringValue.isEmpty ? nil : (nameLabel.stringValue, nameLabel.convert(nameLabel.bounds, to: nil)) }
    var debugQuery: (text: String, isHint: Bool) { (isTextLayout ? textQueryLabel.stringValue : queryLabel.stringValue, hintShown) }
    var debugQueryFit: (lines: Int, whole: Bool, endShown: Bool)? {
        guard !hintShown else { return nil }
        let label = isTextLayout ? textQueryLabel : queryLabel
        guard !label.stringValue.isEmpty else { return nil }
        layoutSubtreeIfNeeded()
        let whole = label.fittingSize.width <= label.frame.width + 0.5
        let endShown = whole || label.lineBreakMode == .byTruncatingHead
        return (label.maximumNumberOfLines, whole, endShown)
    }
    var debugAnswer: (text: String, fontSize: CGFloat)? { answerLabel.isHidden || answerLabel.stringValue.isEmpty ? nil : (answerLabel.stringValue, answerLabel.font?.pointSize ?? 0) }
    var debugDetail: String? { detailLabel.isHidden || detailLabel.stringValue.isEmpty ? nil : detailLabel.stringValue }
    var debugEmojiGlyph: (glyph: String, fontSize: CGFloat)? { emojiLabel.isHidden || emojiLabel.stringValue.isEmpty ? nil : (emojiLabel.stringValue, emojiLabel.font?.pointSize ?? 0) }
    var debugFieldDrawn: Bool { fieldHolder.alphaValue > 0 && field?.isHidden == false }
    /// Whether the tile's drawn parts all lie inside it and the icon clears the chip above it.
    var debugFits: Bool {
        layoutSubtreeIfNeeded()
        let parts = [iconView, nameLabel, queryLabel, textQueryLabel, detailLabel, answerLabel, emojiLabel, chip].filter { !$0.isHidden }
        let inside = parts.allSatisfy { bounds.contains($0.frame) }
        return inside && (chip.isHidden || iconView.isHidden || iconView.frame.maxY <= chip.frame.minY)
    }
    var debugChip: (text: String, dot: NSColor?)? { chip.isHidden ? nil : (chipLabel.stringValue, chipDot.layer?.backgroundColor.flatMap { NSColor(cgColor: $0) }) }
    var debugChipFrame: NSRect? { chip.isHidden ? nil : chip.convert(chip.bounds, to: nil) }
    var debugEdge: CGFloat { edge }
    var debugUnderlined: String {
        let a = nameLabel.attributedStringValue
        var out = ""
        a.enumerateAttribute(.underlineStyle, in: NSRange(location: 0, length: a.length)) { v, r, _ in
            if (v as? Int ?? 0) != 0 { out += (a.string as NSString).substring(with: r) }
        }
        return out
    }

    /// Underlines the characters at `scalars` (Unicode scalar positions, as the core counts them); positions past the end are ignored.
    fileprivate static func underline(scalars: [Int], in name: NSMutableAttributedString) {
        let wanted = Set(scalars)
        var at = 0
        var offset = 0
        for u in name.string.unicodeScalars {
            let len = String(u).utf16.count
            if wanted.contains(at) { name.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: offset, length: len)) }
            at += 1
            offset += len
        }
    }

    fileprivate static func underline(_ query: String, in name: NSMutableAttributedString) {
        let n = name.string as NSString
        var hits: [NSRange] = []
        var from = 0
        for ch in query where !ch.isWhitespace {
            let r = n.range(of: String(ch), options: [.caseInsensitive, .diacriticInsensitive], range: NSRange(location: from, length: n.length - from))
            if r.location == NSNotFound { return }
            hits.append(r)
            from = r.location + r.length
        }
        for r in hits { name.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r) }
    }
}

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

private extension NSTextField {
    /// Whether the last 10 pt of the drawn field hold ink: a text cut at a word, or clipped, leaves that edge blank, while "…" fills it.
    var drawsEllipsis: Bool {
        guard let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return false }
        cacheDisplay(in: bounds, to: rep)
        let w = rep.pixelsWide, h = rep.pixelsHigh
        let scale = CGFloat(w) / max(bounds.width, 1)
        let from = max(0, w - Int(10 * scale))
        for x in from..<w { for y in 0..<h { if (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3 { return true } } }
        return false
    }
}

final class RowView: NSView {
    /// Below the window's own size priority (500) and above a badge's (.defaultLow, 250), so a badge is cut before a title.
    static let titleResistance = NSLayoutConstraint.Priority(490)
    private(set) var title: String
    private(set) var badge: String?
    /// Optional 24-pt keycap in the first column (Leader mode).
    let leadingKeycap: String?
    /// The right-hand column, such as "alias sf", "0x26" or "›".
    private(set) var trailing: String?
    /// What the row's icon was asked for, so an icon that loads late finds its row; see `IconCache`.
    private(set) var iconKey: String?
    /// Rows with the same structure have the same views and constraints and differ only in text and icon, which is what lets the list reuse them.
    let structure: String
    private var iconView: NSImageView?
    private var badgeField: NSTextField?
    private var titleInk: NSColor = .labelColor
    private var titleFont: NSFont = .systemFont(ofSize: 13)
    /// Whether the trailing text is a key, drawn on a small rounded cap; other trailing text (an alias row's "alias sf") stays plain.
    let keycap: Bool
    /// Set on two-line rows, to check the type and age is drawn whole.
    private(set) var subtitleField: NSTextField?
    private(set) var titleField: NSTextField?
    private(set) var trailingField: NSTextField?
    private(set) var leadingKeycapBox: NSView?
    /// Whether the row does something that cannot be undone: its text is red, and when chosen its fill is.
    let isDanger: Bool
    /// The chosen row. The pointer wash never covers it.
    let isSelected: Bool
    /// The keycaps at the right, one per key.
    let keyCaps: [String]
    /// A selection ink that is light reads best as white on the deepened fill; a dark one (phosphor on amber) stays as the theme has it.
    static func keycapInk(_ c: NSColor) -> NSColor { (c.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.5 ? .white : c }
    static let minWidth: CGFloat = 300
    /// The badge of a leader key that opens a group of keys.
    static let groupChevron = "›"
    /// On a glass theme the selected row is filled with the mode's colour and its text is white, its second line white at 82%;
    /// other themes keep their own selection ink.
    static let selectedSecondaryAlpha: CGFloat = 0.82

    /// Everything that decides which views the row has and how they are coloured, as one string; the title, badge, trailing text and icon image are left out.
    static func structure(icon: NSImage?, leadingKeycap: String?, badge: String?, trailing: String?, keycap: Bool, keys: [String], danger: Bool, action: Bool, query: String, indices: [Int], twoLines: Bool, selected: Bool) -> String {
        [selected, twoLines, icon != nil, icon?.isTemplate ?? false, badge != nil, badge == groupChevron, trailing != nil, trailing == groupChevron, keycap, danger, action, !query.isEmpty || !indices.isEmpty]
            .map { $0 ? "1" : "0" }.joined() + "|" + (leadingKeycap ?? "") + "|" + keys.joined(separator: ",")
    }

    /// Gives a row of the same `structure` new content: only strings and the icon change, so no view is built and no constraint added.
    func recycle(title: String, badge: String?, trailing: String?, icon: NSImage?, iconKey: String?, query: String, indices: [Int]) {
        self.title = title
        self.badge = badge
        self.trailing = trailing
        self.iconKey = iconKey
        if let titleField {
            if query.isEmpty && indices.isEmpty {
                titleField.stringValue = title
            } else {
                let para = NSMutableParagraphStyle()
                para.lineBreakMode = .byTruncatingTail
                let a = NSMutableAttributedString(string: title, attributes: [.font: titleFont, .foregroundColor: titleInk, .paragraphStyle: para])
                if indices.isEmpty { PaneView.underline(query, in: a) } else { PaneView.underline(scalars: indices, in: a) }
                titleField.attributedStringValue = a
            }
        }
        badgeField?.stringValue = badge ?? ""
        trailingField?.stringValue = trailing ?? ""
        if let icon { iconView?.image = icon }
    }

    func setIcon(_ image: NSImage) { iconView?.image = image }
    var currentIcon: NSImage? { iconView?.image }
    /// Rows built since launch (not recycled); a proof reads it to show a refresh reuses rows.
    static var built = 0

    /// `indices` (from the core's ranking) underline exactly the characters it matched; without them `query` underlines its letters in order.
    init(theme: Theme, icon: NSImage?, iconKey: String? = nil, leadingKeycap: String? = nil, title: String, badge: String?, trailing: String? = nil, keycap: Bool = false, keys: [String] = [], danger: Bool = false, action: Bool = false, query: String = "", indices: [Int] = [], twoLines: Bool = false, selected: Bool = false) {
        Self.built += 1
        self.title = title
        self.badge = badge
        self.iconKey = iconKey
        self.structure = Self.structure(icon: icon, leadingKeycap: leadingKeycap, badge: badge, trailing: trailing, keycap: keycap, keys: keys, danger: danger, action: action, query: query, indices: indices, twoLines: twoLines, selected: selected)
        self.leadingKeycap = leadingKeycap
        self.trailing = trailing
        self.isSelected = selected
        self.keycap = keycap
        self.isDanger = danger
        self.keyCaps = keys
        super.init(frame: .zero)
        wantsLayer = true
        let glass = theme.material == "glass"
        let ink: (text: NSColor, secondary: NSColor)? = selected
            ? (glass || danger ? (NSColor.white, NSColor.white.withAlphaComponent(Self.selectedSecondaryAlpha)) : (theme.selection.text, theme.selection.secondary))
            : nil
        let leadingView: NSView?
        if let key = leadingKeycap {
            let box = NSView()
            box.wantsLayer = true
            box.layer?.cornerRadius = 6
            box.layer?.cornerCurve = .continuous
            box.layer?.backgroundColor = (theme.isDark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.07)).cgColor
            let kl = NSTextField(labelWithString: key)
            kl.font = .monospacedSystemFont(ofSize: 12, weight: .semibold)
            kl.alignment = .center
            kl.textColor = theme.text
            kl.identifier = NSUserInterfaceItemIdentifier("keycap")
            kl.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(kl)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalToConstant: Shell.leaderKeycapSide),
                box.heightAnchor.constraint(equalToConstant: Shell.leaderKeycapSide),
                kl.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                kl.centerYAnchor.constraint(equalTo: box.centerYAnchor),
            ])
            leadingKeycapBox = box
            leadingView = box
        } else if let icon {
            let side: CGFloat = twoLines ? 24 : 22
            let img = NSImageView(image: icon)
            // Template symbols (Clipboard's text and link icons, the fallbacks', Text alternatives') take the row's secondary ink, so they stay readable on reverse-video
            // highlights and follow the theme's grey elsewhere instead of AppKit's default.
            if icon.isTemplate { img.contentTintColor = ink?.secondary ?? theme.secondary }
            // An action's symbol takes the title's ink: white when chosen, red for what cannot be undone.
            if action || !keys.isEmpty || danger { img.contentTintColor = ink?.text ?? (danger ? Shell.destructiveInk(theme) : theme.text) }
            img.widthAnchor.constraint(equalToConstant: side).isActive = true
            img.heightAnchor.constraint(equalToConstant: side).isActive = true
            iconView = img
            leadingView = img
        } else {
            leadingView = nil
        }
        let t = NSTextField(labelWithString: title)
        t.font = theme.font()
        t.textColor = ink?.text ?? (danger ? Shell.destructiveInk(theme) : theme.text)
        titleInk = t.textColor ?? theme.text
        titleFont = t.font ?? theme.font()
        if danger && ink == nil { t.identifier = NSUserInterfaceItemIdentifier("danger") }
        if !query.isEmpty || !indices.isEmpty {
            // An attributed value replaces the label's own paragraph style, whose default clips at a word; the break mode has to ride in the string.
            let para = NSMutableParagraphStyle()
            para.lineBreakMode = .byTruncatingTail
            let a = NSMutableAttributedString(string: title, attributes: [.font: t.font as Any, .foregroundColor: t.textColor as Any, .paragraphStyle: para])
            if indices.isEmpty { PaneView.underline(query, in: a) } else { PaneView.underline(scalars: indices, in: a) }
            t.attributedStringValue = a
        }
        // A title longer than the row gives way (its end is cut). At the default 750 it would outrank the window's own size (500), and
        // AppKit would widen the window to fit it, to the right of its fixed left edge.
        // A label cut by a truncating break mode still wraps while its line limit is 0, and with a limit of 1 alone it is cut at a word with no ellipsis;
        // single-line mode is what draws "…" at the end instead of a second line over the next row.
        t.lineBreakMode = .byTruncatingTail
        t.maximumNumberOfLines = 1
        t.usesSingleLineMode = true
        t.setContentCompressionResistancePriority(Self.titleResistance, for: .horizontal)
        titleField = t
        var views: [NSView] = leadingView.map { [$0, t] } ?? [t]
        if twoLines {
            // Prototype rows: the title is cut at its end over a "type · age" line that always shows.
            t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let b = NSTextField(labelWithString: badge ?? "")
            b.font = theme.font(-2, weight: .regular)
            b.textColor = ink?.secondary ?? theme.secondary
            b.identifier = NSUserInterfaceItemIdentifier("row-badge")
            // A long path gives way (its middle is cut) so the line never widens the window.
            b.lineBreakMode = .byTruncatingMiddle
            b.maximumNumberOfLines = 1
            b.usesSingleLineMode = true
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            subtitleField = b
            badgeField = b
            let col = NSStackView(views: [t, b])
            col.orientation = .vertical
            col.alignment = .leading
            col.spacing = 1
            views = leadingView.map { [$0, col] } ?? [col]
        } else if let badge {
            let b = NSTextField(labelWithString: badge)
            // The chevron is one thin stroke: at the badges' small size its antialiased stem never darkens to the grey (3.8:1 over a white
            // window under Daylight), so it takes the title's size, as a disclosure chevron does.
            b.font = badge == Self.groupChevron ? theme.font(weight: .medium) : theme.font(-2, weight: .regular)
            b.textColor = ink?.secondary ?? theme.secondary
            b.identifier = NSUserInterfaceItemIdentifier("row-badge")
            // A long path gives way (its middle is cut) before the title does.
            b.lineBreakMode = .byTruncatingMiddle
            b.maximumNumberOfLines = 1
            b.usesSingleLineMode = true
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            badgeField = b
            views.append(b)
        }
        let s = NSStackView(views: views)
        s.spacing = 10
        s.translatesAutoresizingMaskIntoConstraints = false
        addSubview(s)
        var pins = [
            heightAnchor.constraint(equalToConstant: twoLines ? Shell.rowHeight : 34),
            s.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            s.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: Self.minWidth),
        ]
        if !keys.isEmpty {
            let k = KeycapStack(keys: keys, theme: theme, selected: selected && (glass || danger), ink: selected && !glass && !danger ? Self.keycapInk(theme.selection.text) : nil)
            k.translatesAutoresizingMaskIntoConstraints = false
            addSubview(k)
            pins += [k.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), k.centerYAnchor.constraint(equalTo: centerYAnchor),
                     s.trailingAnchor.constraint(lessThanOrEqualTo: k.leadingAnchor, constant: -10)]
        } else if let trailing {
            let r = NSTextField(labelWithString: trailing)
            r.font = trailing == Self.groupChevron ? theme.font(weight: .medium) : .systemFont(ofSize: 11.5, weight: .regular)
            r.textColor = ink?.secondary ?? theme.secondary
            r.identifier = NSUserInterfaceItemIdentifier("row-badge")
            r.lineBreakMode = .byTruncatingTail
            r.maximumNumberOfLines = 1
            r.usesSingleLineMode = true
            // Keycaps and chevrons stay whole; value text (Also understood, aliases) yields to the row title before crushing it.
            r.setContentCompressionResistancePriority(keycap || trailing == Self.groupChevron ? .defaultHigh : NSLayoutConstraint.Priority(400), for: .horizontal)
            r.translatesAutoresizingMaskIntoConstraints = false
            trailingField = r
            if keycap {
                // The canvas draws the key as a small rounded keycap behind the glyph.
                let cap = NSView()
                cap.wantsLayer = true
                cap.layer?.cornerRadius = 5
                cap.layer?.cornerCurve = .continuous
                // Light text sits on a darker cap and dark text on a lighter one, so the cap never lowers the glyph's contrast.
                let light = ((ink?.text ?? theme.text).usingColorSpace(.sRGB)?.brightnessComponent ?? 1) > 0.5
                cap.layer?.backgroundColor = (light ? NSColor.black : NSColor.white).withAlphaComponent(0.16).cgColor
                cap.translatesAutoresizingMaskIntoConstraints = false
                cap.addSubview(r)
                addSubview(cap)
                pins += [r.centerXAnchor.constraint(equalTo: cap.centerXAnchor), r.centerYAnchor.constraint(equalTo: cap.centerYAnchor),
                         cap.widthAnchor.constraint(equalTo: r.widthAnchor, constant: 12), cap.heightAnchor.constraint(equalToConstant: 18),
                         cap.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), cap.centerYAnchor.constraint(equalTo: centerYAnchor),
                         s.trailingAnchor.constraint(lessThanOrEqualTo: cap.leadingAnchor, constant: -10)]
            } else {
                addSubview(r)
                pins += [r.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9), r.centerYAnchor.constraint(equalTo: centerYAnchor),
                         s.trailingAnchor.constraint(lessThanOrEqualTo: r.leadingAnchor, constant: -10)]
            }
        } else {
            pins.append(s.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -9))
        }
        NSLayoutConstraint.activate(pins)
    }

    required init?(coder: NSCoder) { fatalError() }
}
