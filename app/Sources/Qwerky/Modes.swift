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

/// A secondary representation listed under "Also understood" in Text mode (hex, in words, rounded, text changes).
struct TextAlternative: Equatable, Sendable {
    let symbol: String
    let label: String
    let value: String
    let copy: String
}

/// Currency, time zones and text changes, answered here; sums and units come from the built-in plugins.
enum TextEngine {
    private static let amount = #"(-?\d[\d,]*(?:\.\d+)?|-?\.\d+)"#

    static func quick(_ query: String, now: Date = Date(), local: TimeZone = .current, rates: RateBook = .builtInOnly) -> [TextAnswer] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return currency(q, rates: rates, now: now, local: local) + zones(q, now: now, local: local) + textTransforms(q)
    }

    /// Explicit text transformations ("upper hello", "lower HELLO", "title hello world", "reverse hello", "length hello").
    static func textTransforms(_ q: String) -> [TextAnswer] {
        guard let sp = q.firstIndex(of: " ") else { return [] }
        let cmd = q[..<sp].lowercased()
        let body = q[q.index(after: sp)...].trimmingCharacters(in: .whitespaces)
        guard !body.isEmpty else { return [] }
        switch cmd {
        case "upper", "uppercase":
            let out = body.uppercased()
            return [TextAnswer(title: out, detail: "UPPERCASE", copy: out)]
        case "lower", "lowercase":
            let out = body.lowercased()
            return [TextAnswer(title: out, detail: "lowercase", copy: out)]
        case "title", "capitalize":
            let out = body.capitalized
            return [TextAnswer(title: out, detail: "Title Case", copy: out)]
        case "reverse":
            let out = String(body.reversed())
            return [TextAnswer(title: out, detail: "Reversed", copy: out)]
        case "length", "count":
            let words = body.split(whereSeparator: \.isWhitespace).count
            let out = "\(body.count)"
            return [TextAnswer(title: out, detail: "\(body.count) \(body.count == 1 ? "char" : "chars") · \(words) \(words == 1 ? "word" : "words")", copy: out)]
        default:
            return []
        }
    }

    /// Builds the "Also understood" rows for a Text mode primary answer: hex, in words, rounded and text changes.
    static func alsoUnderstood(for hit: Hit) -> [TextAlternative] {
        let display = hit.name.hasPrefix("= ") ? String(hit.name.dropFirst(2)) : hit.name
        let rawCopy = hit.copy ?? display
        var rows: [TextAlternative] = []
        if let n = shownNumber(rawCopy.replacingOccurrences(of: ",", with: "")) {
            let whole = rounded(n)
            if let i = whole {
                let hex = (i < 0 ? "-0x" : "0x") + String(i.magnitude, radix: 16, uppercase: true)
                rows.append(TextAlternative(symbol: "number", label: "In hex", value: hex, copy: hex))
            }
            if let words = inWords(n) {
                rows.append(TextAlternative(symbol: "textformat", label: "In words", value: words, copy: words))
            }
            if let i = whole {
                let r = String(i)
                rows.append(TextAlternative(symbol: "number.square", label: "Rounded", value: r, copy: r))
            }
        }
        // Text changes for answers containing letters (units, currencies, times, or text transforms).
        if display.contains(where: \.isLetter) {
            let up = display.uppercased()
            if up != display { rows.append(TextAlternative(symbol: "textformat.size.larger", label: "UPPERCASE", value: up, copy: up)) }
            let lo = display.lowercased()
            if lo != display { rows.append(TextAlternative(symbol: "textformat.size.smaller", label: "lowercase", value: lo, copy: lo)) }
            let ti = display.capitalized
            if ti != display && ti != up && ti != lo { rows.append(TextAlternative(symbol: "textformat.abc", label: "Title Case", value: ti, copy: ti)) }
        }
        return rows
    }

    /// The number an answer shows ("92.11", "3.602879702e+16"), with every digit it shows, or nil when the text is not written as a
    /// decimal number (0X1A). The Also understood rows are all read from it, never from a Double: above 2^53 a Double cannot hold every
    /// whole number, so 924,043,614,858,621,300.00 would turn into 924,043,614,858,621,312. Decimal(string:) alone reads the number at
    /// the start of any text, so the whole text is matched first.
    static func shownNumber(_ shown: String) -> Decimal? {
        guard shown.range(of: #"^[+-]?([0-9]+\.?[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
        return Decimal(string: shown, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// A shown number rounded half away from zero (-2.5 to -3), or nil past ±Int64.max / 2, where the In hex and Rounded rows end.
    static func rounded(_ value: Decimal) -> Int64? {
        var value = value, whole = Decimal()
        NSDecimalRound(&whole, &value, 0, .plain)
        guard let i = Int64(NSDecimalNumber(decimal: whole).stringValue), i.magnitude <= UInt64(Int64.max / 2) else { return nil }
        return i
    }

    /// A shown number in English words, or nil from 10^18, where the spell-out style writes digits. That style spells a whole Decimal
    /// digit for digit, but it spells a Double, and a number with a fraction, through a Double: digits past the fifteenth can change,
    /// and from 2^55 on every number comes back as 18,014,398,509,481,984. So the fraction is spelled after the point one digit at a
    /// time, as the style itself does.
    static func inWords(_ value: Decimal) -> String? {
        guard value.magnitude < Decimal(sign: .plus, exponent: 18, significand: 1) else { return nil }
        let speller = NumberFormatter()
        speller.locale = Locale(identifier: "en_US")
        speller.numberStyle = .spellOut
        let digits = NSDecimalNumber(decimal: value.magnitude).stringValue
        guard let point = digits.firstIndex(of: ".") else { return speller.string(from: NSDecimalNumber(decimal: value)) }
        let fraction = digits[digits.index(after: point)...].map { $0.wholeNumberValue.flatMap { speller.string(from: NSNumber(value: $0)) } }
        guard let whole = speller.string(from: NSDecimalNumber(string: String(digits[..<point]))), !fraction.contains(nil) else { return nil }
        return (value < 0 ? "minus " : "") + whole + " point " + fraction.compactMap { $0 }.joined(separator: " ")
    }

    // MARK: currency

    private static let conversion = #"^\#(amount)\s*([A-Za-z]{3})\s+(?:to|in)\s+([A-Za-z]{3})$"#

    /// A typed conversion between two currencies the app has rates for: the moment worth looking for newer rates.
    static func isCurrencyQuery(_ q: String) -> Bool {
        guard let m = match(conversion, q.trimmingCharacters(in: .whitespaces)), m.count == 4 else { return false }
        return Fiat.codes.contains(m[2].uppercased()) && Fiat.codes.contains(m[3].uppercased())
    }

    private static let ageSeparator = " · "
    private static let ageForm = #"^(?:today's rate|yesterday's rate|rate of [A-Z][a-z]{2} \d{1,2}|offline, .+|built-in rate, [A-Z][a-z]{2} \d{1,2})$"#

    /// The age part of a currency detail line ("today's rate" of "100 USD · today's rate"), which the tile keeps when the amount does not fit.
    static func rateAge(in detail: String) -> String? {
        guard let r = detail.range(of: ageSeparator, options: .backwards) else { return nil }
        let tail = String(detail[r.upperBound...])
        return tail.range(of: ageForm, options: .regularExpression) != nil ? tail : nil
    }

    static func currency(_ q: String, rates: RateBook = .builtInOnly, now: Date = Date(), local: TimeZone = .current) -> [TextAnswer] {
        guard let m = match(conversion, q), m.count == 4 else { return [] }
        let from = m[2].uppercased(), to = m[3].uppercased()
        guard let n = Double(m[1].replacingOccurrences(of: ",", with: "")), let quote = rates.quote(from: from, to: to) else { return [] }
        let out = n * quote.rate
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        let shown = f.string(from: NSNumber(value: out)) ?? String(out)
        f.usesGroupingSeparator = false
        let plain = f.string(from: NSNumber(value: out)) ?? String(out)
        let echo = "\(m[1]) \(from)"
        let detail = rates.age(of: quote, today: now, zone: local).map { echo + ageSeparator + $0 } ?? echo
        return [TextAnswer(title: "= \(shown) \(to)", detail: detail, copy: plain)]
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
    /// Second line shown under the label: key count for groups, "Open app" for apps, or the target address/path.
    var subtitle: String {
        if isGroup { return "\(children.count) \(children.count == 1 ? "key" : "keys")" }
        guard let t = target else { return "" }
        if t.hasSuffix(".app") { return "Open app" }
        if t.hasPrefix("http://") || t.hasPrefix("https://") { return t }
        return (t as NSString).abbreviatingWithTildeInPath
    }
}

enum Leader {
    static let fileName = "leader.txt"

    static let sample = """
    # Leader keys: press one key, then another. One line per key:
    #   keys = label | open <app, file, folder or web address>
    # A line without "| open …" makes a group; give its keys after it, e.g. "g h" is h inside group g.
    # Backspace goes up one level, Esc returns to the root.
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

    /// Whether a glyph is mostly dark ink (™, ©, ➕), which vanishes on a dark theme because Apple Color Emoji ignores the text colour.
    /// Measured from the drawn glyph: the average luminance of its opaque pixels.
    @MainActor static func isDarkGlyph(_ glyph: String) -> Bool {
        if let hit = darkCache[glyph] { return hit }
        let side = 40
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let dark: Bool = pixels.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: glyph, attributes: [.font: CTFontCreateWithName("Apple Color Emoji" as CFString, 28, nil)]))
            ctx.textPosition = CGPoint(x: 4, y: 10)
            CTLineDraw(line, ctx)
            var weight = 0.0, lum = 0.0
            for i in stride(from: 0, to: buf.count, by: 4) {
                let a = Double(buf[i + 3]) / 255
                guard a > 0 else { continue }
                // Premultiplied: channel / alpha is the ink colour.
                lum += (0.299 * Double(buf[i]) + 0.587 * Double(buf[i + 1]) + 0.114 * Double(buf[i + 2])) / 255
                weight += a
            }
            return weight > 0 && lum / weight < 0.3
        }
        darkCache[glyph] = dark
        return dark
    }
    @MainActor private static var darkCache: [String: Bool] = [:]

    /// Default frequently used emojis shown first when no query is typed, matching the canvas prototype.
    static let defaultFrequent: [String] = ["😀", "😂", "❤️", "👍", "🔥", "✨", "🎉", "🚀", "👀", "🤔", "👋", "👏", "✅", "☕", "☀️", "⭐"]
    private static func stripVS16(_ s: String) -> String { s.replacingOccurrences(of: "\u{FE0F}", with: "") }
    private static let recentFile = "emoji-recent.json"
    private static let maxRecent = 24

    @MainActor private static var recentGlyphs: [String] = []
    @MainActor private static var loadedDir: String?

    @MainActor static func loadRecent(dir: String?) {
        guard let dir, loadedDir != dir else { return }
        loadedDir = dir
        let path = dir + "/" + recentFile
        if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            recentGlyphs = list
        } else {
            recentGlyphs = []
        }
    }

    @MainActor static func recordUse(_ glyph: String, dir: String?) {
        loadRecent(dir: dir)
        recentGlyphs.removeAll { $0 == glyph }
        recentGlyphs.insert(glyph, at: 0)
        if recentGlyphs.count > maxRecent { recentGlyphs = Array(recentGlyphs.prefix(maxRecent)) }
        guard let dir, let data = try? JSONEncoder().encode(recentGlyphs) else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? data.write(to: URL(fileURLWithPath: dir + "/" + recentFile), options: .atomic)
    }

    @MainActor static func clearRecent(dir: String?) {
        recentGlyphs = []
        loadedDir = nil
        if let dir { try? FileManager.default.removeItem(atPath: dir + "/" + recentFile) }
    }

    /// Items whose name holds every word typed; an empty query lists only the frequently used ones (recent first), the rest of the catalog is reached by typing.
    @MainActor static func search(_ q: String, dir: String? = nil) -> [EmojiItem] {
        let words = q.lowercased().split(separator: " ").map(String.init)
        guard !words.isEmpty else {
            loadRecent(dir: dir)
            let byGlyph = Dictionary(all.map { (stripVS16($0.glyph), $0) }, uniquingKeysWith: { first, _ in first })
            var seen = Set<String>()
            var head: [EmojiItem] = []
            for g in recentGlyphs + defaultFrequent {
                let key = stripVS16(g)
                guard seen.insert(key).inserted, let item = byGlyph[key] else { continue }
                head.append(item)
            }
            return head
        }
        let hits = all.filter { e in words.allSatisfy { e.name.contains($0) } }
        // Names that start with the word come first: “heart” before “broken heart”.
        let first = words[0]
        return hits.filter { $0.name.hasPrefix(first) || $0.name.contains(" " + first) } + hits.filter { !($0.name.hasPrefix(first) || $0.name.contains(" " + first)) }
    }
}

/// The emoji grid: 6 columns, Frequently used first, with the chosen emoji highlighted in pink (or the solid theme's accent).
/// Four rows show; the rest scroll with the trackpad, and the name line stays put under them.
@MainActor
final class EmojiGrid: NSView {
    static let columns = 6
    static let visibleRows = 4
    static let cellWidth: CGFloat = 58
    static let cellHeight: CGFloat = 48
    var items: [EmojiItem] = []
    var selected = 0
    var hovered: Int?
    var theme: Theme?
    var firstRow = 0
    override var isFlipped: Bool { true }
    private let scroll = NSScrollView()
    private let doc = EmojiCells()
    private var scrolledTo = -1
    private var shownRows: Int { max(1, min(Self.visibleRows, (items.count + Self.columns - 1) / Self.columns)) }
    private var allRows: Int { max(1, (items.count + Self.columns - 1) / Self.columns) }
    override var intrinsicContentSize: NSSize { NSSize(width: CGFloat(Self.columns) * Self.cellWidth, height: CGFloat(shownRows) * Self.cellHeight + 26) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .automatic
        scroll.horizontalScrollElasticity = .none
        scroll.borderType = .noBorder
        scroll.contentView.drawsBackground = false
        scroll.documentView = doc
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// VoiceOver walks the cells as a list of named buttons. The elements are made when a screen reader asks and dropped when the cells or the scroll change,
    /// so the full catalog costs nothing otherwise.
    private var cellElements: [NSAccessibilityElement]?

    private func makeCellElements() -> [NSAccessibilityElement] {
        let originX = max(0, (bounds.width - CGFloat(Self.columns) * Self.cellWidth) / 2)
        let scrolled = scroll.contentView.bounds.origin.y
        return items.indices.map { i in
            let e = NSAccessibilityElement()
            e.setAccessibilityRole(.button)
            e.setAccessibilityLabel(items[i].name)
            e.setAccessibilityParent(self)
            e.setAccessibilitySelected(i == selected)
            e.setAccessibilityFrameInParentSpace(NSRect(x: originX + CGFloat(i % Self.columns) * Self.cellWidth, y: CGFloat(i / Self.columns) * Self.cellHeight - scrolled, width: Self.cellWidth, height: Self.cellHeight))
            return e
        }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .list }
    override func accessibilityLabel() -> String? { "Emoji, \(items.count) \(items.count == 1 ? "result" : "results")" }
    override func accessibilityChildren() -> [Any]? {
        if cellElements == nil { cellElements = makeCellElements() }
        return cellElements
    }
    override func accessibilitySelectedChildren() -> [Any]? {
        guard items.indices.contains(selected), let all = accessibilityChildren() as? [NSAccessibilityElement], all.indices.contains(selected) else { return [] }
        return [all[selected]]
    }
    var debugSpokenSelected: String { (accessibilitySelectedChildren() as? [NSAccessibilityElement])?.first?.accessibilityLabel() ?? "" }
    var debugSpokenCount: Int { accessibilityChildren()?.count ?? 0 }

    func set(_ items: [EmojiItem], selected: Int) {
        let before = (self.items.count, self.selected, self.items.first?.glyph)
        self.items = items
        self.selected = max(0, min(selected, max(items.count - 1, 0)))
        cellElements = nil
        if before != (items.count, self.selected, items.first?.glyph) {
            NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        }
        let row = items.isEmpty ? 0 : self.selected / Self.columns
        if row < firstRow { firstRow = row } else if row >= firstRow + Self.visibleRows { firstRow = row - Self.visibleRows + 1 }
        if items.isEmpty { firstRow = 0 }
        invalidateIntrinsicContentSize()
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let h = CGFloat(shownRows) * Self.cellHeight
        scroll.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        let rows = items.isEmpty ? 1 : allRows
        doc.frame = NSRect(x: 0, y: 0, width: bounds.width, height: CGFloat(rows) * Self.cellHeight)
        doc.originX = max(0, (bounds.width - CGFloat(Self.columns) * Self.cellWidth) / 2)
        doc.items = items
        doc.selected = selected
        doc.hovered = hovered
        doc.theme = theme
        doc.needsDisplay = true
        if selected != scrolledTo {
            let row = items.isEmpty ? 0 : selected / Self.columns
            scroll.contentView.scrollToVisible(NSRect(x: 0, y: CGFloat(row) * Self.cellHeight, width: 8, height: Self.cellHeight))
            scrolledTo = selected
        }
        firstRow = max(0, Int(scroll.contentView.bounds.origin.y / Self.cellHeight))
        cellElements = nil
    }

    /// The cell under a point in window coordinates, if it lands on one.
    func index(at windowPoint: NSPoint) -> Int? {
        let local = convert(windowPoint, from: nil)
        guard scroll.frame.contains(local) else { return nil }
        let p = doc.convert(local, from: self)
        let x = p.x - doc.originX
        guard x >= 0, x < CGFloat(Self.columns) * Self.cellWidth, p.y >= 0 else { return nil }
        let i = Int(p.y / Self.cellHeight) * Self.columns + Int(x / Self.cellWidth)
        return items.indices.contains(i) ? i : nil
    }

    override func draw(_ dirtyRect: NSRect) {
        foot.draw(at: footOrigin)
    }

    /// The line under the grid: the chosen emoji's name and the keys that use it.
    private var foot: NSAttributedString {
        let name = items.indices.contains(selected) ? items[selected].name : (items.isEmpty ? "No emoji for that name" : "")
        return NSAttributedString(string: name + (items.isEmpty ? "" : "  ·  ↵ Copy  ·  ⌘↵ Paste"), attributes: [.font: theme?.font(-3, weight: .medium) ?? .systemFont(ofSize: 10), .foregroundColor: theme?.secondary ?? .secondaryLabelColor])
    }
    private var footOrigin: NSPoint { NSPoint(x: max(0, (bounds.width - CGFloat(Self.columns) * Self.cellWidth) / 2) + 6, y: CGFloat(shownRows) * Self.cellHeight + 6) }
    /// The footer's text and box in this view, for the contrast proof.
    var debugFoot: (text: String, rect: NSRect) { let f = foot; return (f.string, NSRect(origin: footOrigin, size: f.size())) }
}

/// The cells of the emoji grid, origin at the top, so the scroll view can move them.
private final class EmojiCells: NSView {
    override var isFlipped: Bool { true }
    var items: [EmojiItem] = []
    var selected = 0
    var hovered: Int?
    var theme: Theme?
    var originX: CGFloat = 0
    override func draw(_ dirtyRect: NSRect) {
        let font = NSFont(name: "Apple Color Emoji", size: 28) ?? .systemFont(ofSize: 28)
        let fill: NSColor = theme.map { Shell.rowFill(.emoji, $0) } ?? Theme.color("#FF375F")
        let hover = theme.map { Shell.hoverFill($0) }
        for i in items.indices {
            let col = i % EmojiGrid.columns, row = i / EmojiGrid.columns
            let r = NSRect(x: originX + CGFloat(col) * EmojiGrid.cellWidth, y: CGFloat(row) * EmojiGrid.cellHeight, width: EmojiGrid.cellWidth, height: EmojiGrid.cellHeight)
            if i == selected || i == hovered {
                let pill = NSBezierPath(roundedRect: r.insetBy(dx: 5, dy: 2), xRadius: 10, yRadius: 10)
                (i == selected ? fill : hover ?? fill).setFill()
                pill.fill()
            }
            if theme?.isDark == true, EmojiCatalog.isDarkGlyph(items[i].glyph) {
                NSColor(white: 0.92, alpha: 1).setFill()
                NSBezierPath(roundedRect: r.insetBy(dx: 9, dy: 6), xRadius: 8, yRadius: 8).fill()
            }
            let g = items[i].glyph as NSString
            let size = g.size(withAttributes: [.font: font])
            g.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: [.font: font])
        }
    }
}

