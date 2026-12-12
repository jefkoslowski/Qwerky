import Foundation

/// One currency's rate, in units per 1 EUR, and the day (yyyy-MM-dd) the rate is for.
struct RateEntry: Equatable, Codable, Sendable {
    var rate: Double
    var date: String
    init(_ rate: Double, _ date: String) { self.rate = rate; self.date = date }
}

/// The currencies Qwerky converts. Frankfurter's whole table also carries crypto tokens and metals, which are not money to convert here.
enum Fiat {
    /// ISO 4217's "X" codes are mostly not currencies (metals, test and fund codes); these six are, and the IMF's XDR is one Frankfurter lists.
    private static let xCurrencies: Set<String> = ["XAF", "XCD", "XCG", "XDR", "XOF", "XPF"]
    /// Money Frankfurter lists that ISO 4217 does not: the COMESA dollar and the Guernsey, Manx and Jersey pounds.
    private static let outsideISO: Set<String> = ["CMD", "GGP", "IMP", "JEP"]
    static let codes: Set<String> = Set(Locale.Currency.isoCurrencies.map(\.identifier).filter { !$0.hasPrefix("X") || xCurrencies.contains($0) }).union(outsideISO)
}

/// The request for the rate table and the check of what comes back.
enum RateFeed {
    static let host = "api.frankfurter.dev"
    static let url = URL(string: "https://\(host)/v2/rates?base=EUR")!
    static let timeout: TimeInterval = 10
    static let maxBytes = 1_000_000
    /// A table smaller than this is a partial or wrong answer; Frankfurter serves 161 fiat currencies.
    static let minCurrencies = 100

    static func request(etag: String?) -> URLRequest {
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = "GET"
        r.httpShouldHandleCookies = false
        r.setValue("Qwerky", forHTTPHeaderField: "User-Agent")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let etag { r.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        return r
    }

    static func isDay(_ s: String) -> Bool {
        guard s.count == 10, let d = RateDay.date(s) else { return false }
        return RateDay.string(d) == s
    }

    /// The fiat part of Frankfurter's answer, or nil when any record is malformed or the table is not plausible.
    static func parse(_ data: Data, now: Date) -> [String: RateEntry]? {
        struct Row: Decodable { let date: String; let base: String; let quote: String; let rate: Double }
        guard data.count <= maxBytes, let rows = try? JSONDecoder().decode([Row].self, from: data) else { return nil }
        let latestAllowed = RateDay.string(now.addingTimeInterval(2 * 86400))
        var table: [String: RateEntry] = [:]
        for r in rows {
            guard r.base == "EUR", isDay(r.date), r.date <= latestAllowed, r.rate.isFinite, r.rate > 0, r.rate < 1e12 else { return nil }
            guard Fiat.codes.contains(r.quote) else { continue }
            guard table[r.quote] == nil else { return nil }
            table[r.quote] = RateEntry(r.rate, r.date)
        }
        if let eur = table["EUR"], eur.rate != 1 { return nil }
        guard table.count >= minCurrencies, ["USD", "GBP", "JPY"].allSatisfy({ table[$0] != nil }) else { return nil }
        if table["EUR"] == nil, let newest = table.values.map(\.date).max() { table["EUR"] = RateEntry(1, newest) }
        return table
    }
}

/// Calendar days as the table writes them, in UTC like the sources that publish them.
enum RateDay {
    private static func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = format
        return f
    }
    static let utc = TimeZone(identifier: "UTC")!
    static func date(_ s: String) -> Date? { formatter("yyyy-MM-dd", utc).date(from: s) }
    static func string(_ d: Date, in zone: TimeZone = utc) -> String { formatter("yyyy-MM-dd", zone).string(from: d) }
    /// "Dec 11" for "2026-12-11".
    static func short(_ s: String) -> String {
        guard let d = date(s) else { return s }
        return formatter("MMM d", utc).string(from: d)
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

    /// The newest rate for a currency, the saved one when the days are equal.
    private func entry(_ code: String) -> (entry: RateEntry, builtIn: Bool)? {
        let s = saved?[code], b = builtIn[code]
        switch (s, b) {
        case let (s?, b?): return s.date >= b.date ? (s, false) : (b, true)
        case let (s?, nil): return (s, false)
        case let (nil, b?): return (b, true)
        default: return nil
        }
    }

    func quote(from: String, to: String) -> Quote? {
        guard let a = entry(from), let b = entry(to) else { return nil }
        // EUR is the base, so it has no day of its own.
        let days = [from == "EUR" ? nil : a.entry.date, to == "EUR" ? nil : b.entry.date].compactMap { $0 }
        let usedBuiltIn = (from != "EUR" && a.builtIn) || (to != "EUR" && b.builtIn)
        return Quote(rate: b.entry.rate / a.entry.rate, date: days.min(), builtIn: usedBuiltIn)
    }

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
