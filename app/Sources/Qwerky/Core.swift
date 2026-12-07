import CCore
import Foundation

struct Hit: Sendable {
    let name: String
    let path: String
    let score: Double
    let reason: String
    /// Plugin results only: "plugin · subtitle", drawn as a badge beside the title, and the text to copy when chosen.
    var subtitle: String? = nil
    var copy: String? = nil
    /// "app", "file" or "folder"; absent on plugin results.
    var kind: String? = nil
    /// Positions (Unicode scalars) of `name` the query matched; absent or empty for alias, learned and non-search rows.
    var indices: [Int]? = nil

    init(name: String, path: String, score: Double, reason: String, subtitle: String? = nil, copy: String? = nil, kind: String? = nil, indices: [Int]? = nil) {
        self.name = name; self.path = path; self.score = score; self.reason = reason
        self.subtitle = subtitle; self.copy = copy; self.kind = kind; self.indices = indices
    }

    init(_ w: Wire.Hit) {
        self.init(name: w.name, path: w.path, score: w.score, reason: w.reason, kind: w.kind, indices: w.indices)
    }

    var isPlugin: Bool { reason == "plugin" }
    var isFolder: Bool { kind == "folder" }
    /// A Text-mode answer: `name` is the answer, `subtitle` says what it was worked out from, `copy` is what Copy and Paste use.
    var isText: Bool { reason == "text" }
    /// A Clipboard-mode row: `copy` is the whole text and `path` repeats it, so a row can be found again by `keeping` after a pin.
    var isClip: Bool { reason == "clip" }
}

/// The edge between Swift and the Rust core. Strings come back as JSON typed by `Wire` (generated from the Rust types);
/// a Rust panic is caught on the Rust side, so here it only has to be read and logged.
enum CoreBoundary {
    /// Decodes and releases a string returned by the core; nil when there was none or it is not the expected shape.
    static func decode<T: Decodable>(_ p: UnsafeMutablePointer<CChar>?, as type: T.Type = T.self) -> T? {
        guard let p else { return nil }
        defer { lc_free(p) }
        do {
            return try JSONDecoder().decode(T.self, from: Data(String(cString: p).utf8))
        } catch {
            Log.shared.error("The core returned JSON this app cannot read as \(T.self): \(error)")
            return nil
        }
    }

    /// Text for a core argument that is a list or an optional list; the core reads it as JSON.
    static func json<T: Encodable>(_ value: T, empty: String) -> String {
        (try? JSONEncoder().encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? empty
    }

    /// Runs a core call and logs any panic the core caught while it ran. The call already returned its safe fallback.
    @discardableResult static func run<T>(_ call: () -> T) -> T {
        let result = call()
        if let p = lc_take_panic() {
            defer { lc_free(p) }
            let message = String(cString: p)
            if !message.isEmpty { Log.shared.error("Core panic caught at the boundary: \(message)") }
        }
        return result
    }
}

struct PluginAnswer: Sendable {
    let hits: [Hit]
    let warnings: [String]
}

/// Luau plugins, behind a lock of their own so a slow plugin never holds up `Core.search`.
final class Plugins: @unchecked Sendable {
    /// Nil only when the core could not build a host at all; every call then answers empty, as the core does for a null handle.
    private let handle: OpaquePointer?

    init(userDir: String) {
        handle = CoreBoundary.run { lp_new(userDir) }
    }

    func search(_ query: String) -> PluginAnswer {
        guard let a = CoreBoundary.decode(CoreBoundary.run { lp_search(handle, query) }, as: Wire.PluginResults.self) else { return PluginAnswer(hits: [], warnings: []) }
        let hits = a.hits.map { Hit(name: $0.title, path: "", score: 0, reason: "plugin", subtitle: $0.subtitle.isEmpty ? $0.plugin : "\($0.plugin) · \($0.subtitle)", copy: $0.copy) }
        return PluginAnswer(hits: hits, warnings: a.warnings)
    }

    var warnings: [String] { CoreBoundary.decode(CoreBoundary.run { lp_warnings(handle) }, as: [String].self) ?? [] }

    typealias Info = Wire.PluginInfo
    typealias Listing = Wire.PluginList

    var list: Listing { CoreBoundary.decode(CoreBoundary.run { lp_list(handle) }) ?? Listing(callMs: 0, memoryMb: 0, plugins: []) }

    /// A plugin folder's name, version and permissions, or the reason it cannot be used.
    static func inspect(_ dir: String) -> Result<(name: String, version: String, permissions: [String]), PluginError> {
        guard let r = CoreBoundary.decode(CoreBoundary.run { lp_inspect(dir) }, as: Wire.PluginInspection.self) else { return .failure(PluginError(message: "Could not read the folder.")) }
        if let e = r.error { return .failure(PluginError(message: e)) }
        return .success((r.name, r.version, r.permissions))
    }

    /// Loads the plugins again from their folder.
    func reload() { CoreBoundary.run { lp_reload(handle) } }

    /// Sets the plugin names switched off by the user in Settings > Plugins.
    func setDisabled(_ names: [String]) {
        CoreBoundary.run { lp_set_disabled(handle, CoreBoundary.json(names, empty: "[]")) }
    }
}

struct PluginError: Error { let message: String }

/// Thin wrapper over the Rust core; the core serialises access with its own lock.
final class Core: @unchecked Sendable {
    /// Nil only when the core could not build an engine at all; every call then answers empty, as the core does for a null handle.
    private let handle: OpaquePointer?

    init(storePath: String) {
        handle = CoreBoundary.run { lc_new(storePath) }
    }

    /// Apps only, instant.
    func search(_ query: String, limit: Int = 6) -> [Hit] {
        hits(CoreBoundary.run { lc_search(handle, query, limit) })
    }

    /// Apps, files and folders ranked together; reads the file index, so keep it off the main thread while typing.
    func searchAll(_ query: String, limit: Int = 6) -> [Hit] {
        hits(CoreBoundary.run { lc_search_all(handle, query, limit) })
    }

    /// Stops the file searches running now: the text changed, so their lists would be dropped. Safe from any thread.
    func cancelSearch() {
        CoreBoundary.run { lc_cancel_search(handle) }
    }

    private func hits(_ p: UnsafeMutablePointer<CChar>?) -> [Hit] {
        (CoreBoundary.decode(p, as: [Wire.Hit].self) ?? []).map(Hit.init)
    }

    /// Set when the learned-data file could not be read at start; it was kept aside, not erased.
    var warning: String? {
        guard let p = CoreBoundary.run({ lc_warning(handle) }) else { return nil }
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
    @discardableResult func indexScan(root: String? = nil) -> Int { Int(CoreBoundary.run { lc_index_scan(handle, root) }) }

    /// Reads only the folders in `changed` (under `root`) again, as one update, on the calling thread.
    @discardableResult func indexRescan(root: String, changed: [String]) -> Int {
        Int(CoreBoundary.run { lc_index_rescan(handle, root, CoreBoundary.json(changed, empty: "[]")) })
    }

    /// Swaps in the saved names of `root` when its saved copy is intact and belongs to `volume`. `eventId` is where the change stream resumes; `stale` asks for a full read
    /// in the background meanwhile. Nil when nothing usable was saved.
    func indexLoad(root: String, volume: String) -> (eventId: UInt64, stale: Bool)? {
        struct Loaded: Decodable { let event_id: UInt64; let stale: Bool }
        guard let l = CoreBoundary.decode(CoreBoundary.run { lc_index_load(handle, root, volume) }, as: Loaded.self) else { return nil }
        return (l.event_id, l.stale)
    }

    /// Saves the names held for `root`, current as of `eventId` on `volume`, on the calling thread.
    @discardableResult func indexSave(root: String, volume: String, eventId: UInt64) -> Bool { CoreBoundary.run { lc_index_save(handle, root, volume, eventId) } }

    var indexRoots: [String] { CoreBoundary.decode(CoreBoundary.run { lc_index_roots() }, as: [String].self) ?? [] }

    typealias Folder = Wire.FolderStatus

    var indexStatus: [Folder] { CoreBoundary.decode(CoreBoundary.run { lc_index_status(handle) }, as: [Folder].self) ?? [] }

    /// Reads the folder's children for `browse`; slow on a big folder, so call it off the main thread.
    func browseRead(_ dir: String) { CoreBoundary.run { lc_browse_read(dir) } }

    /// The children read by `browseRead` for `dir`, narrowed by `query`, in memory.
    func browse(_ dir: String, query: String, limit: Int = 60) -> [Hit] {
        hits(CoreBoundary.run { lc_browse(dir, query, limit) })
    }

    typealias Learning = Wire.Learning

    func learning(top: Int = 8) -> Learning {
        CoreBoundary.decode(CoreBoundary.run { lc_learning_stats(handle, top) }) ?? Learning(abbreviations: 0, launches: 0, top: [])
    }

    func setLearning(_ on: Bool) { CoreBoundary.run { lc_set_learning(handle, on) } }
    /// Drops what is older than `days`; nil keeps everything.
    func prune(days: Int?) { CoreBoundary.run { lc_prune(handle, UInt32(days ?? 0)) } }
    /// What was learned about one item (its abbreviations and count); its aliases stay.
    func forgetItem(_ path: String) { CoreBoundary.run { lc_forget_item(handle, path) } }
    func forgetAbbreviation(_ a: String) { CoreBoundary.run { lc_forget_abbreviation(handle, a) } }
    /// Abbreviations and counts only; aliases stay.
    func forgetLearning() { CoreBoundary.run { lc_forget_learning(handle) } }

    /// Alias and the path it opens, sorted by alias.
    var aliases: [(alias: String, path: String)] {
        (CoreBoundary.decode(CoreBoundary.run { lc_aliases(handle) }, as: [Wire.AliasRow].self) ?? []).map { ($0.alias, $0.path) }
    }
    func removeAlias(_ a: String) { CoreBoundary.run { lc_remove_alias(handle, a) } }

    /// Replaces the indexed folders; nil goes back to the defaults.
    func setIndexRoots(_ roots: [String]?) {
        CoreBoundary.run { lc_set_index_roots(CoreBoundary.json(roots, empty: "null")) }
    }
    func dropIndexRoot(_ root: String) { CoreBoundary.run { lc_index_drop(handle, root) } }
    func setSkipHidden(_ skip: Bool) { CoreBoundary.run { lc_set_skip_hidden(skip) } }

    func learn(_ query: String, path: String) { CoreBoundary.run { lc_learn(handle, query, path) } }
    func uses(_ query: String, path: String) -> Int { Int(CoreBoundary.run { lc_uses(handle, query, path) }) }
    func setAlias(_ alias: String, path: String) { CoreBoundary.run { lc_set_alias(handle, alias, path) } }
    func forget() { CoreBoundary.run { lc_forget(handle) } }
    @discardableResult func rescan() -> Int { Int(CoreBoundary.run { lc_rescan(handle) }) }
}

/// Keeps the file-name index current. FSEvents names the folders that changed; only those are read again (`request(root:changed:)`).
/// Each chosen folder has a queue of its own, so a busy one never holds back another, and changes that arrive during a read are read together afterwards.
final class IndexRefresher: @unchecked Sendable {
    private let core: Core
    private let lock = NSLock()
    private var queues: [String: DispatchQueue] = [:]
    /// For each chosen folder, the changed folders to read again; `.some(nil)` means all of it.
    private var pending: [String: Set<String>?] = [:]
    /// Newest FSEvents id among the requests waiting for each folder: the names saved after reading them are current as of it.
    private var cursor: [String: UInt64] = [:]
    private var scheduled = Set<String>()
    private var active = Set<String>()
    private let onDone: @Sendable () -> Void
    private var fullReads = 0

    /// How many times a whole folder was walked (not just changed folders read again); the index cache proof uses it to show a launch did not walk.
    var fullReadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return fullReads
    }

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

    /// `changed` nil reads the whole folder (launch, Rebuild, or FSEvents losing track of what changed). `eventId` is the newest FSEvents id the request covers;
    /// a full read is current as of the moment it was asked for, since it starts after that.
    func request(root: String, changed: [String]? = nil, eventId: UInt64? = nil) {
        lock.lock()
        cursor[root] = max(cursor[root] ?? 0, eventId ?? EventCursor.now)
        if let changed, let had = pending[root] {
            if let had { pending[root] = had.union(changed) }
        } else if let changed {
            pending[root] = Set(changed)
        } else {
            pending[root] = .some(nil)
        }
        let start = scheduled.insert(root).inserted
        let queue = queues[root] ?? DispatchQueue(label: "qwerky.index." + root, qos: .utility)
        queues[root] = queue
        lock.unlock()
        if start { queue.async { self.drain(root) } }
    }

    private func drain(_ root: String) {
        lock.lock()
        let work = pending.removeValue(forKey: root) ?? nil
        let readAt = cursor.removeValue(forKey: root) ?? 0
        if work == nil { fullReads += 1 }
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
        // A burst of changes is saved once, after its last read; a folder that is read again right away would only overwrite it.
        let settled = pending[root] == nil
        lock.unlock()
        if settled, readAt > 0, let volume = EventCursor.volume(of: root) { core.indexSave(root: root, volume: volume, eventId: readAt) }
        onDone()
    }
}
