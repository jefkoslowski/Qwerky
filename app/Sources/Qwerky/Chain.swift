import AppKit

/// What several items at once, proxy objects and chained actions need that is not drawing: the held set a comma builds, the actions every
/// item in it shares, what an action that returns items returns, and where a proxy object's items come from (Quicksilver's Comma Trick,
/// Action Chaining and Proxy Objects, LAUN-107).

/// The items collected with the comma. A path is held once; the order is the order they were added in.
struct HeldItems: Equatable {
    private(set) var items: [Hit] = []
    /// True for a set an action returned: the first key typed afterwards replaces it, where a set built with commas keeps growing.
    private(set) var replacedByTyping = false

    var isEmpty: Bool { items.isEmpty }
    var count: Int { items.count }

    static func == (a: HeldItems, b: HeldItems) -> Bool { a.items.map(\.path) == b.items.map(\.path) && a.replacedByTyping == b.replacedByTyping }

    /// Adds what the comma took; false when every one of `hits` was held already.
    @discardableResult mutating func add(_ hits: [Hit]) -> Bool {
        let before = items.count
        for h in hits where !items.contains(where: { $0.path == h.path }) { items.append(h) }
        replacedByTyping = false
        return items.count > before
    }

    /// Takes the result of an action as the whole set.
    mutating func replace(with hits: [Hit]) {
        items = []
        add(hits)
        replacedByTyping = true
    }

    @discardableResult mutating func removeLast() -> Hit? { items.popLast() }
    mutating func clear() { items = []; replacedByTyping = false }

    /// The held items followed by `shown` (the item or proxy under the cursor), each path once.
    func combined(with shown: [Hit]) -> [Hit] {
        var out = items
        for h in shown where !out.contains(where: { $0.path == h.path }) { out.append(h) }
        return out
    }
}

enum Chain {
    /// The entries of the first list that every list has, in the first list's order.
    static func common<T: Hashable>(_ lists: [[T]]) -> [T] {
        guard let first = lists.first else { return [] }
        let rest = lists.dropFirst().map(Set.init)
        return first.filter { x in rest.allSatisfy { $0.contains(x) } }
    }

    /// "1 item", "3 items".
    static func items(_ n: Int) -> String { "\(n) \(n == 1 ? "item" : "items")" }

    /// One path per line, for Copy path on several items.
    static func pathsText(_ hits: [Hit]) -> String { hits.map(\.path).joined(separator: "\n") }

    /// The folders that contain `paths`, each once, in order.
    static func parents(of paths: [String]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for p in paths where p != "/" {
            let parent = (p as NSString).deletingLastPathComponent
            if !parent.isEmpty, seen.insert(parent).inserted { out.append(parent) }
        }
        return out
    }

    /// What is inside `dirs`, visible names only, each folder's entries in Finder's name order, at most `limit` in all.
    static func contents(of dirs: [String], limit: Int = 200) -> [String] {
        var out: [String] = []
        for dir in dirs {
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
                .filter { !$0.hasPrefix(".") }
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for n in names {
                if out.count >= limit { return out }
                out.append((dir as NSString).appendingPathComponent(n))
            }
        }
        return out
    }
}

extension Hit {
    /// An item found by path rather than by search, as an action's result or a proxy object's items are.
    static func item(at path: String) -> Hit {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let kind = path.hasSuffix(".app") ? "app" : isDir.boolValue ? "folder" : "file"
        let last = (path as NSString).lastPathComponent
        let name = kind == "app" ? (last as NSString).deletingPathExtension : last
        return Hit(name: name.isEmpty ? path : name, path: path, score: 0, reason: "chain", kind: kind)
    }

    var isProxy: Bool { reason == "proxy" }
}

/// Objects that stand for something outside the launcher and turn into items when used (Quicksilver's Proxy Objects).
enum ProxyObject: String, CaseIterable {
    case finderSelection = "finder-selection"
    case finderFolder = "finder-folder"
    case frontApp = "front-app"

    var title: String {
        switch self {
        case .finderSelection: "Finder Selection"
        case .finderFolder: "Finder Folder"
        case .frontApp: "Frontmost App"
        }
    }
    var symbol: String {
        switch self {
        case .finderSelection: "cursorarrow.click.2"
        case .finderFolder: "macwindow"
        case .frontApp: "app.badge.checkmark"
        }
    }
    /// Words a person may type, lowercased; a typed word that starts any word of one of them finds the proxy.
    private var keywords: [String] {
        switch self {
        case .finderSelection: ["finder selection", "selection", "selected"]
        case .finderFolder: ["finder folder", "current folder", "front folder"]
        case .frontApp: ["frontmost app", "front app", "current app"]
        }
    }
    var path: String { "proxy:" + rawValue }
    init?(path: String) { self.init(rawValue: String(path.dropFirst("proxy:".count))) }

    var hit: Hit { Hit(name: title, path: path, score: 0, reason: "proxy", subtitle: "Proxy object", kind: nil) }

    /// Proxies for a typed query: three letters or more, each starting a word of what the proxy is called, so an ordinary app search stays clean.
    static func matching(_ query: String) -> [ProxyObject] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard q.count >= 3 else { return [] }
        return allCases.filter { p in
            p.keywords.contains { k in k.hasPrefix(q) || k.split(separator: " ").contains { $0.hasPrefix(q) } }
        }
    }
}

/// Where each proxy object's items come from. The proofs and tests replace it so no real Finder is asked.
struct ProxyResolver: Sendable {
    var finderSelection: @Sendable () -> [String]
    var finderFolder: @Sendable () -> [String]
    var frontApp: @Sendable () -> [String]

    func items(_ p: ProxyObject) -> [Hit] {
        let paths: [String]
        switch p {
        case .finderSelection: paths = finderSelection()
        case .finderFolder: paths = finderFolder()
        case .frontApp: paths = frontApp()
        }
        return paths.map(Hit.item(at:))
    }

    /// AppleScript prints one POSIX path per line; blank lines and anything not absolute are dropped.
    static func parsePaths(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("/") }
            .map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
    }

    /// Finder is asked through AppleScript, which makes macOS ask once for permission to control Finder; nothing is read until a proxy is used.
    private static func finder(_ body: String) -> [String] {
        let src = "tell application \"Finder\"\n\(body)\nend tell"
        var error: NSDictionary?
        guard let out = NSAppleScript(source: src)?.executeAndReturnError(&error).stringValue, error == nil else { return [] }
        return parsePaths(out)
    }

    static let live = ProxyResolver(
        finderSelection: {
            finder("""
            set out to ""
            repeat with f in (get selection as alias list)
            set out to out & POSIX path of f & linefeed
            end repeat
            return out
            """)
        },
        finderFolder: {
            finder("""
            if (count of Finder windows) > 0 then return POSIX path of (target of front Finder window as alias)
            return POSIX path of (desktop as alias)
            """)
        },
        frontApp: {
            guard let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier != Bundle.main.bundleIdentifier, let p = app.bundleURL?.path else { return [] }
            return [p]
        }
    )
}
