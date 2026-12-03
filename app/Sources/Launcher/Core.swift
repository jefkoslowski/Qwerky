import CCore
import Foundation

struct Hit: Decodable, Sendable {
    let name: String
    let path: String
    let score: Double
    let reason: String
    /// Plugin results only: "plugin · subtitle", drawn as a badge beside the title, and the text to copy when chosen.
    var subtitle: String? = nil
    var copy: String? = nil
    /// "app", "file" or "folder"; absent on plugin results.
    var kind: String? = nil

    var isPlugin: Bool { reason == "plugin" }
    var isFolder: Bool { kind == "folder" }
}

private struct PluginHit: Decodable {
    let plugin: String
    let title: String
    let subtitle: String
    let copy: String?
}

struct PluginAnswer: Sendable {
    let hits: [Hit]
    let warnings: [String]
}

/// Luau plugins, behind a lock of their own so a slow plugin never holds up `Core.search`.
final class Plugins: @unchecked Sendable {
    private let handle: OpaquePointer

    init(userDir: String) {
        handle = lp_new(userDir)!
    }

    private func json(_ p: UnsafeMutablePointer<CChar>?) -> Data {
        guard let p else { return Data() }
        defer { lc_free(p) }
        return Data(String(cString: p).utf8)
    }

    func search(_ query: String) -> PluginAnswer {
        struct Answer: Decodable { let hits: [PluginHit]; let warnings: [String] }
        guard let a = try? JSONDecoder().decode(Answer.self, from: json(lp_search(handle, query))) else { return PluginAnswer(hits: [], warnings: []) }
        let hits = a.hits.map { Hit(name: $0.title, path: "", score: 0, reason: "plugin", subtitle: $0.subtitle.isEmpty ? $0.plugin : "\($0.plugin) · \($0.subtitle)", copy: $0.copy) }
        return PluginAnswer(hits: hits, warnings: a.warnings)
    }

    var warnings: [String] { (try? JSONDecoder().decode([String].self, from: json(lp_warnings(handle)))) ?? [] }
}

/// Thin wrapper over the Rust core; the core serialises access with its own lock.
final class Core: @unchecked Sendable {
    private let handle: OpaquePointer

    init(storePath: String) {
        handle = lc_new(storePath)!
    }

    /// Apps only, instant.
    func search(_ query: String, limit: Int = 6) -> [Hit] {
        decode(lc_search(handle, query, limit))
    }

    /// Apps, files and folders ranked together; reads the file index, so keep it off the main thread while typing.
    func searchAll(_ query: String, limit: Int = 6) -> [Hit] {
        decode(lc_search_all(handle, query, limit))
    }

    private func decode(_ p: UnsafeMutablePointer<CChar>?) -> [Hit] {
        guard let p else { return [] }
        defer { lc_free(p) }
        return (try? JSONDecoder().decode([Hit].self, from: Data(String(cString: p).utf8))) ?? []
    }

    /// Set when the learned-data file could not be read at start; it was kept aside, not erased.
    var warning: String? {
        guard let p = lc_warning(handle) else { return nil }
        defer { lc_free(p) }
        let s = String(cString: p)
        return s.isEmpty ? nil : s
    }

    /// The theme warning and the learned-data warning, joined for the panel's warning line.
    func warningLine(theme: String?) -> String? {
        let parts = [theme, warning].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Names under the chosen folders, read on the calling thread; nil rescans all of them. Returns how many names are indexed.
    @discardableResult func indexScan(root: String? = nil) -> Int { Int(lc_index_scan(handle, root)) }

    var indexRoots: [String] {
        guard let p = lc_index_roots() else { return [] }
        defer { lc_free(p) }
        return (try? JSONDecoder().decode([String].self, from: Data(String(cString: p).utf8))) ?? []
    }

    struct Folder: Decodable, Sendable {
        let path: String
        let files: Int
        /// "ok", "denied" or "missing"
        let access: String
    }

    var indexStatus: [Folder] {
        guard let p = lc_index_status(handle) else { return [] }
        defer { lc_free(p) }
        return (try? JSONDecoder().decode([Folder].self, from: Data(String(cString: p).utf8))) ?? []
    }

    /// Reads the folder's children for `browse`; slow on a big folder, so call it off the main thread.
    func browseRead(_ dir: String) { lc_browse_read(dir) }

    /// The children read by `browseRead` for `dir`, narrowed by `query`, in memory.
    func browse(_ dir: String, query: String, limit: Int = 60) -> [Hit] {
        guard let p = lc_browse(dir, query, limit) else { return [] }
        defer { lc_free(p) }
        return (try? JSONDecoder().decode([Hit].self, from: Data(String(cString: p).utf8))) ?? []
    }

    func learn(_ query: String, path: String) { lc_learn(handle, query, path) }
    func uses(_ query: String, path: String) -> Int { Int(lc_uses(handle, query, path)) }
    func setAlias(_ alias: String, path: String) { lc_set_alias(handle, alias, path) }
    func forget() { lc_forget(handle) }
    @discardableResult func rescan() -> Int { Int(lc_rescan(handle)) }
}

/// Keeps the file-name index current. FSEvents calls `request`; changes in one folder are read again on a queue of their own,
/// at most once at a time, and a busy scan holds back the next one for four times its length so a long download cannot keep the disk busy.
final class IndexRefresher: @unchecked Sendable {
    private let core: Core
    private let queue = DispatchQueue(label: "launcher.index", qos: .utility)
    private let lock = NSLock()
    private var pending = Set<String>()
    private var scheduled = false
    private var caused = false
    private let onDone: @Sendable () -> Void

    init(core: Core, onDone: @escaping @Sendable () -> Void) {
        self.core = core
        self.onDone = onDone
    }

    /// `afterChange` is false for the first read of a launch or a Rebuild, which no file change caused.
    func request(root: String, afterChange: Bool = true) {
        lock.lock()
        pending.insert(root)
        caused = caused || afterChange
        let start = !scheduled
        scheduled = true
        lock.unlock()
        if start { queue.async { self.drain() } }
    }

    private func drain() {
        lock.lock()
        let roots = pending
        pending = []
        scheduled = false
        let isInitial = !caused
        caused = false
        lock.unlock()
        let t0 = DispatchTime.now().uptimeNanoseconds
        for r in roots.sorted() { core.indexScan(root: r) }
        onDone()
        // Only a read a change caused holds the next one back; the first read of a launch or Rebuild includes waiting on a permission prompt.
        guard !isInitial else { return }
        let took = Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e9
        Thread.sleep(forTimeInterval: took * 4)
    }
}
