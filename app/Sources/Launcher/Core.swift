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
    /// A Text-mode answer: `name` is the answer, `subtitle` says what it was worked out from, `copy` is what Copy and Paste use.
    var isText: Bool { reason == "text" }
    /// A Clipboard-mode row: `copy` is the whole text and `path` repeats it, so a row can be found again by `keeping` after a pin.
    var isClip: Bool { reason == "clip" }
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

    struct Info: Decodable, Sendable {
        let name: String
        let version: String
        let permissions: [String]
        /// "built-in" or the plugin's folder name.
        let origin: String
        let off: Bool
    }
    struct Listing: Decodable, Sendable {
        let call_ms: Int
        let memory_mb: Int
        let plugins: [Info]
    }

    var list: Listing { (try? JSONDecoder().decode(Listing.self, from: json(lp_list(handle)))) ?? Listing(call_ms: 0, memory_mb: 0, plugins: []) }

    /// A plugin folder's name, version and permissions, or the reason it cannot be used.
    static func inspect(_ dir: String) -> Result<(name: String, version: String, permissions: [String]), PluginError> {
        guard let p = lp_inspect(dir) else { return .failure(PluginError(message: "Could not read the folder.")) }
        defer { lc_free(p) }
        let o = (try? JSONSerialization.jsonObject(with: Data(String(cString: p).utf8))) as? [String: Any] ?? [:]
        if let e = o["error"] as? String { return .failure(PluginError(message: e)) }
        return .success((o["name"] as? String ?? "", o["version"] as? String ?? "", o["permissions"] as? [String] ?? []))
    }

    /// Loads the plugins again from their folder.
    func reload() { lp_reload(handle) }

    /// Sets the plugin names switched off by the user in Settings > Plugins.
    func setDisabled(_ names: [String]) {
        let json = (try? JSONEncoder().encode(names)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        lp_set_disabled(handle, json)
    }
}

struct PluginError: Error { let message: String }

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

    /// Reads only the folders in `changed` (under `root`) again, as one update, on the calling thread.
    @discardableResult func indexRescan(root: String, changed: [String]) -> Int {
        let json = (try? JSONEncoder().encode(changed)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return Int(lc_index_rescan(handle, root, json))
    }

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

    struct Learning: Decodable, Sendable {
        let abbreviations: Int
        let launches: Int
        /// Abbreviation, item path and times chosen, most used first.
        let top: [Row]
        struct Row: Decodable, Sendable {
            let abbreviation: String, path: String, times: Int
            init(from d: Decoder) throws {
                var c = try d.unkeyedContainer()
                abbreviation = try c.decode(String.self); path = try c.decode(String.self); times = try c.decode(Int.self)
            }
        }
    }

    func learning(top: Int = 8) -> Learning {
        guard let p = lc_learning_stats(handle, top) else { return Learning(abbreviations: 0, launches: 0, top: []) }
        defer { lc_free(p) }
        return (try? JSONDecoder().decode(Learning.self, from: Data(String(cString: p).utf8))) ?? Learning(abbreviations: 0, launches: 0, top: [])
    }

    func setLearning(_ on: Bool) { lc_set_learning(handle, on) }
    /// Drops what is older than `days`; nil keeps everything.
    func prune(days: Int?) { lc_prune(handle, UInt32(days ?? 0)) }
    /// What was learned about one item (its abbreviations and count); its aliases stay.
    func forgetItem(_ path: String) { lc_forget_item(handle, path) }
    func forgetAbbreviation(_ a: String) { lc_forget_abbreviation(handle, a) }
    /// Abbreviations and counts only; aliases stay.
    func forgetLearning() { lc_forget_learning(handle) }

    /// Alias and the path it opens, sorted by alias.
    var aliases: [(alias: String, path: String)] {
        guard let p = lc_aliases(handle) else { return [] }
        defer { lc_free(p) }
        let rows = (try? JSONDecoder().decode([[String]].self, from: Data(String(cString: p).utf8))) ?? []
        return rows.compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
    }
    func removeAlias(_ a: String) { lc_remove_alias(handle, a) }

    /// Replaces the indexed folders; nil goes back to the defaults.
    func setIndexRoots(_ roots: [String]?) {
        let json = roots.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        lc_set_index_roots(json)
    }
    func dropIndexRoot(_ root: String) { lc_index_drop(handle, root) }
    func setSkipHidden(_ skip: Bool) { lc_set_skip_hidden(skip) }

    func learn(_ query: String, path: String) { lc_learn(handle, query, path) }
    func uses(_ query: String, path: String) -> Int { Int(lc_uses(handle, query, path)) }
    func setAlias(_ alias: String, path: String) { lc_set_alias(handle, alias, path) }
    func forget() { lc_forget(handle) }
    @discardableResult func rescan() -> Int { Int(lc_rescan(handle)) }
}

/// Keeps the file-name index current. FSEvents names the folders that changed; only those are read again (`request(root:changed:)`).
/// Each chosen folder has a queue of its own, so a busy one never holds back another, and changes that arrive during a read are read together afterwards.
final class IndexRefresher: @unchecked Sendable {
    private let core: Core
    private let lock = NSLock()
    private var queues: [String: DispatchQueue] = [:]
    /// For each chosen folder, the changed folders to read again; `.some(nil)` means all of it.
    private var pending: [String: Set<String>?] = [:]
    private var scheduled = Set<String>()
    private var active = Set<String>()
    private let onDone: @Sendable () -> Void

    /// True while any root is queued or currently scanning.
    var isBusy: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !scheduled.isEmpty || !active.isEmpty || !pending.isEmpty
    }

    init(core: Core, onDone: @escaping @Sendable () -> Void) {
        self.core = core
        self.onDone = onDone
    }

    /// `changed` nil reads the whole folder (launch, Rebuild, or FSEvents losing track of what changed).
    func request(root: String, changed: [String]? = nil) {
        lock.lock()
        if let changed, let had = pending[root] {
            if let had { pending[root] = had.union(changed) }
        } else if let changed {
            pending[root] = Set(changed)
        } else {
            pending[root] = .some(nil)
        }
        let start = scheduled.insert(root).inserted
        let queue = queues[root] ?? DispatchQueue(label: "launcher.index." + root, qos: .utility)
        queues[root] = queue
        lock.unlock()
        if start { queue.async { self.drain(root) } }
    }

    private func drain(_ root: String) {
        lock.lock()
        let work = pending.removeValue(forKey: root) ?? nil
        scheduled.remove(root)
        active.insert(root)
        lock.unlock()
        if let changed = work {
            core.indexRescan(root: root, changed: changed.sorted())
        } else {
            core.indexScan(root: root)
        }
        lock.lock()
        active.remove(root)
        lock.unlock()
        onDone()
    }
}
