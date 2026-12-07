#if PROOFS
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
        // Scratch names no one else has, so the Trash holds nothing of theirs by the same name and what the proof removes from it is its own.
        let tag = String(UUID().uuidString.prefix(6)).lowercased()
        let junk = "lixo\(tag).txt", rubble = "Entulho\(tag)", nameless = "nada\(tag).zqxq9"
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
            let pb = NSPasteboard(name: NSPasteboard.Name("qwerky-actions-proof"))
            panel.pasteboard = pb
            try? fm.createDirectory(atPath: root + "/Viagem", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: root + "/" + rubble, withIntermediateDirectories: true)
            for n in ["foto.png", "foto-extra.png", "Viagem/praia.txt", junk, rubble + "/resto.txt", nameless] { fm.createFile(atPath: root + "/" + n, contents: Data("x".utf8)) }
            await pause(2)
            let appPath = core.search("textedit").first?.path ?? "?"

            // Actions by type, grouped: Suggested, the item's own, then what cannot be undone.
            await fresh("textedit"); await tab()
            check("app not running: Suggested Open, Show in Finder, Copy path; the item's Set alias…", Array(panel.debugListWithBadges.dropFirst()) == ["# Suggested", "Open | ↵", "Show in Finder | ⌘↵", "Copy path | ⌘C", "# TextEdit", "Set alias… | ⌘L", "Go to parent folder"], "\(panel.debugListWithBadges)")
            shot("1-app-actions")
            await fresh("foto.png"); await tab()
            check("file: Open, Open with…; Show in Finder, Copy path, Set alias…; Can’t be undone: Move to Trash", Array(panel.debugListWithBadges.dropFirst()) == ["# Suggested", "Open | ↵", "Open with…", "# foto.png", "Show in Finder | ⌘↵", "Copy path | ⌘C", "Set alias… | ⌘L", "Go to parent folder", "# Can’t be undone", "Move to Trash | ⌘⌫"], "\(panel.debugListWithBadges)")
            shot("1b-file-actions")
            await fresh("viagem"); await tab()
            check("folder: Open, Browse contents →, Show in Finder; Copy path, Set alias…; Move to Trash", Array(panel.debugListWithBadges.dropFirst()) == ["# Suggested", "Open | ↵", "Browse contents | →", "Show in Finder | ⌘↵", "# Viagem", "Copy path | ⌘C", "Set alias… | ⌘L", "Go to parent folder", "Get contents", "# Can’t be undone", "Move to Trash | ⌘⌫"], "\(panel.debugListWithBadges)")
            await down(); await enter()
            check("Browse contents lists the folder's children", panel.debugList.contains("praia.txt") && panel.debugList.first?.hasSuffix("Viagem") == true, "\(panel.debugList)")
            panel.debugKey("\u{F702}", code: 123); await pause()

            // Typing filters the actions; ⌘L sets an alias from the subject.
            await fresh("foto.png"); await tab()
            await type("cop")
            check("typing “cop” leaves only Copy path", panel.debugListWithBadges.filter { $0.contains(" | ") } == ["Copy path | ⌘C"], "\(panel.debugListWithBadges)")
            await type("zz")
            check("a filter that matches nothing says so", panel.debugListWithBadges.contains { $0.hasPrefix("No actions match") }, "\(panel.debugListWithBadges)")
            pb.clearContents()
            await enter()
            check("Return does nothing while no action matches", panel.isVisible && pb.string(forType: .string) == nil, "\(panel.debugSummary) \(pb.string(forType: .string) ?? "nil")")
            await esc()
            check("Esc clears the filter first", panel.debugActionFilter.isEmpty && panel.isVisible && panel.debugListWithBadges.contains("Open | ↵"), "\(panel.debugListWithBadges) filter=\(panel.debugActionFilter) visible=\(panel.isVisible)")
            await fresh("foto.png"); await tab(); await type("cop"); await enter()
            check("Return runs the first match: Copy path", pb.string(forType: .string) == root + "/foto.png" && panel.debugToast.contains("Copied the path of foto.png"), "\(pb.string(forType: .string) ?? "nil") \(panel.debugToast)")
            await pause(0.5)
            check("the panel closed after the tile's pulse", !panel.isVisible)
            await fresh("foto.png")
            await key("l", 37, .command)
            check("⌘L opens the alias tile from the subject", panel.debugSummary.contains("focus=2") && panel.debugSummary.contains("action=Set alias…"), panel.debugSummary)
            check("the list is a hint, not rows", panel.debugListWithBadges.contains { $0.hasPrefix("Type the word") } && panel.debugListWithBadges.contains { $0.contains("↵ saves") }, "\(panel.debugListWithBadges)")
            check("the tile asks for the word with “↵ to save”", panel.debugAliasHint, "")
            shot("1c-alias-tile")
            await enter()
            check("an empty alias is not saved and the tile stays", panel.isVisible && panel.debugSummary.contains("focus=2") && !core.aliases.contains { $0.path == root + "/foto.png" }, panel.debugSummary)
            await type("abc"); await esc()
            await key("l", 37, .command)
            check("words typed for an alias and left with Esc are not kept", panel.debugAliasText.isEmpty && panel.debugSummary.contains("focus=2"), "\(panel.debugAliasText) \(panel.debugSummary)")
            await type("  "); await enter()
            check("spaces alone are not saved either", panel.isVisible && !core.aliases.contains { $0.path == root + "/foto.png" })
            await type("Web")
            check("typing shows what it will open", panel.debugListWithBadges.contains { $0.contains("“web”") }, "\(panel.debugListWithBadges)")
            await enter()
            check("↵ saves the alias in lower case", core.aliases.contains { $0.alias == "web" && $0.path == root + "/foto.png" }, "\(core.aliases)")
            check("the notice says what typing it does", panel.debugToast.contains("Typing “web” now opens foto.png"), panel.debugToast)
            core.removeAlias("web")
            await pause(0.5)

            // ⌘C, ⌘↵ and Open with on a file.
            await fresh("foto.png")
            await key("c", 8, .command)
            check("⌘C copies the item's path", pb.string(forType: .string) == root + "/foto.png", "\(pb.string(forType: .string) ?? "nil")")
            check("⌘C shows a past-tense notice", panel.debugToast.contains("Copied the path of foto.png"), panel.debugToast)
            await fresh("foto.png"); await tab()
            let narrow = panel.debugTrayFrame?.width ?? 0
            panel.animates = true
            panel.debugKey("\u{F701}", code: 125)
            check("the third tile slides in", panel.debugTileSliding)
            panel.animates = false
            await pause(0.4)
            let wide = panel.debugTrayFrame?.width ?? 0
            check("choosing Open with… slides in the third tile and widens the tray", wide > narrow + 100 && panel.debugSummary.contains("subject+action+target"), "\(narrow) → \(wide) \(panel.debugSummary)")
            await tab()
            check("Open with…: the Target tile takes the keys, listing apps with the default first", panel.debugSummary.contains("focus=2") && panel.debugListWithBadges.contains { $0.hasPrefix("Open “foto.png” with") } && panel.debugListWithBadges.contains { $0.contains("Default for this file") }, "\(panel.debugSummary) \(panel.debugListWithBadges)")
            shot("2-open-with")
            await esc()
            check("Esc leaves the Target tile for Action, the panel stays", panel.isVisible && panel.debugSummary.contains("focus=1"), panel.debugSummary)
            await fresh(nameless); await tab(); await down(); await tab()
            check("a file no app opens says so in the tile and the list", panel.debugListWithBadges.contains("No app can open this file") && panel.debugSummary.contains("subject+action+target"), "\(panel.debugSummary) \(panel.debugListWithBadges)")
            pb.clearContents()
            await enter()
            check("Return does nothing without an app", panel.isVisible && pb.string(forType: .string) == nil, panel.debugSummary)
            await fresh("foto.png")
            await key("\r", 36, .command); await pause(0.5)
            check("⌘↵ shows the file in Finder", panel.debugToast.contains("Showed foto.png in Finder"), panel.debugToast)

            // Move to Trash asks first, for a file and for a folder.
            await fresh(junk)
            await key("\u{7F}", 51, .command)
            check("⌘⌫ asks in the strip: Move \(junk) to the Trash?", panel.debugConfirm?.title == "Move \(junk) to the Trash?" && panel.debugConfirm?.reason == "You can restore it from the Trash", "\(String(describing: panel.debugConfirm))")
            check("the strip offers Press again ↵ and Cancel esc", (panel.debugConfirm?.foot ?? []).joined(separator: " ").contains("Press again") && (panel.debugConfirm?.foot ?? []).joined(separator: " ").contains("Cancel"), "\(String(describing: panel.debugConfirm))")
            let ring = panel.debugRingColor?.usingColorSpace(.sRGB)
            check("the ring turns red for Move to Trash", (ring?.redComponent ?? 0) > 0.9 && (ring?.greenComponent ?? 1) < 0.4, "\(String(describing: ring))")
            check("the list gives way to the strip", panel.debugListHidden, "")
            shot("3b-trash-confirm")
            await type("a")
            check("any other key waits", panel.debugConfirm != nil && fm.fileExists(atPath: root + "/" + junk))
            await esc()
            check("Esc cancels: the file stays and the panel stays", panel.isVisible && panel.debugConfirm == nil && fm.fileExists(atPath: root + "/" + junk), "\(panel.debugSummary)")
            await key("\u{7F}", 51, .command); await enter()
            check("Return moves the file to the Trash", await waitFor(6) { !fm.fileExists(atPath: root + "/" + junk) })
            check("the notice says it was moved", await waitFor(3) { panel.debugToast.contains("Moved \(junk) to the Trash") }, panel.debugToast)
            await fresh("entulho\(tag)"); await tab()
            await key("\u{7F}", 51, .command)
            check("a folder asks the same way", panel.debugConfirm?.title == "Move \(rubble) to the Trash?", "\(String(describing: panel.debugConfirm))")
            await enter()
            check("Return moves the folder to the Trash", await waitFor(6) { !fm.fileExists(atPath: root + "/" + rubble) })
            // Both scratch items must be in the Trash under their own unique names; the proof removes only those two.
            let trash = fm.homeDirectoryForCurrentUser.appendingPathComponent(".Trash")
            for n in [junk, rubble] {
                check("\(n) is in the Trash", await waitFor(3) { fm.fileExists(atPath: trash.appendingPathComponent(n).path) })
                try? fm.removeItem(at: trash.appendingPathComponent(n))
            }

            // A running app: Hide, Quit confirmation.
            _ = try? await NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: appPath), configuration: NSWorkspace.OpenConfiguration())
            let up = await waitFor(8) { edit()?.isFinishedLaunching == true }
            await pause(1.5)
            check("TextEdit started for the proof", up)
            await fresh("textedit"); await tab()
            check("running app adds Hide ⌘H and the red group's Quit ⌘Q", Array(panel.debugListWithBadges.suffix(4)) == ["Hide | ⌘H", "Go to parent folder", "# Can’t be undone", "Quit | ⌘Q"], "\(panel.debugListWithBadges)")
            await key("h", 4, .command); await pause(0.6)
            check("⌘H hides the app", edit()?.isHidden == true)
            check("the notice says it was hidden", panel.debugToast.contains("Hid TextEdit"), panel.debugToast)
            edit()?.unhide()
            await fresh("textedit")
            await key("q", 12, .command)
            check("⌘Q asks in the strip first", edit() != nil && (panel.debugConfirm?.title ?? "") == "Quit TextEdit?" && !(panel.debugConfirm?.reason ?? "").isEmpty, "\(String(describing: panel.debugConfirm))")
            print("     reason: \(panel.debugConfirm?.reason ?? "")")
            let strip = panel.debugStripFrame, tray = panel.debugTrayFrame
            check("the strip is 340 pt wide, centred, 10 pt under the tray", strip != nil && tray != nil && abs(strip!.width - 340) < 0.5 && abs(strip!.midX - tray!.midX) < 1 && abs((tray!.minY - strip!.maxY) - 10) < 1, "\(String(describing: strip)) \(String(describing: tray))")
            let red = panel.debugRingColor?.usingColorSpace(.sRGB)
            check("Quit turns the tile and ring red", (red?.redComponent ?? 0) > 0.9 && (red?.greenComponent ?? 1) < 0.4, "\(String(describing: red))")
            shot("3-quit-confirm")
            await type("a"); await key("\t", 48)
            check("other keys do nothing while it asks", panel.debugConfirm != nil && edit() != nil)
            await esc()
            check("Esc gives up: the app keeps running and the panel stays on the Action tile", edit() != nil && panel.isVisible && panel.debugConfirm == nil && panel.debugSummary.contains("focus=1"), "\(panel.debugSummary) \(String(describing: panel.debugRingColor))")
            await key("q", 12, .command)
            panel.animates = true
            let pressed = Date()
            panel.debugKey("\r", code: 36)
            check("Return starts the tile's pulse before the panel closes", panel.debugPulsing && panel.isVisible)
            panel.debugResignKey()
            check("another app taking the keyboard does not cut the pulse short", panel.debugPulsing && panel.isVisible)
            let held = await waitFor(1) { !panel.debugPulsing }
            let pulseTime = Date().timeIntervalSince(pressed)
            check("the pulse lasts about 120 ms", held && pulseTime > 0.1 && pulseTime < 0.35, "\(pulseTime)")
            await pause(0.4)
            panel.animates = false
            check("Return confirms: the app quits", await waitFor(6) { edit() == nil })
            check("the notice says it quit", panel.debugToast.contains("Quit TextEdit"), panel.debugToast)
            check("the panel closes after the pulse", await waitFor(2) { !panel.isVisible && !panel.debugPulsing })

            // Reduce Motion closes at once, with no pulse.
            Motion.forced = true
            panel.animates = true
            await fresh("foto.png"); await tab(); await type("cop")
            panel.debugKey("\r", code: 36)
            let pulsed = panel.debugPulsing
            let closed = await waitFor(0.4) { !panel.isVisible }
            check("with Reduce Motion the panel closes in its 100 ms fade, without the pulse", !pulsed && closed, "pulsing=\(pulsed) visible=\(panel.isVisible)")
            Motion.forced = false
            panel.animates = false
            // Text mode: no action matching the filter leaves Return with nothing to do.
            panel.hide(); await pause(0.3); panel.show(mode: .text); await pause(0.4)
            await type("1+1"); await pause(0.5); await tab(); await type("zz")
            pb.clearContents()
            await enter()
            check("in Text mode Return does nothing while no action matches", panel.isVisible && pb.string(forType: .string) == nil, "\(panel.debugSummary) \(pb.string(forType: .string) ?? "nil")")

            // ⌘K, the glass side panel.
            await fresh("foto"); 
            let both = panel.debugRows
            await key("k", 40, .command)
            let side = panel.debugSide
            check("⌘K lists the item's settings with what they are now", side?.rows.map { $0.title } == ["Set alias…", "Assign hotkey", "Pin to top", "Hide from results", "Forget what was learned"] && side?.rows.map { $0.value } == ["none", "none", "off", "", "foto"], "\(String(describing: side)) rows=\(both)")
            check("the panel is 290 pt wide, 10 pt right of the list, and its filter has the keyboard", side != nil && abs(side!.frame.width - 290) < 0.5 && abs(side!.frame.minX - side!.list.maxX - 10) < 1 && side!.filterFocused, "\(String(describing: side?.frame)) \(String(describing: side?.list))")
            check("the tray and list stay while it is open", panel.debugTrayFrame != nil && !panel.debugListHidden)
            shot("4-command-k")
            await type("pi")
            check("typing filters the side panel", panel.debugSide?.rows.map { $0.title } == ["Pin to top"], "\(String(describing: panel.debugSide?.rows))")
            await type("zz")
            check("a filter with no match leaves no row", panel.debugSide?.rows.isEmpty == true, "\(String(describing: panel.debugSide?.rows))")
            pb.clearContents()
            let before = panel.debugToast
            await enter()
            check("Return does nothing while no ⌘K row matches", panel.debugSide != nil && panel.isVisible && pb.string(forType: .string) == nil && panel.debugToast == before, "\(panel.debugSummary) \(pb.string(forType: .string) ?? "nil")")
            await esc()
            check("Esc closes only the panel", panel.isVisible && panel.debugSide == nil && panel.debugTrayFrame != nil && panel.debugSubject == "foto", "\(panel.debugSummary)")
            await key("k", 40, .command)
            await key("k", 40, .command)
            check("⌘K again closes it too", panel.isVisible && panel.debugSide == nil && panel.debugSubject == "foto")
            let chosen = panel.debugSelected
            await key("k", 40, .command)
            await key("c", 8, .command)
            check("⌘C with the ⌘K panel open copies the path, not the highlighted row", pb.string(forType: .string) == root + "/" + chosen && panel.debugSide == nil, "\(pb.string(forType: .string) ?? "nil") \(String(describing: panel.debugSide))")
            await fresh("foto")
            await down()
            let second = panel.debugSelected
            await key("k", 40, .command); await down(); await down(); await enter()
            check("Pin to top moves \(second) first", panel.debugSelected == second && panel.debugRows.first?.contains(second) == true, "\(panel.debugRows)")
            check("the notice says it pinned", panel.debugToast.contains("Pinned \(second) to the top"), panel.debugToast)
            check("the pin is saved in config.toml", ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("pinned_items = [\"\(root)/\(second)\"]"))
            await key("k", 40, .command)
            check("a pinned item offers Unpin, valued on", panel.debugSide?.rows.contains { $0.title == "Unpin from top" && $0.value == "on" } == true, "\(String(describing: panel.debugSide?.rows))")
            await esc()
            await key("k", 40, .command); await down(); await down(); await down(); await enter()
            check("Hide from results removes it from the list", !panel.debugRows.contains { $0.contains(second) }, "\(panel.debugRows)")
            check("the notice says it hid it and where to find it again", panel.debugToast.contains("Hid \(second) from results"), panel.debugToast)
            check("the hidden item is saved", ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("hidden_items"))
            check("search no longer returns it (after reopening)", await { await fresh("foto"); return !panel.debugRows.contains { $0.contains(second) } }(), "\(panel.debugRows)")

            // Learned badge and forgetting one item.
            for _ in 0..<3 { core.learn("tex", path: appPath) }
            await fresh("tex")
            check("learned badge reads “tex” used 3×", panel.debugListWithBadges.contains { $0.contains("“tex” used 3×") }, "\(panel.debugListWithBadges)")
            shot("5-learned-badge")
            await key("k", 40, .command); await down(); await down(); await down(); await down(); await enter()
            check("Forget asks first: the strip names the item and nothing is forgotten yet", panel.debugConfirm?.title == "Forget TextEdit?" && core.uses("tex", path: appPath) == 3, "\(String(describing: panel.debugConfirm)) \(core.uses("tex", path: appPath))")
            shot("5b-forget-confirm")
            await esc()
            check("Esc keeps what was learned", core.uses("tex", path: appPath) == 3 && panel.debugConfirm == nil)
            await key("k", 40, .command); await down(); await down(); await down(); await down(); await enter(); await enter()
            check("Return forgets what was learned about the item", core.uses("tex", path: appPath) == 0, "\(core.uses("tex", path: appPath))")
            check("the notice says it forgot", panel.debugToast.contains("Forgot what was learned about"), panel.debugToast)

            // Alias from ⌘K, then a global shortcut for an item.
            await fresh("textedit")
            await key("k", 40, .command); await enter()
            check("⌘K › Set alias… moves to the alias tile", panel.debugSummary.contains("focus=2"), panel.debugSummary)
            await type("txe"); await enter(); await pause(0.4)
            check("the alias is made", core.aliases.contains { $0.alias == "txe" && $0.path == appPath }, "\(core.aliases)")
            await fresh("textedit")
            await key("k", 40, .command); await down(); await enter()
            check("Assign hotkey waits for a key", panel.recording && panel.debugList.first?.hasPrefix("Press the shortcut") == true, "\(panel.debugList)")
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
            check("the system holds that shortcut for Qwerky", taken != noErr, "register status \(taken)")
            if let probe { UnregisterEventHotKey(probe) }
            // The pressed-shortcut event, as Carbon delivers it, goes through the real handler.
            var ev: EventRef?
            CreateEvent(nil, UInt32(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &ev)
            var id = EventHotKeyID(signature: HotkeyCenter.signature, id: 2)
            SetEventParameter(ev, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            SendEventToEventTarget(ev, GetApplicationEventTarget())
            check("pressing it opens the item", await waitFor(8) { edit() != nil })
            edit()?.terminate()
            _ = await waitFor(5) { edit() == nil }
            await fresh("textedit"); await key("k", 40, .command)
            let rows = panel.debugSide?.rows ?? []
            check("the panel shows the current alias and shortcut and a Remove row", rows.contains { $0.title == "Set alias…" && $0.value == "txe" } && rows.contains { $0.title == "Change hotkey" && $0.value == "⌃ ⌥ ⌘ J" } && rows.contains { $0.title == "Remove hotkey" }, "\(rows)")
            await down(); await down(); await enter()
            check("the notice says it removed the shortcut", panel.debugToast.contains("Removed the shortcut from TextEdit"), panel.debugToast)
            check("Remove drops it from the list and the file", prefs.items.hotkeys.isEmpty && !((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("item_hotkeys"))

            // LAUN-45 lesson 9: the next opening shows the last command run, ready for Enter. One of the two photos was hidden above.
            let visible = second == "foto.png" ? "foto-extra.png" : "foto.png"
            await fresh(visible)
            await key("\r", 36, .command); await pause(0.5)
            panel.hide(); await pause(0.3); panel.toggle(); await pause(0.5)
            check("reopening shows the last command: its text typed and its row chosen", panel.debugSubject == visible && panel.debugSelected == visible, "\(panel.debugSubject) \(panel.debugSelected)")
            check("the Action pane is open on it, ready to run", panel.debugSummary.contains("subject+action"), panel.debugSummary)
            check("the restored text is selected, so a key replaces it", panel.debugCaretSelection == NSRange(location: 0, length: visible.count), "\(panel.debugCaretSelection)")
            shot("7-reopen-last-command")
            await type("v"); await pause(0.4)
            check("typing replaces the restored text", panel.debugSubject == "v", panel.debugSubject)
            panel.reopensLastCommand = false
            panel.hide(); await pause(0.3); panel.toggle(); await pause(0.5)
            check("with the setting off the panel opens empty", panel.debugSubject.isEmpty, panel.debugSubject)
            panel.reopensLastCommand = true
            var off = Prefs(); off.reopenLastCommand = false
            check("reopen_last_command is saved in config.toml and read back", { if case .success(let q) = Prefs.parse(off.toml()) { return q.reopenLastCommand == false && off.toml().contains("reopen_last_command = false") }; return false }())
            try? fm.removeItem(atPath: root + "/" + visible)
            _ = await waitFor(10) { !core.searchAll(visible).contains { $0.path == root + "/" + visible } }
            panel.hide(); await pause(0.3); panel.toggle(); await pause(0.5)
            check("a command whose item is gone leaves the empty opening", panel.debugSubject.isEmpty, panel.debugSubject)

            edit()?.terminate()
            for n in ["foto.png", "foto-extra.png", junk, rubble, nameless] { try? fm.removeItem(atPath: root + "/" + n) }
            try? fm.removeItem(atPath: root + "/Viagem")
            print(failed == 0 ? "all checks held" : "\(failed) check(s) failed"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
