import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Mouse and drag handling over rows and tiles.
@MainActor
extension PanelController {
    /// One recognizer for every pointer gesture. A click outside an open layer never confirms the strip: it only closes that layer, or the panel when the click is in the clear margin.
    func handlePointer(_ e: NSEvent) -> Bool {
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

    func singleClick(_ role: MouseRole?, at p: NSPoint) {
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

    func doubleClick(_ role: MouseRole?, at p: NSPoint) {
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

    func rightClick(_ p: NSPoint) {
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

    func runSide(_ i: Int) {
        if let extra = extraSide {
            extraSide = nil
            extra.run(i)
            return
        }
        if let rows = menu, rows.indices.contains(i) { runMenu(rows[i]) }
    }

    func closeSide() {
        menu = nil
        extraSide = nil
        refresh()
    }

    func openClipboardSide() {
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

    func openEmojiSide() {
        menu = nil
        extraSide = ("Emoji", [
            SidePanelView.Line(symbol: "doc.on.doc", title: "Copy", value: "↵", danger: false, separated: false),
            SidePanelView.Line(symbol: "doc.on.clipboard", title: "Paste", value: "⌘↵", danger: false, separated: false),
        ], { [weak self] i in self?.runEmoji(paste: i == 1) })
        refresh()
    }

    func openTextSide() {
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

    func showChipMenu(at p: NSPoint) {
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

    @objc func openSettingsFromChip() { hide(); onSettings?() }

    func role(at p: NSPoint) -> MouseRole? {
        var v = panel.contentView?.hitTest(p)
        while let cur = v {
            if let r = cur.mouseRole { return r }
            v = cur.superview
        }
        if let tray = trayHost, !tray.isHidden, tray.convert(tray.bounds, to: nil).contains(p) { return .tray }
        return nil
    }

    func emojiAt(_ p: NSPoint) -> Int? {
        var v = panel.contentView?.hitTest(p)
        while let cur = v {
            if let g = cur as? EmojiGrid { return g.index(at: p) }
            v = cur.superview
        }
        return nil
    }

    func insideSurface(_ p: NSPoint) -> Bool {
        for host in [trayHost, listHost, previewHost, stripHost, sideHost, sheetHost, modeBarHost] {
            guard let host, !host.isHidden, host.alphaValue > 0.01 else { continue }
            if host.convert(host.bounds, to: nil).contains(p) { return true }
        }
        return false
    }

    func isChevron(at p: NSPoint) -> Bool {
        var v = panel.contentView?.hitTest(p)
        while let cur = v {
            if let row = cur as? RowView, row.trailing == RowView.groupChevron, let f = row.trailingField {
                return f.convert(f.bounds, to: nil).insetBy(dx: -8, dy: -8).contains(p)
            }
            v = cur.superview
        }
        return false
    }

    func isWindowDrag(_ role: MouseRole?) -> Bool {
        switch role {
        case .tray, .tile, .chip: return true
        default: return false
        }
    }

    func beginDrag(_ press: (point: NSPoint, role: MouseRole?, event: NSEvent), event: NSEvent) {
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

    func dragPayload(_ role: MouseRole?, at p: NSPoint) -> (label: String, writer: NSPasteboardWriting)? {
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

    func shiftWindow(by delta: NSPoint) {
        var f = panel.frame
        f.origin.x += delta.x
        f.origin.y += delta.y
        panel.setFrame(f, display: true)
    }

    func paintHover(_ p: NSPoint) {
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

    func clearHover() {
        hover.isHidden = true
        panes.forEach { $0.setPointerHover(false) }
        panes[0].setChipHovered(false)
    }

    func activateLeader(_ c: Character) {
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
    func jumpCrumb(_ i: Int) {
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

    func place(on screen: NSScreen?) -> PanelPlace? {
        guard let key = screen.map(Self.screenKey) else { return nil }
        return panelPlaces.first { $0.screen == key }
    }

    func savePlace() {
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

    func clampedTopLeft(_ p: NSPoint, in visible: NSRect) -> NSPoint {
        let size = drawnFrame.size
        let x = min(max(p.x, visible.minX), max(visible.minX, visible.maxX - size.width))
        let top = min(max(p.y, visible.minY + size.height), visible.maxY)
        return NSPoint(x: x, y: top)
    }

    static func screenKey(_ screen: NSScreen) -> String {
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
    /// The list's rows as drawn: the title's font and ink and the second line's ink, read from what each label holds, for the rows proof.
    var debugRowStyles: [(title: String, selected: Bool, font: NSFont?, ink: NSColor?, secondaryInk: NSColor?)] {
        listStack.arrangedSubviews.compactMap { v in
            guard let r = v as? RowView, let t = r.titleField else { return nil }
            // A title with typed letters holds its font and ink in its attributed string, not in the label's own properties.
            let a = t.attributedStringValue
            let font = a.length > 0 ? a.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : t.font
            let ink = a.length > 0 ? a.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : t.textColor
            return (r.title, r.isSelected, font, ink, r.subtitleField?.textColor)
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
