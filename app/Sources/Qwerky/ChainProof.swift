#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-107 RICE #15 (`--chain-proof <dir>`): the comma collects items and the action runs on all of them, a proxy object (the Finder selection,
    /// stood in for) becomes its items, and an action that returns items (Go to parent folder, Get contents) hands them to the next action.
    /// Over scratch data and index folders, through the panel window's key dispatch; Finder, the pasteboard and opening files are replaced by recorders.
    func runChainProof(dir: String) {
        let fm = FileManager.default
        let root = core.indexRoots[0]
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func wait(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(40)) }; await wait(0.5) }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await wait(0.3) }
            @MainActor func comma() async { await key(",", 43) }
            @MainActor func tab() async { await key("\t", 48) }
            @MainActor func enter() async { await key("\r", 36) }
            @MainActor func esc() async { await key("\u{1b}", 53) }
            @MainActor func back() async { await key("\u{7F}", 51) }
            @MainActor func fresh() async { panel.hide(); await wait(0.4); panel.toggle(); await wait(0.5) }
            @MainActor func tile() -> String { panel.debugSubjectTileText.title }
            @MainActor func shot(_ n: String) { panel.captureScreen(to: "\(dir)/\(n).png") }

            let tag = String(UUID().uuidString.prefix(5)).lowercased()
            let folder = "\(root)/Orcamento\(tag)"
            let q1 = "\(root)/relatorio\(tag)q1.txt", q2 = "\(root)/relatorio\(tag)q2.txt"
            let plano = "\(folder)/plano\(tag).txt", notas = "\(folder)/notas\(tag).txt"
            try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for f in [q1, q2, plano, notas] { fm.createFile(atPath: f, contents: Data("x".utf8)) }
            let pb = NSPasteboard(name: NSPasteboard.Name("qwerky-chain-proof"))
            var opened: [String] = [], revealed: [[String]] = []
            panel.pasteboard = pb
            panel.openPath = { opened.append($0) }
            panel.revealPaths = { revealed.append($0) }
            panel.proxyResolver = ProxyResolver(finderSelection: { [q1, q2] }, finderFolder: { [folder] }, frontApp: { [] })
            panel.staysOpen = true
            panel.toggle(); await wait(2.5)

            // The Comma Trick: each comma holds the shown item and empties the field for the next.
            await fresh()
            await type("relatorio\(tag)q1")
            await comma()
            check("a comma holds the item and empties the field", panel.debugSubject.isEmpty && tile() == "1 item", "field=\(panel.debugSubject) tile=\(tile())")
            check("the list says what is held and how to undo", panel.debugList.contains { $0.hasPrefix("Holding 1 item · relatorio\(tag)q1.txt") }, "\(panel.debugList)")
            await type("relatorio\(tag)q2")
            check("the item under the cursor counts with the held one", tile() == "2 items", tile())
            shot("chain-1-two-items")
            await tab()
            let acts = panel.debugListWithBadges
            check("the Action tile lists what both items share, without the single-item actions", acts.contains("Open | ↵") && acts.contains("Show in Finder | ⌘↵") && acts.contains("Copy path | ⌘C") && acts.contains("Go to parent folder") && !acts.contains { $0.hasPrefix("Set alias") || $0.hasPrefix("Open with") || $0.hasPrefix("Get contents") }, "\(acts)")
            check("the actions are headed for the set", acts.first == "Actions for 2 items" && acts.contains("# These items"), "\(acts)")
            shot("chain-2-actions")

            // Each action runs on every item.
            await enter(); await wait(0.5)
            check("Open opens both files", opened == [q1, q2], "\(opened)")
            await fresh(); await type("relatorio\(tag)q1"); await comma(); await type("relatorio\(tag)q2"); await tab()
            for c in "show" { panel.debugKey(String(c), code: 0) }; await wait(0.3)
            await enter(); await wait(0.5)
            check("Show in Finder reveals both in one window", revealed == [[q1, q2]], "\(revealed)")
            await fresh(); await type("relatorio\(tag)q1"); await comma(); await type("relatorio\(tag)q2"); await tab()
            for c in "copy" { panel.debugKey(String(c), code: 0) }; await wait(0.3)
            await enter(); await wait(0.5)
            check("Copy path copies both paths, one per line", pb.string(forType: .string) == "\(q1)\n\(q2)", "\(pb.string(forType: .string) ?? "nil")")

            // Taking back and clearing.
            await fresh(); await type("relatorio\(tag)q1"); await comma(); await type("relatorio\(tag)q2"); await comma()
            check("two commas hold two items", tile() == "2 items" && panel.debugSubject.isEmpty, tile())
            await back()
            check("⌫ on the empty field takes back the last item", tile() == "1 item", tile())
            await esc()
            check("Esc clears the held items", panel.debugSummary.hasPrefix("panes=subject ") && !panel.debugList.contains { $0.hasPrefix("Holding") }, panel.debugSummary)
            await esc(); await fresh()
            await type("zzq\(tag)")
            await comma()
            check("a comma with nothing to hold is typed as a comma", panel.debugSubject == "zzq\(tag),", panel.debugSubject)

            // Moving the set to the Trash asks first, for both.
            await fresh(); await type("relatorio\(tag)q1"); await comma(); await type("relatorio\(tag)q2")
            await key("\u{7F}", 51, .command)
            check("⌘⌫ asks about both items", panel.debugConfirm?.title == "Move 2 items to the Trash?", "\(String(describing: panel.debugConfirm))")
            shot("chain-3-trash-strip")
            await esc()
            check("Esc keeps them", fm.fileExists(atPath: q1) && fm.fileExists(atPath: q2))

            // Proxy objects stand for what the Finder has selected.
            await fresh(); await type("finder sel"); await wait(0.5)
            check("typing “finder sel” finds the Finder Selection proxy, resolved to two items", panel.debugListWithBadges.contains("Finder Selection | Proxy object · 2 items"), "\(panel.debugListWithBadges)")
            check("the Subject tile shows the two items", tile() == "2 items", tile())
            shot("chain-4-proxy")
            await tab()
            for c in "copy" { panel.debugKey(String(c), code: 0) }; await wait(0.3)
            await enter(); await wait(0.5)
            check("Copy path on the proxy copies the selection's paths", pb.string(forType: .string) == "\(q1)\n\(q2)", "\(pb.string(forType: .string) ?? "nil")")

            // Action chaining: the folder proxy → Get contents → the two files → Copy path.
            await fresh(); await type("finder fol"); await tab()
            check("a folder offers Get contents", panel.debugListWithBadges.contains("Get contents"), "\(panel.debugListWithBadges)")
            for c in "get cont" { panel.debugKey(String(c), code: 0) }; await wait(0.3)
            await enter(); await wait(0.6)
            check("Get contents keeps the panel open with the folder's items as the Subject", tile() == "2 items" && panel.debugSubject.isEmpty && panel.debugList.contains { $0.contains("plano\(tag).txt") && $0.contains("notas\(tag).txt") }, "\(tile()) \(panel.debugList)")
            shot("chain-5-contents")
            await tab()
            for c in "copy" { panel.debugKey(String(c), code: 0) }; await wait(0.3)
            await enter(); await wait(0.5)
            check("the next action runs on what the first returned", Set((pb.string(forType: .string) ?? "").split(separator: "\n").map(String.init)) == Set([plano, notas]), "\(pb.string(forType: .string) ?? "nil")")

            // One item, one step up, then replaced by typing.
            await fresh(); await type("plano\(tag)"); await tab()
            for c in "parent" { panel.debugKey(String(c), code: 0) }; await wait(0.3)
            await enter(); await wait(0.6)
            check("Go to parent folder returns the folder", panel.debugList.contains { $0.hasPrefix("Holding 1 item · Orcamento\(tag)") }, "\(panel.debugList)")
            await type("relatorio\(tag)q1")
            check("typing replaces a returned item instead of adding to it", tile() == "relatorio\(tag)q1.txt", tile())

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            try? fm.removeItem(atPath: folder)
            for f in [q1, q2] { try? fm.removeItem(atPath: f) }
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
