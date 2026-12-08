import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Folder browsing (→ and ←) and focus between panes.
@MainActor
extension PanelController {
    /// → on a folder lists its children; ← goes back to the query and row it was entered from.
    func enterFolder() {
        guard focus == 0, results.indices.contains(sel), results[sel].isFolder else { return }
        levels.append(Level(dir: results[sel].path, backQuery: field.stringValue))
        field.stringValue = ""
        setPlaceholder(field, "filter this folder")
        readListing()
    }

    /// Reads the browsed folder off the main thread; keys then narrow it in memory. The shown rows stay until it answers.
    /// A `reload` keeps narrowing the listing already held; entering or leaving a folder waits for the new one.
    func readListing(keeping: String? = nil, reload: Bool = false) {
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
    func stepBack() {
        if confirming != nil { confirming = nil; refresh() }
        else if menu != nil { menu = nil; refresh() }
        else if focus == 1 && !actionFilter.isEmpty { resetActionFilter(); actionIdx = 0; refresh(animated: false) }
        else if pendingAlias != nil { pendingAlias = nil; setPlaceholder(field, mode.placeholder); refresh() }
        else if focus > 0 { setFocus(focus - 1) }
        else if mode == .leader && !leaderPath.isEmpty { leaderPath.removeAll(); refresh() }
        else if !field.stringValue.isEmpty {
            searchPinned = false
            if modeAuto { setMode(.search); return }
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

    func leaveFolder() {
        guard let l = levels.popLast() else { return }
        field.stringValue = l.backQuery
        if levels.isEmpty { setPlaceholder(field, mode.placeholder) }
        // Setting the text leaves the caret at the start; typing and → must continue from the end.
        field.currentEditor()?.selectedRange = NSRange(location: (l.backQuery as NSString).length, length: 0)
        // The row it was entered from is found again by its path; the list may have changed meanwhile.
        if levels.isEmpty { update(query: l.backQuery, keeping: l.dir) } else { readListing(keeping: l.dir) }
    }

    func setFocus(_ n: Int) {
        focus = n
        if n == 0 { resetActionFilter() } else { textAlsoSel = nil }
        // Words typed for an alias and left with Esc or Shift-Tab are not carried to the next item.
        if n != 2 { aliasField.stringValue = "" }
        ringGlides = true
        refresh(animated: false)
        panel.makeFirstResponder(n == 2 ? aliasField : n == 1 ? actionField : field)
    }

    func resetActionFilter() {
        actionFilter = ""
        actionField.stringValue = ""
    }
}
