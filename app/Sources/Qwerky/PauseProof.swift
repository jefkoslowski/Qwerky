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

            // Samples the list's opacity every few milliseconds, each with the seconds since the last key.
            @MainActor func trace(for seconds: Double, lastKey: Date) async -> [(Double, Float)] {
                var out: [(Double, Float)] = []
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { out.append((Date().timeIntervalSince(lastKey), panel.debugListOpacity)); await wait(0.004) }
                return out
            }
            func save(_ samples: [(Double, Float)], _ name: String) {
                let lines = samples.map { String(format: "%.3f %.3f", $0.0, $0.1) }
                try? ("seconds_after_last_key opacity\n" + lines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/\(name).txt", atomically: true, encoding: .utf8)
            }
            // No results is drawn during the pause, so the pause ending has nothing left to show: the rows stay as they are instead of
            // fading in again. "saf" is held (it has results) and "safq" onwards has none; sampling starts once those rows have settled.
            await fresh()
            await type("safqzx")
            // `type` returns 0.06 s after its last key.
            var lastKey = Date().addingTimeInterval(-0.06)
            await wait(0.3)
            let steady = await trace(for: pause, lastKey: lastKey)
            save(steady, "no-result-opacity")
            check("the drawn No results list stays at full opacity when the pause ends", !steady.isEmpty && steady.allSatisfy { $0.1 >= 0.99 },
                  "lowest \(steady.map(\.1).min() ?? -1) at \(steady.min { $0.1 < $1.1 }?.0 ?? -1) s")
            for _ in 0..<3 { panel.debugKey("\u{7f}", code: 51); await wait(0.05) }
            check("and the pause did end then: back at “saf” its results are drawn at once", panel.debugSubject == "saf" && shown() > 0, "\(panel.debugSubject) shown=\(shown())")

            await fresh()
            await type("saf")
            lastKey = Date().addingTimeInterval(-0.06)
            // Long enough for the 90 ms fade to finish even when the pause timer fires 0.2 s late on a busy machine.
            let held = await trace(for: pause + 0.4, lastKey: lastKey)
            save(held, "held-opacity")
            let midFade = held.contains { $0.1 > 0.02 && $0.1 < 0.98 }
            if Motion.reduced || Motion.off {
                check("with reduced motion a held list appears at once when the pause ends", !midFade && (held.last?.1 ?? 0) >= 0.99, "\(held.map(\.1))")
            } else {
                check("a held list still fades in when the pause ends", midFade && (held.last?.1 ?? 0) >= 0.99, "\(held.map(\.1))")
            }

            // The selected Use … with row's highlight spans the whole row with its ↵ keycap inside it in every frame, from the first key with
            // no result through the end of the pause, and with the pause off. The bug this guards: a legacy scroller shown while the list's
            // surface grew took 15 pt from the rows, and the highlight sized from them stayed that much short until the next refresh.
            @MainActor func typeSampling(_ text: String, after: Double) async -> [(short: CGFloat, keycapInside: Bool?)] {
                var out: [(short: CGFloat, keycapInside: Bool?)] = []
                @MainActor func sample(for s: Double) async {
                    let end = Date().addingTimeInterval(s)
                    while Date() < end { out.append((panel.debugHighlightShort, panel.debugKeycapInsideHighlight)); await wait(0.004) }
                }
                for c in text { panel.debugKey(String(c), code: 0); await sample(for: 0.06) }
                await sample(for: after)
                return out
            }
            let style = panel.debugListScrollerStyle
            for (name, file, delay) in [("after a pause", "highlight-after-pause", pause), ("as you type", "highlight-as-you-type", 0)] {
                panel.listPause = delay
                await fresh()
                panel.debugListScrollerStyle = .legacy
                // "saf" has results and "safq" onwards has none; only the Use … with row carries a keycap.
                let rows = await typeSampling("safqzx", after: pause + 0.3).filter { $0.keycapInside != nil }
                let lines = rows.map { String(format: "%.1f ", $0.short) + ($0.keycapInside == true ? "inside" : "outside") }
                try? ("points_short keycap\n" + lines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/\(file).txt", atomically: true, encoding: .utf8)
                let off = rows.filter { abs($0.short) >= 0.5 || $0.keycapInside != true }
                check("with legacy scroll bars and results \(name), the selected Use … with row's highlight reaches its right edge with ↵ inside it in every frame",
                      panel.debugListScrollerStyle == .legacy && rows.count >= 50 && off.isEmpty,
                      "\(off.count) of \(rows.count) samples off, up to \(off.map { abs($0.short) }.max() ?? 0) pt short; legacy \(panel.debugListScrollerStyle == .legacy)")
            }
            // While No results grows to its height after the first key with no match, no scroll bar shows at the list's right edge, with the
            // pause and without. The bug this guards: the scroll view glided with the surface, so for those frames the rows were taller than it,
            // it scrolled to the chosen Use … with row and its overlay scroller showed until the glide ended.
            panel.debugListScrollerStyle = .overlay
            for (name, file, delay) in [("after a pause", "scroller-after-pause", pause), ("as you type", "scroller-as-you-type", 0)] {
                panel.listPause = delay
                await fresh()
                // "saf" has results and "safq" has none: sampling starts at "q".
                await type("saf")
                var frames: [(height: CGFloat, shown: Bool, offset: CGFloat)] = []
                panel.debugKey("q", code: 0)
                let end = Date().addingTimeInterval(0.8)
                while Date() < end { let s = panel.debugListScroller; frames.append((panel.debugListHeight, s.shown, s.offset)); await wait(0.004) }
                let lines = frames.map { String(format: "%.1f %@ %.1f", $0.height, $0.shown ? "up" : "hidden", $0.offset) }
                try? ("list_height scroller offset\n" + lines.joined(separator: "\n") + "\n").write(toFile: "\(dir)/\(file).txt", atomically: true, encoding: .utf8)
                let full = frames.last?.height ?? 0
                let gliding = frames.filter { $0.height > 0 && $0.height < full - 0.5 }.count
                let off = frames.filter { $0.shown || abs($0.offset) >= 0.5 }
                check("with overlay scroll bars and results \(name), the scroll bar stays hidden and the rows unscrolled in every frame while No results grows to its height",
                      panel.debugListWithBadges.first?.hasPrefix("No results") == true && (gliding >= 2 || !panel.moves) && off.isEmpty,
                      "\(off.count) of \(frames.count) frames with the scroller up or the rows scrolled, up to \(off.map(\.offset).max() ?? 0) pt; \(gliding) frames mid-glide; \(panel.debugListWithBadges.first ?? "no list")")
            }
            panel.listPause = pause
            panel.debugListScrollerStyle = style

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
