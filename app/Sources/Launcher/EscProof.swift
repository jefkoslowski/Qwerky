import AppKit

extension AppDelegate {
    /// LAUN-91 improvement 18: Esc goes back one layer at a time (menu, Action tile, typed words, a mode other than Search) and closes the panel only
    /// from an empty Search. Driven through the panel window's key dispatch over a scratch data folder.
    func runEscProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); await wait(0.06) } }
            @MainActor func esc() async { panel.debugKey("\u{1B}", code: 53); await wait(0.45) }
            panel.staysOpen = false
            panel.animates = false
            panel.toggle(); await wait(0.5)

            await type("saf"); await wait(0.3)
            panel.debugKey("k", code: 40, modifiers: .command); await wait(0.3)
            check("⌘K opens the item menu", panel.debugListWithBadges.contains { $0.hasPrefix("Actions for") }, "\(panel.debugListWithBadges)")
            await esc()
            check("Esc closes the menu and nothing else", panel.isVisible && panel.debugSubject == "saf" && !panel.debugListWithBadges.contains { $0.hasPrefix("Actions for") }, "\(panel.debugListWithBadges)")
            panel.debugKey("\t", code: 48); await wait(0.3)
            check("Tab moves to the Action tile", panel.debugSummary.contains("focus=1"), panel.debugSummary)
            await esc()
            check("Esc goes back to the Subject tile with the words kept", panel.isVisible && panel.debugSummary.contains("focus=0") && panel.debugSubject == "saf", panel.debugSummary)
            await esc()
            check("the next Esc clears the typed words", panel.isVisible && panel.debugSubject.isEmpty, panel.debugSubject)

            panel.debugKey("2", code: 19, modifiers: .command); await wait(0.3)
            await type("1+1"); await wait(0.4)
            await esc()
            check("in Text mode Esc clears the words first", panel.isVisible && panel.debugMode == .text && panel.debugSubject.isEmpty)
            await esc()
            check("then it returns to Search", panel.isVisible && panel.debugMode == .search)
            await esc()
            check("only from an empty Search does Esc close the panel", !panel.isVisible)

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
