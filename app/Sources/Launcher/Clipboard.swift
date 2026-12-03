import AppKit
import CryptoKit

/// One thing that was copied: text, or a picture kept as a file in `clipboard-images` (then `text` is empty), the app in front when it
/// was noticed, and when.
struct ClipEntry: Codable, Equatable, Sendable {
    var text: String
    var app: String?
    var date: Date
    var pinned = false
    /// File name of the picture in the images folder; its SHA-256, so the same picture copied twice is one entry.
    var image: String?
    var width: Int?
    var height: Int?
    /// What identifies the entry: the picture's file name, or the text.
    var key: String { image ?? text }
}

/// What the system lets Launcher do with the clipboard of other apps (macOS 15.4 and later asks the person).
enum ClipboardAccess: Equatable {
    case off, ok, waiting, denied
}

/// What the Mac has copied, kept in `clipboard.json` in the data folder and nowhere else. The system gives no notice when the clipboard
/// changes, so a timer reads its change counter twice a second (a number, not the contents) and reads the contents only when it moved.
/// Text and pictures are kept. It reads nothing until the person turns it on, and then only while macOS allows Launcher to read the clipboard.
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
    /// The switch in Settings › Privacy.
    var enabled = false
    /// macOS's answer for this app's reading of the watched clipboard; a proof replaces it. Before macOS 15.4 and on a private clipboard nothing asks.
    var behavior: @MainActor () -> Behavior = {
        guard #available(macOS 15.4, *) else { return .alwaysAllow }
        switch NSPasteboard.general.accessBehavior {
        case .alwaysAllow: return .alwaysAllow
        case .alwaysDeny: return .alwaysDeny
        default: return .ask
        }
    }
    /// `ask` stands for macOS's "default" and "ask" alike: both put a question to the person at each read, so nothing is read.
    enum Behavior { case alwaysAllow, ask, alwaysDeny }
    /// The pasteboard that is watched; a proof points it at a private one.
    var pasteboard: NSPasteboard = .general
    /// The app in front, as its bundle identifier and name; a proof replaces it.
    var frontApp: @MainActor () -> (id: String?, name: String?) = {
        let a = NSWorkspace.shared.frontmostApplication
        return (a?.bundleIdentifier, a?.localizedName)
    }
    var now: @MainActor () -> Date = { Date() }
    private let path: String
    private let imageDir: String
    /// Pictures larger than this are left out.
    nonisolated static let maxImageBytes = 10_000_000
    /// Longest side, in pixels, of the small picture a row shows and of the one the preview shows; both are made once, when the picture is kept.
    nonisolated static let thumbSide = 88, previewSide = 560
    private var seen = 0
    private var timer: Timer?
    private let writer = DispatchQueue(label: "launcher.clipboard.write")

    init(dir: String) {
        path = dir + "/" + Self.fileName
        imageDir = dir + "/clipboard-images"
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let list = try? decoder.decode([ClipEntry].self, from: data) {
            entries = list
        } else if FileManager.default.fileExists(atPath: path) {
            // Unreadable: kept beside the new file rather than overwritten by the first copy.
            try? FileManager.default.moveItem(atPath: path, toPath: path + ".bad-\(Int(Date().timeIntervalSince1970))")
        }
        seen = pasteboard.changeCount
        sweepImages()
    }

    var access: ClipboardAccess {
        guard enabled else { return .off }
        switch behavior() {
        case .alwaysAllow: return .ok
        case .alwaysDeny: return .denied
        default: return .waiting
        }
    }

    /// Reads the clipboard once and drops what it read, so macOS puts its question to the person now, when they turned the switch on,
    /// and not at some later copy. The answer is never stored.
    func askAccess() {
        guard pasteboard === NSPasteboard.general, behavior() != .alwaysAllow else { return }
        _ = pasteboard.string(forType: .string)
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
        // The counter moves whether or not reading is allowed, so what was copied before the person said yes is not picked up late.
        guard access == .ok else { return }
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
        if let text = pasteboard.string(forType: .string) {
            guard text.count <= Self.maxChars, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            add(text, app: front.name)
        } else if let raw = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) {
            // Only the bytes are read here; converting, hashing and shrinking a large picture happen off the main thread.
            addImage(raw, app: front.name)
        }
    }

    /// Keeps a picture (PNG or TIFF bytes) once it is converted, hashed and shrunk in the background; a picture copied again moves to the top
    /// and keeps its pin, like text. Pictures over the cap, and bytes that are not a picture, are left out.
    func addImage(_ raw: Data, app: String?) {
        guard raw.count <= 4 * Self.maxImageBytes else { return }
        let date = now(), dir = imageDir
        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let made = Self.makePicture(raw, dir: dir) else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let was = self.entries.first { $0.image == made.name }
                    self.entries.removeAll { $0.image == made.name }
                    self.entries.append(ClipEntry(text: "", app: app, date: date, pinned: was?.pinned ?? false, image: made.name, width: made.width, height: made.height))
                    self.prune()
                    self.save()
                    // After the sweep that save queued, so none queued earlier can run once the name is free to be swept.
                    let base = String(made.name.dropLast(4))
                    self.writer.async { Self.setPending(base, false) }
                }
            }
        }
    }

    /// The three files of a kept picture: the picture as PNG, a thumbnail and a preview, named after the picture's SHA-256.
    nonisolated private static func makePicture(_ raw: Data, dir: String) -> (name: String, width: Int, height: Int)? {
        guard let rep = NSBitmapImageRep(data: raw) else { return nil }
        let isPNG = raw.starts(with: [0x89, 0x50, 0x4E, 0x47])
        guard let png = isPNG ? raw : rep.representation(using: .png, properties: [:]), png.count <= maxImageBytes else { return nil }
        let base = SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined()
        setPending(base, true)
        let fm = FileManager.default
        try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        for (suffix, data) in [(".png", png as Data?), (".t.png", shrunk(png, side: thumbSide)), (".p.png", shrunk(png, side: previewSide))] {
            let file = dir + "/" + base + suffix
            if !fm.fileExists(atPath: file), let data { fm.createFile(atPath: file, contents: data, attributes: [.posixPermissions: 0o600]) }
        }
        return (base + ".png", rep.pixelsWide, rep.pixelsHigh)
    }

    /// The picture with its longest side at most `side` pixels; one already that small is returned as it is.
    nonisolated private static func shrunk(_ png: Data, side: Int) -> Data? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        if max(w, h) <= side { return png }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: side, kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        return CGImageDestinationFinalize(dest) ? out as Data : nil
    }

    /// Pictures whose files are written but whose entry is not in the list yet; a sweep in that moment must not take them as orphans.
    nonisolated(unsafe) private static var pending = Set<String>()
    nonisolated private static let pendingLock = NSLock()
    nonisolated private static func isPending(_ file: String) -> Bool {
        pendingLock.lock(); defer { pendingLock.unlock() }
        return pending.contains { file.hasPrefix($0) }
    }
    nonisolated private static func setPending(_ base: String, _ on: Bool) {
        pendingLock.lock(); defer { pendingLock.unlock() }
        if on { pending.insert(base) } else { pending.remove(base) }
    }

    func imagePath(_ e: ClipEntry) -> String? { e.image.map { imageDir + "/" + $0 } }
    /// The small and the preview-sized pictures of an entry.
    func thumbPath(_ e: ClipEntry) -> String? { e.image.map { imageDir + "/" + String($0.dropLast(4)) + ".t.png" } }
    func previewPath(_ e: ClipEntry) -> String? { e.image.map { imageDir + "/" + String($0.dropLast(4)) + ".p.png" } }

    /// Puts an entry back on the watched clipboard: its text, or its picture as PNG, which every app that takes pictures reads.
    func put(_ e: ClipEntry, on board: NSPasteboard) {
        board.clearContents()
        if let p = imagePath(e), let png = try? Data(contentsOf: URL(fileURLWithPath: p)) {
            board.setData(png, forType: .png)
        } else {
            board.setString(e.text, forType: .string)
        }
    }

    /// A text copied again moves to the top and keeps its pin.
    func add(_ text: String, app: String?) {
        let was = entries.first { $0.image == nil && $0.text == text }
        entries.removeAll { $0.image == nil && $0.text == text }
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
            let drop = Set(entries.filter { !$0.pinned }.sorted { $0.date < $1.date }.prefix(extra).map(\.key))
            entries.removeAll { drop.contains($0.key) }
        }
        if entries.count != before { save() }
    }

    func togglePin(_ key: String) {
        guard let i = entries.firstIndex(where: { $0.key == key }) else { return }
        entries[i].pinned.toggle()
        save()
    }

    func delete(_ key: String) {
        entries.removeAll { $0.key == key }
        save()
    }

    func clear() {
        entries = []
        let path = self.path
        let images = imageDir
        writer.async {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: images)
        }
    }

    /// Removes picture files no entry points to: deleted, aged out, or left by a quit before the list was written.
    private func sweepImages() {
        let keep = Set(entries.compactMap(\.image).flatMap { n in [n, String(n.dropLast(4)) + ".t.png", String(n.dropLast(4)) + ".p.png"] })
        let dir = imageDir
        writer.async {
            let fm = FileManager.default
            for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !keep.contains(f) {
                if Self.isPending(f) { continue }
                try? fm.removeItem(atPath: dir + "/" + f)
            }
        }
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
        sweepImages()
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

    /// "text", "link" (one web address) or "image": what a row says an entry is.
    static func kind(_ e: ClipEntry) -> String {
        if e.image != nil { return "image" }
        let t = e.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t.hasPrefix("http://") || t.hasPrefix("https://")) && !t.contains(where: \.isWhitespace) ? "link" : "text"
    }

    /// The time of day for a copy made today ("3:24 PM"), the date and time for an older one.
    static func stamp(_ date: Date, now: Date) -> String {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = Calendar.current.isDate(date, inSameDayAs: now) ? .none : .medium
        return f.string(from: date)
    }

    /// One line for a row: whitespace runs become single spaces and a long text is cut.
    static func preview(_ text: String) -> String {
        // Only the start is read: a copy can be 200,000 characters long and a row shows 90.
        let one = text.prefix(600).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return one.count > 90 ? String(one.prefix(90)) + "…" : one
    }
}
