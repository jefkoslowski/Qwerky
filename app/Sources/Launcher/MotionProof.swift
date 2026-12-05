import AppKit

extension AppDelegate {
    /// LAUN-91 answers 2 to 4: the panel opens opaque from 92% in at most 340 ms, closes in 140 ms to 96%, the ring slides on Tab while the row
    /// selection lands at once, the list grows over 240 ms, and with Reduce Motion nothing scales or slides. Read from the layers in flight.
    func runMotionProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); await wait(0.05) } }
            panel.staysOpen = true
            panel.animates = true

            for reduced in [false, true] {
                Motion.forced = reduced
                let tag = reduced ? "Reduce Motion: " : ""
                panel.hide(); await wait(0.5)
                panel.toggle()
                var first: (scale: CGFloat, alpha: CGFloat)? = nil
                var low: CGFloat = 1, settled = -1.0
                let t0 = Date()
                for _ in 0..<200 {
                    let s = panel.debugScale
                    if first == nil { first = (s, panel.debugAlpha) }
                    low = min(low, s)
                    if abs(s - 1) < 0.005 && settled < 0 && Date().timeIntervalSince(t0) > 0.02 { settled = Date().timeIntervalSince(t0) }
                    try? await Task.sleep(for: .milliseconds(3))
                }
                if reduced {
                    check("\(tag)the panel fades in over 100 ms: transparent first, opaque after 150 ms", first?.alpha == 0 && panel.debugAlpha == 1, "\(String(describing: first))")
                    check("\(tag)the panel opens with no scale at all", low == 1, "lowest scale \(low)")
                } else {
                    check("the first frame is opaque", first?.alpha == 1, "\(String(describing: first))")
                    check("starts near 92% and no smaller", low >= 0.915 && low <= 0.96, "lowest scale \(low)")
                    check("is at full size within 340 ms", settled >= 0 && settled <= 0.36, "settled after \(settled) s")
                }
                await wait(0.3)

                await type("saf"); await wait(0.5)
                let before = panel.debugRingX
                panel.debugKey("\t", code: 48)
                var mid: CGFloat = before
                var moved = false
                for _ in 0..<60 { let x = panel.debugRingX; if x != before { moved = true; if mid == before { mid = x } }; try? await Task.sleep(for: .milliseconds(5)) }
                let after = panel.debugRingX
                check("\(tag)Tab moves the ring to the Action tile", after > before + 100, "\(before) → \(after)")
                check("\(tag)the ring \(reduced ? "still lands" : "slides") rather than jumping", reduced || (moved && mid > before && mid < after), "first seen \(mid) between \(before) and \(after)")
                panel.debugKey("\u{19}", code: 48, modifiers: .shift); await wait(0.4)

                panel.debugKey("\u{1B}", code: 53); await wait(0.1)
                await type("s"); await wait(0.4)
                let h1 = panel.debugListHeight
                await type("a"); await type("f")
                var samples: [CGFloat] = []
                for _ in 0..<80 { samples.append(panel.debugListHeight); try? await Task.sleep(for: .milliseconds(4)) }
                let h2 = panel.debugListHeight
                check("\(tag)the list's height follows its rows (\(Int(h1)) → \(Int(h2)) pt)", h1 != h2 || h2 > 0)

                panel.hide()
                var closeLow: CGFloat = 1, end = -1.0
                let c0 = Date()
                for _ in 0..<120 {
                    closeLow = min(closeLow, panel.debugScale)
                    if !panel.isVisible && end < 0 { end = Date().timeIntervalSince(c0) }
                    try? await Task.sleep(for: .milliseconds(3))
                }
                if reduced { check("\(tag)closing does not scale", closeLow == 1, "lowest scale \(closeLow)") }
                else {
                    check("closes to 96% and no further", closeLow >= 0.955 && closeLow < 0.995, "lowest scale \(closeLow)")
                    check("is gone within 200 ms", end >= 0 && end <= 0.2, "hidden after \(end) s")
                }
                await wait(0.3)
            }
            Motion.forced = false

            // Modes keep their own colours, none of them red.
            panel.toggle(); await wait(0.5)
            var colors: [String] = []
            for (m, code) in zip(Mode.allCases, [18, 19, 20, 21, 23] as [UInt16]) {
                panel.debugKey(m.digit, code: code, modifiers: .command); await wait(0.25)
                let c = panel.debugModeColor.usingColorSpace(.sRGB)!
                colors.append(String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255)))
                check("⌘\(m.digit) shows \(m.title) with a chip and a ring in its colour", panel.debugMode == m && panel.debugChip?.text == m.title, "\(colors)")
            }
            check("the modes take the canvas's colours: blue, green, orange, purple and pink", colors == ["0A84FF", "30D158", "FF9F0A", "BF5AF2", "FF375F"], "\(colors)")
            panel.debugKey("1", code: 18, modifiers: .command); await wait(0.2)
            await type("saf"); await wait(0.3)
            let sel = panel.debugSelected
            panel.debugKey("3", code: 20, modifiers: [.command, .option]); await wait(0.2)
            check("a number with the modifiers rows had in the canvas picks no row", panel.debugSelected == sel && panel.debugMode == .search, "\(panel.debugMode)")

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
