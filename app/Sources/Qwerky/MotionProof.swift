#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-91 answers 2 to 4 (`--motion-proof <dir>`): the panel opens opaque from 92% in at most 340 ms, closes in 140 ms to 96%, the ring slides on Tab while the row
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
                var low: CGFloat = 1, lastOff = 0.0
                let t0 = Date()
                // A key pressed at once, while the panel is still opening, must reach the field.
                panel.debugKey("s", code: 1)
                for _ in 0..<200 {
                    let s = panel.debugScale
                    if first == nil { first = (s, panel.debugAlpha) }
                    low = min(low, s)
                    if abs(s - 1) >= 0.005 { lastOff = Date().timeIntervalSince(t0) }
                    try? await Task.sleep(for: .milliseconds(3))
                }
                check("\(tag)a key pressed while opening reaches the field", panel.debugSubject == "s", "\(panel.debugSubject)")
                panel.debugKey("\u{7f}", code: 51); await wait(0.1)
                if reduced {
                    check("\(tag)the panel fades in over 100 ms: transparent first, opaque after 150 ms", first?.alpha == 0 && panel.debugAlpha == 1, "\(String(describing: first))")
                    check("\(tag)the panel opens with no scale at all", low == 1, "lowest scale \(low)")
                } else {
                    check("the first frame is opaque", first?.alpha == 1, "\(String(describing: first))")
                    check("starts near 92% and no smaller", low >= 0.915 && low <= 0.96, "lowest scale \(low)")
                    check("is at full size, for good, within 340 ms", lastOff <= 0.36, "last off full size at \(lastOff) s")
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
                check(reduced ? "\(tag)the ring jumps to its place with no slide" : "the ring slides rather than jumping", moved && (reduced ? mid == after : (mid > before && mid < after)), "first seen \(mid) between \(before) and \(after)")
                panel.debugKey("\u{19}", code: 48, modifiers: .shift); await wait(0.4)

                panel.debugKey("\u{1B}", code: 53); await wait(0.1)
                await type("s"); await wait(0.5)
                let h1 = panel.debugListHeight
                // Three keys at once leave one result: the list gives up most of its height, over 240 ms or at once.
                for c in "afx" { panel.debugKey(String(c), code: 0) }
                var inFlight = Set<Int>()
                for _ in 0..<100 { inFlight.insert(Int(panel.debugListHeight)); try? await Task.sleep(for: .milliseconds(3)) }
                let h2 = panel.debugListHeight
                check("\(tag)the list shrinks with its rows (\(Int(h1)) → \(Int(h2)) pt)", h1 > h2 && h2 > 0, "\(h1) → \(h2)")
                let between = inFlight.filter { Double($0) > Double(h2) + 2 && Double($0) < Double(h1) - 2 }.count
                check(reduced ? "\(tag)the list changes height at once" : "the list glides to its height through values in between", reduced ? between == 0 : between >= 2, "\(inFlight.sorted())")
                panel.debugKey("\u{1B}", code: 53); await wait(0.2)

                panel.hide()
                var closeLow: CGFloat = 1, end = -1.0
                let c0 = Date()
                for _ in 0..<120 {
                    closeLow = min(closeLow, panel.debugScale)
                    if !panel.isVisible && end < 0 { end = Date().timeIntervalSince(c0) }
                    try? await Task.sleep(for: .milliseconds(3))
                }
                if reduced {
                    check("\(tag)closing does not scale", closeLow == 1, "lowest scale \(closeLow)")
                    check("\(tag)closing is a fade of about 100 ms", end >= 0.05 && end <= 0.2, "hidden after \(end) s")
                }
                else {
                    check("closes to 96% and no further", closeLow >= 0.955 && closeLow < 0.995, "lowest scale \(closeLow)")
                    check("is gone within 200 ms", end >= 0 && end <= 0.2, "hidden after \(end) s")
                }
                await wait(0.3)
            }
            Motion.forced = false

            // Modes keep their own colours, drawn on the chip, the ring and the selected row.
            panel.toggle(); await wait(0.5)
            func hex(_ c: NSColor?) -> String {
                guard let c = c?.usingColorSpace(.sRGB) else { return "none" }
                return String(format: "%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
            }
            let canvas = ["0A84FF", "30D158", "FF9F0A", "BF5AF2", "FF375F"]
            for (m, code) in zip(Mode.allCases, [18, 19, 20, 21, 23] as [UInt16]) {
                panel.debugKey(m.digit, code: code, modifiers: .command); await wait(0.3)
                let r = panel.debugRendered, want = canvas[Mode.allCases.firstIndex(of: m)!]
                check("⌘\(m.digit) shows \(m.title): chip dot, ring and row fill drawn in its colour", panel.debugMode == m && panel.debugChip?.text == m.title && hex(r.dot) == want && hex(r.ring) == want && hex(r.row) == hex(panel.debugExpectedRowFill), "dot \(hex(r.dot)) ring \(hex(r.ring)) row \(hex(r.row)), want \(want)")
            }
            panel.debugKey("1", code: 18, modifiers: .command); await wait(0.2)
            await type("s"); await wait(0.5)
            check("the query \"s\" lists at least three rows", panel.debugRows.count >= 3, "\(panel.debugRows.count)")
            let sel = panel.debugSelected
            for (k, code, flags) in [("6", UInt16(22), NSEvent.ModifierFlags.command), ("3", UInt16(20), [.command, .option])] {
                panel.debugKey(k, code: code, modifiers: flags); await wait(0.2)
                check("\(flags.contains(.option) ? "⌥⌘" : "⌘")\(k) picks no row and changes no mode", panel.debugSelected == sel && panel.debugMode == .search, "\(panel.debugSelected) \(panel.debugMode)")
            }

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
