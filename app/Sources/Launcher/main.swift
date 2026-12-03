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
    var indexWatchers: [AppWatcher] = []
    var refresher: IndexRefresher?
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
        let refresher = IndexRefresher(core: core) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.panel.reload(); self?.settings.refreshIndex() } }
        }
        self.refresher = refresher
        let indexRoots = core.indexRoots
        settings = SettingsController(core: core, themes: themes, panel: panel, hotkeyOK: hotkeyOK, rebuildIndex: { indexRoots.forEach { refresher.request(root: $0) } })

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

        // Names are read in the background, so results from apps never wait. Only a normal run and the proofs that are about the index
        // read folders; the proofs read only LAUNCHER_INDEX_DIRS, so they refuse to run without it rather than reading the real ones.
        let indexProof = args.contains("--files-proof") || args.contains("--index-settings-proof") || args.contains("--busy-proof")
        if indexProof && ProcessInfo.processInfo.environment["LAUNCHER_INDEX_DIRS"] == nil {
            print("The index proofs need LAUNCHER_INDEX_DIRS, so they never read the real folders."); exit(2)
        }
        // --real-downloads-proof is the one proof that reads the real folders, and should run only with the consent of the person whose folders it reads, since it writes a file in their Downloads.
        let readsIndex = indexProof || args.contains("--real-downloads-proof") || !args.contains { $0.hasPrefix("--") }
        if readsIndex { indexRoots.forEach { refresher.request(root: $0) } }
        if readsIndex { indexWatchers = indexRoots.map { root in AppWatcher(roots: [root], onPaths: { dirs, lost in refresher.request(root: root, changed: lost ? nil : dirs) }) } }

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
                @MainActor func log(_ what: String) { print("\(what): panel visible=\(panel.isVisible) key=\(panel.panel.isKeyWindow) theme=\(panel.theme.name) panel=\(panel.panel.frame) settingsKey=\(settings.isKey) settings=\(settings.windowFrame!)"); fflush(stdout) }
                // A second show sometimes makes the window key; settingsKey in the log says whether it did.
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                log("settings open")
                settings.debugPick("daylight")
                try? await Task.sleep(for: .seconds(1))
                log("picked Daylight")
                print("overlap=\(panel.panel.frame.intersects(settings.windowFrame!))"); fflush(stdout)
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
            // Searches, browses and the empty state through the panel window's key dispatch over the folders in LAUNCHER_INDEX_DIRS; used by validation.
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
                let file = NSHomeDirectory() + "/Downloads/foto-launcher-proof.png"
                // Never touch a file that is not this proof's own.
                if FileManager.default.fileExists(atPath: file) { print("~/Downloads/foto-launcher-proof.png already exists; not touching it."); exit(3) }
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
                    rows = core.searchAll("foto-launcher-proof")
                    if rows.first?.path == file { break }
                    try? await Task.sleep(for: .milliseconds(20))
                }
                print(String(format: "first row after %.2f s: %@ kind=%@ path=%@", Double(DispatchTime.now().uptimeNanoseconds - t1) / 1e9, rows.first?.name ?? "none", rows.first?.kind ?? "-", (rows.first?.path ?? "-").replacingOccurrences(of: NSHomeDirectory(), with: "~")))
                panel.toggle(); try? await Task.sleep(for: .milliseconds(400))
                for c in "foto-launcher-proof" { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) }
                try? await Task.sleep(for: .milliseconds(600))
                print("panel list: \(panel.debugList)"); fflush(stdout)
                panel.hide()
                try? FileManager.default.removeItem(atPath: file)
                print("proof file still in ~/Downloads after deleting it: \(FileManager.default.fileExists(atPath: file))"); fflush(stdout)
                exit(0)
            }
        } else if args.contains("--busy-proof") {
            // LAUNCHER_INDEX_DIRS="<Documents-like>:<Downloads-like>": while the first changes continuously, files saved in the second are found fast.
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
            // Settings with the folders in LAUNCHER_INDEX_DIRS: counts, and "No access" for a refused folder.
            let dir = args[i + 1]
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                settings.show()
                try? await Task.sleep(for: .seconds(1))
                settings.snapshot(to: "\(dir)/settings-index.png")
                print("windowNumber=\(settings.windowNumber)")
                print("rebuild button title: \(settings.debugRebuildTitle)"); fflush(stdout)
                try? await Task.sleep(for: .seconds(4))
                settings.refreshIndex()
                print("status: \(core.indexStatus)")
                print("Settings folder lines:\n\(settings.debugIndexInfo)")
                exit(0)
            }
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
            // A theme applied at run time must leave the panel's content laid out; a switch between glass and solid once left it zero-sized.
            panel.debugState(query: "saf")
            let size = panel.debugContentSize
            print("content size after applying the theme: \(size)")
            if size.height < 100 { print("FAIL: panel content collapsed"); exit(1) }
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
