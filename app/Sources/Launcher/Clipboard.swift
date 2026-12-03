import AppKit

/// One thing that was copied: its text, the app in front when it was noticed, and when.
struct ClipEntry: Codable, Equatable, Sendable {
    var text: String
    var app: String?
    var date: Date
    var pinned = false
}

/// What the Mac has copied, kept in `clipboard.json` in the data folder and nowhere else. The system gives no notice when the clipboard
/// changes, so a timer reads its change counter twice a second (a number, not the contents) and reads the contents only when it moved.
/// Only text is kept.
@MainActor
final class ClipboardHistory {
    nonisolated static let fileName = "clipboard.json"
    nonisolated static let retentionChoices = [1, 7, 30]
    /// A copy longer than this is left out; a history of whole documents would be slow to write and is not what the list is for.
    static let maxChars = 200_000
    /// A runaway guard on unpinned entries, far above what 30 days of copying makes.
    static let maxEntries = 5_000

    /// Copies from apps that hold passwords, by bundle identifier prefix: 1Password, Bitwarden, Keychain Access and Passwords.
    static let managerPrefixes = ["com.1password", "com.agilebits.onepassword", "com.bitwarden", "com.apple.keychainaccess", "com.apple.passwords"]
    /// Markers apps put on a copy that must not be kept (nspasteboard.org): a secret, and something that lasts only for a moment.
    static let hiddenTypes = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
    /// 1Password marks its own copies with this type.
    static let managerType = "com.agilebits.onepassword"

    private(set) var entries: [ClipEntry] = []
    var days = 7
    var ignoreManagers = true
    /// The pasteboard that is watched; a proof points it at a private one.
    var pasteboard: NSPasteboard = .general
    /// The app in front, as its bundle identifier and name; a proof replaces it.
    var frontApp: @MainActor () -> (id: String?, name: String?) = {
        let a = NSWorkspace.shared.frontmostApplication
        return (a?.bundleIdentifier, a?.localizedName)
    }
    var now: @MainActor () -> Date = { Date() }
    private let path: String
    private var seen = 0
    private var timer: Timer?
    private let writer = DispatchQueue(label: "launcher.clipboard.write")

    init(dir: String) {
        path = dir + "/" + Self.fileName
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let list = try? decoder.decode([ClipEntry].self, from: data) {
            entries = list
        } else if FileManager.default.fileExists(atPath: path) {
            // Unreadable: kept beside the new file rather than overwritten by the first copy.
            try? FileManager.default.moveItem(atPath: path, toPath: path + ".bad-\(Int(Date().timeIntervalSince1970))")
        }
        seen = pasteboard.changeCount
    }

    /// The list a person sees: pinned entries first, then the rest, each group newest first.
    var listed: [ClipEntry] {
        let byDate = entries.sorted { $0.date > $1.date }
        return byDate.filter(\.pinned) + byDate.filter { !$0.pinned }
    }

    func start() {
        seen = pasteboard.changeCount
        timer?.invalidate()
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.poll() } }
        t.tolerance = 0.25
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Reads the clipboard if it changed since the last look.
    func poll() {
        let n = pasteboard.changeCount
        guard n != seen else { return }
        seen = n
        capture()
    }

    /// Call after Launcher itself put something on the watched clipboard to paste it, so the paste is not counted as a new copy.
    func markSeen() { seen = pasteboard.changeCount }

    private func capture() {
        let types = (pasteboard.types ?? []).map(\.rawValue)
        if types.contains(where: Self.hiddenTypes.contains) { return }
        let front = frontApp()
        if ignoreManagers {
            if types.contains(Self.managerType) { return }
            if let id = front.id?.lowercased(), Self.managerPrefixes.contains(where: id.hasPrefix) { return }
        }
        guard let text = pasteboard.string(forType: .string), text.count <= Self.maxChars,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        add(text, app: front.name)
    }

    /// A text copied again moves to the top and keeps its pin.
    func add(_ text: String, app: String?) {
        let was = entries.first { $0.text == text }
        entries.removeAll { $0.text == text }
        entries.append(ClipEntry(text: text, app: app, date: now(), pinned: was?.pinned ?? false))
        prune()
        save()
    }

    /// Drops unpinned entries older than the retention and, past the guard, the oldest ones.
    func prune() {
        let before = entries.count
        let cutoff = now().addingTimeInterval(-Double(days) * 86_400)
        entries.removeAll { !$0.pinned && $0.date < cutoff }
        let extra = entries.filter { !$0.pinned }.count - Self.maxEntries
        if extra > 0 {
            let drop = Set(entries.filter { !$0.pinned }.sorted { $0.date < $1.date }.prefix(extra).map(\.text))
            entries.removeAll { drop.contains($0.text) }
        }
        if entries.count != before { save() }
    }

    func togglePin(_ text: String) {
        guard let i = entries.firstIndex(where: { $0.text == text }) else { return }
        entries[i].pinned.toggle()
        save()
    }

    func delete(_ text: String) {
        entries.removeAll { $0.text == text }
        save()
    }

    func clear() {
        entries = []
        let path = self.path
        writer.async { try? FileManager.default.removeItem(atPath: path) }
    }

    /// Writes the file on a background queue. It is created readable by its owner only, and replaced by renaming so a crash never leaves half a file.
    private func save() {
        let snapshot = entries
        let path = self.path
        writer.async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            guard let data = try? encoder.encode(snapshot) else { return }
            let tmp = path + ".tmp"
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            guard FileManager.default.createFile(atPath: tmp, contents: data, attributes: [.posixPermissions: 0o600]) else { return }
            rename(tmp, path)
        }
    }

    /// Keeps the write queue busy for `seconds`, so a proof can tell a flush from a write that merely finished on its own.
    func holdWrites(for seconds: Double) { writer.async { Thread.sleep(forTimeInterval: seconds) } }

    /// Waits until every write queued so far is on disk; for proofs and for quitting.
    func flush() { writer.sync {} }

    /// "just now", "5 min ago", "3 h ago", "2 days ago".
    static func age(_ date: Date, now: Date) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86_400 { return "\(s / 3600) h ago" }
        let d = s / 86_400
        return "\(d) \(d == 1 ? "day" : "days") ago"
    }

    /// One line for a row: whitespace runs become single spaces and a long text is cut.
    static func preview(_ text: String) -> String {
        // Only the start is read: a copy can be 200,000 characters long and a row shows 90.
        let one = text.prefix(600).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return one.count > 90 ? String(one.prefix(90)) + "…" : one
    }
}
