import AppKit
import ApplicationServices

/// What the panel is for right now. Search is the launcher; the others take over the same panel.
enum Mode: Int, CaseIterable, Sendable {
    case search, text, leader, clipboard, emoji

    var title: String { ["Search", "Text", "Leader", "Clipboard", "Emoji"][rawValue] }
    var digit: String { ["1", "2", "3", "4", "5"][rawValue] }
    var keyCode: UInt16 { [18, 19, 20, 21, 23][rawValue] }
    var configName: String { title.lowercased() }
    var placeholder: String {
        switch self {
        case .search: return "Type…"
        case .text: return "Type a sum, unit, time zone or currency…"
        case .leader: return "Press a key"
        case .clipboard: return "Search copies…"
        case .emoji: return "Search emoji…"
        }
    }
    init?(configName: String) { guard let m = Mode.allCases.first(where: { $0.configName == configName }) else { return nil }; self = m }
}

// MARK: Text mode

struct TextAnswer: Equatable, Sendable {
    let title: String
    let detail: String
    /// What Copy and Paste put on the clipboard.
    let copy: String
}

/// Currency and time zones, answered here; sums and units come from the built-in plugins.
enum TextEngine {
    private static let amount = #"(-?\d[\d,]*(?:\.\d+)?|-?\.\d+)"#

    static func quick(_ query: String, now: Date = Date(), local: TimeZone = .current) -> [TextAnswer] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return currency(q) + zones(q, now: now, local: local)
    }

    // MARK: currency

    /// "Dec 2" for the day the shipped rates are dated.
    static var rateDay: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: Rates.date) else { return Rates.date }
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }

    static func currency(_ q: String) -> [TextAnswer] {
        guard let m = match(#"^\#(amount)\s*([A-Za-z]{3})\s+(?:to|in)\s+([A-Za-z]{3})$"#, q), m.count == 4 else { return [] }
        let from = m[2].uppercased(), to = m[3].uppercased()
        guard let n = Double(m[1].replacingOccurrences(of: ",", with: "")), let a = Rates.perEuro[from], let b = Rates.perEuro[to] else { return [] }
        let out = n / a * b
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        let shown = f.string(from: NSNumber(value: out)) ?? String(out)
        f.usesGroupingSeparator = false
        let plain = f.string(from: NSNumber(value: out)) ?? String(out)
        return [TextAnswer(title: "= \(shown) \(to)", detail: "\(m[1]) \(from) · local rate, \(rateDay)", copy: plain)]
    }

    // MARK: time zones

    private static let aliases: [String: String] = [
        "ny": "America/New_York", "nyc": "America/New_York", "new york": "America/New_York", "la": "America/Los_Angeles", "sf": "America/Los_Angeles",
        "san francisco": "America/Los_Angeles", "pst": "America/Los_Angeles", "pdt": "America/Los_Angeles", "est": "America/New_York", "edt": "America/New_York",
        "cst": "America/Chicago", "mst": "America/Denver", "utc": "UTC", "gmt": "GMT", "cet": "Europe/Paris", "brt": "America/Sao_Paulo", "jst": "Asia/Tokyo",
        "ist": "Asia/Kolkata", "uk": "Europe/London", "hong kong": "Asia/Hong_Kong", "rio": "America/Sao_Paulo", "sao paulo": "America/Sao_Paulo",
    ]

    /// A place a person would name ("tokyo", "new york", "utc") as a time zone; nil when none matches.
    static func zone(named name: String, local: TimeZone = .current) -> TimeZone? {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if n == "local" || n == "here" { return local }
        if let id = aliases[n] { return TimeZone(identifier: id) }
        let id = TimeZone.knownTimeZoneIdentifiers.first { $0.split(separator: "/").last?.replacingOccurrences(of: "_", with: " ").lowercased() == n }
        return id.flatMap { TimeZone(identifier: $0) }
    }

    private static func label(_ z: TimeZone, named: String) -> String {
        let s = z.secondsFromGMT()
        let h = abs(s) / 3600, m = abs(s) % 3600 / 60
        let offset = "UTC" + (s < 0 ? "-" : "+") + String(h) + (m == 0 ? "" : ":" + String(format: "%02d", m))
        return "\(named.capitalized) · \(offset)"
    }

    static func zones(_ q: String, now: Date, local: TimeZone) -> [TextAnswer] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.dateFormat = "h:mm a"
        if let m = match(#"^(?:time in (.+)|(.+) time)$"#, q), let name = (m[1].isEmpty ? m[2] : m[1]) as String?, let z = zone(named: name, local: local) {
            f.timeZone = z
            let text = f.string(from: now).replacingOccurrences(of: "\u{202F}", with: " ")
            return [TextAnswer(title: "= \(text)", detail: label(z, named: name), copy: text)]
        }
        guard let m = match(#"^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\s+(.+?)\s+(?:to|in)\s+(.+)$"#, q, caseInsensitive: true), m.count == 6,
              var hour = Int(m[1]), let a = zone(named: m[4], local: local), let b = zone(named: m[5], local: local) else { return [] }
        let minute = Int(m[2]) ?? 0
        let ampm = m[3].lowercased()
        if ampm.isEmpty { guard hour < 24 else { return [] } } else {
            guard hour >= 1, hour <= 12 else { return [] }
            hour = hour % 12 + (ampm == "pm" ? 12 : 0)
        }
        guard minute < 60 else { return [] }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = a
        guard let at = cal.date(bySettingHour: hour, minute: minute, second: 0, of: now) else { return [] }
        f.timeZone = b
        let text = f.string(from: at).replacingOccurrences(of: "\u{202F}", with: " ")
        // Whole days between the date on the clock in the first place and the date on the clock in the second.
        func day(_ z: TimeZone) -> Date {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = z
            let d = c.dateComponents([.year, .month, .day], from: at)
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(identifier: "UTC")!
            return utc.date(from: d)!
        }
        let shift = Calendar(identifier: .gregorian).dateComponents([.day], from: day(a), to: day(b)).day ?? 0
        let note = shift > 0 ? ", next day" : shift < 0 ? ", previous day" : ""
        return [TextAnswer(title: "= \(text)", detail: "\(m[4].capitalized) → \(label(b, named: m[5]))\(note)", copy: text)]
    }

    private static func match(_ pattern: String, _ s: String, caseInsensitive: Bool = true) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
    }

    // MARK: Paste

    /// Paste puts the text on the clipboard and sends ⌘V to the app that was in front. Sending keys needs the Accessibility permission, asked for at the first use.
    @MainActor static func canPaste(prompt: Bool) -> Bool {
        let key = "AXTrustedCheckOptionPrompt"
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func sendPaste() {
        let src = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: 9, keyDown: down)
            e?.flags = .maskCommand
            e?.post(tap: .cghidEventTap)
        }
    }
}

// MARK: Leader mode

/// One key in the leader tree: a leaf opens something, a group holds more keys.
final class LeaderNode {
    let key: Character
    var label: String
    var target: String?
    var children: [LeaderNode] = []
    init(key: Character, label: String, target: String? = nil) { self.key = key; self.label = label; self.target = target }
    var isGroup: Bool { target == nil }
}

enum Leader {
    static let fileName = "leader.txt"

    static let sample = """
    # Leader keys: press one key, then another. One line per key:
    #   keys = label | open <app, file, folder or web address>
    # A line without "| open …" makes a group; give its keys after it, e.g. "g h" is h inside group g.
    # Backspace goes up one level, Esc closes.
    a = Applications
    a s = Safari | open /Applications/Safari.app
    a t = Terminal | open /System/Applications/Utilities/Terminal.app
    a n = Notes | open /System/Applications/Notes.app
    f = Folders
    f d = Downloads | open ~/Downloads
    f h = Home | open ~
    w = Web
    w g = GitHub | open https://github.com
    w m = Maps | open https://maps.apple.com
    """

    /// The tree a file's text describes and a message for each line that could not be used.
    static func parse(_ text: String) -> (roots: [LeaderNode], problems: [String]) {
        var roots: [LeaderNode] = []
        var problems: [String] = []
        for (n, raw) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let eq = line.firstIndex(of: "=") else { problems.append("Line \(n + 1): expected “keys = label”."); continue }
            let keys = line[..<eq].split(separator: " ").map(String.init)
            var rest = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            var target: String?
            if let bar = rest.range(of: " | open ") {
                target = rest[bar.upperBound...].trimmingCharacters(in: .whitespaces)
                rest = String(rest[..<bar.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else if rest.contains("|") {
                problems.append("Line \(n + 1): after the label use “| open <place>”."); continue
            }
            guard !keys.isEmpty, keys.allSatisfy({ $0.count == 1 }), !rest.isEmpty, target?.isEmpty != true else { problems.append("Line \(n + 1): each key is one character and each line needs a label."); continue }
            var level = roots
            var parent: LeaderNode?
            var failed = false
            for (i, k) in keys.enumerated() {
                let ch = Character(k.lowercased())
                let last = i == keys.count - 1
                if let node = level.first(where: { $0.key == ch }) {
                    if last {
                        if !node.isGroup || target != nil && !node.children.isEmpty { problems.append("Line \(n + 1): “\(k)” is already used."); failed = true; break }
                        node.label = rest
                        node.target = target
                    } else if !node.isGroup { problems.append("Line \(n + 1): “\(k)” opens something, so it cannot hold more keys."); failed = true; break }
                    parent = node
                    level = node.children
                } else {
                    let node = LeaderNode(key: ch, label: last ? rest : String(k), target: last ? target : nil)
                    if let p = parent { p.children.append(node) } else { roots.append(node) }
                    parent = node
                    level = node.children
                }
            }
            _ = failed
        }
        return (roots, problems)
    }

    static func load(dir: String) -> (roots: [LeaderNode], problems: [String]) {
        let path = dir + "/" + fileName
        if !FileManager.default.fileExists(atPath: path) {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? sample.split(separator: "\n", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
        }
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return ([], ["leader.txt could not be read."]) }
        return parse(text)
    }

    /// Opens an app, file, folder or web address; false when there is nothing there.
    @MainActor @discardableResult static func open(_ target: String) -> Bool {
        if let u = URL(string: target), let s = u.scheme, s == "http" || s == "https" { return NSWorkspace.shared.open(u) }
        let path = (target as NSString).expandingTildeInPath
        guard FileManager.default.fileExists(atPath: path) else { return false }
        PanelController.openItem(path)
        return true
    }

    /// Format-preserving editor for `leader.txt`: keeps `#` comments, blank lines and the order of untouched entries.
    struct Document {
        enum Line: Equatable {
            case raw(String)
            case entry(keys: [Character], label: String, target: String?)

            var rendered: String {
                switch self {
                case .raw(let s): return s
                case .entry(let keys, let label, let target):
                    let k = keys.map(String.init).joined(separator: " ")
                    if let target { return "\(k) = \(label) | open \(target)" }
                    return "\(k) = \(label)"
                }
            }
        }

        var lines: [Line]

        init(text: String) {
            var out: [Line] = []
            for rawSub in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let raw = String(rawSub)
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") {
                    out.append(.raw(raw))
                    continue
                }
                guard let eq = trimmed.firstIndex(of: "=") else { out.append(.raw(raw)); continue }
                let keys = trimmed[..<eq].split(separator: " ").map(String.init)
                var rest = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                var target: String?
                if let bar = rest.range(of: " | open ") {
                    target = rest[bar.upperBound...].trimmingCharacters(in: .whitespaces)
                    rest = String(rest[..<bar.lowerBound]).trimmingCharacters(in: .whitespaces)
                } else if rest.contains("|") {
                    out.append(.raw(raw)); continue
                }
                guard !keys.isEmpty, keys.allSatisfy({ $0.count == 1 }), !rest.isEmpty, target?.isEmpty != true else {
                    out.append(.raw(raw)); continue
                }
                out.append(.entry(keys: keys.map { Character($0.lowercased()) }, label: rest, target: target))
            }
            // Drop a trailing empty line produced by splitting on the final newline; `text()` restores it.
            if case .raw("") = out.last, text.hasSuffix("\n") { out.removeLast() }
            self.lines = out
        }

        static func load(dir: String) -> Document {
            _ = Leader.load(dir: dir)
            let path = dir + "/" + Leader.fileName
            let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
            return Document(text: text)
        }

        func text() -> String {
            lines.map(\.rendered).joined(separator: "\n") + "\n"
        }

        func save(dir: String) {
            let path = dir + "/" + Leader.fileName
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            try? text().write(toFile: path, atomically: true, encoding: .utf8)
        }

        var roots: [LeaderNode] { Leader.parse(text()).roots }

        /// Validates and inserts a new key or group under `parentKeys`. Returns an inline error message on conflict or invalid input.
        mutating func add(parentKeys: [Character], key rawKey: String, label rawLabel: String, target rawTarget: String?) -> String? {
            let kStr = rawKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            let target = rawTarget?.trimmingCharacters(in: .whitespacesAndNewlines)
            let keyForbidden = CharacterSet(charactersIn: "=|\r\n")
            let labelForbidden = CharacterSet(charactersIn: "|\r\n")
            let targetForbidden = CharacterSet(charactersIn: "\r\n")
            guard kStr.count == 1, let ch = kStr.first, !ch.isWhitespace, kStr.rangeOfCharacter(from: keyForbidden) == nil else {
                return "Enter a single key (not = or |)."
            }
            guard !label.isEmpty else { return "Enter a label." }
            guard label.rangeOfCharacter(from: labelForbidden) == nil else { return "Labels cannot contain | or line breaks." }
            if let t = target {
                if t.isEmpty { return "Enter an app, folder or URL to open." }
                if t.rangeOfCharacter(from: targetForbidden) != nil { return "Targets cannot contain line breaks." }
            }
            let full = parentKeys + [ch]
            for line in lines {
                if case .entry(let keys, _, let existingTarget) = line {
                    if keys == full { return "Key “\(ch)” is already used here." }
                    if keys.starts(with: full) { return "Key “\(ch)” is already used as a group here." }
                    if full.starts(with: keys) && existingTarget != nil {
                        return "“\(keys.last!)” opens an item, so it cannot hold nested keys."
                    }
                }
            }
            let entry = Line.entry(keys: full, label: label, target: target)
            if parentKeys.isEmpty {
                lines.append(entry)
            } else if let idx = lines.lastIndex(where: {
                if case .entry(let keys, _, _) = $0 { return keys.starts(with: parentKeys) }
                return false
            }) {
                lines.insert(entry, at: idx + 1)
            } else {
                lines.append(entry)
            }
            return nil
        }

        /// Removes the entry at `path` and any nested children beneath it; comments and other lines stay untouched.
        mutating func remove(path: [Character]) {
            guard !path.isEmpty else { return }
            lines.removeAll { line in
                if case .entry(let keys, _, _) = line { return keys.starts(with: path) }
                return false
            }
        }

        /// Moves a sibling under `parentKeys` from `fromIndex` to `toIndex` atomically, keeping its nested children contiguous and never wedging comments inside a group.
        mutating func move(parentKeys: [Character], from fromIndex: Int, to toIndex: Int) {
            var order: [Character] = []
            for line in lines {
                guard case .entry(let keys, _, _) = line,
                      keys.count > parentKeys.count,
                      keys.starts(with: parentKeys) else { continue }
                let childKey = keys[parentKeys.count]
                if !order.contains(childKey) { order.append(childKey) }
            }
            guard order.indices.contains(fromIndex), order.indices.contains(toIndex), fromIndex != toIndex else { return }
            let movedPath = parentKeys + [order[fromIndex]]
            let targetPath = parentKeys + [order[toIndex]]

            let movedBlock = lines.filter { line in
                if case .entry(let keys, _, _) = line { return keys.starts(with: movedPath) }
                return false
            }
            guard !movedBlock.isEmpty else { return }
            lines.removeAll { line in
                if case .entry(let keys, _, _) = line { return keys.starts(with: movedPath) }
                return false
            }
            if fromIndex < toIndex {
                if let idx = lines.lastIndex(where: {
                    if case .entry(let keys, _, _) = $0 { return keys.starts(with: targetPath) }
                    return false
                }) {
                    lines.insert(contentsOf: movedBlock, at: idx + 1)
                } else {
                    lines.append(contentsOf: movedBlock)
                }
            } else {
                if let idx = lines.firstIndex(where: {
                    if case .entry(let keys, _, _) = $0 { return keys.starts(with: targetPath) }
                    return false
                }) {
                    lines.insert(contentsOf: movedBlock, at: idx)
                } else {
                    lines.append(contentsOf: movedBlock)
                }
            }
        }
    }
}

// MARK: Emoji mode

struct EmojiItem: Sendable {
    let glyph: String
    let name: String
}

enum EmojiCatalog {
    /// Every emoji the system font can draw, named by Unicode (so “heart” finds “red heart”-style names), in Unicode order. Built once.
    static let all: [EmojiItem] = {
        let font = CTFontCreateWithName("Apple Color Emoji" as CFString, 20, nil)
        var out: [EmojiItem] = []
        for v in UInt32(0x203C)...UInt32(0x1FAFF) {
            guard let s = Unicode.Scalar(v), s.properties.isEmoji, !(0x1F3FB...0x1F3FF).contains(v), !(0x1F1E6...0x1F1FF).contains(v), let name = s.properties.name else { continue }
            var chars = [UniChar](String(s).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            guard CTFontGetGlyphsForCharacters(font, &chars, &glyphs, chars.count), glyphs[0] != 0 else { continue }
            out.append(EmojiItem(glyph: s.properties.isEmojiPresentation ? String(s) : String(s) + "\u{FE0F}", name: name.lowercased()))
        }
        return out
    }()

    /// Items whose name holds every word typed; the whole catalog for an empty query.
    static func search(_ q: String) -> [EmojiItem] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else { return all }
        let hits = all.filter { e in words.allSatisfy { e.name.contains($0) } }
        // Names that start with the word come first: “heart” before “broken heart”.
        let first = words[0]
        return hits.filter { $0.name.hasPrefix(first) || $0.name.contains(" " + first) } + hits.filter { !($0.name.hasPrefix(first) || $0.name.contains(" " + first)) }
    }

    @MainActor private static var glowCache: [String: NSColor] = [:]

    /// The colour a glyph is mostly drawn in (its more saturated pixels count more), used for the glow behind it.
    @MainActor static func glow(_ glyph: String) -> NSColor {
        if let c = glowCache[glyph] { return c }
        let size = 24
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return .systemBlue }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        (glyph as NSString).draw(in: NSRect(x: 0, y: 0, width: size, height: size), withAttributes: [.font: NSFont(name: "Apple Color Emoji", size: 18) ?? NSFont.systemFont(ofSize: 18)])
        NSGraphicsContext.restoreGraphicsState()
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for y in 0..<size { for x in 0..<size {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), c.alphaComponent > 0.6 else { continue }
            let weight = 0.1 + Double(c.saturationComponent)
            r += Double(c.redComponent) * weight; g += Double(c.greenComponent) * weight; b += Double(c.blueComponent) * weight; w += weight
        } }
        let color = w == 0 ? NSColor.systemBlue : NSColor(deviceRed: r / w, green: g / w, blue: b / w, alpha: 1)
        glowCache[glyph] = color
        return color
    }
}

/// The emoji grid: a few rows that follow the selection, the selected emoji lit by a glow in its own colour.
@MainActor
final class EmojiGrid: NSView {
    static let columns = 8
    static let visibleRows = 4
    static let cell: CGFloat = 40
    var items: [EmojiItem] = []
    var selected = 0
    var theme: Theme?
    var firstRow = 0
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(Self.columns) * Self.cell, height: CGFloat(Self.visibleRows) * Self.cell + 26) }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// The grid is centred in the list, whose width is more than its eight columns.
    private var originX: CGFloat { max(0, (bounds.width - CGFloat(Self.columns) * Self.cell) / 2) }

    func set(_ items: [EmojiItem], selected: Int) {
        self.items = items
        self.selected = max(0, min(selected, max(items.count - 1, 0)))
        let row = self.selected / Self.columns
        if row < firstRow { firstRow = row } else if row >= firstRow + Self.visibleRows { firstRow = row - Self.visibleRows + 1 }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let t = theme
        let font = NSFont(name: "Apple Color Emoji", size: 26) ?? .systemFont(ofSize: 26)
        for i in (firstRow * Self.columns)..<min(items.count, (firstRow + Self.visibleRows) * Self.columns) {
            let col = i % Self.columns, row = i / Self.columns - firstRow
            let r = NSRect(x: originX + CGFloat(col) * Self.cell, y: CGFloat(row) * Self.cell, width: Self.cell, height: Self.cell)
            let g = items[i].glyph as NSString
            let size = g.size(withAttributes: [.font: font])
            let at = NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2)
            if i == selected {
                let glow = EmojiCatalog.glow(items[i].glyph)
                NSGraphicsContext.saveGraphicsState()
                let pill = NSBezierPath(roundedRect: r.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10)
                glow.withAlphaComponent(0.28).setFill()
                pill.fill()
                let sh = NSShadow()
                sh.shadowColor = glow.withAlphaComponent(0.95)
                sh.shadowBlurRadius = 14
                sh.shadowOffset = .zero
                sh.set()
                g.draw(at: at, withAttributes: [.font: font])
                NSGraphicsContext.restoreGraphicsState()
                (t?.accent ?? glow).withAlphaComponent(0.8).setStroke()
                pill.lineWidth = 1.5
                pill.stroke()
            }
            g.draw(at: at, withAttributes: [.font: font])
        }
        foot.draw(at: footOrigin)
    }

    /// The line under the grid: the chosen emoji's name and the keys that use it.
    private var foot: NSAttributedString {
        let name = items.indices.contains(selected) ? items[selected].name : (items.isEmpty ? "No emoji for that name" : "")
        return NSAttributedString(string: name + (items.isEmpty ? "" : "  ·  ↵ Copy  ·  ⌘↵ Paste"), attributes: [.font: theme?.font(-3, weight: .medium) ?? .systemFont(ofSize: 10), .foregroundColor: theme?.secondary ?? .secondaryLabelColor])
    }
    private var footOrigin: NSPoint { NSPoint(x: originX + 6, y: CGFloat(Self.visibleRows) * Self.cell + 6) }
    /// The footer's text and box in this view, for the contrast proof.
    var debugFoot: (text: String, rect: NSRect) { let f = foot; return (f.string, NSRect(origin: footOrigin, size: f.size())) }
}

