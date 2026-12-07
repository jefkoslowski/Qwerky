#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-45 lesson 12 through the panel's own key dispatch over a scratch data folder: Search holds its list for `resultsPause` after the last
    /// key, ↓ and Tab show it at once, and once drawn it follows every key. Each line says what it checked and whether it held.
    func runPauseProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); await wait(0.06) } }
            @MainActor func shown() -> Int { panel.debugListWithBadges.count }
            @MainActor func shot(_ n: String) { panel.captureScreen(to: "\(dir)/\(n).png") }
            @MainActor func fresh() async { panel.hide(); await wait(0.3); panel.toggle(); await wait(0.4) }
            let pause = Self.resultsPause
            panel.staysOpen = true

            check("the real pause is \(pause) s and is on", panel.listPause == pause, "\(panel.listPause)")
            panel.toggle(); await wait(0.4)
            await type("saf")
            check("right after typing, Search has results but draws no list", !panel.debugRows.isEmpty && shown() == 0, "rows=\(panel.debugRows) shown=\(shown())")
            check("the Action pane is already there", panel.debugSummary.contains("action"), panel.debugSummary)
            await wait(pause * 0.5)
            check("half the pause later the list is still not drawn", shown() == 0, "shown=\(shown())")
            await wait(pause * 0.5 + 0.35)
            check("after the pause the list is drawn", shown() > 0, "shown=\(shown())")

            await type("a")
            check("once drawn, the list follows the next key at once", shown() > 0, "shown=\(shown())")
            for _ in 0..<4 { panel.debugKey("\u{7f}", code: 51); await wait(0.05) }
            check("emptying the field brings back suggestions at once", panel.debugSubject.isEmpty)

            await fresh()
            await type("s"); await wait(0.3); await type("a"); await wait(0.3); await type("f")
            check("a key inside the pause starts the wait again: still held when the first key is 0.72 s old", shown() == 0, "shown=\(shown())")
            await wait(pause + 0.3)
            check("then it appears one pause after the last key", shown() > 0, "shown=\(shown())")

            await fresh()
            await type("saf")
            let before = panel.debugSelected
            panel.debugKey("\u{F701}", code: 125); await wait(0.15)
            check("↓ shows the list at once without moving the highlight", shown() > 0 && panel.debugSelected == before, "shown=\(shown()) \(before) -> \(panel.debugSelected)")
            panel.debugKey("\u{F701}", code: 125); await wait(0.15)
            check("a second ↓ moves the highlight to the next row", panel.debugRows.count < 2 || panel.debugSelected != before, "\(panel.debugRows)")

            await fresh()
            await type("saf")
            panel.debugKey("\t", code: 48); await wait(0.3)
            check("Tab lists the actions at once", panel.debugSummary.contains("focus=1") && shown() > 0, panel.debugSummary)
            panel.debugKey("\u{19}", code: 48, modifiers: .shift); await wait(0.3)
            check("and Shift-Tab back finds the results list drawn", panel.debugSummary.contains("focus=0") && shown() > 0, panel.debugSummary)

            // Reopening with the last command is not typing: its list shows with the panel.
            if let safari = core.search("saf").first {
                panel.debugRemember("saf", path: safari.path)
                panel.hide(); await wait(0.3); panel.toggle(); await wait(0.1)
                check("a reopened last command shows its list at once", panel.debugSubject == "saf" && shown() > 0, "\(panel.debugSubject) shown=\(shown())")
            } else { check("Safari is installed for the reopen check", false) }
            panel.reopensLastCommand = false

            // A picture of the held state needs a longer wait than a screen capture takes.
            panel.listPause = 30
            await fresh()
            await type("saf"); await wait(0.5)
            shot("1-held")
            panel.debugKey("\u{F701}", code: 125); await wait(0.5)
            shot("2-after-pause")
            panel.listPause = pause

            await fresh()
            await type("qzx"); await wait(0.2)
            check("a query with no result still says so during the pause", panel.debugListWithBadges.contains { $0.contains("No results") }, "\(panel.debugListWithBadges)")

            await fresh()
            panel.listPause = 0
            await type("saf")
            check("with the setting off the list is drawn with the key", shown() > 0, "shown=\(shown())")
            panel.listPause = pause

            var p = Prefs()
            check("the setting is on by default", p.resultsAfterPause)
            p.resultsAfterPause = false
            check("results_after_pause is saved in config.toml and read back", { if case .success(let q) = Prefs.parse(p.toml()) { return !q.resultsAfterPause && p.toml().contains("results_after_pause = false") }; return false }())
            check("a non-boolean results_after_pause fails the import", { if case .failure = Prefs.parse("results_after_pause = \"soon\"\n") { return true }; return false }())
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
