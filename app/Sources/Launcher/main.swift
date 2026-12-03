import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let core: Core
    let plugins: Plugins
    let themes: ThemeStore
    var panel: PanelController!
    var settings: SettingsController!
    var item: NSStatusItem!
    var watcher: AppWatcher?
    var hotkeyOK = false
    let args = CommandLine.arguments

    override init() {
        let dir = ProcessInfo.processInfo.environment["LAUNCHER_DATA_DIR"]
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Launcher").path
        core = Core(storePath: dir + "/learned.bin")
        plugins = Plugins(userDir: dir + "/plugins")
        themes = ThemeStore(dataDir: dir)
        super.init()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let t = themes.load(themes.choice)
        // A choice saved under an old theme id moves to the theme that replaced it.
        if t.warning == nil && t.id != themes.choice { themes.setChoice(t.id) }
        panel = PanelController(core: core, plugins: plugins, theme: t.theme)
        panel.themeWarning = core.warningLine(theme: t.warning)
        hotkeyOK = registerHotkey { [weak self] in MainActor.assumeIsolated { self?.panel.toggle() } }
        settings = SettingsController(core: core, themes: themes, panel: panel, hotkeyOK: hotkeyOK)

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.grid.3x1.below.line.grid.1x2", accessibilityDescription: "Launcher")
        let menu = NSMenu()
        menu.addItem(withTitle: "Show Launcher", action: #selector(showPanel), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        // Apps installed or removed show up within the 0.5 s FSEvents latency plus a rescan.
        let core = self.core
        watcher = AppWatcher(roots: ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]) { [weak self] in
            core.rescan()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.panel.reload() } }
        }

        if args.contains("--measure") {
            Task { @MainActor in
                await runMeasure(panel: panel)
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--async-proof"), args.count > i + 1 {
            let dir = args[i + 1]
            panel.animates = false
            Task { @MainActor in
                let t0 = DispatchTime.now().uptimeNanoseconds
                func ms() -> String { String(format: "%.1f ms", Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6) }
                panel.show()
                panel.debugTypeAsync("saf")
                print("A right after typing saf (\(ms())): \(panel.debugRows)")
                panel.snapshot(to: "\(dir)/A-core-first.png")
                try? await Task.sleep(for: .milliseconds(400))
                print("B plugin answer arrived (\(ms())): \(panel.debugRows)")
                panel.snapshot(to: "\(dir)/B-plugin-arrived.png")
                panel.debugTypeAsync("saf")
                panel.debugTypeAsync("12*3")
                try? await Task.sleep(for: .milliseconds(400))
                print("C saf then 12*3 at once (\(ms())): \(panel.debugRows)")
                panel.snapshot(to: "\(dir)/C-stale-dropped.png")
                panel.hide()
                exit(0)
            }
        } else if args.contains("--settings-live") {
            // Opens the real Settings window, picks themes through its picker, and logs what the panel does.
            Task { @MainActor in
                @MainActor func log(_ what: String) { print("\(what): panel visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) theme=\(panel.theme.name) panel=\(panel.panel.frame) settingsKey=\(settings.isKey) settings=\(settings.windowFrame!)"); fflush(stdout) }
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                log("settings open")
                settings.debugPick("daylight")
                try? await Task.sleep(for: .seconds(1))
                log("picked Daylight")
                print("overlap=\(panel.panel.frame.intersects(settings.windowFrame!))"); fflush(stdout)
                try? await Task.sleep(for: .seconds(3))
                settings.debugPick("retro-phosphor")
                try? await Task.sleep(for: .seconds(1))
                log("second pick Retro Phosphor")
                try? await Task.sleep(for: .seconds(2))
                settings.debugPick("quicksilver-classic")
                settings.debugClose()
                try? await Task.sleep(for: .seconds(1))
                log("pick then Settings closed at once")
                print("saved choice=\(themes.choice)")
                exit(0)
            }
        } else if args.contains("--toast-proof") {
            // The notice after Enter, on a scratch data folder: learns "sfi" for Safari three times and shows it without opening anything.
            Task { @MainActor in
                let path = core.search("saf").first!.path
                for _ in 0..<3 { core.learn("sfi", path: path) }
                panel.show()
                panel.hide()
                panel.notify("Opened Safari", typed: "sfi", path: path)
                try? await Task.sleep(for: .seconds(0.8))
                print("toast shown, frontmost app: \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
                fflush(stdout)
                try? await Task.sleep(for: .seconds(3))
                exit(0)
            }
        } else if args.contains("--preview-proof") {
            // A theme picked in Settings shows on the open panel without taking focus, and the panel closes with Settings.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                panel.preview(themes.load("daylight").theme, beside: settings.windowFrame)
                try? await Task.sleep(for: .seconds(1))
                print("after pick: panel visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) theme=\(panel.theme.name)")
                print("panel \(panel.panel.frame) overlaps settings \(settings.windowFrame!): \(panel.panel.frame.intersects(settings.windowFrame!))")
                panel.toggle()
                print("right after shortcut: visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) active=\(NSApp.isActive)")
                try? await Task.sleep(for: .seconds(1))
                print("after shortcut: panel visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow)")
                panel.hide()
                try? await Task.sleep(for: .seconds(1))
                panel.preview(themes.load("retro-phosphor").theme, beside: settings.windowFrame)
                try? await Task.sleep(for: .seconds(1))
                panel.endPreview()
                try? await Task.sleep(for: .seconds(1))
                print("after Settings closes: panel visible=\(panel.isVisible)")
                // A pick followed at once by closing Settings, or by the shortcut, must still reach the panel.
                panel.preview(themes.load("quicksilver-classic").theme, beside: settings.windowFrame)
                panel.endPreview()
                print("pick then Settings closes: theme=\(panel.theme.name)")
                try? await Task.sleep(for: .seconds(1))
                panel.preview(themes.load("daylight").theme, beside: settings.windowFrame)
                panel.toggle()
                print("pick then shortcut: theme=\(panel.theme.name)")
                try? await Task.sleep(for: .seconds(1))
                exit(0)
            }
        } else if args.contains("--motion-proof") {
            // Opens, types, clears and closes with real animations so a screen recording can show them; used by validation.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                panel.show()
                try? await Task.sleep(for: .seconds(1))
                panel.debugTypeAsync("saf")
                try? await Task.sleep(for: .seconds(1))
                panel.debugTypeAsync("")
                try? await Task.sleep(for: .seconds(1))
                panel.hide()
                try? await Task.sleep(for: .seconds(1))
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--snapshot"), args.count > i + 1 {
            let dir = args[i + 1]
            panel.animates = false
            if let i = args.firstIndex(of: "--theme"), args.count > i + 1 {
                let r = themes.load(args[i + 1])
                panel.apply(r.theme)
                panel.themeWarning = core.warningLine(theme: r.warning)
            }
            let shots: [(String, String, Int, Int, String)] = [("0-open", "", 0, 0, ""), ("1-typed", "saf", 0, 0, ""), ("2-actions", "saf", 1, 0, ""), ("3-alias", "saf", 2, 2, "nav"), ("4-multi", "chr", 0, 0, "")]
            for (name, q, f, a, al) in shots {
                panel.debugState(query: q, focus: f, action: a, alias: al)
                panel.snapshot(to: "\(dir)/\(name).png")
            }
            // Learn "sfi" -> Safari as a real choice would, then show it.
            if let safari = core.search("saf").first { core.learn("sfi", path: safari.path) }
            panel.debugState(query: "sfi")
            panel.snapshot(to: "\(dir)/5-learned.png")
            // Plugin results, and the copy action on a private pasteboard so the real clipboard is left alone.
            for (name, q) in [("6-calculator", "12*3"), ("7-emoji", ":heart")] {
                panel.debugState(query: q)
                panel.snapshot(to: "\(dir)/\(name).png")
            }
            let scratch = NSPasteboard(name: NSPasteboard.Name("local.launcher.snapshot"))
            panel.pasteboard = scratch
            for q in ["12*3", ":heart"] {
                panel.debugState(query: q)
                panel.run()
                print("copied \(q) -> \(scratch.string(forType: .string) ?? "nothing")")
            }
            scratch.releaseGlobally()
            exit(0)
        } else if args.contains("--show") {
            panel.show()
        }
    }

    @objc func showPanel() { panel.show() }
    @objc func showSettings() { settings.show() }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
