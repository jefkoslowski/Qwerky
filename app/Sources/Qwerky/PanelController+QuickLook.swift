import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Quick Look preview of the chosen item.
@MainActor
extension PanelController {
    /// The file Quick Look shows for the selected row: a file, folder or app, or a clipboard picture. Text and plugin rows have none.
    func quickLookURL() -> URL? {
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
    @discardableResult func toggleQuickLook() -> Bool {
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
    func quickLookClosed() {
        guard panel.isVisible, !hiding else { return }
        panel.makeKey()
    }

    /// Quick Look gave up the keys. If the launcher did not take them, the person went to another window, and the launcher closes as it
    /// does when it loses the keys itself; the key window changes after the notification, so this looks one turn later.
    func quickLookLostKeys() {
        DispatchQueue.main.async { [weak self] in
                guard let self, self.panel.isVisible, !self.hiding, !self.staysOpen, !self.panel.isKeyWindow, !QLPreviewPanel.shared().isKeyWindow else { return }
            self.hide()
        }
    }
}
