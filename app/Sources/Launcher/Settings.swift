import AppKit
import ServiceManagement

@MainActor
final class SettingsController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let core: Core
    private let themes: ThemeStore
    private let panel: PanelController
    private let themePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var themeIDs: [String] = []
    private let hotkeyOK: Bool
    private let loginBox = NSButton(checkboxWithTitle: "Open at login", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")
    private let indexInfo = NSTextField(wrappingLabelWithString: "")
    private let rebuildIndex: () -> Void
    private let rebuildButton = NSButton(title: "Rebuild index", target: nil, action: nil)

    init(core: Core, themes: ThemeStore, panel: PanelController, hotkeyOK: Bool, rebuildIndex: @escaping () -> Void) {
        self.rebuildIndex = rebuildIndex
        self.core = core
        self.themes = themes
        self.panel = panel
        self.hotkeyOK = hotkeyOK
        super.init()
    }

    func windowDidResignKey(_ notification: Notification) { panel.endPreview() }
    func windowWillClose(_ notification: Notification) { panel.endPreview() }

    var windowFrame: NSRect? { window?.frame }
    var isKey: Bool { window?.isKeyWindow ?? false }
    /// Picks a theme through the real picker control (select, then send its action), for --settings-live.
    func debugPick(_ id: String) {
        guard let i = themeIDs.firstIndex(of: id) else { return }
        themePicker.selectItem(at: i)
        themePicker.sendAction(themePicker.action, to: themePicker.target)
    }
    var debugIndexInfo: String { indexInfo.stringValue }
    var debugRebuildTitle: String { rebuildButton.title }
    var windowNumber: Int { window?.windowNumber ?? 0 }
    func snapshot(to path: String) {
        guard let v = window?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
    func debugClose() { window?.performClose(nil) }

    func show() {
        if window == nil { build() }
        reloadThemes()
        refreshIndex()
        loginBox.state = SMAppService.mainApp.status == .enabled ? .on : .off
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// One line per indexed folder: its name count, or "No access" when macOS refused it.
    func refreshIndex() {
        let lines = core.indexStatus.filter { $0.access != "missing" }.map { f -> String in
            let name = (f.path as NSString).abbreviatingWithTildeInPath
            return f.access == "denied" ? "\(name): No access" : "\(name): \(f.files.formatted()) items"
        }
        indexInfo.stringValue = lines.isEmpty ? "Searched folders: reading…" : "Searched folders\n" + lines.joined(separator: "\n")
    }

    private func build() {
        let hint = NSTextField(wrappingLabelWithString: "⌘ Space is the Spotlight shortcut. To use Launcher, turn off Spotlight's shortcut in System Settings › Keyboard › Keyboard Shortcuts › Spotlight. Launcher never changes Spotlight's settings.")
        hint.preferredMaxLayoutWidth = 380
        let open = NSButton(title: "Open Keyboard Settings…", target: self, action: #selector(openKeyboard))
        loginBox.target = self
        loginBox.action = #selector(toggleLogin)
        let forget = NSButton(title: "Forget what it learned", target: self, action: #selector(forget))
        status.textColor = .secondaryLabelColor
        themePicker.target = self
        themePicker.action = #selector(pickTheme)
        let themeLabel = NSTextField(labelWithString: "Theme")
        let folder = NSButton(title: "Open themes folder", target: self, action: #selector(openThemes))
        let themeRow = NSStackView(views: [themeLabel, themePicker, folder])
        themeRow.spacing = 8
        indexInfo.preferredMaxLayoutWidth = 380
        indexInfo.textColor = .secondaryLabelColor
        let access = NSButton(title: "Open System Settings…", target: self, action: #selector(openFiles))
        rebuildButton.target = self
        rebuildButton.action = #selector(rebuild)
        let indexRow = NSStackView(views: [access, rebuildButton])
        indexRow.spacing = 8
        let stack = NSStackView(views: [hint, open, loginBox, themeRow, indexInfo, indexRow, forget, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 460), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Launcher Settings"
        w.contentView = stack
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.center()
        window = w
        if !hotkeyOK { status.stringValue = "⌘ Space is taken by another app." }
    }

    /// Lists built-in themes plus any file in the themes folder, so a file dropped there shows up on the next open.
    private func reloadThemes() {
        let list = themes.list()
        themeIDs = list.map(\.id)
        themePicker.removeAllItems()
        themePicker.addItems(withTitles: list.map(\.name))
        if let i = themeIDs.firstIndex(of: themes.load(themes.choice).id) { themePicker.selectItem(at: i) }
    }

    @objc private func pickTheme() {
        let id = themeIDs[themePicker.indexOfSelectedItem]
        let r = themes.load(id)
        themes.setChoice(id)
        panel.preview(r.theme, beside: window?.frame)
        panel.themeWarning = core.warningLine(theme: r.warning)
        status.stringValue = r.warning ?? ""
    }

    @objc private func openThemes() {
        try? FileManager.default.createDirectory(atPath: themes.themesDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: themes.themesDir))
    }

    @objc private func openFiles() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!)
    }

    @objc private func rebuild() {
        indexInfo.stringValue = "Searched folders: reading…"
        rebuildIndex()
    }

    @objc private func openKeyboard() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
    }

    @objc private func toggleLogin() {
        do {
            if loginBox.state == .on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            status.stringValue = ""
        } catch {
            loginBox.state = SMAppService.mainApp.status == .enabled ? .on : .off
            status.stringValue = "Could not change it: run the app installed in Applications."
        }
    }

    @objc private func forget() {
        core.forget()
        status.stringValue = "Learning erased."
    }
}
