import AppKit

extension AppDelegate {
    /// LAUN-19 part 6, over a scratch data folder and a private pasteboard that a second process copies to, through the panel's own key dispatch
    /// and Settings' own controls. Each line says what it checked and whether it held. Paste is replaced by recorders, so no key reaches another app.
    func runClipboardProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(40)) } }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.25) }
            @MainActor func shot(_ n: String) { panel.captureScreen(to: "\(dir)/\(n).png") }
            @MainActor func fresh() async { panel.hide(); await pause(0.3); panel.toggle(); await pause(0.4) }
            @MainActor func rows() -> [String] { panel.debugListWithBadges }
            @MainActor func texts(_ h: ClipboardHistory) -> [String] { h.listed.map(\.text) }

            // A real second process does the copying, as another app would. It is compiled here from a few lines.
            let source = dir + "/copier.swift", tool = dir + "/copier"
            try? """
            import AppKit
            let a = CommandLine.arguments
            let pb = NSPasteboard(name: NSPasteboard.Name(a[1]))
            var types: [NSPasteboard.PasteboardType] = [.string]
            if a.count > 3 { types.append(NSPasteboard.PasteboardType(a[3])) }
            pb.declareTypes(types, owner: nil)
            pb.setString(a[2], forType: .string)
            if a.count > 3 { pb.setData(Data(), forType: types[1]) }
            """.write(toFile: source, atomically: true, encoding: .utf8)
            let build = Process()
            build.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            build.arguments = ["swiftc", "-O", source, "-o", tool]
            try? build.run(); build.waitUntilExit()
            guard FileManager.default.isExecutableFile(atPath: tool) else { print("The copier could not be built."); exit(2) }

            let name = "launcher-clipboard-proof"
            let pb = NSPasteboard(name: NSPasteboard.Name(name))
            pb.clearContents()
            let front = FrontBox()
            history.pasteboard = pb
            history.frontApp = { (front.id, front.name) }
            history.start()
            panel.pasteboard = pb
            var pasteAsked: [Bool] = []
            var pasteSent = 0
            panel.pasteGate = { prompt in pasteAsked.append(prompt); return false }
            panel.sendPaste = { pasteSent += 1 }
            @MainActor func copy(_ text: String, marker: String? = nil, app: String? = "Notes", id: String? = "com.apple.Notes") async {
                front.id = id; front.name = app
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = [name, text] + (marker.map { [$0] } ?? [])
                try? p.run(); p.waitUntilExit()
                await pause(0.8)
            }

            // keeps-other-apps
            await copy("alpha"); await copy("beta"); await copy("alpha")
            check("three copies from another process, one repeated, give two entries, newest first", texts(history) == ["alpha", "beta"], "\(texts(history))")
            check("each entry knows the app that was in front", history.listed.map(\.app) == ["Notes", "Notes"], "\(history.listed.map(\.app))")
            let before = texts(history)
            await copy("   \n "); await copy(String(repeating: "x", count: ClipboardHistory.maxChars + 1))
            check("a blank copy and one over \(ClipboardHistory.maxChars) characters are not kept", texts(history) == before, "\(texts(history))")
            history.flush()
            let dataFile = ProcessInfo.processInfo.environment["LAUNCHER_DATA_DIR"]! + "/" + ClipboardHistory.fileName
            let mode = ((try? FileManager.default.attributesOfItem(atPath: dataFile)[.posixPermissions]) as? Int) ?? -1
            check("clipboard.json exists and only its owner can read it (mode \(String(mode, radix: 8)))", mode == 0o600, "\(mode)")
            check("a new store reads the same entries back", texts(ClipboardHistory(dir: ProcessInfo.processInfo.environment["LAUNCHER_DATA_DIR"]!)) == ["alpha", "beta"])

            // privacy-filters
            let hidden = texts(history)
            await copy("conceal-me", marker: "org.nspasteboard.ConcealedType")
            await copy("transient-me", marker: "org.nspasteboard.TransientType")
            check("a copy marked secret and one marked temporary are not kept", texts(history) == hidden, "\(texts(history))")
            await copy("one-password-type", marker: "com.agilebits.onepassword")
            check("a copy carrying 1Password's own marker is not kept", texts(history) == hidden, "\(texts(history))")
            for (n, id) in ["1Password": "com.1password.1password", "Bitwarden": "com.bitwarden.desktop", "Keychain Access": "com.apple.keychainaccess", "Passwords": "com.apple.Passwords"].sorted(by: { $0.key < $1.key }) {
                await copy("from-\(n)", app: n, id: id)
                check("a copy made in \(n) is not kept", texts(history) == hidden, "\(texts(history))")
            }
            history.ignoreManagers = false
            await copy("from-bitwarden-allowed", app: "Bitwarden", id: "com.bitwarden.desktop")
            check("with Ignore password managers off a copy from Bitwarden is kept", texts(history).first == "from-bitwarden-allowed", "\(texts(history))")
            await copy("conceal-again", marker: "org.nspasteboard.ConcealedType", app: "Bitwarden", id: "com.bitwarden.desktop")
            check("a copy marked secret is never kept, whatever the setting", !texts(history).contains("conceal-again"), "\(texts(history))")
            history.ignoreManagers = true
            history.delete("from-bitwarden-allowed")

            // retention
            let ret = dir + "/retention"
            try? FileManager.default.createDirectory(atPath: ret, withIntermediateDirectories: true)
            let day = 86_400.0, base = Date()
            @MainActor func kept(days: Int) -> [String] {
                try? FileManager.default.removeItem(atPath: ret + "/" + ClipboardHistory.fileName)
                let h = ClipboardHistory(dir: ret)
                h.days = 30
                for (text, age) in [("pinned-40d", 40.0), ("old-40d", 40), ("old-10d", 10), ("mid-3d", 3), ("new-12h", 0.5)] {
                    h.now = { base.addingTimeInterval(-age * day) }
                    h.days = 365
                    h.add(text, app: nil)
                }
                h.togglePin("pinned-40d")
                h.now = { base }
                h.days = days
                h.prune()
                return h.listed.map(\.text)
            }
            check("retention 1 day keeps the pinned entry and the last 12 hours", kept(days: 1) == ["pinned-40d", "new-12h"], "\(kept(days: 1))")
            check("retention 7 days adds the 3-day-old entry", kept(days: 7) == ["pinned-40d", "new-12h", "mid-3d"], "\(kept(days: 7))")
            check("retention 30 days adds the 10-day-old entry; 40-day-old unpinned is gone", kept(days: 30) == ["pinned-40d", "new-12h", "mid-3d", "old-10d"], "\(kept(days: 30))")
            var p = Prefs(); p.clipboardDays = 30; p.ignorePasswordManagers = false
            check("clipboard_days and ignore_password_managers are saved in config.toml and read back", { if case .success(let q) = Prefs.parse(p.toml()) { return q.clipboardDays == 30 && !q.ignorePasswordManagers && p.toml().contains("clipboard_days = 30") }; return false }())
            check("a retention of 5 days fails the import", { if case .failure = Prefs.parse("clipboard_days = 5\n") { return true }; return false }())
            check("ages read as now, 5 min ago, 3 h ago, 2 days ago", [0.0, 300, 3 * 3600, 2 * day].map { ClipboardHistory.age(base.addingTimeInterval(-$0), now: base) } == ["just now", "5 min ago", "3 h ago", "2 days ago"])

            // clipboard-mode
            await copy("gamma line one\n   line two", app: "Safari", id: "com.apple.Safari")
            await copy("delta", app: "Terminal", id: "com.apple.Terminal")
            await fresh()
            panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("⌘4 switches to Clipboard", panel.debugMode == .clipboard)
            check("rows show the newest first with app and age", rows() == ["↵ Paste · ⌘P Pin · ⌘⌫ Delete", "delta | Terminal · just now", "gamma line one line two | Safari · just now", "alpha | Notes · just now", "beta | Notes · just now"], "\(rows())")
            shot("1-clipboard")
            await type("gam"); await pause(0.3)
            check("typing narrows the list to what holds the letters", rows().count == 2 && rows()[1].hasPrefix("gamma line one line two"), "\(rows())")
            await key("\u{7f}", 51); await key("\u{7f}", 51); await key("\u{7f}", 51)
            await key("\t", 48)
            check("Tab opens no Action pane in Clipboard mode", panel.debugSummary.hasPrefix("panes=subject action="), panel.debugSummary)
            await type("zzzz"); await pause(0.3)
            check("a search with no match says so and offers no alias", rows() == ["Nothing found for “zzzz”"], "\(rows())")
            for _ in 0..<4 { await key("\u{7f}", 51) }

            // paste (the panel writes to the same private pasteboard the history watches)
            let order = texts(history)
            await key("\u{F701}", 125); await key("\u{F701}", 125)
            let target = panel.debugSelected
            await key("\r", 36); await pause(1.2)
            check("Enter on “\(target)” puts it on the clipboard and asks for the Accessibility permission", pb.string(forType: .string) == "alpha" && pasteAsked == [true] && pasteSent == 0 && panel.debugToast.contains("Accessibility"), "\(pb.string(forType: .string) ?? "nil") \(pasteAsked) \(panel.debugToast)")
            check("pasting an entry does not move it or count as a new copy", texts(history) == order, "\(texts(history)) vs \(order)")
            panel.pasteGate = { _ in true }
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\r", 36); await pause(0.6)
            check("with the permission Paste sends ⌘V once", pb.string(forType: .string) == "delta" && pasteSent == 1, "\(pb.string(forType: .string) ?? "nil") \(pasteSent)")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\r", 36, .command)
            check("⌘↵ does nothing to an entry (it is not a file to show in Finder)", !panel.debugToast.contains("Showed") && panel.isVisible && pasteSent == 1, "\(panel.debugToast) \(pasteSent)")

            // pin-delete
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\u{F701}", 125); await key("\u{F701}", 125); await key("\u{F701}", 125)
            check("the last row (beta) is chosen", panel.debugSelected == "beta", panel.debugSelected)
            await key("p", 35, .command)
            check("⌘P pins it: it moves first and says Pinned", rows()[1] == "beta | Pinned · Notes · just now" && panel.debugSelected == "beta", "\(rows())")
            shot("2-clipboard-pinned")
            await copy("epsilon", app: "Mail", id: "com.apple.mail")
            check("a newer copy stays below the pinned entry", texts(history).first == "beta" && texts(history)[1] == "epsilon", "\(texts(history))")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\u{7f}", 51, .command)
            check("⌘⌫ deletes the chosen entry (the pinned beta)", !texts(history).contains("beta") && !rows().contains { $0.hasPrefix("beta") }, "\(rows())")
            history.flush()
            check("the deleted entry is gone from the file too", !((try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? "").contains("\"beta\""))
            check("the other entries are still in the file", ((try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? "").contains("\"epsilon\""))

            // delete keeps the place
            await copy("p1"); await copy("p2"); await copy("p3")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\u{F701}", 125)
            let second = panel.debugSelected
            await key("\u{7f}", 51, .command)
            check("after ⌘⌫ the next entry takes the place of the deleted one (\(second) → \(panel.debugSelected))", panel.debugSelected == texts(history)[1] && !texts(history).contains(second), "\(panel.debugSelected) \(texts(history))")
            history.delete("p1"); history.delete("p3")

            // settings-privacy
            settings.show(.privacy); await pause(0.8)
            let text = settings.debugPageText
            check("Settings > Privacy shows retention and Ignore password managers", text.contains("Keep history for") && text.contains("Ignore password managers"), text)
            check("Privacy says it reads copied text, and what the filter recognizes", text.contains("and the text you copy") && text.contains("only when it marks its copies as secret"), text)
            settings.show(.shortcuts); await pause(0.6)
            check("Settings > Shortcuts lists ⇧⌘V from anywhere", settings.debugPageText.contains("Clipboard history, from anywhere"), settings.debugPageText)
            settings.show(.privacy); await pause(0.6)
            settings.debugUse(row: "Keep history for", segment: 2); await pause(0.3)
            check("choosing 30 days changes the setting, the history and config.toml", prefs.clipboardDays == 30 && history.days == 30 && ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("clipboard_days = 30"))
            settings.debugUse(row: "Ignore password managers"); await pause(0.3)
            check("turning Ignore password managers off reaches the history", !prefs.ignorePasswordManagers && !history.ignoreManagers)
            settings.captureScreen(to: "\(dir)/3-settings-privacy.png")
            settings.debugClick("Delete all data…"); await pause(0.5)
            settings.debugClick("Cancel"); await pause(0.5)
            check("cancelling Delete all data keeps the history and the settings", !history.entries.isEmpty && prefs.clipboardDays == 30)
            settings.debugClick("Delete all data…"); await pause(0.5)
            settings.debugClick("Delete all data"); await pause(0.8)
            history.flush()
            check("Delete all data empties the history and removes clipboard.json", history.entries.isEmpty && !FileManager.default.fileExists(atPath: dataFile), "\(history.entries.count) \(FileManager.default.fileExists(atPath: dataFile))")
            check("and puts retention and the toggle back to 7 days and on", prefs.clipboardDays == 7 && prefs.ignorePasswordManagers && history.days == 7 && history.ignoreManagers)
            settings.debugClose()
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("an empty history says so", rows() == ["Nothing copied yet. What you copy appears here."], "\(rows())")
            shot("4-clipboard-empty")
            history.holdWrites(for: 1.5)
            history.add("quit-test", app: nil)
            let early = (try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? ""
            applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            check("a write held back is not on disk until quitting flushes it", !early.contains("quit-test") && ((try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? "").contains("quit-test"), "before quit: \(early.contains("quit-test"))")
            history.add("stale", app: nil)
            history.days = 1
            history.now = { Date().addingTimeInterval(3 * 86_400) }
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("with nothing copied since, entries older than the retention are gone when the list opens", rows() == ["Nothing copied yet. What you copy appears here."] && history.entries.isEmpty, "\(rows()) \(history.entries.count)")
            history.now = { Date() }
            history.days = 7

            // menu-hotkey
            panel.hide(); await pause(0.4)
            let clip = item.menu?.items.first { $0.title == "Clipboard History" }
            check("the menu bar menu has Clipboard History", clip != nil)
            let registered = clip?.keyEquivalent == "v"
            print("info shortcut ⇧⌘V registered=\(registered) (false only when another app holds it; then the item shows no shortcut: keyEquivalent=\"\(clip?.keyEquivalent ?? "")\")")
            if registered { check("it shows ⇧⌘V", clip?.keyEquivalentModifierMask == [.command, .shift]) }
            if let clip, let target = clip.target, let action = clip.action { _ = target.perform(action, with: clip) }
            await pause(0.5)
            check("choosing it opens the panel in Clipboard mode", panel.isVisible && panel.debugMode == .clipboard)
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}

@MainActor
private final class FrontBox {
    var id: String? = "com.apple.Notes"
    var name: String? = "Notes"
}
