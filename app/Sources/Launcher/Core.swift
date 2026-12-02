import CCore
import Foundation

struct Hit: Decodable, Sendable {
    let name: String
    let path: String
    let score: Double
    let reason: String
}

/// Thin wrapper over the Rust core; the core serialises access with its own lock.
final class Core: @unchecked Sendable {
    private let handle: OpaquePointer

    init(storePath: String) {
        handle = lc_new(storePath)!
    }

    func search(_ query: String, limit: Int = 6) -> [Hit] {
        guard let p = lc_search(handle, query, limit) else { return [] }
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

    func learn(_ query: String, path: String) { lc_learn(handle, query, path) }
    func setAlias(_ alias: String, path: String) { lc_set_alias(handle, alias, path) }
    func forget() { lc_forget(handle) }
    @discardableResult func rescan() -> Int { Int(lc_rescan(handle)) }
}
