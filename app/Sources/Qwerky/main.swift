import AppKit
import Carbon

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let core: Core
    let plugins: Plugins
    let themes: ThemeStore
    var panel: PanelController!
    var settings: SettingsController!
    var item: NSStatusItem!
    var watcher: AppWatcher?
    /// One watcher per indexed folder, by its path.
    var indexWatchers: [String: AppWatcher] = [:]
    var refresher: IndexRefresher?
    var isRebuildingIndex: Bool { refresher?.isBusy ?? false }
    private var appearanceObserver: NSKeyValueObservation?
    var hotkeyOK = false
    var clipboardHotkeyOK = false
    private var clipboardItem: NSMenuItem?
    private var openItem: NSMenuItem?
    private var pauseItem: NSMenuItem?
    var firstRun: FirstRunController?
    var supportWindow: SupportWindow!
    var supportReminder: SupportReminder?

    /// The clipboard shortcut is held system-wide only while the clipboard history is on, so a person who never turns it on keeps it in their other apps.
    /// The menu item shows it only while the registration holds, so the menu never promises a shortcut another app owns.
    func syncClipboardHotkey() {
        if prefs.clipboardOn {
            clipboardHotkeyOK = hotkeys.registerClipboard(prefs.clipboardHotkey)
            if !clipboardHotkeyOK { Log.shared.error("\(prefs.clipboardHotkey.text) is taken by another app, so Clipboard History has no shortcut.") }
        } else {
            hotkeys.unregisterClipboard()
            clipboardHotkeyOK = false
        }
        syncMenuKeys()
    }

    /// A menu item shows its shortcut only while Qwerky holds it, so the menu never promises one another app owns or that Pause let go of.
    /// Open Qwerky shows the main shortcut when its key has a name a menu can draw (Space or one character).
    func syncMenuKeys() {
        let held = !hotkeys.paused
        let ck = prefs.clipboardHotkey
        let cname = ck.key == UInt32(kVK_Space) ? " " : ck.keyName.count == 1 ? ck.keyName.lowercased() : ""
        clipboardItem?.keyEquivalent = held && clipboardHotkeyOK ? cname : ""
        var cf: NSEvent.ModifierFlags = []
        if ck.mods & UInt32(cmdKey) != 0 { cf.insert(.command) }
        if ck.mods & UInt32(optionKey) != 0 { cf.insert(.option) }
        if ck.mods & UInt32(controlKey) != 0 { cf.insert(.control) }
        if ck.mods & UInt32(shiftKey) != 0 { cf.insert(.shift) }
        clipboardItem?.keyEquivalentModifierMask = held && clipboardHotkeyOK ? cf : []
        let k = prefs.hotkey
        let name = k.key == UInt32(kVK_Space) ? " " : k.keyName.count == 1 ? k.keyName.lowercased() : ""
        openItem?.keyEquivalent = held && hotkeyOK ? name : ""
        var f: NSEvent.ModifierFlags = []
        if k.mods & UInt32(cmdKey) != 0 { f.insert(.command) }
        if k.mods & UInt32(optionKey) != 0 { f.insert(.option) }
        if k.mods & UInt32(controlKey) != 0 { f.insert(.control) }
        if k.mods & UInt32(shiftKey) != 0 { f.insert(.shift) }
        openItem?.keyEquivalentModifierMask = f
    }

    /// Pause lets go of every global shortcut until Resume; the panel still opens from the menu.
    @objc func togglePause() {
        if hotkeys.paused {
            let r = hotkeys.resume(main: prefs.hotkey)
            hotkeyOK = r.main
            if !r.main { Log.shared.error("The shortcut \(prefs.hotkey.text) is taken by another app.") }
            for (k, ok) in zip(prefs.items.hotkeys, r.items) where !ok { Log.shared.error("The shortcut \(k.hotkey.text) for \(k.path) is taken by another app.") }
            clipboardHotkeyOK = r.clipboard ?? false
        } else {
            hotkeys.pause()
        }
        pauseItem?.title = hotkeys.paused ? "Resume Qwerky" : "Pause Qwerky"
        item.button?.appearsDisabled = hotkeys.paused
        syncMenuKeys()
    }
    var clipboardAccess: ClipboardAccess { history.access }
    var readsIndex = false
    /// Only the real app and `--pause-proof` hold the list back; the other proofs and snapshots read it at once.
    var pausesResults = false
    static let resultsPause: TimeInterval = 0.5
    let args = CommandLine.arguments
    let dataDir: String
    var prefs: Prefs
    let hotkeys = HotkeyCenter()
    let history: ClipboardHistory
    var updater: Updater!
    var rates: RateService!

    override init() {
        let resolved = Migration.resolveDataDir(migrateDefaults: !args.contains(where: { $0.hasPrefix("--") }))
        dataDir = resolved.path
        prefs = Prefs.load(dir: resolved.path)
        core = Core(storePath: resolved.path + "/learned.bin")
        plugins = Plugins(userDir: resolved.path + "/plugins")
        history = ClipboardHistory(dir: resolved.path)
        themes = ThemeStore(dataDir: resolved.path)
        super.init()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(prefs.showDockIcon ? .regular : .accessory)
        // Settings that reach the core are applied before the first folder is read.
        Log.shared.setLevel(prefs.logLevel)
        core.setSkipHidden(prefs.ignoreHidden)
        core.setLearning(prefs.learn)
        core.prune(days: prefs.keepDays == 0 ? nil : prefs.keepDays)
        core.setIndexRoots(prefs.indexFolders)
        history.days = prefs.clipboardDays
        history.ignoreManagers = prefs.ignorePasswordManagers
        history.enabled = prefs.clipboardOn
        history.prune()
        // The proofs name a mode of their own with a --flag; only a normal run watches the real clipboard.
        if !args.contains(where: { $0.hasPrefix("--") }) { history.start() }
        // --update-restart-proof runs a normal Qwerky whose update address is a scratch file (see scripts/update-restart-proof.sh). It exists only in a
        // build made with QWERKY_RESTART_PROOF=1: anywhere else it would let any program make an installed Qwerky replace itself with its own app.
        #if RESTART_PROOF
        let restartFlags = ["--update-restart-proof"]
        #else
        let restartFlags: [String] = []
        #endif
        let restartProof = args.contains(where: restartFlags.contains)
        #if PROOFS
        let updateProofFlag = args.contains("--update-proof")
        #else
        let updateProofFlag = false
        #endif
        if restartProof && AppEnv.dataDir() == nil { print("The update restart proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
        updater = Updater(config: .fromBundle(proof: updateProofFlag || restartProof), dataDir: dataDir) { [unowned self] in self.prefs }
        updater.onChange = { [weak self] in self?.settings?.refreshUpdates() }
        updater.present = { [weak self] alert, done in MainActor.assumeIsolated { self?.settings.present(alert, done) } }
        if !args.contains(where: { $0.hasPrefix("--") && !restartFlags.contains($0) }) { updater.startSchedule() }
        #if RESTART_PROOF
        if restartProof {
            // Stands in for a person: presses the update dialog's first button once it is on screen. Everything after it is the real install.
            if let o = AppEnv.updateOpener() { updater.opener = o }
            let updater = self.updater!
            // Common modes: a modal alert runs the loop in its own mode.
            let press = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let w = NSApp.modalWindow ?? self?.settings?.window?.attachedSheet, updater.state != .idle else { return }
                    func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
                    if let b = w.contentView.flatMap({ walk($0).compactMap { $0 as? NSButton }.first { $0.title == "Restart to Update" || $0.title == "Download and Restart" } }) {
                        print("pressing \(b.title)"); fflush(stdout); b.performClick(nil)
                    }
                }
            }
            RunLoop.main.add(press, forMode: .common)
        }
        #endif
        // The install helper of an update waits for this file (60 s) before it gives up on this version and puts the previous one back. It is written
        // a few seconds into a normal run, so a build that opens but crashes or hangs at start is never confirmed.
        let skipConfirm: Bool
        #if RESTART_PROOF
        skipConfirm = AppEnv.value("QWERKY_SKIP_LAUNCH_CONFIRM") != nil
        if let s = AppEnv.value("QWERKY_UPDATE_CONFIRM_SECONDS").flatMap(Int.init) { updater.confirmSeconds = s }
        #else
        skipConfirm = false
        #endif
        if (!args.contains(where: { $0.hasPrefix("--") }) || restartProof) && !skipConfirm {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in MainActor.assumeIsolated { self?.updater.confirmLaunch() } }
        }
        if !args.contains(where: { $0.hasPrefix("--") }) || restartProof {
            Task { @MainActor [weak self] in try? await Task.sleep(for: .seconds(1)); await self?.updater.reportRollbackIfAny() }
        }
        plugins.setDisabled(prefs.disabledPlugins)
        Motion.preference = prefs.animations
        Shell.ringFollowsMode = prefs.ringFollowsMode
        let t = effectiveTheme(nil)
        // A choice saved under an old theme id moves to the theme that replaced it.
        if t.warning == nil && t.id != themes.choice { themes.setChoice(t.id) }
        panel = PanelController(core: core, plugins: plugins, theme: t.theme)
        panel.onSettings = { [weak self] in self?.settings.show() }
        panel.themeWarning = core.warningLine(theme: t.warning)
        panel.setScale(prefs.panelSize.scale)
        panel.opensOnMainDisplay = prefs.appearOn == .main
        panel.defaultMode = prefs.defaultMode
        panel.switchesModes = prefs.switchModes
        panel.reopensLastCommand = prefs.reopenLastCommand
        panel.fallbacks = prefs.fallbacks
        panel.webEngine = prefs.webEngine
        #if PROOFS
        pausesResults = !args.contains { $0.hasPrefix("--") } || args.contains("--pause-proof")
        #else
        pausesResults = !args.contains { $0.hasPrefix("--") }
        #endif
        panel.listPause = pausesResults && prefs.resultsAfterPause ? Self.resultsPause : 0
        panel.leaderDir = dataDir
        // A proof launch never reaches the real service: a proof that wants rates injects its own fetch.
        var rateFetch: RateService.Fetch = RateService.liveFetch
        #if PROOFS
        if args.contains(where: { $0.hasPrefix("--") }) { rateFetch = { _ in throw URLError(.notConnectedToInternet) } }
        #endif
        rates = RateService(dir: dataDir, fetch: rateFetch, enabled: { [unowned self] in self.prefs.liveRates })
        rates.onChange = { [weak self] in self?.panel.ratesChanged() }
        panel.rates = rates
        panel.history = history
        hotkeys.setAction { [weak self] in MainActor.assumeIsolated { self?.panel.toggle() } }
        hotkeyOK = hotkeys.register(prefs.hotkey)
        hotkeys.setItemAction { [weak self] i in
            MainActor.assumeIsolated {
                guard let self, self.prefs.items.hotkeys.indices.contains(i) else { return }
                PanelController.openItem(self.prefs.items.hotkeys[i].path)
            }
        }
        for (k, ok) in zip(prefs.items.hotkeys, hotkeys.registerItems(prefs.items.hotkeys.map(\.hotkey))) where !ok {
            Log.shared.error("The shortcut \(k.hotkey.text) for \(k.path) is taken by another app.")
        }
        panel.items = prefs.items
        panel.onItems = { [weak self] in self?.setItems($0) ?? false }
        if !hotkeyOK { Log.shared.error("The shortcut \(prefs.hotkey.text) is taken by another app.") }
        let refresher = IndexRefresher(core: core) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.panel.reload()
                self?.settings.refreshIndex()
            } }
        }
        self.refresher = refresher
        settings = SettingsController(core: core, plugins: plugins, themes: themes, panel: panel, host: self)
        appearanceObserver = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.handleSystemAppearanceChange() } }
        }

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Brand.menuBarImage()
        item.isVisible = prefs.showMenuIcon
        let menu = NSMenu()
        let open = menu.addItem(withTitle: "Open Qwerky", action: #selector(showPanel), keyEquivalent: "")
        open.target = self
        openItem = open
        let clip = menu.addItem(withTitle: "Clipboard History", action: #selector(showClipboard), keyEquivalent: "")
        clip.target = self
        hotkeys.setClipboardAction { [weak self] in MainActor.assumeIsolated { self?.showClipboard() } }
        clipboardItem = clip
        syncClipboardHotkey()
        syncMenuKeys()
        menu.addItem(.separator())
        let pause = menu.addItem(withTitle: "Pause Qwerky", action: #selector(togglePause), keyEquivalent: "")
        pause.target = self
        pauseItem = pause
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        let support = menu.addItem(withTitle: "Support Qwerky…", action: #selector(showSupport), keyEquivalent: "")
        support.target = self
        if let img = NSImage(systemSymbolName: "heart", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .regular)) {
            img.isTemplate = true
            support.image = img
        }
        if updater.isConfigured { menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesNow), keyEquivalent: "").target = self }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Qwerky", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu

        // Apps installed or removed show up within the 0.5 s FSEvents latency plus a rescan.
        let core = self.core
        watcher = AppWatcher(roots: ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]) { [weak self] in
            core.rescan()
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.panel.reload() } }
        }

        // Names are read in the background, so results from apps never wait. Only a normal run and the proofs that are about the index
        // read folders; the proofs read only QWERKY_INDEX_DIRS, so they refuse to run without it rather than reading the real ones.
        #if PROOFS
        let indexProof = args.contains("--files-proof") || args.contains("--index-settings-proof") || args.contains("--busy-proof") || args.contains("--settings-tabs-proof") || args.contains("--settings-scroll-proof") || args.contains("--actions-proof") || args.contains("--first-run-proof") || args.contains("--drift-proof") || args.contains("--fallbacks-proof") || args.contains("--index-cache-proof") || args.contains("--chain-proof") || args.contains("--demo-proof")
        if indexProof && AppEnv.indexDirs() == nil {
            print("The index proofs need QWERKY_INDEX_DIRS, so they never read the real folders."); exit(2)
        }
        // --real-downloads-proof is the one proof that reads the real folders, and should run only with the consent of the person whose folders it reads, since it writes a file in their Downloads.
        // The contrast and modes proofs read the scratch folders only when given them, for file and folder states.
        let optionalIndex = (args.contains("--contrast-proof") || args.contains("--modes-proof")) && AppEnv.indexDirs() != nil
        readsIndex = indexProof || optionalIndex || args.contains("--real-downloads-proof") || !args.contains { $0.hasPrefix("--") }
        #else
        readsIndex = !args.contains { $0.hasPrefix("--") }
        #endif
        // Wait until first run finishes before reading index folders, so macOS asks for folder access after setup.
        let firstRunPending = !args.contains { $0.hasPrefix("--") } && !FileManager.default.fileExists(atPath: Prefs.path(in: dataDir))
        #if PROOFS
        let firstRunProof = args.contains("--first-run-proof")
        #else
        let firstRunProof = false
        #endif
        if readsIndex && !firstRunPending && !firstRunProof { watchIndexRoots() }
        if firstRunPending { startFirstRun() }
        supportWindow = SupportWindow()
        if !args.contains(where: { $0.hasPrefix("--") }) {
            let reminder = SupportReminder(dir: dataDir)
            reminder.openSupport = { [weak self] in self?.showSupport() }
            reminder.avoid = { [weak self] in
                guard let self else { return nil }
                if self.panel.isVisible { return self.panel.panel.frame }
                return nil
            }
            reminder.anchor = { [weak self] in self?.item.button?.window?.frame }
            reminder.blocked = { [weak self] in self?.firstRun != nil }
            supportReminder = reminder
            reminder.start()
        }

        #if PROOFS
        if args.contains("--measure") {
            Task { @MainActor in
                await runMeasure(panel: panel, core: core)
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
                @MainActor func log(_ what: String) { print("\(what): panel visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) theme=\(panel.theme.name) panel=\(panel.drawnFrame) settingsKey=\(settings.isKey) settings=\(settings.windowFrame!)"); fflush(stdout) }
                // A second show sometimes makes the window key; settingsKey in the log says whether it did.
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                log("settings open")
                settings.debugPick("daylight")
                try? await Task.sleep(for: .seconds(1))
                log("picked Daylight")
                print("overlap=\(panel.drawnFrame.intersects(settings.windowFrame!))"); fflush(stdout)
                for i in 1...6 { try? await Task.sleep(for: .seconds(0.5)); log("\(i * 500) ms after the pick") }
                settings.debugPick("retro-phosphor")
                try? await Task.sleep(for: .seconds(1))
                log("second pick Retro Phosphor")
                try? await Task.sleep(for: .seconds(2))
                // Another app comes to the front, as a click on it would do: the preview must end.
                NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
                try? await Task.sleep(for: .seconds(1.5))
                log("another app activated")
                try? await Task.sleep(for: .seconds(1))
                log("one second later")
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                log("Settings shown again")
                settings.debugPick("quicksilver-classic")
                settings.debugClose()
                try? await Task.sleep(for: .seconds(1))
                log("pick then Settings closed at once")
                print("saved choice=\(themes.choice)")
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--files-proof"), args.count > i + 1 {
            // Searches, browses and the empty state through the panel window's key dispatch over the folders in QWERKY_INDEX_DIRS; used by validation.
            let dir = args[i + 1]
            panel.animates = false
            Task { @MainActor in
                @MainActor func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
                @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(40)) } }
                @MainActor func clear(_ n: Int) { for _ in 0..<n { panel.debugKey("\u{7f}", code: 51) } }
                @MainActor func log(_ what: String, shot: String? = nil) { print("\(what): list=\(panel.debugList) \(panel.debugSummary)"); fflush(stdout); if let shot { panel.captureScreen(to: "\(dir)/\(shot).png") } }
                await pause(2)
                print("index: \(core.indexStatus)")
                panel.toggle(); await pause()
                var frames: [String] = []
                // Rows are read right after each key, before the file answer can arrive, which is when an emptied list would show.
                for c in "foto.png" { panel.debugKey(String(c), code: 0); frames.append("\(panel.debugRows.count)"); try? await Task.sleep(for: .milliseconds(40)) }
                print("rows per key while typing foto.png: \(frames)"); await pause(); log("typed foto.png", shot: "1-foto")
                clear(8)
                try? FileManager.default.createDirectory(atPath: core.indexRoots[0], withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: core.indexRoots[0] + "/novo-arquivo.txt", contents: Data("x".utf8))
                let t0 = DispatchTime.now().uptimeNanoseconds
                var found = false
                while !found && DispatchTime.now().uptimeNanoseconds - t0 < 4_000_000_000 {
                    try? await Task.sleep(for: .milliseconds(50))
                    found = core.searchAll("novo-arquivo").contains { $0.name == "novo-arquivo.txt" }
                }
                print(String(format: "new file searchable after %.2f s (found=%@)", Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9, "\(found)"))
                clear(0); await type("viagem"); await pause(); log("typed viagem", shot: "2-folder")
                // → with the caret inside the typed text must move the caret, not enter the folder.
                panel.debugSetCaret(3); let caretBefore = panel.debugCaret
                let beforeRows = panel.debugList
                panel.debugKey("\u{F703}", code: 124); await pause()
                print("Right with the caret inside 'viagem' (caret \(caretBefore) of 6, then \(panel.debugCaret)): list unchanged=\(panel.debugList == beforeRows) list=\(panel.debugList)")
                panel.debugSetCaret(6)
                panel.debugKey("\u{F703}", code: 124); print("Right, read before the folder answers: \(panel.debugList)"); await pause(); log("Right: browse", shot: "3-browse")
                await type("foto"); await pause(); log("typed foto inside the folder")
                clear(4); await pause()
                panel.debugKey("\u{F701}", code: 125); panel.debugKey("\u{F703}", code: 124); await pause(); log("Down to a file, Right: nothing happens")
                panel.debugKey("\u{F702}", code: 123); await pause(); log("Left: back to the typed query", shot: "4-back")
                panel.debugKey("\u{F702}", code: 123); await pause(); log("Left at the top level: nothing happens")
                // A folder that is not the first row: ← must put the highlight back on it, not on whatever row sits at its old index.
                panel.debugTypeAsync(""); await type("praia"); await pause(); log("typed praia")
                panel.debugKey("\u{F701}", code: 125); await pause(); let entered = panel.debugSelected
                panel.debugKey("\u{F703}", code: 124); await pause(); log("Right on \(entered)")
                panel.debugKey("\u{F702}", code: 123); await pause(); print("Left: highlight is \(panel.debugSelected) (entered from \(entered))"); fflush(stdout)
                panel.debugTypeAsync(""); await type("qzx"); await pause(); log("typed qzx", shot: "5-empty")
                panel.debugTypeAsync(""); await type("12*"); panel.debugKey("3", code: 0); log("12*3 right after the keystroke (plugin pending)"); await pause(); log("12*3 after the plugin answered")
                panel.debugTypeAsync(""); await type("qzx"); await pause()
                panel.debugKey("\r", code: 36); await pause(); log("Enter on Create alias", shot: "6-alias")
                await type("foto.p"); await pause(); panel.debugKey("\r", code: 36); await pause(0.5)
                print("notice after Enter on the chosen result: \(panel.debugToast)")
                print("alias qzx now finds: \(core.searchAll("qzx").map { $0.name })")
                try? FileManager.default.removeItem(atPath: core.indexRoots[0] + "/novo-arquivo.txt")
                exit(0)
            }
        } else if args.contains("--real-downloads-proof") {
            // Creates one empty disposable file in the real ~/Downloads, finds it through the panel's search and deletes it again, whatever happens.
            Task { @MainActor in
                let file = NSHomeDirectory() + "/Downloads/foto-qwerky-proof.png"
                // Never touch a file that is not this proof's own.
                if FileManager.default.fileExists(atPath: file) { print("~/Downloads/foto-qwerky-proof.png already exists; not touching it."); exit(3) }
                print("index status at start: \(core.indexStatus.map { "\($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) files=\($0.files) access=\($0.access)" })"); fflush(stdout)
                // The first read can wait on macOS folder prompts: wait until the counts stop changing for 3 s.
                var last = -1, steady = 0
                let t0 = DispatchTime.now().uptimeNanoseconds
                while steady < 6 && DispatchTime.now().uptimeNanoseconds - t0 < 120_000_000_000 {
                    try? await Task.sleep(for: .milliseconds(500))
                    let total = core.indexStatus.reduce(0) { $0 + $1.files }
                    steady = total == last && total > 0 ? steady + 1 : 0
                    last = total
                }
                print("index status after reading: \(core.indexStatus.map { "\($0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")) files=\($0.files) access=\($0.access)" })"); fflush(stdout)
                FileManager.default.createFile(atPath: file, contents: Data())
                let t1 = DispatchTime.now().uptimeNanoseconds
                var rows: [Hit] = []
                while DispatchTime.now().uptimeNanoseconds - t1 < 5_000_000_000 {
                    rows = core.searchAll("foto-qwerky-proof")
                    if rows.first?.path == file { break }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                print(String(format: "first row after %.2f s: %@ kind=%@ path=%@", Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e9, rows.first?.name ?? "none", rows.first?.kind ?? "-", (rows.first?.path ?? "-").replacingOccurrences(of: NSHomeDirectory(), with: "~")))
                panel.toggle(); try? await Task.sleep(for: .milliseconds(400))
                for c in "foto-qwerky-proof" { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) }
                try? await Task.sleep(for: .milliseconds(600))
                print("panel list: \(panel.debugList)"); fflush(stdout)
                panel.hide()
                try? FileManager.default.removeItem(atPath: file)
                print("proof file still in ~/Downloads after deleting it: \(FileManager.default.fileExists(atPath: file))"); fflush(stdout)
                exit(0)
            }
        } else if args.contains("--busy-proof") {
            // QWERKY_INDEX_DIRS="<Documents-like>:<Downloads-like>": while the first changes continuously, files saved in the second are found fast.
            Task { @MainActor in
                let fm = FileManager.default
                let docs = core.indexRoots[0], dl = core.indexRoots[1]
                try? fm.createDirectory(atPath: dl + "/Sub", withIntermediateDirectories: true)
                fm.createFile(atPath: dl + "/relatorio.txt", contents: Data("x".utf8))
                try? await Task.sleep(for: .seconds(2))
                func cpu() -> Double { var u = rusage(); getrusage(RUSAGE_SELF, &u); return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6 }
                let cpu0 = cpu(), t0 = DispatchTime.now().uptimeNanoseconds
                // The burst runs in its own process so the CPU time printed below is the app's alone.
                let burst = Process()
                burst.executableURL = URL(fileURLWithPath: "/bin/sh")
                burst.arguments = ["-c", "i=0; while [ $i -lt 4000 ]; do mkdir -p \"$1/build/d$i/x\"; : > \"$1/build/d$i/x/out.o\"; i=$((i+1)); done", "sh", docs]
                try? burst.run()
                try? await Task.sleep(for: .seconds(1))
                @MainActor func wait(_ what: String, _ ok: @MainActor () -> Bool) async {
                    let t = DispatchTime.now().uptimeNanoseconds
                    while !ok() && DispatchTime.now().uptimeNanoseconds - t < 5_000_000_000 { try? await Task.sleep(for: .milliseconds(20)) }
                    print(String(format: "%@ after %.2f s (found=%@)", what, Double(DispatchTime.now().uptimeNanoseconds - t) / 1e9, "\(ok())")); fflush(stdout)
                }
                fm.createFile(atPath: dl + "/foto.png", contents: Data("x".utf8))
                await wait("foto.png saved in the quiet folder is found at its path") { core.searchAll("foto.png").first?.path == dl + "/foto.png" }
                try? fm.moveItem(atPath: dl + "/relatorio.txt", toPath: dl + "/Sub/relatorio.txt")
                await wait("relatorio.txt moved into a subfolder is found at its new path") { core.searchAll("relatorio").first?.path == dl + "/Sub/relatorio.txt" }
                print(String(format: "burst running=%@ for %.1f s of wall time; app CPU time during it: %.2f s", "\(burst.isRunning)", Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9, cpu() - cpu0))
                while burst.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1.5))
                print("Documents-like names after the burst: \(core.indexStatus.first { $0.path == docs }?.files ?? 0) (expected build + 4000 folders d + 4000 x + 4000 out.o = 12001)")
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--index-settings-proof"), args.count > i + 1 {
            // Settings with the folders in QWERKY_INDEX_DIRS: counts, and "No access" for a refused folder.
            let dir = args[i + 1]
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                settings.refreshIndex()
                settings.show(.search)
                print("Settings folder lines when captured:\n\(settings.debugPageText)")
                settings.captureScreen(to: "\(dir)/settings-index.png")
                print("windowNumber=\(settings.windowNumber)")
                try? await Task.sleep(for: .seconds(4))
                print("status: \(core.indexStatus)")
                exit(0)
            }
        } else if let i = args.firstIndex(of: "--settings-tabs-proof"), args.count > i + 1 {
            // Every canvas Settings section and confirmation sheet, driven through the real controls over scratch folders; pictures are screen captures of the window in dark and light appearances.
            let dir = args[i + 1]
            if AppEnv.dataDir() == nil || AppEnv.indexDirs() == nil || AppEnv.logDir() == nil { print("The Settings proof needs QWERKY_DATA_DIR, QWERKY_INDEX_DIRS and QWERKY_LOG_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            Task { @MainActor in
                var failed = 0
                @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                    if !ok { failed += 1 }
                    print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
                }
                @MainActor func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
                @MainActor func shot(_ name: String) async { await pause(0.5); settings.captureScreen(to: "\(dir)/\(name).png") }
                let safari = core.search("saf").first!.path, calc = core.search("calc").first!.path
                for _ in 0..<3 { core.learn("sfi", path: safari) }
                core.learn("cal", path: calc)
                core.setAlias("sf", path: safari)
                await pause(1.2)

                // Capture all 9 sections in dark and light appearances and check VoiceOver labels.
                for (idx, t) in SettingsTab.allCases.enumerated() {
                    settings.window?.appearance = NSAppearance(named: .darkAqua)
                    settings.show(t); await pause(0.35)
                    check("\(t.title): every control has a VoiceOver label", settings.debugUnlabeledControls.isEmpty, "\(settings.debugUnlabeledControls)")
                    await shot("\(idx + 1)-\(t.title.lowercased())-dark")
                    settings.window?.appearance = NSAppearance(named: .aqua)
                    settings.rebuildPage(); await pause(0.35)
                    await shot("\(idx + 1)-\(t.title.lowercased())-light")
                }
                settings.window?.appearance = nil

                // Settings > General > Currency: Live exchange rates is on by default, saved in config.toml and read back.
                settings.show(.general); await pause(0.35)
                check("General has the Live exchange rates switch, on by default", settings.debugRow("Live exchange rates") != nil && prefs.liveRates)
                func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }
                let currencyRow = settings.debugRow("Live exchange rates").map(texts) ?? []
                check("the Currency row names the day and source of the rates in use", currencyRow.contains("Rates of \(RateDay.short(rates.book.newestDay)) from Frankfurter."), "\(currencyRow)")
                settings.debugUse(row: "Live exchange rates"); await pause(0.3)
                check("switching Live exchange rates off is saved as live_exchange_rates = false", !prefs.liveRates && ((try? String(contentsOfFile: Prefs.path(in: dataDir), encoding: .utf8)) ?? "").contains("live_exchange_rates = false"))
                settings.debugScroll(to: 230); await pause(0.3)
                await shot("general-currency-off")
                settings.debugUse(row: "Live exchange rates"); await pause(0.3)
                check("and on again", prefs.liveRates)
                await shot("general-currency-on")
                settings.window?.appearance = NSAppearance(named: .aqua)
                settings.rebuildPage(); settings.debugScroll(to: 230); await pause(0.3)
                await shot("general-currency-light")
                settings.window?.appearance = nil
                settings.debugScroll(to: 0)

                // Group cards (General) and metric cards (Advanced) are built under Dark, then the whole app switches appearance
                // the way a System Settings change does, with no page rebuild: each card's drawn fill must follow (black at 5% in Light, white at 5% in Dark).
                for t in [SettingsTab.general, .advanced] {
                    NSApp.appearance = NSAppearance(named: .darkAqua)
                    settings.show(t); await pause(0.35)
                    for (name, white, word) in [(NSAppearance.Name.aqua, CGFloat(0), "light"), (.darkAqua, CGFloat(1), "dark")] {
                        NSApp.appearance = NSAppearance(named: name); await pause(0.35)
                        let fills = settings.debugFillColors
                        let follows = !fills.isEmpty && fills.allSatisfy { c in
                            c.count == 4 && c[0...2].allSatisfy { abs($0 - white) < 0.02 } && abs(c[3] - 0.05) < 0.01
                        }
                        check("\(t.title): \(fills.count) cards draw \(white == 0 ? "black" : "white") at 5% after a live switch to \(word.capitalized)", follows, "\(fills)")
                        await shot("\(t.title.lowercased())-live-\(word)")
                    }
                }
                NSApp.appearance = nil

                // 1. General: Panel size, Appear on, Show results, Show Qwerky in (including Neither + ⌘, + reopen).
                settings.show(.general); await pause(0.4)
                check("General defaults Show results to After a pause", prefs.resultsAfterPause)
                settings.debugUse(row: "Show results", segment: 0); await pause(0.15)
                check("Show results switches to As you type", !prefs.resultsAfterPause)
                settings.debugUse(row: "Show results", segment: 1)
                settings.debugUse(row: "Panel size", segment: 0); await pause(0.15)
                check("Panel size Compact updates scale", prefs.panelSize == .compact && abs(panel.scale - 128.0 / 148.0) < 0.01)
                settings.debugUse(row: "Panel size", segment: 2); await pause(0.15)
                check("Panel size Large updates scale", prefs.panelSize == .large && abs(panel.scale - 172.0 / 148.0) < 0.01)
                settings.debugUse(row: "Panel size", segment: 1)
                settings.debugUse(row: "Appear on", segment: 1)
                check("Appear on Main display", prefs.appearOn == .main && panel.opensOnMainDisplay)
                settings.debugUse(row: "Appear on", segment: 0)
                // Show Qwerky in: Neither allowed; config.toml parses cleanly; ⌘, in panel and reopen open Settings.
                settings.debugUse(row: "Show Qwerky in", segment: 3); await pause(0.3)
                check("Show Qwerky in Neither hides menu bar and Dock", !prefs.showMenuIcon && !prefs.showDockIcon && !item.isVisible && NSApp.activationPolicy() == .accessory)
                let savedToml = (try? String(contentsOfFile: Prefs.path(in: dataDir), encoding: .utf8)) ?? ""
                if case .success(let reparsed) = Prefs.parse(savedToml) {
                    check("Neither persists and reparses cleanly in config.toml", !reparsed.showMenuIcon && !reparsed.showDockIcon)
                } else {
                    check("Neither persists and reparses cleanly in config.toml", false, "parse failed")
                }
                settings.debugClose(); await pause(0.2)
                panel.show(); await pause(0.2)
                panel.debugKey(",", code: 43, modifiers: .command); await pause(0.4)
                check("⌘, in the panel opens Settings when Show Qwerky in is Neither", settings.window?.isVisible == true)
                settings.debugClose(); await pause(0.2)
                _ = self.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false); await pause(0.3)
                check("Reopening the app opens Settings when Show Qwerky in is Neither", settings.window?.isVisible == true)
                settings.show(.general); settings.debugUse(row: "Show Qwerky in", segment: 0); await pause(0.2)

                // 2. Appearance: Liquid rename + legacy liquid-dark, Appearance Auto/Light/Dark, Material Solid, Ring follows mode, Animations Off.
                let legacy = themes.load("liquid-dark")
                check("Legacy liquid-dark resolves to Liquid without warning", legacy.id == "liquid" && legacy.theme.name == "Liquid" && legacy.warning == nil)
                settings.show(.appearance); await pause(0.3)
                settings.debugUse(row: "Appearance", segment: 1); await pause(0.2)
                check("Appearance Light turns Liquid light", prefs.appearance == .light && !panel.theme.isDark)
                settings.debugUse(row: "Appearance", segment: 2); await pause(0.2)
                check("Appearance Dark turns Liquid dark", prefs.appearance == .dark && panel.theme.isDark)
                settings.debugPick("daylight"); await pause(0.2)
                check("Daylight stays light even when Appearance is Dark", !panel.theme.isDark)
                settings.debugPick("liquid"); await pause(0.2)
                settings.debugUse(row: "Material", segment: 1); await pause(0.2)
                check("Material Solid makes Liquid opaque while keeping glass mode colors", prefs.material == .solid && panel.theme.material == "glass" && panel.theme.opaque && Shell.color(.text, panel.theme) != panel.theme.accent)
                settings.debugUse(row: "Material", segment: 0); await pause(0.2)
                settings.debugUse(row: "Ring follows the mode's color"); await pause(0.2)
                check("Ring follows mode color off keeps accent color in Text mode", !prefs.ringFollowsMode && Shell.color(.text, panel.theme) == panel.theme.accent)
                settings.debugUse(row: "Ring follows the mode's color"); await pause(0.2)
                settings.debugUse(row: "Animations", segment: 2); await pause(0.2)
                check("Animations Off disables Motion", prefs.animations == .off && Motion.off)
                let savedPB = panel.pasteboard
                panel.pasteboard = NSPasteboard.withUniqueName()
                panel.animates = true
                panel.show(); await pause(0.1)
                for c in "Safari" { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) }
                await pause(0.15)
                panel.debugKey("k", code: 40, modifiers: .command)
                check("Animations Off opens ⌘K side panel with no enter animation", panel.debugSide != nil && !panel.debugSideEntering, "side=\(panel.debugSide != nil) entering=\(panel.debugSideEntering)")
                await pause(0.1)
                for _ in 0..<4 { panel.debugKey("\u{F701}", code: 125) }
                panel.debugKey("\r", code: 36)
                check("Animations Off opens confirmation strip with no enter animation", panel.debugConfirm != nil && !panel.debugStripEntering, "confirm=\(String(describing: panel.debugConfirm)) entering=\(panel.debugStripEntering)")
                await pause(0.1)
                panel.debugKey("\u{1b}", code: 53); await pause(0.1)
                panel.debugKey("\t", code: 48); await pause(0.05)
                panel.debugKey("c", code: 8, modifiers: .command)
                check("Animations Off skips tile pulse and closes panel immediately on action", !panel.debugPulsing && !panel.isVisible && (panel.pasteboard.string(forType: .string)?.contains("Safari") == true), "pulsing=\(panel.debugPulsing) visible=\(panel.isVisible) pb=\(panel.pasteboard.string(forType: .string) ?? "nil")")
                panel.pasteboard = savedPB
                settings.debugUse(row: "Animations", segment: 0)

                // 3. Keyboard: global + clipboard shortcut recorders & conflicts, visual Leader UI (form, inline errors, click+Backspace, drag-and-drop), Aliases, no Mode rows.
                settings.show(.keyboard); await pause(0.3)
                check("Keyboard omits Mode rows", !settings.debugPageText.contains("Search mode"))

                // Undo for Replace Spotlight, over a scratch plist so this Mac's real Spotlight setting is never touched.
                let spotPlist = dir + "/scratch-spotlight-undo.plist"
                func spotEnabled() -> Bool? {
                    guard let data = FileManager.default.contents(atPath: spotPlist),
                          let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                          let entry = (root["AppleSymbolicHotKeys"] as? [String: Any])?["64"] as? [String: Any] else { return nil }
                    return entry["enabled"] as? Bool
                }
                settings.spotlightIsOff = { SpotlightShortcut.isDisabled(plistPath: spotPlist) }
                settings.giveBackSpotlight = { SpotlightShortcut.enable(plistPath: spotPlist) }
                settings.rebuildPage(); await pause(0.2)
                check("no Spotlight row while Spotlight's shortcut is on (no entry yet)", settings.debugRow("Spotlight's ⌘ Space shortcut") == nil)
                _ = SpotlightShortcut.disable(plistPath: spotPlist)
                self.change { $0.hotkey = Hotkey.spotlight }
                settings.rebuildPage(); await pause(0.3)
                check("Spotlight row appears once its shortcut is off", settings.debugRow("Spotlight's ⌘ Space shortcut") != nil && spotEnabled() == false)
                await shot("keyboard-spotlight-undo")
                settings.debugClick(row: "Spotlight's ⌘ Space shortcut", button: "Give back to Spotlight"); await pause(0.4)
                check("Give back turns Spotlight's shortcut on, keeping its key combination", spotEnabled() == true && !SpotlightShortcut.isDisabled(plistPath: spotPlist))
                check("Qwerky leaves ⌘ Space for Shift-Command-Space and the row goes away", prefs.hotkey != Hotkey.spotlight && settings.debugRow("Spotlight's ⌘ Space shortcut") == nil, "hotkey=\(prefs.hotkey.text)")
                settings.debugClick(row: "Open Qwerky", button: "Record"); await pause(0.5)
                settings.debugKeyDown(code: UInt16(kVK_ANSI_L), modifiers: [.control, .option, .command]); await pause(0.6)
                check("Record sets global shortcut to ⌃ ⌥ ⌘ L", prefs.hotkey.text == "⌃ ⌥ ⌘ L", "got \(prefs.hotkey.text)")
                let other = HotkeyCenter()
                _ = other.register(Hotkey(key: UInt32(kVK_ANSI_J), mods: UInt32(optionKey | cmdKey)))
                settings.debugClick(row: "Open Qwerky", button: "Record"); await pause(0.5)
                settings.debugKeyDown(code: UInt16(kVK_ANSI_J), modifiers: [.option, .command]); await pause(0.7)
                check("Conflict sheet offers alternative", settings.debugHasSheet && settings.debugSheetText.contains("already used"))
                settings.debugClickSheet(startingWith: "Use "); await pause(0.6)

                // Clipboard shortcut recording and conflict preservation.
                self.change { $0.clipboardOn = true }
                let prevClipKey = prefs.clipboardHotkey
                settings.show(.keyboard); await pause(0.3)
                settings.debugClick(row: "Clipboard history", button: "Record"); await pause(0.4)
                settings.debugKeyDown(code: UInt16(kVK_ANSI_J), modifiers: [.option, .command]); await pause(0.6)
                check("Clipboard conflict sheet appears and preserves previous shortcut", settings.debugHasSheet && prefs.clipboardHotkey == prevClipKey && hotkeys.currentClipboard == prevClipKey)
                settings.debugClick("Cancel"); await pause(0.3)
                settings.debugClick(row: "Clipboard history", button: "Record"); await pause(0.4)
                settings.debugKeyDown(code: UInt16(kVK_ANSI_K), modifiers: [.control, .option, .command]); await pause(0.5)
                check("Clipboard shortcut records cleanly", prefs.clipboardHotkey.text == "⌃ ⌥ ⌘ K")
                self.change { $0.clipboardOn = false; $0.clipboardHotkey = Prefs.defaultClipboardHotkey }

                // Leader editor through the real UI: form submission, inline duplicate & reserved-character errors, comment-safe root move, and click + Backspace.
                let leaderPath = dataDir + "/" + Leader.fileName
                let customLeader = "# My custom comment\na = Applications\na s = Safari | open /Applications/Safari.app\na t = Terminal | open /System/Applications/Utilities/Terminal.app\n# Section two\nf = Folders\nf d = Downloads | open ~/Downloads\n"
                try? customLeader.write(toFile: leaderPath, atomically: true, encoding: .utf8)
                settings.rebuildPage(); await pause(0.2)
                check("Clicking + Add key opens the inline Leader form", settings.debugClick("+ Add key"))
                await pause(0.2)
                _ = settings.debugPickPopup(label: "Leader group", prefix: "a ·")
                _ = settings.debugSetField(label: "Leader key character", value: "s")
                _ = settings.debugSetField(label: "Leader key label", value: "Duplicate")
                _ = settings.debugSetField(label: "Leader key target", value: "/Applications/Safari.app")
                check("Clicking Add submits the Leader form", settings.debugClick("Add"))
                await pause(0.2)
                check("Leader form refuses repeated key inline", settings.leaderInlineError != nil && settings.debugPageText.contains("already used"))
                _ = settings.debugSetField(label: "Leader key character", value: "z")
                _ = settings.debugSetField(label: "Leader key label", value: "Bad|Label")
                settings.debugClick("Add"); await pause(0.2)
                check("Leader form refuses reserved | in label inline", settings.leaderInlineError != nil && settings.debugPageText.contains("cannot contain"))
                _ = settings.debugSetField(label: "Leader key character", value: "q")
                _ = settings.debugSetField(label: "Leader key label", value: "Query")
                _ = settings.debugSetField(label: "Leader key target", value: "https://example.com/?q=1")
                settings.debugClick("Add"); await pause(0.2)
                let afterUrlAdd = (try? String(contentsOfFile: leaderPath, encoding: .utf8)) ?? ""
                let parsedAfterUrl = Leader.parse(afterUrlAdd)
                let urlNode = parsedAfterUrl.roots.first(where: { $0.key == "a" })?.children.first(where: { $0.key == "q" })
                check("Leader form accepts URL target with = query parameter", settings.leaderInlineError == nil && parsedAfterUrl.problems.isEmpty && urlNode?.target == "https://example.com/?q=1")
                settings.removeLeaderEntry(path: ["a", "q"])
                check("Clicking + Add key opens the inline Leader form again", settings.debugClick("+ Add key"))
                await pause(0.2)
                _ = settings.debugPickPopup(label: "Leader group", prefix: "a ·")
                _ = settings.debugSetField(label: "Leader key character", value: "n")
                _ = settings.debugSetField(label: "Leader key label", value: "Notes")
                _ = settings.debugSetField(label: "Leader key target", value: "/System/Applications/Notes.app")
                settings.debugClick("Add"); await pause(0.2)
                let afterFormAdd = (try? String(contentsOfFile: leaderPath, encoding: .utf8)) ?? ""
                check("Leader form adds new key and preserves comments", settings.leaderInlineError == nil && afterFormAdd.contains("a n = Notes | open /System/Applications/Notes.app") && afterFormAdd.contains("# My custom comment"))
                // Reorder root groups across # Section two comment and verify comments are never wedged inside a group's children.
                settings.reorderLeaderEntry(parentKeys: [], from: 0, to: 1)
                let afterRootMove = (try? String(contentsOfFile: leaderPath, encoding: .utf8)) ?? ""
                let aLines = afterRootMove.split(separator: "\n").enumerated().filter { $0.element.hasPrefix("a ") }.map(\.offset)
                check("Root group reorder keeps group lines contiguous without wedging comments", aLines.count == 4 && aLines.last! - aLines.first! == 3 && afterRootMove.contains("# Section two"))
                // Click a Leader row (mouseDown + mouseUp) and press Backspace (keyCode 51) through the window's first responder.
                if let rowView = settings.debugLeaderRow(["a", "n"]), let w = settings.window {
                    let pt = rowView.convert(NSPoint(x: 10, y: 10), to: nil)
                    if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1),
                       let up = NSEvent.mouseEvent(with: .leftMouseUp, location: pt, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0) {
                        rowView.mouseDown(with: down)
                        rowView.mouseUp(with: up)
                    }
                    await pause(0.2)
                    check("Clicked Leader row becomes first responder after rebuild", (w.firstResponder as? LeaderRowView)?.path == ["a", "n"])
                    if let bs = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "\u{7f}", charactersIgnoringModifiers: "\u{7f}", isARepeat: false, keyCode: 51) {
                        w.firstResponder?.keyDown(with: bs)
                    }
                    await pause(0.2)
                }
                let afterBackspace = (try? String(contentsOfFile: leaderPath, encoding: .utf8)) ?? ""
                check("Backspace on selected Leader row removes it while keeping comments", !afterBackspace.contains("a n =") && afterBackspace.contains("# My custom comment"))
                // Alias remove through Keyboard UI.
                check("Remove button removes alias sf", settings.debugClick(row: "Safari", button: "Remove") && core.aliases.isEmpty)
                core.setAlias("sf", path: safari)

                // 4. Search: Folders (add/remove/rebuild/ignore-hidden), Learning (single Forget, legacy 90-day display, Forget All… keeping aliases), Fallbacks.
                settings.show(.search); await pause(0.4)
                check("Search shows Folders, Learning and When nothing matches together", settings.debugPageText.contains("names only") && settings.debugPageText.contains("Learn from what I open") && settings.debugPageText.contains("Create alias"))
                let extra = dir + "/extra-folder"
                try? FileManager.default.createDirectory(atPath: extra, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: extra + "/extra-nome-unico.txt", contents: Data("x".utf8))
                FileManager.default.createFile(atPath: extra + "/.oculto-unico.txt", contents: Data("x".utf8))
                self.change { p in p.indexFolders = (p.indexFolders ?? core.indexRoots) + [extra] }
                await pause(1.2)
                check("Adding folder indexes visible file and skips hidden", core.searchAll("extra-nome-unico").first?.name == "extra-nome-unico.txt" && core.searchAll("oculto-unico").isEmpty)
                settings.debugUse(row: "Ignore hidden files and folders"); await pause(1.2)
                check("Ignore hidden off indexes hidden file", core.searchAll("oculto-unico").first?.name == ".oculto-unico.txt")
                settings.debugUse(row: "Ignore hidden files and folders"); await pause(0.5)
                settings.show(.search); await pause(0.2)
                check("Remove folder drops it from index roots", settings.debugClick(row: "extra-folder", button: "Remove") && !core.indexRoots.contains(extra))
                settings.debugUse(row: "Learn from what I open"); await pause(0.15)
                core.learn("zzz", path: safari)
                check("Learn off records nothing", core.learning().abbreviations == 2)
                settings.debugUse(row: "Learn from what I open")
                // Legacy keep_history_days = 90 must not display as Forever.
                self.change { $0.keepDays = 90 }
                settings.rebuildPage(); await pause(0.15)
                check("Legacy 90-day retention is shown instead of Forever", settings.debugPageText.contains("90 days"))
                settings.debugUse(row: "Keep learned data", segment: 0); await pause(0.15)
                check("Keep learned data 30 days saved", prefs.keepDays == 30)
                check("Single-row Forget removes cal", settings.debugClick(row: "cal → Calculator", button: "Forget") && core.learning().abbreviations == 1)
                settings.debugClick("Forget All…"); await pause(0.5)
                check("Forget All… opens confirmation sheet", settings.debugHasSheet)
                settings.debugClick("Forget All"); await pause(0.4)
                check("Forget All clears learning and keeps aliases", core.learning().abbreviations == 0 && core.aliases.count == 1)

                // 5. Clipboard: turning off keeps stored entries until Clear… confirms.
                let clipBefore = history.entries.count
                history.add("kept-when-off", app: "Proof")
                await pause(0.2)
                settings.show(.clipboard); await pause(0.3)
                settings.debugUse(row: "Keep a clipboard history"); await pause(0.2)
                settings.debugUse(row: "Keep a clipboard history"); await pause(0.2)
                check("Turning clipboard history off keeps stored entries", history.entries.count == clipBefore + 1)
                settings.debugClick("Clear…"); await pause(0.5)
                check("Clear… opens confirmation sheet", settings.debugHasSheet)
                settings.debugClick("Clear History"); await pause(0.4)
                check("Clear History erases entries", history.entries.isEmpty)

                // 6. Plugins: per-plugin switch silences disabled plugin, Sandbox On shown, install valid & reject invalid folder.
                settings.show(.plugins); await pause(0.3)
                check("Plugins shows Sandbox On and built-in plugins", settings.debugPageText.contains("On") && settings.debugPageText.contains("Calculator"))
                check("Calculator answers before switching off", !plugins.search("12*3").hits.isEmpty)
                settings.debugUse(row: "Calculator"); await pause(0.2)
                check("Switching Calculator off returns no answers", plugins.search("12*3").hits.isEmpty && prefs.disabledPlugins.contains("Calculator"))
                settings.debugUse(row: "Calculator"); await pause(0.2)
                check("Switching Calculator back on restores answers", !plugins.search("12*3").hits.isEmpty)
                let src = dir + "/plugin-src/shout"
                try? FileManager.default.createDirectory(atPath: src, withIntermediateDirectories: true)
                try? "name = \"Shout\"\nversion = \"0.2.0\"\npermissions = [\"clipboard\"]\n".write(toFile: src + "/plugin.toml", atomically: true, encoding: .utf8)
                try? "return { query = function(q) if q:sub(1, 6) == \"shout \" then return { { title = q:sub(7):upper(), action = { kind = \"copy\", text = q:sub(7):upper() } } } end return {} end }".write(toFile: src + "/main.luau", atomically: true, encoding: .utf8)
                settings.confirmInstall(URL(fileURLWithPath: src)); await pause(0.4)
                check("Install sheet opens for valid plugin", settings.debugHasSheet)
                settings.debugClick("Install"); await pause(0.4)
                check("Installed plugin answers queries", plugins.search("shout hi").hits.first?.name == "HI")
                settings.confirmInstall(URL(fileURLWithPath: dir + "/plugin-src/missing")); await pause(0.4)
                check("Invalid plugin folder is rejected with alert", settings.debugHasSheet && settings.debugSheetText.contains("cannot be installed"))
                settings.debugClick("OK"); await pause(0.2)

                // 7. Advanced: Not measured yet before first reading, measured values after panel typing, Log level output, Export/Import valid & invalid, Reset…
                settings.show(.advanced); await pause(0.3)
                check("Advanced shows Not measured yet before first panel timing", settings.debugPageText.contains("Not measured yet"))
                panel.animates = true
                for _ in 0..<2 { panel.toggle(); try? await Task.sleep(for: .milliseconds(250)); for c in "saf" { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) }; panel.hide(); try? await Task.sleep(for: .milliseconds(200)) }
                panel.animates = false
                settings.show(.advanced); await pause(0.4)
                check("Advanced shows measured ms readings after panel use", settings.debugPageText.contains(" ms"))
                settings.debugUse(row: "Log level", segment: 2); await pause(0.15)
                Log.shared.debug("proof debug line")
                check("Log level Debug writes to log file", ((try? String(contentsOfFile: Log.file, encoding: .utf8)) ?? "").contains("proof debug line"))
                try? "panel_size = \"large\"\nlearn_from_use = false\nkeep_history_days = 365\nshow_menu_icon = false\nshow_dock_icon = false\nlog_level = \"errors\"\ntheme = \"daylight\"\n".write(toFile: dir + "/import-ok.toml", atomically: true, encoding: .utf8)
                settings.importConfig(from: dir + "/import-ok.toml"); await pause(0.4)
                check("Import applies readable TOML including Neither", prefs.panelSize == .large && !prefs.showMenuIcon && !prefs.showDockIcon && themes.choice == "daylight")
                try? "panel_size = \"huge\"\n".write(toFile: dir + "/import-bad.toml", atomically: true, encoding: .utf8)
                settings.importConfig(from: dir + "/import-bad.toml"); await pause(0.4)
                check("Broken TOML import is refused without changing settings", settings.debugHasSheet && prefs.panelSize == .large)
                settings.debugClick("OK"); await pause(0.2)
                settings.debugClick("Reset…"); await pause(0.5)
                settings.debugClick("Reset settings"); await pause(0.5)
                check("Reset restores defaults", prefs.panelSize == .regular && themes.choice == "liquid")

                // 8. About: centered icon, version, signing state, Licenses sheet.
                settings.show(.about); await pause(0.3)
                let signingLine = CodeSigning.staticCode(at: Bundle.main.bundleURL).map { CodeSigning.aboutLine(for: $0) } ?? ""
                check("About shows Qwerky, version and this copy's signing line", settings.window?.title == "Qwerky Settings" && settings.debugPageText.contains("Qwerky") && !settings.debugPageText.contains("Launcher") && settings.debugPageText.contains("free and open source") && !signingLine.isEmpty && settings.debugPageText.contains(signingLine) && settings.debugPageText.contains("Quicksilver, but qwerky."), settings.debugPageText)
                settings.debugClick("Licenses"); await pause(0.4)
                check("Licenses opens sheet", settings.debugHasSheet)
                check("Licenses names Qwerky's license, copyright and source", ["GNU General Public License, version 3", "Copyright © 2026 Jeferson Koslowski", "github.com/jefkoslowski/Qwerky"].allSatisfy { settings.debugSheetText.contains($0) }, String(settings.debugSheetText.prefix(400)))
                // The GPL asks that every copy come with its text, readable offline. `scripts/release.sh` owns that the bundled file is the repository's LICENSE; this check owns that the app carries it and the sheet opens on all of it.
                let gpl = Bundle.main.url(forResource: "LICENSE", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                check("Licenses opens on the full text of the GNU GPL, version 3, bundled with Qwerky", gpl.map { $0.contains("GNU GENERAL PUBLIC LICENSE") && $0.contains("Version 3, 29 June 2007") && settings.debugSheetText.contains($0) } ?? false, gpl == nil ? "LICENSE.txt is not in the app" : String(settings.debugSheetText.prefix(400)))
                settings.debugPickSheetSegment("Libraries"); await pause(0.2)
                // Which libraries the notices name is owned by `scripts/gen-notices.sh --check` and `--covers`; this check owns that the app carries the file and shows all of it.
                let notices = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
                check("Licenses shows the bundled notices of every library built into Qwerky, whole", notices.map { $0.hasPrefix("Third-party software in Qwerky") && settings.debugSheetText.contains($0) } ?? false, notices == nil ? "ThirdPartyNotices.txt is not in the app" : String(settings.debugSheetText.prefix(400)))
                settings.debugClick("OK"); await pause(0.2)

                // 9. Privacy: Delete… confirmation sheet preserves plugins folder.
                settings.show(.privacy); await pause(0.3)
                check("Privacy shows Everything stays on this Mac and real permissions", settings.debugPageText.contains("Everything stays on this Mac") && settings.debugPageText.contains("Accessibility"))
                settings.debugClick("Delete…"); await pause(0.5)
                check("Delete… opens confirmation sheet", settings.debugHasSheet)
                settings.debugClick("Delete all data"); await pause(0.5)
                check("Delete all data erases learned.bin and aliases while keeping plugins", !FileManager.default.fileExists(atPath: dataDir + "/learned.bin") && core.aliases.isEmpty && FileManager.default.fileExists(atPath: dataDir + "/plugins/shout/main.luau"))

                // Sidebar search filters the 9 sections and handles non-matching queries safely.
                settings.search.stringValue = "leader"
                settings.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: settings.search))
                check("Sidebar search 'leader' filters to Keyboard", settings.visibleTabs == [.keyboard], "got \(settings.visibleTabs)")
                settings.search.stringValue = "zzzz-no-match"
                settings.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: settings.search))
                check("Sidebar search with no matches empties visibleTabs without crashing", settings.visibleTabs.isEmpty)

                settings.debugClose()
                print(failed == 0 ? "ALL OK" : "FAILED: \(failed)"); fflush(stdout)
                exit(failed == 0 ? 0 : 1)
            }
        } else if let i = args.firstIndex(of: "--first-run-proof"), args.count > i + 1 {
            // Walks the three first-run steps (Permissions, Shortcut, Try it), Skip from each, both shortcut choices against a scratch
            // Spotlight plist, the Try it practice checklist, and the menu bar menu over scratch folders (QWERKY_DATA_DIR, QWERKY_INDEX_DIRS).
            let dir = args[i + 1]
            panel.animates = false
            Task { @MainActor in
                @MainActor func pause(_ s: Double = 0.35) async { try? await Task.sleep(for: .seconds(s)) }
                var failed = false
                @MainActor func check(_ what: String, _ ok: Bool, _ detail: String = "") { print("\(ok ? "PASS" : "FAIL"): \(what)\(detail.isEmpty ? "" : " [\(detail)]")"); fflush(stdout); if !ok { failed = true } }
                let configPath = Prefs.path(in: dataDir)
                check("a fresh data folder has no config.toml, so the first run is due", !FileManager.default.fileExists(atPath: configPath))
                check("new install defaults to ⇧⌘Space", prefs.hotkey == Hotkey.standard && Hotkey.standard == Hotkey(key: UInt32(kVK_Space), mods: UInt32(cmdKey | shiftKey)), prefs.hotkey.text)
                // Existing installs with ⌘Space in config.toml keep their saved shortcut.
                let legacyToml = "hotkey_key_code = \(kVK_Space)\nhotkey_modifiers = [\"command\"]\n"
                if case .success(let legacy) = Prefs.parse(legacyToml) {
                    check("existing config.toml keeps its saved ⌘Space shortcut", legacy.hotkey == Hotkey.spotlight, legacy.hotkey.text)
                } else {
                    check("existing config.toml keeps its saved ⌘Space shortcut", false, "parse failed")
                }

                // Seed a scratch symbolic-hotkeys plist so Replace Spotlight is proved end-to-end without touching this Mac's real Spotlight setting.
                let scratchPlist = dir + "/scratch-symbolichotkeys.plist"
                func resetScratchPlist() {
                    let seed: [String: Any] = [
                        "AppleSymbolicHotKeys": [
                            "64": ["enabled": true, "value": ["parameters": [32, 49, 1048576], "type": "standard"]],
                            "65": ["enabled": true, "value": ["parameters": [32, 49, 1572864], "type": "standard"]],
                        ]
                    ]
                    if let data = try? PropertyListSerialization.data(fromPropertyList: seed, format: .binary, options: 0) {
                        try? data.write(to: URL(fileURLWithPath: scratchPlist), options: .atomic)
                    }
                }
                func readScratchKeyEnabled(_ id: String) -> Bool? {
                    guard let data = FileManager.default.contents(atPath: scratchPlist),
                          let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                          let hotkeys = root["AppleSymbolicHotKeys"] as? [String: Any],
                          let entry = hotkeys[id] as? [String: Any] else { return nil }
                    return entry["enabled"] as? Bool
                }
                func scratchKeyHasValue(_ id: String) -> Bool {
                    guard let data = FileManager.default.contents(atPath: scratchPlist),
                          let root = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
                          let hotkeys = root["AppleSymbolicHotKeys"] as? [String: Any],
                          let entry = hotkeys[id] as? [String: Any] else { return false }
                    return entry["value"] != nil
                }
                resetScratchPlist()

                @MainActor func focus() { NSApp.activate(ignoringOtherApps: true) }
                @MainActor func resetWatchersAndConfig() {
                    for (_, w) in indexWatchers { w.stop() }
                    indexWatchers = [:]
                    try? FileManager.default.removeItem(atPath: configPath)
                }

                startFirstRun(); focus(); await pause(0.6)
                var f = firstRun!
                var disableCalls = 0
                f.disableSpotlight = { disableCalls += 1; return SpotlightShortcut.disable(plistPath: scratchPlist) }

                check("first run has exactly three steps (Permissions, Shortcut, Try it) and no folders step", FirstRunController.Step.allCases == [.permissions, .shortcut, .tryIt])
                let names = ["1-permissions", "2-shortcut", "3-tryit"]
                let titles = ["Two permissions, both explained", "How do you want to open Qwerky?", "Try it once"]
                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    f.debugSetAppearance(appearance)
                    for (n, s) in FirstRunController.Step.allCases.enumerated() {
                        f.go(s, animate: false); await pause(0.25)
                        check("step \(n + 1) says “\(titles[n])” and offers Skip", f.debugTexts.contains(titles[n]) && f.debugButtonTitles.contains("Skip"), f.debugTexts.joined(separator: " | "))
                        f.captureScreen(to: "\(dir)/\(names[n])-\(appearance == .darkAqua ? "dark" : "light").png")
                    }
                }
                f.debugSetAppearance(nil)

                // Step slide animation: inspect real CAAnimation attached to the rendered step layer (Full, Reduced, Off).
                func slideXFromValue(_ layer: CALayer?) -> Double? {
                    guard let group = layer?.animation(forKey: "stepSlide") as? CAAnimationGroup,
                          let slide = group.animations?.compactMap({ $0 as? CABasicAnimation }).first(where: { $0.keyPath == "transform.translation.x" }) else { return nil }
                    return (slide.fromValue as? NSNumber)?.doubleValue
                }
                f.go(.permissions, animate: false)
                f.go(.shortcut, animate: true)
                let fwdGroup = f.debugStepPageLayer?.animation(forKey: "stepSlide") as? CAAnimationGroup
                check("forward transition attaches +14 pt / 200 ms stepSlide animation",
                      slideXFromValue(f.debugStepPageLayer) == 14 && abs((fwdGroup?.duration ?? 0) - 0.20) < 0.001,
                      "dx=\(String(describing: slideXFromValue(f.debugStepPageLayer))) dur=\(String(describing: fwdGroup?.duration))")
                f.go(.permissions, animate: true)
                let backGroup = f.debugStepPageLayer?.animation(forKey: "stepSlide") as? CAAnimationGroup
                check("back transition attaches -14 pt / 200 ms stepSlide animation",
                      slideXFromValue(f.debugStepPageLayer) == -14 && abs((backGroup?.duration ?? 0) - 0.20) < 0.001,
                      "dx=\(String(describing: slideXFromValue(f.debugStepPageLayer))) dur=\(String(describing: backGroup?.duration))")
                Motion.forced = true
                f.go(.shortcut, animate: true)
                let fadeAnim = f.debugStepPageLayer?.animation(forKey: "stepFade") as? CABasicAnimation
                check("Reduce Motion attaches 100 ms opacity stepFade with no stepSlide",
                      fadeAnim?.keyPath == "opacity" && abs((fadeAnim?.duration ?? 0) - 0.10) < 0.001 && f.debugStepPageLayer?.animation(forKey: "stepSlide") == nil,
                      "key=\(String(describing: fadeAnim?.keyPath)) dur=\(String(describing: fadeAnim?.duration))")
                Motion.forced = false
                Motion.preference = .off
                f.go(.permissions, animate: true)
                check("Animations Off attaches neither stepSlide nor stepFade",
                      f.debugStepPageLayer?.animation(forKey: "stepSlide") == nil && f.debugStepPageLayer?.animation(forKey: "stepFade") == nil)
                Motion.preference = .full

                // Step 1: Permissions (including windowDidBecomeKey refresh).
                f.go(.permissions, animate: false)
                if let w = f.window { f.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: w)) }
                let axAllowed = AXIsProcessTrusted()
                let fdaAllowed = FullDiskAccess.state == "Allowed"
                check("Permissions explains Accessibility and Full Disk Access with real state after key refresh",
                      f.debugTexts.filter({ $0 == "Accessibility" }).count == 1
                      && f.debugTexts.contains("Full Disk Access")
                      && f.debugTexts.contains("optional")
                      && (axAllowed ? f.debugTexts.contains("Allowed") : f.debugButtonTitles.contains("Allow…"))
                      && (fdaAllowed ? f.debugTexts.contains("Allowed") : f.debugButtonTitles.contains("Allow…")),
                      f.debugTexts.joined(separator: " | "))
                check("no folder is watched while first run is open", indexWatchers.isEmpty, "\(indexWatchers.keys)")
                check("Continue on Permissions moves to Shortcut without requiring permissions", f.debugClick("Continue") && f.step == .shortcut)

                // Step 2: Shortcut — both choices via UI controls + Record another shortcut.
                check("Shortcut step points to Settings › Keyboard and defaults to Shift-Command-Space",
                      f.debugTexts.contains { $0.contains("Settings › Keyboard") }
                      && f.debugTexts.contains("Shift-Command-Space")
                      && f.debugTexts.contains("recommended")
                      && f.debugTexts.contains("Replace Spotlight")
                      && f.shortcutChoice == .shiftCommandSpace)
                check("Continue with Shift-Command-Space keeps Spotlight enabled and moves to Try it",
                      f.debugClick("Continue") && f.step == .tryIt && prefs.hotkey == Hotkey.standard && readScratchKeyEnabled("64") == true && disableCalls == 0)

                // Go back, activate Replace Spotlight card through accessibilityPerformPress, and click Continue.
                check("Back returns to Shortcut", f.debugClick("Back") && f.step == .shortcut)
                check("Replace Spotlight card activates via accessibilityPerformPress and Continue disables key 64 while preserving key 65 and value",
                      f.debugClickCard("Replace Spotlight")
                      && f.shortcutChoice == .replaceSpotlight
                      && f.debugClick("Continue")
                      && f.step == .tryIt
                      && prefs.hotkey == Hotkey.spotlight
                      && disableCalls == 1
                      && readScratchKeyEnabled("64") == false
                      && scratchKeyHasValue("64")
                      && readScratchKeyEnabled("65") == true,
                      "hotkey=\(prefs.hotkey.text) calls=\(disableCalls) 64=\(String(describing: readScratchKeyEnabled("64"))) 65=\(String(describing: readScratchKeyEnabled("65"))) note=\(f.note)")
                // Going Back and clicking Continue while ⌘ Space is already active must not mutate Spotlight again.
                check("returning to Shortcut when ⌘ Space is already owned skips redundant Spotlight mutation",
                      f.debugClick("Back") && f.step == .shortcut && f.debugClick("Continue") && f.step == .tryIt && disableCalls == 1,
                      "calls=\(disableCalls)")

                // Record another shortcut… and taken shortcut handling.
                f.go(.shortcut, animate: false)
                let recorded = Hotkey(key: UInt32(kVK_F8), mods: UInt32(controlKey | optionKey))
                check("Record another shortcut… waits for keys", f.debugClick("Record another shortcut…") && f.debugButtonTitles.contains("Press the new shortcut…"))
                if let w = f.window, let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_F8)) { NSApp.sendEvent(e) }
                await pause(0.2)
                check("recorded shortcut is saved and link resets", prefs.hotkey == recorded && f.note == "Shortcut set to \(recorded.text)." && f.debugButtonTitles.contains("Record another shortcut…"), f.note)
                let held = Hotkey(key: UInt32(kVK_F10), mods: UInt32(controlKey | optionKey))
                _ = hotkeys.registerItems([held])
                f.use(held); await pause(0.2)
                check("taken shortcut says so and keeps the old one", prefs.hotkey == recorded && f.note.contains("already used by another app") && f.note.contains(recorded.text), f.note)
                _ = hotkeys.registerItems(prefs.items.hotkeys.map(\.hotkey))

                // Step 3: Try it — practice checklist driven through real window keyDown events.
                f.go(.tryIt, animate: false); focus(); f.window?.makeKeyAndOrderFront(nil); await pause(0.25)
                @MainActor func sendKey(_ chars: String, _ code: Int, _ mods: NSEvent.ModifierFlags = []) {
                    guard let w = f.window,
                          let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code)) else { return }
                    NSApp.sendEvent(e)
                }
                check("Try it shows all three checklist instructions",
                      f.debugTexts.contains("Type sfi: Qwerky finds Safari")
                      && f.debugTexts.contains("Press ⇥ to pick a verb")
                      && f.debugTexts.contains("Press ↵ to run it"))
                // Adverse: Tab and Return before typing sfi do not tick checklist items or close the window.
                sendKey("\t", kVK_Tab)
                sendKey("\r", kVK_Return)
                check("Tab and Return before typing sfi do not prematurely tick or close", !f.practiceTypedSfi && !f.practicePressedTab && !f.practiceRan && firstRun != nil)
                // Type s, f, x, Backspace, i -> Safari matched & item 1 ticked through the event monitor.
                sendKey("s", kVK_ANSI_S)
                sendKey("f", kVK_ANSI_F)
                sendKey("x", kVK_ANSI_X)
                sendKey("", kVK_Delete)
                sendKey("i", kVK_ANSI_I)
                check("typing sfi via keyDown finds Safari and ticks item 1", f.practiceTypedSfi && f.debugTexts.contains("Safari"), "query=\(f.practiceQuery) key=\(f.window?.isKeyWindow == true)")
                // Press Tab -> focus moves to Action tile & item 2 ticked.
                sendKey("\t", kVK_Tab)
                check("pressing ⇥ via keyDown moves focus to Open and ticks item 2", f.practicePressedTab && f.practiceFocus == 1)
                // Press Return -> runs inside wizard (without launching Safari) & ticks item 3, primary button becomes Done.
                sendKey("\r", kVK_Return)
                await pause(0.2)
                check("pressing ↵ via keyDown ticks item 3 and offers Done", f.practiceRan && f.debugButtonTitles.contains("Done") && firstRun != nil)
                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    f.debugSetAppearance(appearance); await pause(0.2)
                    f.captureScreen(to: "\(dir)/3-tryit-done-\(appearance == .darkAqua ? "dark" : "light").png")
                }
                f.debugSetAppearance(nil)
                focus()
                check("Done ends first run, opens panel and starts watching default folders", f.debugClick("Done"))
                await pause(0.45)
                check("after Done: firstRun closed, panel visible, watchers started, config.toml written",
                      firstRun == nil && panel.isVisible && !indexWatchers.isEmpty && FileManager.default.fileExists(atPath: configPath),
                      "firstRun=\(firstRun == nil) panel=\(panel.isVisible) watchers=\(indexWatchers.count)")
                panel.hide()

                // Skip from each of the three steps + window close.
                for skipStep in FirstRunController.Step.allCases {
                    resetWatchersAndConfig()
                    resetScratchPlist()
                    startFirstRun(); focus(); await pause(0.25)
                    f = firstRun!
                    f.disableSpotlight = { SpotlightShortcut.disable(plistPath: scratchPlist) }
                    f.go(skipStep, animate: false)
                    if skipStep == .shortcut { _ = f.debugClickCard("Replace Spotlight") }
                    let clicked = f.debugClick("Skip")
                    await pause(0.25)
                    check("Skip from \(skipStep.label) ends first run, writes config.toml, starts watchers and leaves Spotlight untouched",
                          clicked && firstRun == nil && !panel.isVisible && !indexWatchers.isEmpty && FileManager.default.fileExists(atPath: configPath) && readScratchKeyEnabled("64") == true,
                          "clicked=\(clicked) watchers=\(indexWatchers.count) 64=\(String(describing: readScratchKeyEnabled("64")))")
                }

                // Closing the window mid-wizard ends first run cleanly.
                startFirstRun(); await pause(0.25)
                firstRun?.window?.performClose(nil); await pause(0.25)
                check("closing the window ends first run without opening the panel", firstRun == nil && !panel.isVisible)

                // Menu bar menu.
                let menu = item.menu!
                func menuTitles() -> [String] { menu.items.map { $0.isSeparatorItem ? "-" : $0.title } }
                print("menu: \(menuTitles())")
                check("menu groups Open Qwerky and Clipboard History, then Pause Qwerky with Settings…, then Quit Qwerky apart", menuTitles().filter { $0 != "Check for Updates…" } == ["Open Qwerky", "Clipboard History", "-", "Pause Qwerky", "Settings…", "Support Qwerky…", "-", "Quit Qwerky"])
                let open = menu.items[0]
                check("Open Qwerky shows no key for a shortcut a menu cannot draw (\(prefs.hotkey.text))", open.keyEquivalent == "" && open.keyEquivalentModifierMask == [.control, .option], "\(open.keyEquivalent) \(open.keyEquivalentModifierMask)")
                change { $0.hotkey = Hotkey.standard }
                _ = hotkeys.register(Hotkey.standard)
                check("Open Qwerky shows ⇧⌘Space with the new default shortcut", open.keyEquivalent == " " && open.keyEquivalentModifierMask == [.command, .shift], "\(open.keyEquivalent.debugDescription) \(open.keyEquivalentModifierMask)")
                let settingsItem = menu.items.first { $0.title == "Settings…" }, quitItem = menu.items.first { $0.title == "Quit Qwerky" }
                check("Settings… has ⌘, and Quit Qwerky has ⌘Q", settingsItem?.keyEquivalent == "," && quitItem?.keyEquivalent == "q" && quitItem?.keyEquivalentModifierMask == [.command])
                // Capture the real status-bar menu on dark and light backgrounds.
                panel.hide()
                for (name, appearance, bg) in [
                    ("menu-dark", NSAppearance.Name.darkAqua, NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1)),
                    ("menu-light", NSAppearance.Name.aqua, NSColor.white),
                ] {
                    NSApp.appearance = NSAppearance(named: appearance)
                    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 240), styleMask: .borderless, backing: .buffered, defer: false)
                    w.appearance = NSAppearance(named: appearance)
                    w.backgroundColor = bg
                    w.isOpaque = true
                    w.hasShadow = false
                    w.level = .floating
                    w.setFrameTopLeftPoint(NSPoint(x: 40, y: NSScreen.screens[0].frame.maxY - 80))
                    w.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                    await pause(0.25)
                    let top = NSScreen.screens[0].frame.maxY
                    let f = w.frame
                    let menuPath = "\(dir)/\(name).png"
                    let timer = Timer(timeInterval: 0.35, repeats: false) { [weak self] _ in
                        MainActor.assumeIsolated {
                            let p = Process()
                            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                            p.arguments = ["-x", "-R", "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))", menuPath]
                            try? p.run(); p.waitUntilExit()
                            self?.item.menu?.cancelTracking()
                        }
                    }
                    RunLoop.main.add(timer, forMode: .common)
                    menu.popUp(positioning: nil, at: NSPoint(x: 56, y: f.height - 28), in: w.contentView)
                    timer.invalidate()
                    w.orderOut(nil)
                }
                NSApp.appearance = nil
                change { $0.clipboardOn = true }
                check("Clipboard History shows ⇧⌘V while the history is on", menu.items[1].keyEquivalent == "v" && menu.items[1].keyEquivalentModifierMask == [.command, .shift])
                menu.performActionForItem(at: 3)
                check("Pause releases every shortcut and the item reads Resume Qwerky", hotkeys.paused && !hotkeys.clipboardHeld && menu.items[3].title == "Resume Qwerky" && prefs.hotkey == Hotkey.standard)
                check("while paused the menu shows no shortcut it does not hold", menu.items[0].keyEquivalent == "" && menu.items[1].keyEquivalent == "")
                // While paused another app's combination is still refused, so Resume never ends with no shortcut.
                var other: EventHotKeyRef?
                let otherCombo = Hotkey(key: UInt32(kVK_F11), mods: UInt32(controlKey | optionKey))
                RegisterEventHotKey(otherCombo.key, otherCombo.mods, EventHotKeyID(signature: OSType(0x50524F42), id: 9), GetApplicationEventTarget(), 0, &other)
                check("while paused a combination another app holds is refused and the shortcut stays", !setHotkey(otherCombo) && prefs.hotkey == Hotkey.standard)
                // Pause released Qwerky's own shortcuts, but a duplicate of one of them is refused as when they are held.
                check("while paused the main shortcut is refused as an item shortcut, and ⇧⌘V as the main one", !setItems(ItemPrefs(pinned: [], hidden: [], hotkeys: [ItemHotkey(hotkey: Hotkey.standard, path: "/Applications")])) && !setHotkey(Hotkey(key: UInt32(kVK_ANSI_V), mods: UInt32(cmdKey | shiftKey))) && prefs.hotkey == Hotkey.standard && prefs.items.hotkeys.isEmpty)
                if let other { UnregisterEventHotKey(other) }
                // While paused the combination is free: another registration of it works.
                var probe: EventHotKeyRef?
                let freeNow = RegisterEventHotKey(Hotkey.standard.key, Hotkey.standard.mods, EventHotKeyID(signature: OSType(0x50524F42), id: 7), GetApplicationEventTarget(), 0, &probe) == noErr
                if let probe { UnregisterEventHotKey(probe) }
                check("paused, ⇧⌘Space can be registered by another app", freeNow)
                menu.performActionForItem(at: 3)
                check("Resume takes them back and the item reads Pause Qwerky", !hotkeys.paused && hotkeys.clipboardHeld && hotkeyOK && menu.items[3].title == "Pause Qwerky")
                check("after Resume the menu shows ⇧⌘Space and ⇧⌘V again", menu.items[0].keyEquivalent == " " && menu.items[1].keyEquivalent == "v")
                var probe2: EventHotKeyRef?
                let heldAgain = RegisterEventHotKey(Hotkey.standard.key, Hotkey.standard.mods, EventHotKeyID(signature: OSType(0x50524F42), id: 8), GetApplicationEventTarget(), 0, &probe2) != noErr
                if let probe2 { UnregisterEventHotKey(probe2) }
                check("after Resume, ⇧⌘Space is held by Qwerky again", heldAgain)
                focus(); menu.performActionForItem(at: 0); await pause(0.4)
                check("Open Qwerky shows the panel", panel.isVisible)
                panel.hide()
                menu.performActionForItem(at: 4); await pause(0.4)
                check("Settings… opens Settings", settings.isKey || settings.windowFrame != nil)
                settings.debugClose()
                print(failed ? "FIRST-RUN PROOF FAILED" : "FIRST-RUN PROOF PASSED")
                exit(failed ? 1 : 0)
            }
        } else if let i = args.firstIndex(of: "--index-cache-proof"), args.count > i + 1 {
            if AppEnv.dataDir() == nil { print("The index cache proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runIndexCacheProof(phase: args[i + 1])
        } else if args.contains("--drift-proof") {
            if AppEnv.dataDir() == nil { print("needs QWERKY_DATA_DIR"); exit(2) }
            runDriftProof(dir: args[(args.firstIndex(of: "--drift-proof") ?? 0) + 1])
        } else if let i = args.firstIndex(of: "--migration-proof"), args.count > i + 1 {
            if AppEnv.dataDir() == nil { print("The migration proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runMigrationProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--settings-scroll-proof"), args.count > i + 1 {
            // In-page Settings changes keep scroll position while tab switches and fresh opens start at the top.
            panel.animates = false
            runSettingsScrollProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--actions-proof"), args.count > i + 1 {
            // Actions by item type, ⌘K, Quit confirmation and per-item shortcuts, through the panel window's key dispatch, over scratch data and index folders.
            let dir = args[i + 1]
            if AppEnv.dataDir() == nil { print("The actions proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runActionsProof(dir: dir)
        } else if let i = args.firstIndex(of: "--clipboard-proof"), args.count > i + 1 {
            // Clipboard history over a scratch data folder and a private pasteboard, through the panel window's key dispatch.
            if AppEnv.dataDir() == nil { print("The clipboard proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runClipboardProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--contrast-proof"), args.count > i + 1 {
            // Secondary labels and selected rows measured over a dark and a light backdrop in every mode, over a scratch data folder and a private clipboard.
            if AppEnv.dataDir() == nil { print("The contrast proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            let ids = args.firstIndex(of: "--themes").flatMap { args.count > $0 + 1 ? args[$0 + 1].split(separator: ",").map(String.init) : nil } ?? ["liquid", "daylight", "quicksilver-classic", "retro-phosphor", "qwerky"]
            let states = args.firstIndex(of: "--states").flatMap { args.count > $0 + 1 ? args[$0 + 1].split(separator: ",").map(String.init) : nil }
            runContrastProof(dir: args[i + 1], themeIds: ids, strict: ["liquid", "liquid-dark", "daylight", "qwerky"], stateNames: states)
        } else if let i = args.firstIndex(of: "--update-proof"), args.count > i + 1 {
            // Update checks, downloads, signature checks, the dialog and the install over scratch files; never reads a real feed.
            if AppEnv.dataDir() == nil { print("The update proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runUpdateProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--mouse-proof"), args.count > i + 1 {
            if AppEnv.dataDir() == nil { print("The mouse proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runMouseProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--quicklook-proof"), args.count > i + 1 {
            if AppEnv.dataDir() == nil { print("The Quick Look proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runQuickLookProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--rows-proof"), args.count > i + 1 {
            if AppEnv.dataDir() == nil { print("The rows proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runRowsProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--modes-proof"), args.count > i + 1 {
            // Text, Leader and Emoji modes through the panel window's key dispatch, over a scratch data folder.
            if AppEnv.dataDir() == nil { print("The modes proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runModesProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--auto-mode-proof"), args.count > i + 1 {
            // The mode following the typed text, through the panel window's key dispatch over a scratch data folder.
            if AppEnv.dataDir() == nil { print("The auto-mode proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runAutoModeProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--motion-proof"), args.count > i + 1 {
            // The panel's motion, measured from the layers while it runs over a scratch data folder.
            if AppEnv.dataDir() == nil { print("The motion proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runMotionProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--esc-proof"), args.count > i + 1 {
            // Esc steps back one layer at a time; over a scratch data folder, through the panel window's key dispatch.
            if AppEnv.dataDir() == nil { print("The Esc proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runEscProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--chain-proof"), args.count > i + 1 {
            // The comma, proxy objects and chained actions; over scratch data and index folders, through the panel window's key dispatch, with Finder and opening stood in for.
            if AppEnv.dataDir() == nil { print("The chain proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            panel.animates = false
            runChainProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--fallbacks-proof"), args.count > i + 1 {
            // The no-result fallbacks; over scratch data and index folders, through the panel window's key dispatch, with the browser and Finder stood in for.
            if AppEnv.dataDir() == nil { print("The fallbacks proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runFallbacksProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--sheet-proof"), args.count > i + 1 {
            // Holding ⌘ shows the shortcut sheet; over a scratch data folder, through the panel window's event dispatch.
            if AppEnv.dataDir() == nil { print("The sheet proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runSheetProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--pause-proof"), args.count > i + 1 {
            // Search holds its list until a pause after the last key; over a scratch data folder, through the panel window's key dispatch.
            if AppEnv.dataDir() == nil { print("The pause proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runPauseProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--support-proof"), args.count > i + 1 {
            if AppEnv.dataDir() == nil { print("The support proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runSupportProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--brand-proof"), args.count > i + 1 {
            // Captures About, Appearance, the menu bar glyph and the Qwerky-theme panel for review.
            if AppEnv.dataDir() == nil { print("The brand proof needs QWERKY_DATA_DIR, so it never touches real data."); exit(2) }
            runBrandProof(dir: args[i + 1])
        } else if let i = args.firstIndex(of: "--demo-proof"), args.count > i + 1 {
            // Plays the README demo through the real panel; `--record` also records the screen region it uses (scripts/demo-gif.sh).
            if AppEnv.dataDir() == nil || AppEnv.indexDirs() == nil || AppEnv.logDir() == nil { print("The demo needs QWERKY_DATA_DIR, QWERKY_INDEX_DIRS and QWERKY_LOG_DIR, so it never touches real data."); exit(2) }
            runDemoProof(dir: args[i + 1], record: args.contains("--record"))
        } else if args.contains("--enter-proof") {
            // Enter on a learned abbreviation through the panel window's own key dispatch: opens Safari, then the notice shows and fades alone.
            Task { @MainActor in
                let path = core.search("saf").first!.path
                for _ in 0..<2 { core.learn("sfi", path: path) }
                func front() -> String { NSWorkspace.shared.frontmostApplication?.localizedName ?? "?" }
                print("before: frontmost=\(front())"); fflush(stdout)
                panel.toggle(); try? await Task.sleep(for: .seconds(0.8))
                for c in "sfi" { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(60)) }
                try? await Task.sleep(for: .seconds(0.5))
                print("typed sfi: \(panel.debugRows)")
                panel.debugKey("\r", code: 36)
                for (i, t) in [0.3, 1.0, 1.8, 2.6, 4.0].enumerated() {
                    try? await Task.sleep(for: .seconds(i == 0 ? t : t - [0.3, 1.0, 1.8, 2.6, 4.0][i - 1]))
                    print(String(format: "Enter +%.1fs: ", t) + "panel visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) toast \(panel.debugToast) frontmost=\(front())"); fflush(stdout)
                }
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
                print("panel \(panel.drawnFrame) overlaps settings \(settings.windowFrame!): \(panel.drawnFrame.intersects(settings.windowFrame!))")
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
        } else if args.contains("--live-proof") {
            // Drives the real panel with animations on through key events delivered to its window, printing the state after each step;
            // a screen recording made alongside shows the motion. --reduce-motion forces the Reduce Motion path.
            if args.contains("--reduce-motion") { Motion.forced = true }
            Task { @MainActor in
                let t0 = DispatchTime.now().uptimeNanoseconds
                @MainActor func log(_ what: String) { print(String(format: "t=%.2f ", Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9) + "\(what): visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) \(panel.debugSummary)"); fflush(stdout) }
                @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(60)) } }
                @MainActor func pause(_ s: Double = 1.0) async { try? await Task.sleep(for: .seconds(s)) }
                print("reduced=\(Motion.reduced)")
                await pause()
                panel.toggle(); await pause(); log("opened")
                await type("saf"); await pause(); log("typed saf")
                panel.debugKey("\t", code: 48); await pause(0.6); log("Tab")
                panel.debugKey("\u{F701}", code: 125); panel.debugKey("\u{F701}", code: 125); await pause(0.6); log("Down twice (Set alias)")
                panel.debugKey("\t", code: 48); await pause(0.8); log("Tab (Target)")
                panel.debugKey("\u{19}", code: 48, modifiers: .shift); panel.debugKey("\u{19}", code: 48, modifiers: .shift); await pause(0.6); log("Backtab twice")
                for _ in 0..<3 { panel.debugKey("\u{7f}", code: 51); try? await Task.sleep(for: .milliseconds(60)) }
                await pause(0.8); log("query cleared (Set alias was chosen)")
                await type("saf"); await pause(0.8); log("typed saf again: Action returns as Open")
                panel.debugKey("\u{1b}", code: 53); await pause(0.05); log("Esc, 50 ms into the fade")
                panel.toggle(); await pause(0.6); log("shortcut during the fade-out reopens")
                for _ in 0..<3 { panel.debugKey("\u{7f}", code: 51); try? await Task.sleep(for: .milliseconds(60)) }
                await type("s"); await pause(0.8); log("typed s: several results")
                panel.debugKey("\u{F701}", code: 125); await pause(0.12); log("Down in the list, 120 ms in")
                await pause(0.6); panel.debugKey("\u{F701}", code: 125); await pause(0.6); log("Down again")
                panel.debugKey("\u{1b}", code: 53); await pause(0.8); log("Esc")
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
            // A theme applied at run time must leave the panel's content laid out; a switch between glass and solid once left it zero-sized.
            panel.debugState(query: "saf")
            let size = panel.debugContentSize
            print("content size after applying the theme: \(size)")
            if size.height < 100 { print("FAIL: panel content collapsed"); exit(1) }
            let shots: [(String, String, Int, Int, String)] = [("0-open", "", 0, 0, ""), ("1-typed", "saf", 0, 0, ""), ("8-empty", "zzzz", 0, 0, ""), ("2-actions", "saf", 1, 0, ""), ("3-alias", "saf", 2, 2, "nav"), ("4-multi", "chr", 0, 0, "")]
            for (name, q, f, a, al) in shots {
                panel.debugState(query: q, focus: f, action: a, alias: al)
                panel.snapshot(to: "\(dir)/\(name).png")
            }
            // Learn "sfi" -> Safari as a real choice would, then show it.
            if let safari = core.search("saf").first { core.learn("sfi", path: safari.path) }
            panel.debugState(query: "sfi")
            panel.snapshot(to: "\(dir)/5-learned.png")
            // An alias is shown in the row's own column.
            if let safari = core.search("saf").first { core.setAlias("sf", path: safari.path) }
            panel.debugState(query: "sf")
            panel.snapshot(to: "\(dir)/9-alias.png")
            // Plugin results, and the copy action on a private pasteboard so the real clipboard is left alone.
            for (name, q) in [("6-calculator", "12*3"), ("7-emoji", ":heart")] {
                panel.debugState(query: q)
                panel.snapshot(to: "\(dir)/\(name).png")
            }
            let scratch = NSPasteboard(name: NSPasteboard.Name("io.github.jefkoslowski.qwerky.snapshot"))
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
        #else
        if args.contains("--show") { panel.show() }
        #endif
    }

    /// A copy, pin or delete queued just before Quit is still written.
    func applicationWillTerminate(_ notification: Notification) { history.flush() }

    /// The welcome shows only while the data folder has no `config.toml`; finishing or closing it writes the file, so it never returns.
    func startFirstRun() {
        let f = FirstRunController(host: self)
        f.onFinish = { [weak self] tryIt in
            guard let self else { return }
            // Writes the file even when nothing was changed, which is what ends the first run.
            self.firstRun = nil
            self.change { _ in }
            if self.readsIndex { self.watchIndexRoots() }
            // After the window has gone, so closing it cannot take the key window the panel just got.
            if tryIt { DispatchQueue.main.async { MainActor.assumeIsolated { self.panel.show() } } }
        }
        firstRun = f
        f.show()
    }

    @objc func showPanel() { panel.show() }
    @objc func showClipboard() { panel.showClipboard() }
    @objc func showSettings() { settings.show() }
    @objc func showSupport() {
        presentSupport(region: Locale.autoupdatingCurrent.region?.identifier ?? "")
    }
    func presentSupport(region: String) {
        if supportWindow == nil { supportWindow = SupportWindow() }
        supportWindow.show(SupportOffer.content(region: region))
    }
    @objc func checkForUpdatesNow() { Task { await updater.checkNow() } }
    var updatesAvailable: Bool { updater.isConfigured }
    var updateStatus: String { updater.statusLine }

    /// With a Dock icon, a click on it opens Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        settings.show()
        return false
    }

    /// Reads and watches every chosen folder that is not watched yet, and stops watching (and forgets the names of) one that is no longer chosen.
    func watchIndexRoots() {
        guard let refresher else { return }
        let roots = core.indexRoots
        for gone in indexWatchers.keys where !roots.contains(gone) {
            indexWatchers.removeValue(forKey: gone)?.stop()
            core.dropIndexRoot(gone)
        }
        for root in roots where indexWatchers[root] == nil {
            // A saved copy is searchable at once; the stream then replays what changed since it was saved, which reads only those folders. Without one (or when it is
            // over a week since the last full read) the folder is read in full in the background.
            let saved = EventCursor.volume(of: root).flatMap { volume in core.indexLoad(root: root, volume: volume) }
            if saved == nil || saved?.stale == true { refresher.request(root: root) }
            indexWatchers[root] = AppWatcher(roots: [root], since: saved?.eventId, onPaths: { dirs, lost, id in refresher.request(root: root, changed: lost ? nil : dirs, eventId: id) })
        }
        panel.reload()
    }
}

extension AppDelegate: SettingsHost {
    var ratesNote: String { "Rates of \(RateDay.short(rates.book.newestDay)) from Frankfurter." }
    func change(_ mutate: (inout Prefs) -> Void) {
        var next = prefs
        mutate(&next)
        next.theme = themes.choice
        apply(next)
    }

    /// Saves `next` and carries out what differs from the settings in force.
    private func apply(_ next: Prefs) {
        let old = prefs
        prefs = next
        next.save(dir: dataDir)
        Log.shared.setLevel(next.logLevel)
        Log.shared.debug("settings changed")
        syncMenuKeys()
        // Turning checking on looks at once, not at the next daily round.
        if !old.checkForUpdates && next.checkForUpdates { Task { await updater.checkAutomatically() } }
        if old.showMenuIcon != next.showMenuIcon { item.isVisible = next.showMenuIcon }
        if old.showDockIcon != next.showDockIcon { NSApp.setActivationPolicy(next.showDockIcon ? .regular : .accessory) }
        if old.panelSize != next.panelSize { panel.setScale(next.panelSize.scale) }
        panel.panelPlaces = next.panelPlaces
        panel.onPlaces = { [weak self] places in self?.change { $0.panelPlaces = places } }
        if old.appearance != next.appearance || old.material != next.material {
            let r = effectiveTheme(nil)
            panel.apply(r.theme)
            panel.themeWarning = core.warningLine(theme: r.warning)
        }
        if old.ringFollowsMode != next.ringFollowsMode {
            Shell.ringFollowsMode = next.ringFollowsMode
            panel.apply(panel.theme)
        }
        if old.animations != next.animations { Motion.preference = next.animations }
        if old.disabledPlugins != next.disabledPlugins {
            plugins.setDisabled(next.disabledPlugins)
            panel.reload()
        }
        if old.clipboardHotkey != next.clipboardHotkey && (!next.clipboardOn || hotkeys.currentClipboard != next.clipboardHotkey) { syncClipboardHotkey() }
        panel.opensOnMainDisplay = next.appearOn == .main
        panel.defaultMode = next.defaultMode
        panel.switchesModes = next.switchModes
        panel.reopensLastCommand = next.reopenLastCommand
        panel.fallbacks = next.fallbacks
        panel.webEngine = next.webEngine
        panel.listPause = pausesResults && next.resultsAfterPause ? Self.resultsPause : 0
        if old.items != next.items {
            panel.items = next.items
            if old.items.hotkeys != next.items.hotkeys { _ = hotkeys.registerItems(next.items.hotkeys.map(\.hotkey)) }
            panel.reload()
        }
        if old.learn != next.learn { core.setLearning(next.learn) }
        if old.clipboardDays != next.clipboardDays { history.days = next.clipboardDays; history.prune() }
        if old.clipboardOn != next.clipboardOn {
            history.enabled = next.clipboardOn
            syncClipboardHotkey()
            if next.clipboardOn { history.askAccess() }
        }
        if old.ignorePasswordManagers != next.ignorePasswordManagers { history.ignoreManagers = next.ignorePasswordManagers }
        if old.keepDays != next.keepDays { core.prune(days: next.keepDays == 0 ? nil : next.keepDays) }
        if old.ignoreHidden != next.ignoreHidden { core.setSkipHidden(next.ignoreHidden); if readsIndex { rebuildIndex() } }
        if old.indexFolders != next.indexFolders {
            core.setIndexRoots(next.indexFolders)
            // Wait until first run ends before starting folder watchers.
            if readsIndex && firstRun == nil { watchIndexRoots() }
        }
    }

    func setHotkey(_ key: Hotkey) -> Bool {
        let ok = hotkeys.register(key)
        hotkeyOK = hotkeys.current != nil
        if ok { change { $0.hotkey = key } } else { Log.shared.error("The shortcut \(key.text) is taken by another app.") }
        return ok
    }

    func setItems(_ items: ItemPrefs) -> Bool {
        if items.hotkeys != prefs.items.hotkeys {
            let tried = hotkeys.registerItems(items.hotkeys.map(\.hotkey))
            guard !tried.contains(false) else {
                _ = hotkeys.registerItems(prefs.items.hotkeys.map(\.hotkey))
                return false
            }
        }
        change { $0.items = items }
        return true
    }

    func handleSystemAppearanceChange() {
        guard prefs.appearance == .auto else { return }
        let r = effectiveTheme(nil)
        panel.apply(r.theme)
        panel.themeWarning = core.warningLine(theme: r.warning)
        if settings.window?.isVisible == true && settings.tab == .appearance {
            settings.refreshAppearancePage()
        }
    }

    func setClipboardHotkey(_ key: Hotkey) -> Bool {
        if prefs.clipboardOn {
            let ok = hotkeys.registerClipboard(key)
            clipboardHotkeyOK = hotkeys.clipboardHeld
            guard ok else {
                syncMenuKeys()
                Log.shared.error("The shortcut \(key.text) is taken by another app.")
                return false
            }
        }
        change { $0.clipboardHotkey = key }
        return true
    }

    func clearClipboardHistory() {
        history.clear()
    }

    func effectiveTheme(_ id: String?) -> (id: String, theme: Theme, warning: String?) {
        themes.effective(id ?? themes.choice, appearance: prefs.appearance, material: prefs.material)
    }

    func rebuildIndex() {
        guard readsIndex, !core.indexRoots.isEmpty else { return }
        core.indexRoots.forEach { refresher?.request(root: $0) }
    }

    func resetPanelPosition() { panel.resetPosition() }

    func resetSettings() {
        let t = themes.load("liquid")
        themes.setChoice(t.id)
        var d = Prefs()
        d.theme = t.id
        let eff = themes.effective(t.id, appearance: d.appearance, material: d.material)
        panel.apply(eff.theme)
        panel.themeWarning = core.warningLine(theme: eff.warning)
        if !hotkeys.register(d.hotkey) { d.hotkey = prefs.hotkey; _ = hotkeys.register(d.hotkey) }
        hotkeyOK = hotkeys.current != nil
        apply(d)
    }

    func importPrefs(_ p: Prefs) -> String? {
        var p = p
        var note: String?
        if p.hotkey != prefs.hotkey {
            if hotkeys.register(p.hotkey) { hotkeyOK = true } else {
                note = "Imported, but \(p.hotkey.text) is taken by another app, so the shortcut stays \(prefs.hotkey.text)."
                p.hotkey = prefs.hotkey
            }
        }
        if let id = p.theme {
            let t = themes.effective(id, appearance: p.appearance, material: p.material)
            themes.setChoice(t.id)
            panel.apply(t.theme)
            panel.themeWarning = core.warningLine(theme: t.warning)
            p.theme = t.id
        }
        apply(p)
        return note
    }

    func deleteAllData() {
        core.forget()
        let fm = FileManager.default
        for f in ["learned.bin", "learned.json", "theme.txt", "config.toml", Leader.fileName, SupportReminderStore.fileName, SavedRates.fileName] { try? fm.removeItem(atPath: dataDir + "/" + f) }
        EmojiCatalog.clearRecent(dir: dataDir)
        rates.erase()
        resetSettings()
        // Last, so no save queued by the settings reset can bring the file back.
        history.clear()
        panel.reload()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
