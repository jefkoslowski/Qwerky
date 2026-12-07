#if PROOFS
import AppKit

// `--drift-proof <dir>`: the panel stays centred where it opened while results change, and the list's surface stays drawn between the
// keys of a query with no result. Types through the panel window's own key dispatch over scratch folders (scripts/drift-proof.sh).
extension AppDelegate {
    func runDriftProof(dir: String) {
        Task { @MainActor in
            var failed = false
            @MainActor func pause(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(110)) } }
            @MainActor func back(_ n: Int) async { for _ in 0..<n { panel.debugKey("\u{7f}", code: 51); try? await Task.sleep(for: .milliseconds(110)) } }
            @MainActor func check(_ ok: Bool, _ what: String) { print((ok ? "PASS " : "FAIL ") + what); fflush(stdout); if !ok { failed = true } }
            let animated = ProcessInfo.processInfo.environment["DRIFT_ANIM"] != "off"
            panel.animates = animated
            await pause(2.5)  // the scratch index is read in the background
            panel.staysOpen = true
            NSApp.activate(ignoringOtherApps: true)
            panel.toggle()
            await pause(0.8)
            let opened = panel.debugDrawn.midX
            // Queries whose results have long titles: "sa"/"fa"/"wha" list long file names, and the long query's own caption is long.
            var mids: [CGFloat] = []
            for _ in 1...3 {
                await type("sa"); await pause(0.6); await type("fa"); await pause(0.6)
                await back(4); await pause(0.6); mids.append(panel.debugDrawn.midX)
                await type("wha"); await pause(0.6); await back(3); await pause(0.6); mids.append(panel.debugDrawn.midX)
                await type("qwertyuiopasdfghjklzxcvbnmqwertyuiopasdfghjklzxcvbnm"); await pause(0.8)
                await back(52); await pause(0.6); mids.append(panel.debugDrawn.midX)
            }
            let drift = (mids.last ?? opened) - opened
            check(abs(drift) <= 1, "the empty panel stays where it opened after 3 cycles (\(animated ? "animations on" : "animations off")): opened midX=\(opened), moved \(drift) pt")
            // A query with no result: the list's surface must read shown after every key, polled every 2 ms for 40 ms.
            await type("zzzzzzzz"); await pause(0.5)
            check(panel.debugListWithBadges == ["No results | Nothing matches “zzzzzzzz”", "USE “zzzzzzzz” WITH", "Create alias “zzzzzzzz”…", "Search inside files", "Search the web"], "a query with no result shows the empty state, then the fallback rows: \(panel.debugListWithBadges)")
            await back(8); await pause(0.5)
            var hidden: [String] = []
            for c in "zqx" {
                panel.debugKey(String(c), code: 0)
                let k0 = DispatchTime.now().uptimeNanoseconds
                var seenHidden = false
                while Double(DispatchTime.now().uptimeNanoseconds - k0) / 1e6 < 40 {
                    if panel.debugListHidden { seenHidden = true }
                    try? await Task.sleep(for: .milliseconds(2))
                }
                if seenHidden { hidden.append(String(c)) }
                await pause(0.3)
            }
            check(hidden.isEmpty, "the list surface stays drawn after every key of a no-result query (hidden after: \(hidden))")
            // The window changes size with the results, and results may land a moment after the key. Each change must be one whole
            // step; a glide shows as many small steps between two sizes. Polled every 2 ms for 500 ms after each key.
            var gliding: [String] = []
            await back(8); await pause(0.5)
            for c in "wha" {
                panel.debugKey(String(c), code: 0)
                var last = panel.debugDrawn.size, smallSteps = 0
                let k0 = DispatchTime.now().uptimeNanoseconds
                while Double(DispatchTime.now().uptimeNanoseconds - k0) / 1e6 < 500 {
                    let now = panel.debugDrawn.size
                    let d = max(abs(now.height - last.height), abs(now.width - last.width))
                    if d > 0 && d < 8 { smallSteps += 1 }
                    last = now
                    try? await Task.sleep(for: .milliseconds(2))
                }
                if smallSteps > 0 { gliding.append("\(c): \(smallSteps) intermediate sizes") }
            }
            check(gliding.isEmpty, "the panel changes size in whole steps, never gliding (gliding after: \(gliding))")
            // Long file names (the index holds names as long as a downloaded report's) keep one title line and one path line per row.
            // "saf" lists the five long "Saf…" names and Safari. "safe" lists four of them: in "Safari Bookmarks …" the nearest e is
            // 32 characters past "Saf", so two of the archive's video names, whose s, a, f and e sit closer together, rank above it.
            await back(8); await pause(0.5)
            for (q, long) in [("saf", 5), ("safe", 4)] {
                await type(q); await pause(0.8)
                let rows = panel.debugListWithBadges.filter { $0.hasPrefix("Saf") }.count
                check(rows >= long && panel.debugWrappedRows.isEmpty, "\(rows) rows for “\(q)” with long names each keep a single title line and path line: \(panel.debugWrappedRows)")
                await back(q.count); await pause(0.4)
            }
            // Selection and Tab land within a frame: the highlight must already sit at its final place 30 ms after the key.
            await back(8); await pause(0.5)
            await type("peri"); await pause(0.8)
            for (name, chars, code) in [("Down", "\u{F701}", UInt16(125)), ("Down", "\u{F701}", 125), ("Tab", "\t", 48)] {
                panel.debugKey(chars, code: code)
                try? await Task.sleep(for: .milliseconds(30))
                let early = panel.debugSelectionDrawn, earlyWin = panel.debugDrawn
                await pause(0.6)
                let settled = panel.debugSelectionDrawn, settledWin = panel.debugDrawn
                check(early != nil && early == settled && earlyWin == settledWin, "\(name) has settled 30 ms after the key (highlight \(String(describing: early)) vs \(String(describing: settled)))")
            }
            await back(8); await pause(0.5)
            // The window keeps one height as the number of results changes; a query with no result and the Action list included.
            var heights: [String: CGFloat] = [:]
            for q in ["s", "sa", "saf", "safari", "zzzzzzzz", "safari"] {
                await back(20); await type(q); await pause(0.6); heights[q + "#\(heights.count)"] = panel.debugDrawn.height
            }
            panel.debugKey("\t", code: 48); await pause(0.6); heights["action list"] = panel.debugDrawn.height
            let spread = (heights.values.max() ?? 0) - (heights.values.min() ?? 0)
            check(spread <= 1, "the window keeps one height across result counts and the action list (\(animated ? "animations on" : "animations off")): \(heights.sorted { $0.key < $1.key })")
            // Closing shrinks the face slightly (animated, full motion only) and leaves it full size for the next opening.
            panel.hide()
            var low: CGFloat = 1
            for _ in 0..<60 { low = min(low, panel.debugScale); try? await Task.sleep(for: .milliseconds(2)) }
            await pause(0.3)
            let shrinks = animated && !Motion.reduced
            check(shrinks ? low < 0.995 && low >= 0.959 : low == 1, "closing \(shrinks ? "shrinks the face to no less than 0.96" : "does not scale"): smallest scale seen \(low)")
            check(panel.debugScale == 1 && panel.debugAlpha == 1, "after closing the face is back at full size and opacity: scale \(panel.debugScale), alpha \(panel.debugAlpha)")
            if animated { panel.toggle(); await pause(0.1); panel.hide(); await pause(0.04); panel.toggle(); await pause(0.4)
                check(panel.debugScale == 1 && panel.debugAlpha == 1, "a reopen during the shrink returns the face to full size: scale \(panel.debugScale), alpha \(panel.debugAlpha)"); panel.hide(); await pause(0.4) }
            for size in PanelSize.allCases {
                panel.setScale(size.scale)
                panel.debugState(query: "saf")
                let t = panel.debugTile
                check(t.edge == size.tile && t.fits, "\(size.rawValue) tiles measure \(size.tile) pt and hold their content: \(t)")
            }
            panel.setScale(PanelSize.regular.scale)
            print(failed ? "DRIFT PROOF FAILED" : "DRIFT PROOF PASSED")
            exit(failed ? 1 : 0)
        }
    }
}
#endif
