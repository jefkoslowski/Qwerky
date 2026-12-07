#if PROOFS
import AppKit

extension AppDelegate {
    /// Two launches over scratch folders (see scripts/index-cache-proof.sh), with the folder edited in between while the app is not running.
    /// "first" has no saved index: it reads the folder in full and saves the result. "second" must have the names from the saved copy, read no folder in full,
    /// and learn from the replayed change events that a file was added and a folder removed.
    func runIndexCacheProof(phase: String) {
        guard let refresher else { print("INDEX CACHE PROOF FAILED: no refresher"); exit(1) }
        let core = self.core
        let dataDir = self.dataDir
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func finds(_ q: String) -> Bool { !core.searchAll(q).filter { $0.kind != "app" }.isEmpty }
            @MainActor func wait(_ what: String, seconds: Double = 15, _ cond: () -> Bool) async -> Bool {
                let t0 = Date()
                while Date().timeIntervalSince(t0) < seconds { if cond() { return true }; try? await Task.sleep(for: .milliseconds(50)) }
                return false
            }
            let saved = (try? FileManager.default.contentsOfDirectory(atPath: dataDir + "/index")) ?? []
            if phase == "first" {
                check("the folder is read in full and its names found", await wait("read") { finds("foto-praia") })
                check("the index is saved after the read", await wait("saved") { ((try? FileManager.default.contentsOfDirectory(atPath: dataDir + "/index")) ?? []).contains { $0.hasSuffix(".bin") } })
            } else {
                check("a saved index exists", saved.contains { $0.hasSuffix(".bin") }, "\(saved)")
                let names = core.indexStatus.map(\.files).reduce(0, +)
                check("the saved names are in the index at start, with no read of the folder yet in the app's own queue", names > 0 && finds("relatorio-anual") && refresher.fullReadCount == 0, "names=\(names) full reads=\(refresher.fullReadCount)")
                check("the file deleted while the app was closed is replayed away", await wait("gone") { !finds("foto-praia") })
                check("the file added while the app was closed is replayed in", await wait("new") { finds("novo-contrato") })
                check("the other names are still there", finds("relatorio-anual"))
                check("no folder was read in full", refresher.fullReadCount == 0, "full reads=\(refresher.fullReadCount)")
            }
            print(failed == 0 ? "INDEX CACHE PROOF PASSED (\(phase))" : "INDEX CACHE PROOF FAILED (\(phase))")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
