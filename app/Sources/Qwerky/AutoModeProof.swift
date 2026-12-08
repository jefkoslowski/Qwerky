#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-198: the mode follows the typed text, through the panel window's key dispatch over a scratch data folder.
    /// Every key is typed at 10 ms; each line says what it checked and whether it held. Captures go to `dir`, over a dark and a light backdrop.
    func runAutoModeProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.3) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String, each ms: Int = 10) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(ms)) }; await pause(0.3) }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.25) }
            @MainActor func fresh() async { panel.hide(); await pause(0.3); panel.toggle(); await pause(0.4) }
            @MainActor func state() -> String { "\(panel.debugMode) “\(panel.debugSubject)” caret \(panel.debugCaret)" }

            panel.staysOpen = true
            let toText = ["12*3", "(2+3)^2/5", "100/7", "5 km to mi", "100 usd to eur", "3pm london to tokyo"]
            for q in toText {
                await fresh(); await type(q)
                check("“\(q)” switches to Text and keeps its text, caret at the end", panel.debugMode == .text && panel.debugSubject == q && panel.debugCaret == q.count, state())
            }
            for q in [":he", "heart emoji"] {
                await fresh(); await type(q)
                check("“\(q)” switches to Emoji and keeps its text, caret at the end", panel.debugMode == .emoji && panel.debugSubject == q && panel.debugCaret == q.count, state())
            }
            let heart = EmojiCatalog.search("he", dir: nil).count
            await fresh(); await type(":he")
            check("Emoji searches “he” without the colon", panel.debugEmoji.count == heart, "\(panel.debugEmoji.count) vs \(heart)")
            for q in ["2048", "2024-12-01", "1.2.3", "1p", "time in tokyo", "upper hello", "safari", "12*"] {
                await fresh(); await type(q)
                check("“\(q)” stays in Search", panel.debugMode == .search && panel.debugSubject == q, state())
            }

            // The key that completes the calculation answers in the same frame: no Search list, no No results.
            await fresh(); await type("12*")
            panel.debugKey("3", code: 0)
            check("the key that completes 12*3 shows Text with the answer 36 at once and no Search rows", panel.debugMode == .text && panel.debugTextAnswer?.text == "36" && !panel.debugListWithBadges.contains { $0.hasPrefix("No results") }, "\(state()) \(String(describing: panel.debugTextAnswer)) \(panel.debugListWithBadges)")
            await pause()

            // Return to Search when the text loses its shape.
            await fresh(); await type("12*3")
            await key("\u{7F}", 51); await type("4")
            check("editing 12*3 to 12* to 12*4 stays in Text", panel.debugMode == .text && panel.debugSubject == "12*4", state())
            for _ in 0..<4 { await key("\u{7F}", 51) }
            check("Backspace to an empty field returns to Search", panel.debugMode == .search && panel.debugSubject.isEmpty, state())
            await fresh(); await type("12*3"); await key("\u{1B}", 53)
            check("Esc after an automatic switch clears the text and returns to Search", panel.debugMode == .search && panel.debugSubject.isEmpty, state())
            await fresh(); await type(":he"); await key("\u{7F}", 51); await key("\u{7F}", 51); await key("\u{7F}", 51)
            check("deleting ':he' goes back to Search on the empty field", panel.debugMode == .search && panel.debugSubject.isEmpty, state())
            await fresh(); await type(":he"); panel.debugSetCaret(1)
            await key("\u{7F}", 51)
            check("removing the colon from :he returns to Search keeping “he”", panel.debugMode == .search && panel.debugSubject == "he", state())
            await fresh(); await type("12*3"); await key("a", 0, [])
            check("a letter after 12*3 changes nothing while the text starts with a number", panel.debugMode == .text, state())

            // ⌘1 after a switch keeps the text and pins Search.
            await fresh(); await type("12*3"); await key("1", 18, .command)
            check("⌘1 right after a switch keeps “12*3” in Search", panel.debugMode == .search && panel.debugSubject == "12*3", state())
            await type("+1")
            check("typing on does not switch again while Search is pinned", panel.debugMode == .search && panel.debugSubject == "12*3+1", state())
            await key("\u{1B}", 53); await type("12*3")
            check("emptying the field lifts the pin", panel.debugMode == .text, state())

            // A mode picked by hand stays.
            await fresh(); await key("2", 19, .command); await type("safari")
            check("⌘2 then “safari” stays in Text", panel.debugMode == .text && panel.debugSubject == "safari", state())
            await fresh(); await key("5", 23, .command); await type("12*3")
            check("⌘5 then 12*3 stays in Emoji", panel.debugMode == .emoji, state())

            // The setting off leaves everything as before.
            panel.switchesModes = false
            await fresh(); await type("12*3")
            check("with the setting off 12*3 stays in Search", panel.debugMode == .search, state())
            await fresh(); await type(":he")
            check("with the setting off :he stays in Search", panel.debugMode == .search, state())
            panel.switchesModes = true

            // Captures: the frame before and the frame after, in two themes, over a dark and a light backdrop.
            let backdrops: [(name: String, color: NSColor)] = [("dark", NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1)), ("light", .white)]
            let backdrop = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
            backdrop.isReleasedWhenClosed = false
            backdrop.ignoresMouseEvents = true
            backdrop.level = NSWindow.Level(rawValue: panel.panel.level.rawValue - 1)
            backdrop.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            @MainActor func capture(_ name: String) async {
                backdrop.setFrame(panel.panel.frame.insetBy(dx: -60, dy: -60), display: true)
                backdrop.orderFront(nil)
                await pause(0.8)
                guard let top = NSScreen.screens.first?.frame.maxY else { return }
                let f = panel.panel.frame.insetBy(dx: -40, dy: -40)
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-x", "-R", "\(Int(f.minX)),\(Int(top - f.maxY)),\(Int(f.width)),\(Int(f.height))", "\(dir)/\(name).png"]
                try? p.run(); p.waitUntilExit()
            }
            for id in ["liquid", "daylight"] {
                panel.apply(themes.load(id).theme)
                for b in backdrops {
                    backdrop.backgroundColor = b.color
                    await fresh(); await type("12*", each: 40)
                    await capture("\(id)-\(b.name)-text-1-search")
                    await type("3", each: 40)
                    await capture("\(id)-\(b.name)-text-2-switched")
                    await fresh(); await type("he", each: 40)
                    await capture("\(id)-\(b.name)-emoji-1-search")
                    await fresh(); await type(":he", each: 40)
                    await capture("\(id)-\(b.name)-emoji-2-switched")
                }
            }
            backdrop.orderOut(nil)
            print(failed == 0 ? "auto-mode proof: all checks held" : "auto-mode proof: \(failed) checks failed"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
