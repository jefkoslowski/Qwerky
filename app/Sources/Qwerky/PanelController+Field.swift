import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// NSTextFieldDelegate: keys typed into the panes and the field editor.
@MainActor
extension PanelController {
    func controlTextDidChange(_ obj: Notification) {
        guard !hiding else { return }
        let f = obj.object as? NSTextField
        if f === field {
            menu = nil; resetActionFilter(); actionIdx = 0
            if held.replacedByTyping, !field.stringValue.isEmpty { held.clear(); heldChanged() }
            if !followText() { update(query: field.stringValue); scheduleReveal() }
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
}
