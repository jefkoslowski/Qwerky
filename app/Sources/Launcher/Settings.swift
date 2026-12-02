import AppKit
import ServiceManagement

@MainActor
final class SettingsController {
    private var window: NSWindow?
    private let core: Core
    private let themes: ThemeStore
    private let panel: PanelController
    private let themePicker = NSPopUpButton(frame: .zero, pullsDown: false)
    private var themeIDs: [String] = []
    private let hotkeyOK: Bool
    private let loginBox = NSButton(checkboxWithTitle: L("Abrir no login", "Open at login"), target: nil, action: nil)
    private let status = NSTextField(labelWithString: "")

    init(core: Core, themes: ThemeStore, panel: PanelController, hotkeyOK: Bool) {
        self.core = core
        self.themes = themes
        self.panel = panel
        self.hotkeyOK = hotkeyOK
    }

    func show() {
        if window == nil { build() }
        reloadThemes()
        loginBox.state = SMAppService.mainApp.status == .enabled ? .on : .off
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func build() {
        let hint = NSTextField(wrappingLabelWithString: L(
            "⌘ Espaço é o atalho do Spotlight. Para usar o Launcher, desligue o atalho do Spotlight em Ajustes do Sistema › Teclado › Atalhos de Teclado › Spotlight. O Launcher não altera os ajustes do Spotlight.",
            "⌘ Space is the Spotlight shortcut. To use Launcher, turn off Spotlight's shortcut in System Settings › Keyboard › Keyboard Shortcuts › Spotlight. Launcher never changes Spotlight's settings."))
        hint.preferredMaxLayoutWidth = 380
        let open = NSButton(title: L("Abrir Ajustes do Teclado…", "Open Keyboard Settings…"), target: self, action: #selector(openKeyboard))
        loginBox.target = self
        loginBox.action = #selector(toggleLogin)
        let forget = NSButton(title: L("Esquecer o que aprendi", "Forget what it learned"), target: self, action: #selector(forget))
        status.textColor = .secondaryLabelColor
        themePicker.target = self
        themePicker.action = #selector(pickTheme)
        let themeLabel = NSTextField(labelWithString: L("Tema", "Theme"))
        let folder = NSButton(title: L("Abrir pasta de temas", "Open themes folder"), target: self, action: #selector(openThemes))
        let themeRow = NSStackView(views: [themeLabel, themePicker, folder])
        themeRow.spacing = 8
        let stack = NSStackView(views: [hint, open, loginBox, themeRow, forget, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 320), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = L("Ajustes do Launcher", "Launcher Settings")
        w.contentView = stack
        w.isReleasedWhenClosed = false
        w.center()
        window = w
        if !hotkeyOK { status.stringValue = L("⌘ Espaço está ocupado por outro app.", "⌘ Space is taken by another app.") }
    }

    /// Lists built-in themes plus any file in the themes folder, so a file dropped there shows up on the next open.
    private func reloadThemes() {
        let list = themes.list()
        themeIDs = list.map(\.id)
        themePicker.removeAllItems()
        themePicker.addItems(withTitles: list.map(\.name))
        if let i = themeIDs.firstIndex(of: themes.choice) { themePicker.selectItem(at: i) }
    }

    @objc private func pickTheme() {
        let id = themeIDs[themePicker.indexOfSelectedItem]
        let r = themes.load(id)
        themes.setChoice(id)
        panel.apply(r.theme)
        panel.themeWarning = r.warning
        status.stringValue = r.warning ?? ""
    }

    @objc private func openThemes() {
        try? FileManager.default.createDirectory(atPath: themes.themesDir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(URL(fileURLWithPath: themes.themesDir))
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
            status.stringValue = L("Não foi possível alterar: abra o app instalado em Aplicativos.", "Could not change it: run the app installed in Applications.")
        }
    }

    @objc private func forget() {
        core.forget()
        status.stringValue = L("Aprendizado apagado.", "Learning erased.")
    }
}
