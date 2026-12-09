#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-19 part 5, driven through the panel's own key dispatch over a scratch data folder: each line says what it checked and whether it held.
    /// Paste and the leader targets are swapped for recorders, so no key reaches another app and nothing is opened.
    func runModesProof(dir: String) {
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

            let pb = NSPasteboard(name: NSPasteboard.Name("qwerky-modes-proof"))
            panel.pasteboard = pb
            var pasteAsked: [Bool] = []
            var pasteSent = 0
            var trusted = false
            panel.pasteGate = { prompt in pasteAsked.append(prompt); return trusted }
            panel.sendPaste = { pasteSent += 1 }
            var opened: [String] = []
            panel.leaderOpen = { opened.append($0); return true }

            // Currency and time zones, with a fixed clock.
            let noon = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!
            let utc = TimeZone(identifier: "UTC")!
            let eur = TextEngine.quick("100 usd to eur", now: noon, local: utc)
            check("100 USD to EUR (100 ÷ 1.0856) uses the shipped rate and shows its date", eur.first?.title == "= 92.11 EUR" && eur.first?.detail == "100 USD · local rate, Dec 2", "\(eur)")
            check("the shipped rates are dated \(Rates.date) and say so as “local rate, \(TextEngine.rateDay)”", Rates.date == "2026-12-02" && TextEngine.rateDay == "Dec 2")
            check("an unknown currency gives no answer", TextEngine.quick("100 usd to xyz", now: noon, local: utc).isEmpty)
            let london = TextEngine.quick("3pm london to tokyo", now: noon, local: utc)
            check("3pm London to Tokyo is 12:00 AM the next day", london.first?.title == "= 12:00 AM" && london.first?.detail.hasSuffix("next day") == true, "\(london)")
            let ny = TextEngine.quick("9:30 tokyo to new york", now: noon, local: utc)
            check("9:30 Tokyo to New York is 7:30 PM the day before", ny.first?.title == "= 7:30 PM" && ny.first?.detail.hasSuffix("previous day") == true, "\(ny)")
            let now = TextEngine.quick("time in tokyo", now: noon, local: utc)
            check("time in Tokyo at noon UTC is 9:00 PM", now.first?.title == "= 9:00 PM" && now.first?.copy == "9:00 PM", "\(now)")
            check("24 o'clock is not a time", TextEngine.quick("25 london to tokyo", now: noon, local: utc).isEmpty)

            // Leader file: a problem line is reported, the rest still works.
            let parsed = Leader.parse("a = Apps\na s = Safari | open /Applications/Safari.app\nx\nq w = Two chars\nzz = bad\n")
            check("leader.txt: groups and leaves are read, bad lines are named", parsed.roots.count == 2 && parsed.roots[0].children.count == 1 && parsed.problems.count == 2 && parsed.problems[0].hasPrefix("Line 3"), "\(parsed.problems)")
            let dup = Leader.parse("a = One | open /x\na b = Two | open /y")
            check("a leaf cannot also hold keys", dup.problems.count == 1, "\(dup.problems)")

            // Panel: the mode chip and Text mode.
            await fresh()
            check("the panel opens in Search", panel.debugMode == .search)
            shot("1-search-tabs")
            await key("2", 19, .command)
            check("⌘2 switches to Text", panel.debugMode == .text)
            check("Text mode widens the Subject tile to 260 pt", abs(panel.debugSubjectTileWidth - 260) < 0.5, "\(panel.debugSubjectTileWidth)")
            check("Text mode shows its hint", rows().first?.hasPrefix("12*3 ·") == true, "\(rows())")
            shot("2-text-empty")
            await type("19*2"); await pause(0.4)
            check("19*2 shows 38 at 36 pt in the tile with Copy answer on the Action tile and no duplicated query detail", panel.debugTextAnswer?.text == "38" && panel.debugTextAnswer?.fontSize == 36 && panel.debugActionTitle == "Copy answer" && panel.debugTextDetail == nil, "\(String(describing: panel.debugTextAnswer)) action=\(panel.debugActionTitle) detail=\(String(describing: panel.debugTextDetail))")
            check("Also understood lists In hex, In words and Rounded", rows() == ["Also understood", "In hex | 0x26", "In words | thirty-eight", "Rounded | 38"], "\(rows())")
            shot("3-text-sum")
            await key("\u{F701}", 125)
            await key("\r", 36)
            check("arrowing into Also understood and pressing Return copies that representation (0x26)", pb.string(forType: .string) == "0x26" && panel.debugToast.contains("Copied 0x26"), "\(pb.string(forType: .string) ?? "nil") \(panel.debugToast)")
            await fresh(); await key("2", 19, .command)
            await type("19*2"); await pause(0.4)
            await key("\u{F701}", 125); await key("\u{F701}", 125)
            await key("u", 32, .command)
            check("⌘U with an Also understood row highlighted copies that row in capitals (THIRTY-EIGHT)", pb.string(forType: .string) == "THIRTY-EIGHT", "\(pb.string(forType: .string) ?? "nil")")
            await fresh(); await key("2", 19, .command)
            await type("19*2"); await pause(0.4)
            await key("\u{F701}", 125)
            await key("\u{F703}", 124)
            check("→ with an Also understood row highlighted uses it as the subject (0x26)", panel.debugSubject == "0x26" && panel.debugMode == .text, panel.debugSubject)
            await fresh(); await key("2", 19, .command)
            await type("12*3"); await pause(0.4)
            await key("\t", 48)
            check("Text actions: Copy answer ↵, Paste ⌘↵, Use as subject →, UPPERCASE ⌘U", rows() == ["Copy answer | ↵", "Paste | ⌘↵", "Use as subject | →", "UPPERCASE | ⌘U"], "\(rows())")
            shot("4-text-actions")
            panel.debugKey("\u{1b}", code: 53)
            await pause()
            await fresh(); await key("2", 19, .command)
            await type("upper hello world"); await pause(0.4)
            check("text changes answer in the tile and list lowercase in Also understood", panel.debugTextAnswer?.text == "HELLO WORLD" && rows().contains("lowercase | hello world"), "\(String(describing: panel.debugTextAnswer)) \(rows())")
            await fresh(); await key("2", 19, .command)
            await type("100 usd to eur"); await pause(0.4)
            check("currency shows 92.11 EUR in the tile, its local rate date and Also understood rows", panel.debugTextAnswer?.text == "92.11 EUR" && panel.debugTextDetail == "100 USD · local rate, Dec 2" && rows().first == "Also understood" && rows().contains("Rounded | 92"), "\(String(describing: panel.debugTextAnswer)) detail=\(String(describing: panel.debugTextDetail)) \(rows())")
            shot("5-text-currency")
            await key("\r", 36)
            check("Enter copies the answer without the thousands separator", pb.string(forType: .string) == "92.11", "\(pb.string(forType: .string) ?? "nil")")
            await fresh(); await key("2", 19, .command)
            await type("5 km to mi"); await pause(0.4)
            check("units answer in Text mode", panel.debugTextAnswer?.text == "3.10686 mi", "\(String(describing: panel.debugTextAnswer))")
            await key("u", 32, .command)
            check("⌘U copies the answer in capitals", pb.string(forType: .string) == "3.10686 MI", "\(pb.string(forType: .string) ?? "nil")")
            await fresh(); await key("2", 19, .command)
            await type("12*3"); await pause(0.4)
            await key("\u{F703}", 124)
            check("→ uses the answer as the subject", panel.debugSubject == "36" && panel.debugMode == .text, panel.debugSubject)
            await fresh(); await key("2", 19, .command)
            await type("2+2"); await pause(0.4)
            await key("\r", 36, .command)
            check("Paste without the permission copies, asks for it and sends nothing", pb.string(forType: .string) == "4" && pasteAsked == [true] && pasteSent == 0 && panel.debugToast.contains("Accessibility"), "\(pasteAsked) \(pasteSent) \(panel.debugToast)")
            trusted = true
            await fresh(); await key("2", 19, .command)
            await type("3+3"); await pause(0.4)
            await key("\r", 36, .command); await pause(0.5)
            check("Paste with the permission copies, shows a Pasted notice and sends ⌘V once", pb.string(forType: .string) == "6" && pasteSent == 1 && panel.debugToast.contains("text=Pasted "), "sent \(pasteSent) toast=\(panel.debugToast)")
            await fresh(); await key("2", 19, .command)
            await type("zzzz qq"); await pause(0.5)
            check("no answer says so and offers no alias", rows().first == "No answer for “zzzz qq”" && rows().count == 1, "\(rows())")

            // Leader mode.
            if let ld = panel.leaderDir {
                let nested = Leader.sample + "\na u = Utilities\na u t = Terminal | open /System/Applications/Utilities/Terminal.app\n"
                try? nested.write(toFile: ld + "/" + Leader.fileName, atomically: true, encoding: .utf8)
            }
            await fresh(); await key("3", 20, .command)
            check("⌘3 switches to Leader", panel.debugMode == .leader && panel.debugTrail == "Leader")
            check("Leader shows header and 24-pt keycap rows with › on groups", rows() == ["Leader", "[a] Applications | 4 keys | ›", "[f] Folders | 2 keys | ›", "[w] Web | 2 keys | ›"] && panel.debugLeadingKeycapSize == CGSize(width: 24, height: 24), "\(rows()) keycap=\(String(describing: panel.debugLeadingKeycapSize))")
            shot("6-leader")
            await key("w", 13)
            check("a group key opens its keys with Leader › w header and tile group/path", panel.debugTrail == "Leader › w" && panel.debugSubjectTileText == ("Web…", "w") && rows() == ["Leader › w", "[g] GitHub | https://github.com", "[m] Maps | https://maps.apple.com"], "\(panel.debugTrail) tile=\(panel.debugSubjectTileText) \(rows())")
            shot("7-leader-group")
            await key("\u{7f}", 51)
            check("Backspace goes up one level", panel.debugTrail == "Leader" && rows().count == 4, panel.debugTrail)
            await key("a", 0); await key("u", 32)
            check("nested group shows Leader › a › u", panel.debugTrail == "Leader › a › u", panel.debugTrail)
            await key("\u{7f}", 51)
            check("Backspace from nested group steps up one level to Leader › a", panel.debugTrail == "Leader › a", panel.debugTrail)
            await key("u", 32)
            await key("\u{1b}", 53)
            check("Esc from nested group returns straight to root Leader", panel.debugMode == .leader && panel.debugTrail == "Leader", "\(panel.debugMode) \(panel.debugTrail)")
            await key("w", 13); await key("g", 5)
            check("w then g opens GitHub with an Opened notice and closes the panel", opened == ["https://github.com"] && panel.debugToast.contains("Opened GitHub"), "\(opened) \(panel.debugToast)")
            await pause(0.5)
            check("the panel closed", !panel.isVisible)
            await fresh(); await key("3", 20, .command)
            let shakesBefore = panel.debugShakeCount
            Motion.forced = false
            panel.animates = true
            panel.debugKey("q", code: 12)
            let shakingFull = panel.debugShaking
            await pause(0.35)
            Motion.forced = true
            panel.debugKey("q", code: 12)
            let shakingReduced = panel.debugShaking
            await pause(0.3)
            Motion.forced = false
            panel.animates = false
            check("a key with nothing on it shakes the tray (skipped under Reduce Motion), says so and stays", panel.isVisible && panel.debugShakeCount == shakesBefore + 2 && shakingFull && !shakingReduced && panel.debugToast.contains("No key “q”"), "shakes=\(panel.debugShakeCount) full=\(shakingFull) reduced=\(shakingReduced) toast=\(panel.debugToast)")

            // Emoji mode.
            EmojiCatalog.clearRecent(dir: panel.leaderDir)
            await fresh(); await key("5", 23, .command)
            check("⌘5 switches to Emoji with 6 columns and Frequently used header", panel.debugMode == .emoji && EmojiGrid.columns == 6 && rows().first == "Frequently used", "\(rows())")
            check("the catalog holds more than a thousand emoji and starts with 😀", panel.debugEmoji.count > 1000 && panel.debugEmojiTile?.glyph == "😀" && (panel.debugEmojiTile?.fontSize ?? 0) >= 50, "\(panel.debugEmoji) \(String(describing: panel.debugEmojiTile))")
            check("Emoji mode shows Copy on the Action tile", panel.debugActionTitle == "Copy", panel.debugActionTitle)
            shot("8-emoji")
            await type("zzzznotanemoji"); await pause(0.3)
            check("an unmatched Emoji search shows one caption, hides the Action tile and survives arrows and Return", rows() == ["No emoji for “zzzznotanemoji”"] && panel.debugSummary.hasPrefix("panes=subject "), "\(rows()) \(panel.debugSummary)")
            await key("\u{F701}", 125); await key("\r", 36)
            await fresh(); await key("5", 23, .command)
            await type("rocket"); await pause(0.4)
            check("typing narrows the grid by name", panel.debugEmoji.count >= 1 && panel.debugEmoji.selected.contains("rocket"), "\(panel.debugEmoji)")
            shot("9-emoji-search")
            await key("\r", 36)
            check("Enter copies the chosen emoji with a notice", pb.string(forType: .string) == "🚀" && panel.debugToast.contains("Copied 🚀"), "\(pb.string(forType: .string) ?? "nil") \(panel.debugToast)")
            await fresh(); await key("5", 23, .command)
            check("the copied emoji moves first in Frequently used", panel.debugEmojiTile?.glyph == "🚀", "\(String(describing: panel.debugEmojiTile))")
            let recentPath = (panel.leaderDir ?? "") + "/emoji-recent.json"
            deleteAllData()
            await fresh(); await key("5", 23, .command)
            check("Delete all data removes emoji-recent.json and resets Frequently used to 😀", !FileManager.default.fileExists(atPath: recentPath) && panel.debugEmojiTile?.glyph == "😀", "exists=\(FileManager.default.fileExists(atPath: recentPath)) glyph=\(String(describing: panel.debugEmojiTile))")
            let first = panel.debugEmoji.selected
            await key("\u{F703}", 124)
            check("→ moves to the next emoji", panel.debugEmoji.selected != first)
            // The hidden field's caret must not gate the side arrows: after typing, ← and → each move.
            await fresh()
            await type(":ang"); await pause(0.4)
            var arrowMoves: [Bool] = []
            for (ch, code) in [("\u{F703}", 124), ("\u{F703}", 124), ("\u{F702}", 123), ("\u{F702}", 123), ("\u{F703}", 124), ("\u{F703}", 124)] as [(String, UInt16)] {
                let before = panel.debugEmoji.selected
                await key(ch, code)
                arrowMoves.append(panel.debugEmoji.selected != before)
            }
            check("Emoji ← and → move the selection on every press after typing, caret or not", arrowMoves.allSatisfy { $0 }, "\(arrowMoves)")
            pb.clearContents()
            pasteSent = 0
            await fresh(); await key("5", 23, .command)
            await key("\r", 36, .command); await pause(0.6)
            check("⌘↵ pastes the chosen emoji with a Pasted notice", (pb.string(forType: .string) ?? "").isEmpty == false && pasteSent == 1 && panel.debugToast.contains("text=Pasted "), "sent \(pasteSent) toast=\(panel.debugToast)")
            await key("1", 18, .command)
            check("⌘1 goes back to Search", panel.debugMode == .search)

            // Folder browsing (when QWERKY_INDEX_DIRS provides a scratch index root).
            if let root = core.indexRoots.first, AppEnv.indexDirs() != nil {
                let proj = root + "/zzprojects/zzlauncher"
                try? FileManager.default.createDirectory(atPath: proj + "/core", withIntermediateDirectories: true)
                try? FileManager.default.createDirectory(atPath: proj + "/app", withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: proj + "/README.md", contents: Data("ok".utf8))
                for _ in 0..<50 where core.searchAll("zzlauncher").isEmpty { await pause(0.2) }
                await fresh()
                await type("zzlauncher"); await pause(0.5)
                check("folder row shows › on the right with no number keys", rows().contains { $0.contains("zzlauncher") && $0.hasSuffix("| ›") && !$0.contains("⌘2") }, "\(rows())")
                await key("\u{F703}", 124); await pause(0.4)
                check("entering a folder shows the › path header and “filter this folder” hint", rows().first?.contains("zzprojects › zzlauncher") == true && panel.debugSubjectHint == "filter this folder", "head=\(rows().first ?? "nil") hint=\(panel.debugSubjectHint ?? "nil")")
                check("subfolder rows show › and file rows do not", rows().contains { $0.hasPrefix("core |") && $0.hasSuffix("| ›") } && rows().contains { $0.hasPrefix("README.md |") && !$0.hasSuffix("| ›") }, "\(rows())")
                shot("13-folder-browse")
                await type("co"); await pause(0.3)
                check("typing filters the folder to matching entries", rows().count == 2 && rows().last?.hasPrefix("core |") == true, "\(rows())")
                panel.debugSetCaret(1)
                await key("\u{F703}", 124); await pause(0.3)
                check("→ with caret before the end does not enter the folder", rows().first?.hasSuffix("zzlauncher") == true, "\(rows().first ?? "nil")")
                panel.debugSetCaret(2)
                await key("\u{F703}", 124); await pause(0.4)
                check("→ with caret at the end enters the subfolder", rows().first?.hasSuffix("zzlauncher › core") == true, "\(rows().first ?? "nil")")
                try? FileManager.default.removeItem(atPath: root + "/zzprojects")
            }

            // The Subject field in every built-in theme. Retro Phosphor's Menlo once wrapped "100 usd to eur" onto a second line and sliced the
            // first in half, and cut Clipboard's "Search copies…" to "Search": 14 characters of Menlo at 15 pt are 126.4 pt wide.
            let original = panel.theme
            for id in ["liquid-dark", "daylight", "quicksilver-classic", "retro-phosphor"] {
                panel.apply(themes.load(id).theme)
                await fresh(); await key("2", 19, .command)
                await type("100 usd to eur"); await pause(0.4)
                let eur = panel.debugSubjectText
                check("\(id): “100 usd to eur” stays on one line, whole inside the Subject field", eur?.lines == 1 && eur?.whole == true, "\(String(describing: eur))")
                shot("10-\(id)-text-currency")
                await fresh(); await key("2", 19, .command)
                await type("3pm london to tokyo"); await pause(0.4)
                let long = panel.debugSubjectText
                check("\(id): a query wider than the field stays on one line and keeps its end, where the caret is, in view", long?.lines == 1 && long?.endShown == true, "\(String(describing: long))")
                shot("11-\(id)-text-long")
                await fresh(); await key("4", 21, .command)
                check("\(id): Clipboard's hint “Search copies…” shows in the Subject pane", panel.debugSubjectHint == "Search copies…", "\(String(describing: panel.debugSubjectHint))")
                let chrome = panel.debugPaneChrome
                check("\(id): panes show no SUBJECT/ACTION/TARGET label and no text field", chrome.captions.isEmpty && !chrome.fieldDrawn, "\(chrome)")
                shot("12-\(id)-clipboard-empty")
            }
            panel.apply(original)

            // Default mode.
            panel.defaultMode = .text
            await fresh()
            check("the panel opens in the default mode", panel.debugMode == .text)
            panel.defaultMode = .search
            var p = Prefs()
            p.defaultMode = .leader
            check("default_mode is saved in config.toml and read back", { if case .success(let q) = Prefs.parse(p.toml()) { return q.defaultMode == .leader && p.toml().contains("default_mode = \"leader\"") }; return false }())
            check("an unknown default_mode fails the import", { if case .failure = Prefs.parse("default_mode = \"calendar\"\n") { return true }; return false }())
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
