#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-92: holding ⌘ alone shows the shortcut sheet after 350 ms with a 150 ms fade (100 ms under Reduce Motion) and hides it at once on release; a quick ⌘ with a digit never shows it.
    func runSheetProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func fresh() async { panel.hide(); await wait(0.3); panel.toggle(); await wait(0.5) }
            panel.staysOpen = true
            panel.toggle(); await wait(0.5)

            panel.debugFlags(.command)
            await wait(0.25)
            check("250 ms into the hold the sheet is not shown", !panel.debugSheetShown)
            await wait(0.17)
            check("350 ms after ⌘ went down the sheet starts to show", panel.debugSheetShown)
            await wait(0.2)
            check("after its 150 ms fade it is fully drawn", panel.debugSheetAlpha > 0.99, "alpha \(panel.debugSheetAlpha)")
            check("it lists the modes and this item's keys", panel.debugSheetText == ["MODES", "THIS ITEM", "Search", "Text", "Leader", "Clipboard", "Emoji", "All actions", "Show in Finder", "Copy path", "Set alias", "⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘K", "⌘↵", "⌘C", "⌘L"], "\(panel.debugSheetText)")
            check("a screen reader hears the sheet's name and every shortcut", panel.debugSheetLabel == "Keyboard shortcuts" && panel.debugSheetSpoken.contains("Clipboard, command 4") && panel.debugSheetSpoken.contains("Set alias, command L"), panel.debugSheetSpoken)
            panel.captureScreen(to: "\(dir)/sheet-shown.png")
            panel.debugFlags([])
            check("letting go hides it at once", !panel.debugSheetShown && panel.debugSheetAlpha == 0, "alpha \(panel.debugSheetAlpha)")

            await fresh()
            panel.debugFlags(.command)
            await wait(0.1)
            panel.debugKey("2", code: 19, modifiers: .command)
            panel.debugFlags([])
            await wait(0.6)
            check("a quick ⌘2 switches the mode and never shows the sheet", panel.debugMode == .text && !panel.debugSheetShown, "\(panel.debugMode)")

            await fresh()
            panel.debugFlags(.command)
            await wait(0.2)
            panel.debugFlags([.command, .shift])
            await wait(0.4)
            check("adding a second modifier before 350 ms cancels it", !panel.debugSheetShown)
            panel.debugFlags([])

            await fresh()
            panel.debugFlags(.command)
            await wait(0.6)
            panel.debugKey("2", code: 19, modifiers: .command)
            check("a mode key pressed during the hold hides the sheet", !panel.debugSheetShown)
            panel.debugFlags([])

            // Under Reduce Motion the fade is 100 ms; the normal one is 150 ms, so the time from first visible to fully drawn tells them apart.
            Motion.forced = true
            await fresh()
            panel.debugFlags(.command)
            var firstSeen: Date?, full: Date?
            for _ in 0..<200 {
                let a = panel.debugSheetAlpha
                if firstSeen == nil && a > 0 { firstSeen = Date() }
                if full == nil && a > 0.99 { full = Date(); break }
                try? await Task.sleep(for: .milliseconds(2))
            }
            let took = (firstSeen != nil && full != nil) ? full!.timeIntervalSince(firstSeen!) : -1
            check("Reduce Motion: the sheet fades in over 100 ms, not 150", took >= 0 && took <= 0.13, "took \(took) s")
            panel.debugFlags([])
            check("Reduce Motion: letting go hides it at once", !panel.debugSheetShown && panel.debugSheetAlpha == 0, "alpha \(panel.debugSheetAlpha)")
            Motion.forced = false

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
