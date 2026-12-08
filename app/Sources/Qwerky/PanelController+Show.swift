import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Showing, hiding, theme preview and placement of the panel window.
@MainActor
extension PanelController {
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
        modeAuto = false
        searchPinned = false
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
    func restore(_ last: (typed: String, path: String)) {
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
    func suggestions() -> [Hit] { mode != .search ? [] : Array(shape(core.search("", limit: 4 + items.hidden.count).filter { $0.score > 0 }).prefix(4)) }

    /// Sets `f`'s placeholder. On the macOS 15 blur, under the theme's tint, the system placeholder colour drew as the same dark grey over
    /// any window and measured 1.3:1 over a dark window and 1.1:1 over a white one, so there it takes the theme's text colour at a fixed
    /// strength: at 0.28 it measures 2.5 to 2.7:1, near the 2.3 to 2.5:1 of the system colour on glass. `--contrast-proof --no-glass` measures it.
    /// The field editor draws the placeholder of the field being typed in and ignores the field's own truncation, so a placeholder wider than
    /// the field, such as Text mode's, ends in "…" only through its own paragraph style; without it the editor cuts it off mid-letter.
    func setPlaceholder(_ f: NSTextField, _ s: String) {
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
    func applyPending() {
        guard let t = pendingTheme else { return }
        pendingTheme = nil
        apply(t)
    }

    /// To the right of `r`, else to its left, else above or below it; never over it, so the theme picker stays clickable.
    func placeBeside(_ r: NSRect, in f: NSRect) {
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

    func setDrawnTopLeft(_ p: NSPoint) {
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
}
