#if PROOFS
import AppKit

extension AppDelegate {
    /// Space and ⌘Y open the system Quick Look panel for the selected file. Runs over scratch `QWERKY_DATA_DIR` and `QWERKY_INDEX_DIRS`; nothing is opened.
    func runQuickLookProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.3) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(30)) } }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.4) }
            @MainActor func fresh() async { panel.hide(); await pause(0.2); panel.toggle(); await pause(0.3) }

            panel.staysOpen = true
            guard let root = core.indexRoots.first else {
                check("an index folder is set", false)
                print("QUICKLOOK PROOF FAILED"); exit(1)
            }
            let folder = root + "/zzqlook"
            try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            for n in ["qlp-a.txt", "qlp-b.txt"] { FileManager.default.createFile(atPath: folder + "/" + n, contents: Data(n.utf8)) }
            _ = core.indexScan(root: root)
            for _ in 0..<40 where core.searchAll("zzqlook").isEmpty { await pause(0.2) }

            await fresh()
            await key(" ", 49)
            check("Space with an empty field and nothing selected does not open Quick Look", panel.debugQuickLookURL == nil)
            await type("zzqlook"); await pause(0.4)
            await key(" ", 49)
            check("Space while a query is being typed is a space in the query, not a preview", panel.debugQuickLookURL == nil)
            await fresh(); await type("zzqlook"); await pause(0.4)
            await key("y", 16, .command)
            check("⌘Y previews the selected folder", panel.debugQuickLookURL?.path == folder, "\(panel.debugQuickLookURL?.path ?? "nil")")
            await key("y", 16, .command)
            check("⌘Y again closes it and the launcher stays open", panel.debugQuickLookURL == nil && panel.isVisible)

            await key("\u{F703}", 124)
            await pause(0.4)
            await key(" ", 49)
            let first = panel.debugQuickLookURL
            check("Space inside a folder with an empty field previews its first file", first?.deletingLastPathComponent().path == folder && first?.lastPathComponent.hasPrefix("qlp-") == true, "\(first?.path ?? "nil")")
            check("the launcher is still open behind Quick Look", panel.isVisible)
            _ = panel.debugQuickLookArrow(125)
            await pause(0.3)
            let second = panel.debugQuickLookURL
            check("the Down arrow inside Quick Look moves the selection to the next file", second != nil && second != first, "\(first?.lastPathComponent ?? "nil") -> \(second?.lastPathComponent ?? "nil")")
            _ = panel.debugQuickLookArrow(126)
            await pause(0.3)
            check("the Up arrow moves back", panel.debugQuickLookURL == first)
            panel.hide()
            await pause(0.3)
            check("closing the launcher closes Quick Look", panel.debugQuickLookURL == nil)

            try? FileManager.default.removeItem(atPath: folder)
            print(failed == 0 ? "QUICKLOOK PROOF PASSED" : "QUICKLOOK PROOF FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
