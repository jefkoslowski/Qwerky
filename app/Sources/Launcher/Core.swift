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

    var isPlugin: Bool { reason == "plugin" }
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
    func uses(_ query: String, path: String) -> Int { Int(lc_uses(handle, query, path)) }
    func setAlias(_ alias: String, path: String) { lc_set_alias(handle, alias, path) }
    func forget() { lc_forget(handle) }
    @discardableResult func rescan() -> Int { Int(lc_rescan(handle)) }
}
