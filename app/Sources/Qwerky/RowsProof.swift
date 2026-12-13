#if PROOFS
import AppKit

extension AppDelegate {
    /// Result rows are reused between refreshes and icons load in the background into a bounded cache.
    /// Runs over scratch `QWERKY_DATA_DIR` and `QWERKY_INDEX_DIRS`; nothing is opened.
    func runRowsProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.3) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) } }
            @MainActor func fresh() async { panel.hide(); await pause(0.2); panel.toggle(); await pause(0.3) }

            // The cache on its own: a slow render never blocks the caller, and the cache holds at most its limit.
            let slow = IconCache(limit: 5)
            var arrived = Set<String>()
            slow.onLoaded = { arrived.formUnion($0) }
            let started = Date()
            let first = slow.icon("slow") { usleep(300_000); return IconCache.small(NSWorkspace.shared.icon(for: .folder)) }
            let asked = Date().timeIntervalSince(started)
            check("an icon that is not cached comes back at once as the blank placeholder", first === IconCache.placeholder && asked < 0.1, "\(asked)s")
            check("and its render has not finished yet", slow.image("slow") == nil)
            await pause(0.7)
            check("the render lands in the cache and onLoaded names its key", slow.image("slow") != nil && arrived == ["slow"], "\(arrived)")
            check("a second ask returns the cached icon without a render", slow.icon("slow") { nil } === slow.image("slow") && slow.renders == 1, "\(slow.renders)")
            let keys = (0..<40).map { "bound-\($0)" }
            for k in keys { _ = slow.icon(k) { IconCache.small(NSWorkspace.shared.icon(for: .folder)) } }
            await pause(1.5)
            let kept = keys.filter { slow.image($0) != nil }.count
            check("40 icons asked of a cache limited to 5 leave at most 5 in it", slow.renders == 41 && kept <= 5, "renders=\(slow.renders) kept=\(kept)")

            guard let root = core.indexRoots.first else {
                check("an index folder is set", false)
                print("ROWS PROOF FAILED"); exit(1)
            }
            // Three kinds of rows: .txt and .pdf files and a folder, so rows differ in icon but not in structure.
            for n in 0..<6 { FileManager.default.createFile(atPath: root + "/rowp-\(n).\(n % 2 == 0 ? "txt" : "pdf")", contents: Data("x".utf8)) }
            try? FileManager.default.createDirectory(atPath: root + "/rowp-dir", withIntermediateDirectories: true)
            _ = core.indexScan(root: root)
            for _ in 0..<40 where core.searchAll("rowp-").count < 7 { await pause(0.2) }

            await fresh(); await type("rowp-"); await pause(0.8)
            let one = panel.debugRowViews
            check("the query lists its rows", one.count >= 4, "\(one.map(\.title))")
            check("every row has its real icon by now, not the placeholder", one.allSatisfy { $0.icon != nil && $0.icon !== IconCache.placeholder }, "\(one.map { $0.icon === IconCache.placeholder })")
            check("rows of one file type share a cached picture", Set(one.filter { $0.title.hasSuffix(".txt") }.compactMap { $0.icon.map(ObjectIdentifier.init) }).count == 1)
            check("the typed letters are underlined in each title", one.allSatisfy { $0.underlined })

            let spoken = panel.debugRowsSpoken
            check("a screen reader hears each row by its title and kind", spoken.count == one.count && zip(spoken, one).allSatisfy { $0.label.hasPrefix($1.title) && $0.label.count > $1.title.count && $0.role == .row }, "\(spoken.map(\.label))")
            check("it hears exactly one row as selected, the one drawn selected", spoken.filter(\.selected).count == 1 && panel.debugRowStyles.map(\.selected) == spoken.map(\.selected), "\(spoken.map(\.selected))")
            panel.debugKey("\u{F701}", code: 125); await pause(0.3)
            let moved = panel.debugRowsSpoken
            check("moving the selection moves what it hears as selected", moved.firstIndex(where: \.selected) == (spoken.firstIndex(where: \.selected) ?? -1) + 1, "\(spoken.map(\.selected)) -> \(moved.map(\.selected))")
            panel.debugKey("\u{F700}", code: 126); await pause(0.3)

            let built = RowView.built
            let renders = panel.icons.renders
            for _ in 0..<5 { panel.debugKey("\u{7f}", code: 51); await pause(0.05); await type("-"); await pause(0.15) }
            await pause(0.4)
            let two = panel.debugRowViews
            check("retyping the same query builds no new row view", RowView.built == built, "built \(built) -> \(RowView.built)")
            check("and asks the system for no new icon", panel.icons.renders == renders, "renders \(renders) -> \(panel.icons.renders)")
            check("the same rows come back with the same titles", two.map(\.title) == one.map(\.title), "\(two.map(\.title)) vs \(one.map(\.title))")
            check("and the same icons", zip(one, two).allSatisfy { $0.icon === $1.icon })
            check("the rows are the same view objects as before", Set(two.map(\.id)) == Set(one.map(\.id)))

            panel.debugKey("", code: 125); await pause(0.3)
            check("moving the selection reuses rows too", RowView.built == built, "built \(built) -> \(RowView.built)")

            await type("1"); await pause(0.4)
            let narrowed = panel.debugRowViews
            check("a narrower query shows fewer rows, reusing the same views", narrowed.count < one.count && narrowed.allSatisfy { $0.title.contains("1") } && RowView.built == built, "\(narrowed.map(\.title)) built \(built) -> \(RowView.built)")
            check("the recycled titles still underline what was typed", narrowed.allSatisfy { $0.underlined })

            // A theme change with rows on screen: those rows and the spare ones were built in the old theme's font and colours, and a recycled
            // row only gets new text and a new icon, so none of them may come back. Retro Phosphor changes the font and Daylight turns the ink dark.
            panel.debugKey("\u{7f}", code: 51); await pause(0.4)
            @MainActor func misdrawn(_ t: Theme) -> [String] {
                let glass = t.material == "glass"
                let font = t.font()
                func differs(_ a: NSColor?, _ b: NSColor) -> Bool {
                    guard let a = a?.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return true }
                    return abs(a.redComponent - b.redComponent) > 0.01 || abs(a.greenComponent - b.greenComponent) > 0.01
                        || abs(a.blueComponent - b.blueComponent) > 0.01 || abs(a.alphaComponent - b.alphaComponent) > 0.01
                }
                var out: [String] = []
                for r in panel.debugRowStyles {
                    let ink = r.selected ? (glass ? NSColor.white : t.selection.text) : t.text
                    let second = r.selected ? (glass ? NSColor.white.withAlphaComponent(RowView.selectedSecondaryAlpha) : t.selection.secondary) : t.secondary
                    if r.font?.fontName != font.fontName || r.font?.pointSize != font.pointSize { out.append("\(r.title): font \(r.font?.fontName ?? "none") \(r.font?.pointSize ?? 0)") }
                    if differs(r.ink, ink) { out.append("\(r.title): title ink \(r.ink.map(String.init(describing:)) ?? "none")") }
                    if r.secondaryInk != nil && differs(r.secondaryInk, second) { out.append("\(r.title): second line ink \(r.secondaryInk.map(String.init(describing:)) ?? "none")") }
                }
                return out
            }
            for id in ["retro-phosphor", "daylight"] {
                let shown = panel.debugRowViews.count
                panel.apply(themes.load(id).theme); await pause(0.4)
                let t = panel.theme
                let rows = panel.debugRowStyles
                check("\(id): the query still lists its rows after the theme change", rows.count == shown && rows.count >= 4, "\(rows.count) rows, \(shown) before")
                check("\(id): one row is selected", rows.filter(\.selected).count == 1, "\(rows.map(\.selected))")
                let wrong = misdrawn(t)
                check("\(id): every row has the theme's font, title ink and second line ink", wrong.isEmpty, wrong.joined(separator: "; "))
                let afterChange = RowView.built
                for _ in 0..<3 { panel.debugKey("\u{7f}", code: 51); await pause(0.05); await type("-"); await pause(0.15) }
                panel.debugKey("", code: 125); await pause(0.3)
                check("\(id): typing after the change reuses the rows built for it", RowView.built == afterChange, "built \(afterChange) -> \(RowView.built)")
                let still = misdrawn(t)
                check("\(id): and they keep the theme's font and inks", still.isEmpty, still.joined(separator: "; "))
                panel.captureScreen(to: dir + "/rows-\(id).png")
            }

            panel.captureScreen(to: dir + "/rows.png")
            print(failed == 0 ? "ROWS PROOF PASSED" : "ROWS PROOF FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
