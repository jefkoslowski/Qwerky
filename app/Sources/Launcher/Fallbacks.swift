import AppKit

/// What the list offers when a search finds nothing ("Use “…” with"). Which of them show, and in what order, is `Prefs.fallbacks`.
enum Fallback: String, CaseIterable {
    case alias, files, web

    var configName: String { rawValue }
    /// The row's title for the typed words.
    func title(_ query: String) -> String {
        switch self {
        case .alias: "Create alias “\(query)”…"
        case .files: "Search inside files"
        case .web: "Search the web"
        }
    }
    /// The name Settings shows for it.
    var label: String {
        switch self {
        case .alias: "Create alias"
        case .files: "Search inside files"
        case .web: "Search the web"
        }
    }
    var symbol: String {
        switch self {
        case .alias: "tag"
        case .files: "magnifyingglass"
        case .web: "link"
        }
    }
}

/// The site "Search the web" opens in the default browser.
enum WebEngine: String, CaseIterable {
    case duckDuckGo, google, bing

    var label: String { switch self { case .duckDuckGo: "DuckDuckGo"; case .google: "Google"; case .bing: "Bing" } }
    var configName: String { switch self { case .duckDuckGo: "duckduckgo"; case .google: "google"; case .bing: "bing" } }
    private var base: String {
        switch self {
        case .duckDuckGo: "https://duckduckgo.com/?q="
        case .google: "https://www.google.com/search?q="
        case .bing: "https://www.bing.com/search?q="
        }
    }

    /// The results page for the typed words. `+`, `&`, `=` and `#` are escaped too: left alone they would end or change the query.
    func url(for words: String) -> URL? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "+&=#")
        guard let q = words.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: base + q)
    }
}

/// "Search inside files": a saved search that Finder opens as a search window for the typed words, over the contents Spotlight already indexed.
/// Launcher reads and stores nothing itself.
enum InsideFilesSearch {
    /// The Spotlight query Finder's own Contents search uses, with the words quoted so none of them is read as syntax.
    static func query(for words: String) -> String {
        let escaped = words.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "(kMDItemTextContent = \"\(escaped)*\"cd)"
    }

    /// The saved-search file's bytes: a property list with the query and the whole computer as its scope.
    static func savedSearch(for words: String) -> Data? {
        let plist: [String: Any] = [
            "RawQuery": query(for: words),
            "SearchCriteria": ["FXScopeArrayOfPaths": ["kMDQueryScopeComputer"]],
            "RawQueryDict": ["RawQuery": query(for: words), "SearchScopes": ["kMDQueryScopeComputer"]],
        ]
        return try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    /// Opens the saved search for the words in Finder.
    @discardableResult
    static func open(words: String) -> URL? {
        guard let file = write(words: words) else { return nil }
        NSWorkspace.shared.open(file)
        return file
    }

    /// Writes the saved search under the user's temporary folder. Files from earlier searches are pruned after a day, never at once:
    /// Finder's open window still reads its own file.
    static func write(words: String, folder: URL = FileManager.default.temporaryDirectory.appendingPathComponent("Launcher-search")) -> URL? {
        guard let data = savedSearch(for: words) else { return nil }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let stale = Date().addingTimeInterval(-86_400)
        for old in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            if let m = try? old.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, m < stale { try? fm.removeItem(at: old) }
        }
        let name = String(words.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }.prefix(40))
            .trimmingCharacters(in: .whitespaces)
        let file = folder.appendingPathComponent((name.isEmpty ? "Search" : name) + ".savedSearch")
        guard (try? data.write(to: file)) != nil else { return nil }
        return file
}
}
