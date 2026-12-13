import Foundation

/// One currency's rate, in units per 1 EUR, and the day (yyyy-MM-dd) the rate is for.
struct RateEntry: Equatable, Codable, Sendable {
    var rate: Double
    var date: String
    init(_ rate: Double, _ date: String) { self.rate = rate; self.date = date }
}

/// The currencies Qwerky converts: the ones in the built-in table, which `scripts/update-rates.sh` fills with the currencies Frankfurter lists as
/// money. Its whole table also carries crypto tokens and metals, which are left out.
enum Fiat {
    static let codes: Set<String> = Set(Rates.table.keys)
}

/// The request for the rate table and the check of what comes back.
enum RateFeed {
    static let host = "api.frankfurter.dev"
    static let url = URL(string: "https://\(host)/v2/rates?base=EUR")!
    static let timeout: TimeInterval = 10
    static let maxBytes = 1_000_000
    /// A table smaller than this is a partial or wrong answer; Frankfurter serves 161 fiat currencies.
    static let minCurrencies = 100
    /// A dollar further than this from the built-in one means a wrong table, not a market move.
    static let dollarTolerance = 0.5

    static func request(etag: String?) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = "GET"
        r.httpShouldHandleCookies = false
        r.setValue("Qwerky", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        return r
    }

    static func isDay(_ s: String) -> Bool { RateDay.parts(s) != nil }

    /// The fiat part of Frankfurter's answer, or nil when a fiat record is malformed or the table is not plausible.
    /// Rows for crypto and metals are never read beyond their code, so one bad token row cannot reject the table.
    static func parse(_ data: Data, now: Date) -> [String: RateEntry]? {
        struct Row: Decodable { let date: String?; let base: String?; let quote: String?; let rate: Double? }
        guard data.count <= maxBytes, let rows = try? JSONDecoder().decode([Row].self, from: data) else { return nil }
        let latestAllowed = RateDay.string(now.addingTimeInterval(2 * 86400))
        var table: [String: RateEntry] = [:]
        for r in rows {
            guard let quote = r.quote, Fiat.codes.contains(quote) else { continue }
            guard r.base == "EUR", let date = r.date, isDay(date), date <= latestAllowed, let rate = r.rate, rate.isFinite, rate > 0, rate < 1e12 else { return nil }
            guard table[quote] == nil else { return nil }
            table[quote] = RateEntry(rate, date)
        }
        if let eur = table["EUR"], eur.rate != 1 { return nil }
        guard table.count >= minCurrencies, ["USD", "GBP", "JPY"].allSatisfy({ table[$0] != nil }) else { return nil }
        if let usd = table["USD"]?.rate, let known = Rates.table["USD"]?.rate, abs(usd / known - 1) > dollarTolerance { return nil }
        if table["EUR"] == nil, let newest = table.values.map(\.date).max() { table["EUR"] = RateEntry(1, newest) }
        return table
    }
}

/// Calendar days as the table writes them (yyyy-MM-dd). Plain arithmetic: this runs for every rate each time the saved table is read.
enum RateDay {
    private static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    static func parts(_ s: String) -> (year: Int, month: Int, day: Int)? {
        let u = Array(s.utf8)
        guard u.count == 10, u[4] == 45, u[7] == 45 else { return nil }
        func num(_ r: Range<Int>) -> Int? { r.reduce(0 as Int?) { acc, i in acc.flatMap { a in (48...57).contains(u[i]) ? a * 10 + Int(u[i]) - 48 : nil } } }
        guard let y = num(0..<4), let m = num(5..<7), let d = num(8..<10), (1...12).contains(m), d >= 1 else { return nil }
        let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        let longest = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][m - 1]
        return d <= longest ? (y, m, d) : nil
    }

    static func string(_ d: Date, in zone: TimeZone = TimeZone(identifier: "UTC")!) -> String {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = zone
        let x = c.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", x.year!, x.month!, x.day!)
    }

    /// "Dec 11" for "2026-12-11".
    static func short(_ s: String) -> String {
        guard let p = parts(s) else { return s }
        return "\(months[p.month - 1]) \(p.day)"
    }
}

/// The table saved as rates.json in the data folder.
struct SavedRates: Codable, Equatable {
    var source = RateFeed.host
    var fetchedAt: Date
    var etag: String?
    var rates: [String: RateEntry]

    static let fileName = "rates.json"

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        return e
    }

    static func load(dir: String) -> SavedRates? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: dir + "/" + fileName)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        guard let s = try? d.decode(SavedRates.self, from: data), s.isPlausible else { return nil }
        return s
    }

    /// A file a person edited or a crash cut short must not become the table.
    var isPlausible: Bool {
        rates.count >= RateFeed.minCurrencies && ["USD", "GBP", "JPY"].allSatisfy { rates[$0] != nil }
            && rates.allSatisfy { $0.value.rate.isFinite && $0.value.rate > 0 && RateFeed.isDay($0.value.date) }
    }

    func save(dir: String) throws {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try Self.encoder.encode(self).write(to: URL(fileURLWithPath: dir + "/" + Self.fileName), options: .atomic)
    }
}

/// Everything a conversion reads: the saved table, if any, beside the one built into the version.
struct RateBook: Equatable, Sendable {
    var saved: [String: RateEntry]? = nil
    var builtIn: [String: RateEntry] = Rates.table
    /// The last attempt to fetch failed and the saved table has not been replaced since.
    var offline = false

    static let builtInOnly = RateBook()

    struct Quote: Equatable {
        /// Units of the target currency per unit of the source.
        let rate: Double
        /// The day of the older of the two rates; nil when no rate was involved (EUR to EUR).
        let date: String?
        /// A rate from the built-in table was used.
        let builtIn: Bool
    }

    /// One pair always comes from one table: the one that holds both currencies and has the newer day for the pair, the saved one on a tie.
    /// EUR is the base of both tables, so it counts as held by either.
    func quote(from: String, to: String) -> Quote? {
        func quote(in table: [String: RateEntry], builtIn: Bool) -> Quote? {
            func rate(_ code: String) -> RateEntry? { code == "EUR" ? RateEntry(1, "") : table[code] }
            guard let a = rate(from), let b = rate(to) else { return nil }
            // EUR has no day of its own.
            let days = [from == "EUR" ? nil : a.date, to == "EUR" ? nil : b.date].compactMap { $0 }
            return Quote(rate: b.rate / a.rate, date: days.min(), builtIn: builtIn)
        }
        let s = saved.flatMap { quote(in: $0, builtIn: false) }, b = quote(in: builtIn, builtIn: true)
        switch (s, b) {
        case let (s?, b?): return (s.date ?? "") >= (b.date ?? "") ? s : b
        case let (s?, nil): return s
        case let (nil, b?): return b
        default: return nil
        }
    }

    /// The newest day in the tables that answer: what Settings says the rates are dated.
    var newestDay: String { max(saved?.values.map(\.date).max() ?? "", builtIn.values.map(\.date).max() ?? "") }

    /// The words after the amount on the tile: "today's rate", "yesterday's rate", "rate of Dec 11", "offline, rate of Dec 10", "built-in rate, Dec 11".
    func age(of q: Quote, today: Date, zone: TimeZone) -> String? {
        guard let date = q.date else { return nil }
        let day = RateDay.short(date)
        if q.builtIn { return "built-in rate, \(day)" }
        let todayString = RateDay.string(today, in: zone)
        let yesterday = RateDay.string(today.addingTimeInterval(-86400), in: zone)
        let when = date >= todayString ? "today's rate" : date == yesterday ? "yesterday's rate" : "rate of \(day)"
        return offline ? "offline, \(when)" : when
    }
}

/// Fetches the table when a currency conversion is typed, keeps it in rates.json and says what it holds.
/// It never fetches by itself: the only entry point is `refreshIfNeeded()`, called when a conversion is typed.
@MainActor
final class RateService {
    typealias Fetch = (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let freshFor: TimeInterval = 6 * 3600
    static let retryAfter: TimeInterval = 15 * 60

    private let dir: String
    private let fetch: Fetch
    private let now: () -> Date
    private let enabled: () -> Bool
    private let zone: TimeZone
    /// Called after a fetch ends, whatever came of it, so the tile can show the new table or the offline label.
    var onChange: (() -> Void)?
    private(set) var saved: SavedRates?
    private var failedAt: Date?
    private var inFlight = false
    /// Bumped by `erase()` so a fetch that began earlier cannot write the file back.
    private var epoch = 0

    init(dir: String, fetch: @escaping Fetch = RateService.liveFetch, now: @escaping () -> Date = Date.init, zone: TimeZone = .current, enabled: @escaping () -> Bool) {
        self.dir = dir
        self.zone = zone
        self.fetch = fetch
        self.now = now
        self.enabled = enabled
        saved = SavedRates.load(dir: dir)
    }

    var book: RateBook {
        let offline = enabled() && failedAt.map { $0 > (saved?.fetchedAt ?? .distantPast) } == true
        return RateBook(saved: saved?.rates, offline: offline)
    }

    /// The moment and time zone that decide whether a rate is today's, so a proof can fix them.
    var clock: (now: Date, zone: TimeZone) { (now(), zone) }

    var isStale: Bool {
        guard let s = saved else { return true }
        let age = now().timeIntervalSince(s.fetchedAt)
        return age >= Self.freshFor || age < 0
    }

    func refreshIfNeeded() {
        guard enabled(), !inFlight, isStale else { return }
        if let f = failedAt, now().timeIntervalSince(f) >= 0, now().timeIntervalSince(f) < Self.retryAfter { return }
        inFlight = true
        let started = epoch
        let etag = saved?.etag
        Task { [weak self, fetch] in
            let result: (Data, HTTPURLResponse)?
            do { result = try await fetch(RateFeed.request(etag: etag)) } catch { result = nil }
            self?.finish(result, epoch: started)
        }
    }

    private func finish(_ result: (Data, HTTPURLResponse)?, epoch started: Int) {
        guard started == epoch else { return }
        inFlight = false
        let at = now()
        if !enabled() { return }
        if let (data, resp) = result, resp.statusCode == 200, let rates = RateFeed.parse(data, now: at) {
            let next = SavedRates(fetchedAt: at, etag: resp.value(forHTTPHeaderField: "ETag"), rates: rates)
            if (try? next.save(dir: dir)) != nil { saved = next; failedAt = nil } else { failedAt = at }
        } else if let (_, resp) = result, resp.statusCode == 304, var s = saved {
            s.fetchedAt = at
            if (try? s.save(dir: dir)) != nil { saved = s; failedAt = nil } else { failedAt = at }
        } else {
            failedAt = at
        }
        onChange?()
    }

    /// Delete all data: the file, the table in memory and any fetch under way.
    func erase() {
        epoch += 1
        inFlight = false
        saved = nil
        failedAt = nil
        try? FileManager.default.removeItem(atPath: dir + "/" + SavedRates.fileName)
    }

    /// An ephemeral session: no cookies, no disk cache, nothing kept between requests.
    nonisolated static func liveFetch(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = RateFeed.timeout
        c.timeoutIntervalForResource = RateFeed.timeout
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: c)
        defer { session.finishTasksAndInvalidate() }
        let (data, resp) = try await session.data(for: request)
        // A redirect off the rate host would hand the answer to someone else.
        guard let http = resp as? HTTPURLResponse, http.url?.host == RateFeed.host else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}
