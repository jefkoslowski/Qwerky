import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Hooks that the --snapshot and proof modes use to drive and capture the panel.
@MainActor
extension PanelController {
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
    /// What VoiceOver says for each tile and for the emoji grid, and which result rows it hears as selected.
    var debugTileSpoken: [String] { panes.map(\.debugSpoken) }
    var debugRowsSpoken: [(label: String, selected: Bool, role: NSAccessibility.Role?)] {
        listStack.arrangedSubviews.compactMap { ($0 as? RowView).map { ($0.accessibilityLabel() ?? "", $0.isAccessibilitySelected(), $0.accessibilityRole()) } }
    }
    var debugEmojiSpoken: (selected: String, count: Int, label: String) { (emojiGrid.debugSpokenSelected, emojiGrid.debugSpokenCount, emojiGrid.accessibilityLabel() ?? "") }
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
    var fieldEditor: NSTextView? { panel.fieldEditor(false, for: field) as? NSTextView }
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
    /// Whether the chosen row's trailing keycap (the ↵ of a Use … with row) lies inside the highlight; nil while the chosen row has none.
    var debugKeycapInsideHighlight: Bool? {
        guard highlightShown, !highlight.isHidden,
              let row = listStack.arrangedSubviews.compactMap({ $0 as? RowView }).first(where: { $0.frame.contains(CGPoint(x: highlight.frame.midX, y: highlight.frame.midY)) }),
              row.keycap, let cap = row.trailingField?.superview, cap !== row else { return nil }
        return highlight.frame.contains(cap.convert(cap.bounds, to: listStack))
    }
    /// The list's scroller style. macOS sets it from the Show scroll bars setting and the pointing device; the pause proof sets legacy,
    /// a scroller that takes room from the rows, so its check holds on a Mac that would use overlay scrollers.
    var debugListScrollerStyle: NSScroller.Style {
        get { listScroll.scrollerStyle }
        set { listScroll.scrollerStyle = newValue }
    }
    /// Whether the drawn list has its vertical scroller up, and how far its rows are scrolled. The scroller autohides, so AppKit puts it up
    /// only while the rows are taller than the scroll view; an overlay one then shows at the list's right edge when the rows scroll.
    var debugListScroller: (shown: Bool, offset: CGFloat) {
        (listHost?.isHidden == false && listScroll.verticalScroller?.isHidden == false, listScroll.contentView.bounds.origin.y)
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
    var debugPendingAnswers: Int { pendingAnswers }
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

    var debugWindowLevel: NSWindow.Level { panel.level }
    /// Moves the open panel so its drawn top-left sits at a point of the screen, for screenshots away from other apps' windows.
    func debugMove(drawnTopLeft p: NSPoint) { setDrawnTopLeft(p) }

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
}

extension NSTextField {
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
