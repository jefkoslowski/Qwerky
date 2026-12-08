import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// The ⌘ shortcut sheet.
@MainActor
extension PanelController {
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

    func showSheet() {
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

    func announceSheet() {
        NSAccessibility.post(element: sheet, notification: .layoutChanged)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: ShortcutSheet.spoken, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// Cancels a pending sheet and hides a shown one at once, with no fade.
    func endSheet() {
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
        if flags == .command, let m = Mode.allCases.first(where: { $0.keyCode == e.keyCode }) {
            if m == .search, modeAuto, !field.stringValue.isEmpty {
                setMode(.search, keeping: field.stringValue)
                searchPinned = true
            } else { setMode(m) }
            return true
        }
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
}
