import Carbon
import AppKit
import Quartz
import UniformTypeIdentifiers

/// Running the chosen action.
@MainActor
extension PanelController {
    static func appName(_ u: URL) -> String { FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "") }

    func loadOpenWith(_ h: Hit) {
        openWithPath = h.path
        owIdx = 0
        openWithApps = Array(NSWorkspace.shared.urlsForApplications(toOpen: URL(fileURLWithPath: h.path)).prefix(Self.maxRows))
    }

    /// Why Quit asks: "3 windows open". Windows are those on screen, counted by the window server; it needs no permission to count them.
    func quitReason(_ h: Hit) -> String {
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
    @discardableResult func trigger(_ act: Act) -> Bool {
        guard let i = allActions(for: shownHit).firstIndex(where: { $0.act == act }) else { return false }
        // A shortcut pressed with the ⌘K panel open acts on the item, not on the panel's highlighted row.
        menu = nil
        resetActionFilter()
        actionIdx = i
        run()
        return true
    }
}
