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

            panel.captureScreen(to: dir + "/rows.png")
            print(failed == 0 ? "ROWS PROOF PASSED" : "ROWS PROOF FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
