import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Panes (Quicksilver-style) launcher. It opens with the subject pane alone; the action pane joins when there is a result and the target pane only when the action needs one.
@MainActor
final class PanelController: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    let core: Core
    let plugins: Plugins
    let pluginQueue = DispatchQueue(label: "qwerky.plugins")
    let fileQueue = DispatchQueue(label: "qwerky.files", qos: .userInitiated)
    /// Changes with each query and each show; a late plugin answer for an older number keeps its warnings but its rows are dropped.
    var generation = 0
    /// Newest query number, readable from the plugin queue so superseded searches skip themselves.
    let latest = LatestGeneration()
    /// Where a plugin's copy action writes; a test can point it at a private pasteboard.
    var pasteboard: NSPasteboard = .general
    var pluginWarnings: [String] = []
    let panel: LauncherPanel
    let field = NSTextField()
    let aliasField = NSTextField()
    let panes: [PaneView]
    let listStack = NSStackView()
    /// The list scrolls inside a fixed height; the window stays the height it had when eight rows showed.
    let listScroll = NSScrollView()
    let listDoc = FlippedDoc()
    /// A wash behind the row under the pointer. It is not the selection.
    let hover = NSView()
    let modeBar = ModeBar()
    var modeBarHost: NSView?
    var modeButtonsShown = false
    var press: (point: NSPoint, role: MouseRole?, event: NSEvent)?
    var dragStarted = false
    var draggingOut = false
    let quickLook = QuickLookPreview()
    var lastScrolledSel = -1
    var lastScrolledCount = -1
    /// A glass side panel opened by a right-click on a clipboard entry, an emoji or a text answer.
    var extraSide: (title: String, lines: [SidePanelView.Line], run: (Int) -> Void)?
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
    var chipMenu: NSMenu?
    /// Clipboard mode's loose glass preview side panel, 10 pt to the right of the list.
    let previewStack = NSStackView()
    var previewHost: NSView?
    /// The tray (one surface holding the tiles), the list under it, and the shortcut sheet that takes the list's place while ⌘ is held.
    var trayHost: NSView?
    var listHost: NSView?
    var sheetHost: NSView?
    var surfaceConstraints: [NSLayoutConstraint] = []
    var trayWidthC: NSLayoutConstraint?
    var listWidthC: NSLayoutConstraint?
    var listHeightC: NSLayoutConstraint?
    /// The scroll view inside the list surface takes the list's final height at once, while `listHeightC` glides; see `setListHeight`.
    var listScrollHeightC: NSLayoutConstraint?
    var trayHeightC: NSLayoutConstraint?
    let ringFill = PassthroughView()
    let ringLine = RingLineView()
    let sheet = ShortcutSheet()
    var sheetToken = 0
    /// Whether the list surface's height, the tray's width or the ring is mid-glide, so a key that moves them at once knows to replace the glide.
    var listGliding = false
    var trayGliding = false
    /// The width the running tray glide ends at, and which glide that is, so a refresh that asks for the same width leaves it running and a
    /// replaced glide's completion cannot mark the new one finished.
    var trayTarget: CGFloat?
    var trayGlideToken = 0
    var ringGliding = false
    var sheetVisible = false
    /// Set by Tab and Shift-Tab: the ring glides to the next tile; every other change puts it where it belongs at once.
    var ringGlides = false
    /// Whether the list had rows at the last layout, so its first rows grow in and later changes only resize it.
    var listWasShown = false
    /// What the list shows: `coreHits` (apps now; apps, files and folders once the file search answers) then `pluginHits`.
    var results: [Hit] = []
    var coreHits: [Hit] = []
    var pluginHits: [Hit] = []
    var sel = 0
    var focus = 0
    var actionIdx = 0
    /// Folders entered with → (the last one is shown); each remembers the query and row to return to with ←.
    struct Level { let dir: String; let backQuery: String }
    var levels: [Level] = []
    /// The browsed folder's children are in memory (read off the main thread after → or ←); until then the list is empty.
    var browseReady = false
    /// Set after "Create alias" on the empty state: the next result chosen gets this alias.
    var pendingAlias: String?
    /// Searches (files, plugins) that have not answered the newest keystroke yet; "Nothing found" waits for none.
    var pendingAnswers = 0
    var scroll = 0
    /// Set by `reload`: the path to keep highlighted when the list is rebuilt.
    var keeping: String?
    static let maxRows = Shell.maxRows
    /// What the Action pane offers depends on the item: apps, files and folders each get their own list (`actionList`).
    enum Act { case open, openWith, browse, show, copyPath, alias, hide, quit, trash, copyText, paste, useSubject, upper, parent, contents }
    /// The canvas groups actions as Suggested, the item's own, and what cannot be undone (shown in red).
    enum Group { case suggested, item, danger }
    struct ActionRow {
        let act: Act; let title: String; let keys: String?; let symbol: String; let group: Group?
        var destructive: Bool { act == .quit || act == .trash }
    }
    /// Actions that ask for something in the Target pane before they run. Quit and Move to Trash ask for a confirmation instead.
    static func needsTarget(_ a: Act) -> Bool { a == .alias || a == .openWith }
    /// What was typed in the Action tile: only the actions whose name holds those letters in order are listed.
    var actionFilter = ""
    /// Whether the Action tile is on Quit or Move to Trash, so the ring and its fill are red; the tile's own text keeps the theme's ink.
    var tileRed = false
    /// Whether the ⌘K panel's filter holds the keyboard, so closing the panel hands it back to the tile that had it.
    var sideHoldsKeys = false
    let actionField = NSTextField()
    /// The strip under the tray that asks before something that cannot be undone; nil when nothing waits for a second Return.
    enum Confirm {
        case quit([Hit]), trash([Hit]), forget(Hit), clip(key: String, label: String)
    }
    var confirming: Confirm?
    let strip = ConfirmStrip()
    var stripHost: NSView?
    /// The ⌘K panel, its glass, and the letters typed in its filter.
    let side = SidePanelView()
    var sideHost: NSView?
    var menuFilter = ""
    /// True during the 120 ms pulse before the panel closes: keys are ignored, as in the close itself.
    var pulsing = false
    /// Apps that can open the chosen file, default first, for "Open with…"; read when that action is chosen.
    var openWithApps: [URL] = []
    var openWithPath = ""
    var owIdx = 0
    /// The ⌘K menu: nil while closed.
    enum MenuAct { case shortcut, removeShortcut, alias, pin, hide, forget }
    struct MenuRow { let act: MenuAct; let title: String; let value: String; let symbol: String; var danger = false; var separated = false }
    var menu: [MenuRow]?
    var menuIdx = 0
    /// Every ⌘K row before the filter in the side panel narrows `menu`.
    var menuAll: [MenuRow] = []
    /// While true the next key combination becomes the chosen item's global shortcut.
    var recording = false
    var recordingFor: Hit?
    /// Pins, hidden items and per-item shortcuts. `onItems` saves a change and answers false when it cannot be kept (a shortcut another app holds).
    var items = ItemPrefs()
    var onItems: ((ItemPrefs) -> Bool)?
    /// App, file-type and folder icons, drawn in the background and kept to `IconCache.defaultLimit`.
    lazy var icons: IconCache = {
        let c = IconCache()
        c.onLoaded = { [weak self] keys in self?.iconsArrived(keys) }
        return c
    }()
    /// Rows the list drew before and can draw again, by `RowView.structure`, all built for the current `theme`; a refresh reconfigures one instead of building a view tree per row.
    var rowPool: [String: [RowView]] = [:]
    static let rowPoolLimit = 64
    /// Keeps a row that left the list for the next refresh. A row's `mouseRole` is cleared with it so the pointer never lands on a stale one.
    func shelve(_ row: RowView) {
        row.mouseRole = nil
        var spares = rowPool[row.structure, default: []]
        if spares.count < Self.rowPoolLimit { spares.append(row) }
        rowPool[row.structure] = spares
    }
    /// The icon key each of the three tiles shows, so a late icon lands on the tile that asked for it.
    var tileIconKeys: [String?] = [nil, nil, nil]
    /// Items collected with the comma (or returned by an action); the next action runs on them and the item under the cursor.
    var held = HeldItems()
    /// What each proxy object turned into at this opening, and the ones still being read; both start empty at every show.
    var proxyCache: [String: [Hit]] = [:]
    var proxyLoading = Set<String>()
    var proxyResolver = ProxyResolver.live
    /// Proofs replace this so a reveal never opens a Finder window.
    var revealPaths: ([String]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0.map { URL(fileURLWithPath: $0) }) }
    /// The mode the panel is in; each open starts in `defaultMode`.
    var mode = Mode.search
    var defaultMode = Mode.search
    /// Settings > General > Switch modes as you type.
    var switchesModes = true
    /// The mode was chosen by the text typed, not by hand; only such a mode goes back to Search when the text loses its shape.
    var modeAuto = false
    /// ⌘1 right after an automatic switch keeps the text in Search; typing does not switch again until the field empties or the panel closes.
    var searchPinned = false
    /// Whether a Search opening shows the last command run again; kept in memory only, so a restart starts clean.
    var reopensLastCommand = true
    /// The rows a search with no result offers, in order, and the site "Search the web" opens (Settings).
    var fallbacks: [Fallback] = Fallback.allCases {
        didSet { if fallbacks != oldValue, panel.isVisible { refresh() } }
    }
    var webEngine = WebEngine.duckDuckGo
    /// Where Text mode's currency answers get their rates; nil answers from the table built into the app.
    var rates: RateService?
    /// How the two outward fallbacks leave the app; the proofs replace them so no browser or Finder window opens.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    var searchInsideFiles: (String) -> Void = { _ = InsideFilesSearch.open(words: $0) }
    /// The chosen fallback row of the empty state.
    var fallbackIdx = 0
    /// The Search list's No results as last drawn once every search had answered: its query, typed words and fallback rows. The next key
    /// draws it again until that key's own searches answer, so the rows never blank in between. Nil while the list shows anything else.
    var noResultsDrawn: (query: String, words: String, fallbacks: [Fallback])?
    var lastCommand: (typed: String, path: String)?
    /// Leader mode: the keys pressed so far and the tree they walk (read again at each open, so an edit to leader.txt shows at once).
    var leaderPath: [Character] = []
    var leaderRoots: [LeaderNode] = []
    var leaderProblems: [String] = []
    /// Where leader.txt lives; nil leaves the tree empty.
    var leaderDir: String?
    /// Clipboard mode reads this; nil shows an empty list.
    var history: ClipboardHistory?
    let emojiGrid = EmojiGrid()
    var emojiItems: [EmojiItem] = []
    var emojiSel = 0
    /// Text mode's "Also understood" rows (hex, in words, rounded, text changes) and which one is highlighted, if any (nil = primary answer).
    var textAlso: [TextAlternative] = []
    var textAlsoSel: Int?
    /// Number of wrong-key tray shakes in Leader mode, for proof verification.
    var debugShakeCount = 0
    /// What the shown row is, whether or not it takes the item actions: the row a person sees chosen.
    var shownHit: Hit? {
        mode != .clipboard && (!field.stringValue.isEmpty || !levels.isEmpty) && results.indices.contains(sel) && !results[sel].isPlugin ? results[sel] : nil
    }
    /// The shown item when it is an app, file or folder; Text answers have their own actions.
    var current: Hit? { shownHit.flatMap { $0.isText ? nil : $0 } }
    func runningApp(_ h: Hit) -> NSRunningApplication? {
        guard h.kind == "app" || h.kind == nil else { return nil }
        return NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == h.path }
    }
    /// Every action the shown item has; `actionList` is what is left after the Action tile's filter.
    func allActions(for h: Hit?) -> [ActionRow] {
        if collecting { return sharedActions(subjectItems) }
        if h?.isText == true {
            return [ActionRow(act: .copyText, title: "Copy answer", keys: "↵", symbol: "doc.on.doc", group: nil), ActionRow(act: .paste, title: "Paste", keys: "⌘↵", symbol: "doc.on.clipboard", group: nil),
                    ActionRow(act: .useSubject, title: "Use as subject", keys: "→", symbol: "arrow.right", group: nil), ActionRow(act: .upper, title: "UPPERCASE", keys: "⌘U", symbol: "textformat", group: nil)]
        }
        guard let h, !h.isPlugin else { return [ActionRow(act: .open, title: "Open", keys: "↵", symbol: "arrow.up.forward.app", group: .suggested)] }
        return allActionsForOne(h)
    }
    func allActionsForOne(_ h: Hit) -> [ActionRow] {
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
    var collecting: Bool { mode == .search && (!held.isEmpty || shownHit?.isProxy == true) }
    /// The held items and what is under the cursor; a proxy object stands for the items it resolved to.
    var subjectItems: [Hit] {
        let shown: [Hit]
        if let h = shownHit, !h.isText { shown = h.isProxy ? (proxyCache[h.path] ?? []) : [h] } else { shown = [] }
        return held.combined(with: shown)
    }
    /// What every item in the set offers, in the first item's order; what needs a Target pane or a single item (Open with…, Set alias…, Browse) is left out.
    func sharedActions(_ items: [Hit]) -> [ActionRow] {
        guard !items.isEmpty else { return [] }
        let lists = items.map { allActionsForOne($0) }
        let common = Set(Chain.common(lists.map { $0.map(\.act) }))
        return lists[0].filter { common.contains($0.act) && ![.openWith, .browse, .alias].contains($0.act) }
    }
    func actionList(for h: Hit?) -> [ActionRow] {
        let all = allActions(for: h)
        return actionFilter.isEmpty ? all : all.filter { ActionFilter.matches(actionFilter, $0.title) }
    }
    /// The chosen action; while the filter leaves none, a stand-in that is never run (`run` returns first).
    var actionNow: ActionRow {
        let l = actionList(for: shownHit)
        return l.indices.contains(actionIdx) ? l[actionIdx] : ActionRow(act: .open, title: "No action", keys: nil, symbol: "magnifyingglass", group: nil)
    }
    /// Pinned items first, hidden items gone; each keeps the order it had.
    func shape(_ hits: [Hit]) -> [Hit] {
        guard !items.hidden.isEmpty || !items.pinned.isEmpty else { return hits }
        let kept = hits.filter { !items.hidden.contains($0.path) }
        return kept.filter { items.pinned.contains($0.path) } + kept.filter { !items.pinned.contains($0.path) }
    }
    let backdrop = Backdrop()
    /// The selected row's fill; it lands on the row within one frame.
    let highlight = NSView()
    var highlightShown = false
    var hideToken = 0
    var rowView = NSView()
    /// True while the panel is open only to show a theme change made in Settings; it closes with that window.
    var previewing = false
    /// Set by the proofs: the panel stays up when another app takes the keyboard, so a capture or check never finds it gone.
    var staysOpen = false
    var pendingTheme: Theme?
    /// True during the 140 ms close: the panel still shows, but it is closing, so the shortcut reopens it and keys are ignored.
    var hiding = false
    let toast = Toast()
    var debugToast: String { toast.debugState }
    var debugToastFace: (text: String, label: NSRect, capsule: NSRect, radius: CGFloat, window: Int, visible: Bool) { toast.debugFace }
    /// False for snapshots, which capture a settled panel.
    var animates = true
    var moves: Bool { animates && !Motion.reduced && !Motion.off }
    /// Opens Settings when the person presses ⌘, inside the panel (keeps Settings reachable even when Show Qwerky in is Neither).
    var onSettings: (() -> Void)?
    /// Seconds after the last key before Search draws its result list; 0 draws it with every key. Only the real app and `--pause-proof` set it,
    /// so every other proof and snapshot sees the list at once.
    var listPause: TimeInterval = 0 { didSet { if listPause == 0 { revealList() } } }
    /// Once the list has appeared it follows every key, until the field is emptied or the panel closes (Quicksilver's behaviour).
    var listRevealed = false
    var revealToken = 0
    /// A new theme changes every row's colours and font, and `RowView.recycle` restyles nothing, so no row built for the old theme may be reused:
    /// the spare rows go, and so do the rows on screen, which the next refresh would otherwise shelve into the emptied pool.
    var theme: Theme {
        didSet {
            rowPool.removeAll()
            for v in listStack.arrangedSubviews where v is RowView { v.removeFromSuperview() }
        }
    }
    /// Shown under the panes when the chosen theme was unusable.
    var themeWarning: String? { didSet { refresh() } }

    /// Panel size from Settings (Compact, Regular, Large) is the tile's edge, 128, 148 or 172 pt, relative to Regular's 148.
    var scale: CGFloat = 1
    var tile: CGFloat { 148 * scale }
    /// Tiles showing at the last layout.
    var shownTiles = 1
    /// Width of the Subject tile: 260 pt (scaled) in Text mode, `tile` in every other mode.
    var subjectWidth: CGFloat { mode == .text ? Shell.textTileWidth * scale : tile }
    var trayWidth: CGFloat { Shell.inset * 2 + subjectWidth + (shownTiles > 1 ? CGFloat(shownTiles - 1) * (tile + Shell.gap) : 0) }
    var trayHeight: CGFloat { tile + Shell.inset * 2 }
    /// The list is as wide as the tray, and never narrower than 380 pt.
    var listWidth: CGFloat { max(Shell.listMinWidth, trayWidth) }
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

    func applyNow(_ t: Theme) {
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
    func buildSurfaces(_ t: Theme) {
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
        let sh = listScroll.heightAnchor.constraint(equalToConstant: 0)
        trayWidthC = tw; trayHeightC = th; listWidthC = lw; listHeightC = lh; listScrollHeightC = sh
        surfaceConstraints = [
            tray.host.topAnchor.constraint(equalTo: fx.topAnchor), tray.host.centerXAnchor.constraint(equalTo: fx.centerXAnchor),
            tw, th,
            rowView.leadingAnchor.constraint(equalTo: tray.body.leadingAnchor, constant: Shell.inset),
            rowView.topAnchor.constraint(equalTo: tray.body.topAnchor, constant: Shell.inset),
            list.host.topAnchor.constraint(equalTo: tray.host.bottomAnchor, constant: Shell.listGap), list.host.centerXAnchor.constraint(equalTo: fx.centerXAnchor), lw, lh,
            listScroll.topAnchor.constraint(equalTo: list.body.topAnchor), listScroll.leadingAnchor.constraint(equalTo: list.body.leadingAnchor),
            listScroll.trailingAnchor.constraint(equalTo: list.body.trailingAnchor), sh,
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

    /// Whether Paste may send keys (asking for the permission when `true` is passed), and the send itself; a proof swaps both so no key reaches another app.
    var pasteGate: @MainActor (Bool) -> Bool = { TextEngine.canPaste(prompt: $0) }
    var sendPaste: @MainActor () -> Void = { TextEngine.sendPaste() }
    var leaderOpen: @MainActor (String) -> Bool = { Leader.open($0) }

    /// The margin the window's current frame was sized with; `backdrop.margin` changes first when the theme does.
    var windowMargin: CGFloat = 0
}
