import AppKit
import Carbon

extension AppDelegate {
    /// LAUN-19 part 4, driven through the panel's own key dispatch: each line says what it checked and whether it held. TextEdit stands in for a
    /// running app; it is started and quit by the proof, which refuses to run when TextEdit is already open (it would quit someone's documents).
    func runActionsProof(dir: String) {
        let editID = "com.apple.TextEdit"
        if !NSRunningApplication.runningApplications(withBundleIdentifier: editID).isEmpty { print("TextEdit is already running; close it first."); exit(2) }
        let fm = FileManager.default
        let root = core.indexRoots[0]
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(40)) } }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.25) }
            @MainActor func tab() async { await key("\t", 48) }
            @MainActor func down() async { await key("\u{F701}", 125) }
            @MainActor func esc() async { await key("\u{1b}", 53) }
            @MainActor func enter() async { await key("\r", 36) }
            @MainActor func shot(_ n: String) { panel.captureScreen(to: "\(dir)/\(n).png") }
            @MainActor func fresh(_ q: String) async { panel.debugTypeAsync(""); panel.hide(); await pause(0.3); panel.toggle(); await pause(0.4); await type(q); await pause(0.6) }
            @MainActor func edit() -> NSRunningApplication? { NSRunningApplication.runningApplications(withBundleIdentifier: editID).first }
            @MainActor func waitFor(_ s: Double, _ ok: () -> Bool) async -> Bool {
                let t = DispatchTime.now().uptimeNanoseconds
                while !ok() && Double(DispatchTime.now().uptimeNanoseconds - t) / 1e9 < s { await pause(0.1) }
                return ok()
            }
            let pb = NSPasteboard(name: NSPasteboard.Name("launcher-actions-proof"))
            panel.pasteboard = pb
            try? fm.createDirectory(atPath: root + "/Viagem", withIntermediateDirectories: true)
            for n in ["foto.png", "foto-extra.png", "Viagem/praia.txt"] { fm.createFile(atPath: root + "/" + n, contents: Data("x".utf8)) }
            await pause(2)
            let appPath = core.search("textedit").first?.path ?? "?"

            // Actions by type.
            await fresh("textedit"); await tab()
            check("app not running: Open, Show in Finder, Copy path, Set alias…", panel.debugListWithBadges == ["Open | ↵", "Show in Finder | ⌘↵", "Copy path | ⌘C", "Set alias…"], "\(panel.debugListWithBadges)")
            shot("1-app-actions")
            await fresh("foto.png"); await tab()
            check("file: Open, Open with…, Show in Finder, Copy path, Set alias…", panel.debugListWithBadges == ["Open | ↵", "Open with…", "Show in Finder | ⌘↵", "Copy path | ⌘C", "Set alias…"], "\(panel.debugListWithBadges)")
            await fresh("viagem"); await tab()
            check("folder: Open, Browse →, Show in Finder, Copy path, Set alias…", panel.debugListWithBadges == ["Open | ↵", "Browse | →", "Show in Finder | ⌘↵", "Copy path | ⌘C", "Set alias…"], "\(panel.debugListWithBadges)")
            await down(); await enter()
            check("Browse in the Action pane lists the folder's children", panel.debugList.contains("praia.txt") && panel.debugList.first?.hasSuffix("Viagem") == true, "\(panel.debugList)")
            panel.debugKey("\u{F702}", code: 123); await pause()

            // ⌘C, ⌘↵ and Open with on a file.
            await fresh("foto.png")
            await key("c", 8, .command)
            check("⌘C copies the item's path", pb.string(forType: .string) == root + "/foto.png", "\(pb.string(forType: .string) ?? "nil")")
            check("⌘C shows a notice", panel.debugToast.contains("Copied the path of foto.png"), panel.debugToast)
            await fresh("foto.png"); await tab(); await down(); await tab()
            check("Open with…: Target pane opens, listing apps", panel.debugSummary.contains("subject+action+target") && panel.debugSummary.contains("focus=2") && panel.debugList.count >= 1, "\(panel.debugSummary) \(panel.debugList)")
            shot("2-open-with")
            await esc()
            check("Esc leaves the Target pane for Action, the panel stays", panel.isVisible && panel.debugSummary.contains("focus=1"), panel.debugSummary)
            await fresh("foto.png")
            await key("\r", 36, .command); await pause(0.5)
            check("⌘↵ shows the file in Finder", panel.debugToast.contains("Showed foto.png in Finder"), panel.debugToast)
            for a in NSWorkspace.shared.runningApplications where a.bundleIdentifier == "com.apple.finder" { _ = a }

            // A running app: Hide, Quit confirmation.
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: NSWorkspace.OpenConfiguration())
            let up = await waitFor(8) { edit()?.isFinishedLaunching == true }
            await pause(1.5)
            check("TextEdit started for the proof", up)
            await fresh("textedit"); await tab()
            check("running app adds Hide ⌘H and Quit ⌘Q", panel.debugListWithBadges.suffix(2) == ["Hide | ⌘H", "Quit | ⌘Q"], "\(panel.debugListWithBadges)")
            await key("h", 4, .command); await pause(0.6)
            check("⌘H hides the app", edit()?.isHidden == true)
            edit()?.unhide()
            await fresh("textedit")
            await key("q", 12, .command)
            check("⌘Q asks in the Target pane first", panel.debugSummary.contains("focus=2") && edit() != nil && (panel.debugList.first ?? "").hasPrefix("Quit TextEdit?"), "\(panel.debugList) \(panel.debugSummary)")
            print("     question: \(panel.debugList.first ?? "")")
            shot("3-quit-confirm")
            await esc()
            check("Esc gives up: the app keeps running and the panel stays", edit() != nil && panel.isVisible && panel.debugSummary.contains("focus=1"), panel.debugSummary)
            await key("q", 12, .command); await enter()
            check("Enter confirms: the app quits", await waitFor(6) { edit() == nil })

            // ⌘K.
            await fresh("foto"); 
            let both = panel.debugRows
            await key("k", 40, .command)
            check("⌘K lists the item actions", panel.debugListWithBadges == ["Actions for “foto.png”", "Set global shortcut…", "Set alias…", "Pin to top", "Hide from results", "Forget what was learned about this item"], "\(panel.debugListWithBadges) rows=\(both)")
            shot("4-command-k")
            await esc()
            check("Esc closes the menu, not the panel", panel.isVisible && !panel.debugList.contains("Pin to top"))
            await down()
            let second = panel.debugSelected
            await key("k", 40, .command); await down(); await down(); await enter()
            check("Pin to top moves \(second) first", panel.debugSelected == second && panel.debugRows.first?.contains(second) == true, "\(panel.debugRows)")
            check("the pin is saved in config.toml", ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("pinned_items = [\"\(root)/\(second)\"]"))
            await key("k", 40, .command)
            check("a pinned item offers Unpin", panel.debugList.contains("Unpin from top"), "\(panel.debugList)")
            await esc()
            await key("k", 40, .command); await down(); await down(); await down(); await enter()
            check("Hide from results removes it from the list", !panel.debugRows.contains { $0.contains(second) }, "\(panel.debugRows)")
            check("the hidden item is saved", ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("hidden_items"))
            check("search no longer returns it (after reopening)", await { await fresh("foto"); return !panel.debugRows.contains { $0.contains(second) } }(), "\(panel.debugRows)")

            // Learned badge and forgetting one item.
            for _ in 0..<3 { core.learn("tex", path: appPath) }
            await fresh("tex")
            check("learned badge reads “tex” used 3×", panel.debugListWithBadges.contains { $0.contains("“tex” used 3×") }, "\(panel.debugListWithBadges)")
            shot("5-learned-badge")
            await key("k", 40, .command); await down(); await down(); await down(); await down(); await enter()
            check("Forget what was learned about this item", core.uses("tex", path: appPath) == 0, "\(core.uses("tex", path: appPath))")

            // Alias from ⌘K, then a global shortcut for an item.
            await fresh("textedit")
            await key("k", 40, .command); await down(); await enter()
            check("⌘K › Set alias… moves to the Target pane", panel.debugSummary.contains("focus=2"), panel.debugSummary)
            await type("txe"); await enter(); await pause(0.4)
            check("the alias is made", core.aliases.contains { $0.alias == "txe" && $0.path == appPath }, "\(core.aliases)")
            await fresh("textedit")
            await key("k", 40, .command); await enter()
            check("Set global shortcut… waits for a key", panel.recording && panel.debugList.first?.hasPrefix("Press the shortcut") == true, "\(panel.debugList)")
            shot("6-record")
            await key("a", 0, [])
            check("a key with no ⌘, ⌃ or ⌥ is ignored", panel.recording)
            await key("j", 38, [.control, .option, .command])
            let saved = prefs.items.hotkeys
            check("⌃⌥⌘J is saved for TextEdit", saved.count == 1 && saved[0].path == appPath && saved[0].hotkey.text == "⌃ ⌥ ⌘ J", "\(saved)")
            check("the shortcut is in config.toml", ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("item_hotkeys = [\"command+option+control:38:\(appPath)\"]"))
            var round = Prefs(); round.items = ItemPrefs(pinned: ["/a/b c.png"], hidden: ["/x:y"], hotkeys: saved)
            if case .success(let back) = Prefs.parse(round.toml()) { check("pins, hidden items and shortcuts survive a write and read of config.toml", back.items == round.items, "\(back.items)") } else { check("config.toml with item settings can be read again", false) }
            var probe: EventHotKeyRef?
            let taken = RegisterEventHotKey(38, UInt32(cmdKey | optionKey | controlKey), EventHotKeyID(signature: 1, id: 99), GetApplicationEventTarget(), 0, &probe)
            check("the system holds that shortcut for Launcher", taken != noErr, "register status \(taken)")
            if let probe { UnregisterEventHotKey(probe) }
            // The pressed-shortcut event, as Carbon delivers it, goes through the real handler.
            var ev: EventRef?
            CreateEvent(nil, UInt32(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &ev)
            var id = EventHotKeyID(signature: OSType(0x4C4E4348), id: 2)
            SetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(ev, GetApplicationEventTarget())
            check("pressing it opens the item", await waitFor(8) { edit() != nil })
            edit()?.terminate()
            _ = await waitFor(5) { edit() == nil }
            await fresh("textedit"); await key("k", 40, .command)
            check("the menu shows the current shortcut and a Remove row", panel.debugListWithBadges.contains("Change global shortcut… | ⌃ ⌥ ⌘ J") && panel.debugList.contains("Remove global shortcut"), "\(panel.debugListWithBadges)")
            await down(); await enter()
            check("Remove drops it from the list and the file", prefs.items.hotkeys.isEmpty && !((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("item_hotkeys"))

            // LAUN-45 lesson 9: the next opening shows the last command run, ready for Enter.
            await fresh("foto.png")
            await key("\r", 36, .command); await pause(0.5)
            panel.hide(); await pause(0.3); panel.toggle(); await pause(0.5)
            check("reopening shows the last command: its text typed and its row chosen", panel.debugSubject == "foto.png" && panel.debugSelected == "foto.png", "\(panel.debugSubject) \(panel.debugSelected)")
            check("the Action pane is open on it, ready to run", panel.debugSummary.contains("subject+action"), panel.debugSummary)
            check("the restored text is selected, so a key replaces it", panel.debugCaretSelection == NSRange(location: 0, length: 8), "\(panel.debugCaretSelection)")
            shot("7-reopen-last-command")
            await type("v"); await pause(0.4)
            check("typing replaces the restored text", panel.debugSubject == "v", panel.debugSubject)
            panel.reopensLastCommand = false
            panel.hide(); await pause(0.3); panel.toggle(); await pause(0.5)
            check("with the setting off the panel opens empty", panel.debugSubject.isEmpty, panel.debugSubject)
            panel.reopensLastCommand = true
            var off = Prefs(); off.reopenLastCommand = false
            check("reopen_last_command is saved in config.toml and read back", { if case .success(let q) = Prefs.parse(off.toml()) { return q.reopenLastCommand == false && off.toml().contains("reopen_last_command = false") }; return false }())
            try? fm.removeItem(atPath: root + "/foto.png")
            _ = await waitFor(10) { !core.searchAll("foto.png").contains { $0.path == root + "/foto.png" } }
            panel.hide(); await pause(0.3); panel.toggle(); await pause(0.5)
            check("a command whose item is gone leaves the empty opening", panel.debugSubject.isEmpty, panel.debugSubject)

            edit()?.terminate()
            for n in ["foto.png", "foto-extra.png"] { try? fm.removeItem(atPath: root + "/" + n) }
            try? fm.removeItem(atPath: root + "/Viagem")
            print(failed == 0 ? "all checks held" : "\(failed) check(s) failed"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
