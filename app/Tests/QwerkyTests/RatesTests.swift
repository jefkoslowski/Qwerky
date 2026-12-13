import XCTest
@testable import Qwerky

/// Intent: Text mode converts currency with live exchange rates from Frankfurter, falls back to the newest local table, fetches only when a
/// conversion is typed and the saved table is over 6 hours old, and says how old the rate is.
/// The fixture is a real answer of https://api.frankfurter.dev/v2/rates?base=EUR (200 records: 161 fiat currencies, crypto tokens and metals).
final class RatesTests: XCTestCase {
    static let etag = "\"5e6d5be660363a74a08c925122c90847\""
    let noon = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
    let utc = TimeZone(identifier: "UTC")!

    func realResponse() throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/frankfurter-rates-2026-12-12.json"))
    }

    func book(saved: [String: RateEntry]? = nil, offline: Bool = false) -> RateBook {
        RateBook(saved: saved, builtIn: ["EUR": RateEntry(1, "2026-12-11"), "USD": RateEntry(1.0856, "2026-12-11"), "BRL": RateEntry(6.0, "2026-12-10")], offline: offline)
    }

    // MARK: the answer

    func testRealResponseKeepsTheFiatCurrenciesOnly() throws {
        let t = try XCTUnwrap(RateFeed.parse(realResponse(), now: noon))
        XCTAssertEqual(t.count, 161)
        XCTAssertEqual(t["USD"], RateEntry(1.0822, "2026-12-12"))
        XCTAssertEqual(t["BRL"], RateEntry(6.1983, "2026-12-12"))
        XCTAssertEqual(t["EUR"], RateEntry(1, "2026-12-12"))
        XCTAssertEqual(t["XOF"]?.rate, 655.96)
        for notMoney in ["BTC", "ADA", "AAVE", "XAU", "XAG"] { XCTAssertNil(t[notMoney], notMoney) }
    }

    func testTableWithAnyMalformedRecordIsRejected() throws {
        var rows = try XCTUnwrap(JSONSerialization.jsonObject(with: realResponse()) as? [[String: Any]])
        func parse(_ edit: (inout [[String: Any]]) -> Void) -> [String: RateEntry]? {
            var r = rows
            edit(&r)
            return RateFeed.parse(try! JSONSerialization.data(withJSONObject: r), now: noon)
        }
        let usd = rows.firstIndex { $0["quote"] as? String == "USD" }!
        XCTAssertNotNil(parse { _ in })
        XCTAssertNil(parse { $0[usd]["rate"] = 2.0 }, "a dollar over 50% above the built-in one")
        XCTAssertNil(parse { $0[usd]["rate"] = 0.5 }, "a dollar over 50% below the built-in one")
        XCTAssertNotNil(parse { $0[usd]["rate"] = 1.2 }, "a dollar that moved 11%")
        let btc = rows.firstIndex { $0["quote"] as? String == "BTC" }!
        XCTAssertNotNil(parse { $0[btc]["rate"] = NSNull() }, "a token row with no rate is not read")
        XCTAssertNotNil(parse { $0[btc]["date"] = "garbage"; $0[btc]["base"] = "USD" }, "a token row with a bad day and base is not read")
        XCTAssertNil(parse { $0[usd]["rate"] = -1.0 }, "negative rate")
        XCTAssertNil(parse { $0[usd]["rate"] = 0.0 }, "zero rate")
        XCTAssertNil(parse { $0[usd]["base"] = "USD" }, "another base")
        XCTAssertNil(parse { $0[usd]["date"] = "2026-13-45" }, "impossible day")
        XCTAssertNil(parse { $0[usd]["date"] = "2027-01-30" }, "a day weeks ahead")
        XCTAssertNil(parse { $0.append($0[usd]) }, "a currency twice")
        XCTAssertNil(parse { $0 = $0.filter { $0["quote"] as? String != "USD" } }, "no dollar")
        XCTAssertNil(parse { $0 = Array($0.prefix(40)) }, "a partial table")
        XCTAssertNil(parse { $0[usd].removeValue(forKey: "rate") }, "a record without a rate")
        XCTAssertNil(RateFeed.parse(Data("{\"message\":\"unavailable\"}".utf8), now: noon))
        rows = []
        XCTAssertNil(RateFeed.parse(try JSONSerialization.data(withJSONObject: rows), now: noon))
    }

    func testFiatCodes() {
        XCTAssertTrue(Fiat.codes.isSuperset(of: ["USD", "EUR", "BRL", "JPY", "XOF", "XPF", "XDR"]))
        XCTAssertTrue(Fiat.codes.isDisjoint(with: ["BTC", "XAU", "XAG", "XPD", "XPT", "XXX", "DEM", "FRF"]))
        XCTAssertFalse(TextEngine.isCurrencyQuery("100 usd to dem"), "an obsolete currency has no rate to fetch for")
    }

    // MARK: the request

    func testRequestIsOneGetOfTheWholeTableAsQwerkyWithTheSavedETag() {
        let r = RateFeed.request(etag: Self.etag)
        XCTAssertEqual(r.url?.absoluteString, "https://api.frankfurter.dev/v2/rates?base=EUR")
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertEqual(r.timeoutInterval, 10)
        XCTAssertEqual(r.value(forHTTPHeaderField: "User-Agent"), "Qwerky")
        XCTAssertEqual(r.value(forHTTPHeaderField: "If-None-Match"), Self.etag)
        XCTAssertFalse(r.httpShouldHandleCookies)
        XCTAssertEqual(r.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertNil(RateFeed.request(etag: nil).value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertNil(r.httpBody)
    }

    // MARK: the answer on the tile

    func testBuiltInRateAnswersWithItsDay() {
        let a = TextEngine.quick("100 usd to eur", now: noon, local: utc, rates: book())
        XCTAssertEqual(a.first?.title, "= 92.11 EUR")
        XCTAssertEqual(a.first?.detail, "100 USD · built-in rate, Dec 11")
        XCTAssertEqual(a.first?.copy, "92.11")
    }

    func testSavedRateNewerThanTheBuiltInOneWinsAndIsLabelledByAge() {
        func detail(_ day: String, offline: Bool = false) -> String? {
            TextEngine.quick("100 usd to eur", now: noon, local: utc, rates: book(saved: ["USD": RateEntry(1.1, day)], offline: offline)).first?.detail
        }
        XCTAssertEqual(TextEngine.quick("100 usd to eur", now: noon, local: utc, rates: book(saved: ["USD": RateEntry(1.1, "2026-12-12")])).first?.title, "= 90.91 EUR")
        XCTAssertEqual(detail("2026-12-12"), "100 USD · today's rate")
        XCTAssertEqual(detail("2026-12-11"), "100 USD · yesterday's rate", "a saved rate of the same day as the built-in one is the saved one")
        XCTAssertEqual(detail("2026-12-12", offline: true), "100 USD · offline, today's rate")
        // A saved rate older than the built-in one loses to it.
        XCTAssertEqual(detail("2026-12-09"), "100 USD · built-in rate, Dec 11")
    }

    func testRateOfADayAndOfflineForASavedTable() {
        let saved = ["USD": RateEntry(1.1, "2026-12-10"), "EUR": RateEntry(1, "2026-12-10")]
        let b = RateBook(saved: saved, builtIn: ["USD": RateEntry(1.0, "2026-12-01"), "EUR": RateEntry(1, "2026-12-01")])
        XCTAssertEqual(TextEngine.quick("100 usd to eur", now: noon, local: utc, rates: b).first?.detail, "100 USD · rate of Dec 10")
        var off = b
        off.offline = true
        XCTAssertEqual(TextEngine.quick("100 usd to eur", now: noon, local: utc, rates: off).first?.detail, "100 USD · offline, rate of Dec 10")
    }

    func testAPairIsDatedByTheOlderCurrency() {
        let b = RateBook(saved: ["USD": RateEntry(1.1, "2026-12-12"), "BRL": RateEntry(6.6, "2026-12-10")], builtIn: [:])
        let a = TextEngine.quick("100 usd to brl", now: noon, local: utc, rates: b)
        XCTAssertEqual(a.first?.title, "= 600.00 BRL")
        XCTAssertEqual(a.first?.detail, "100 USD · rate of Dec 10")
    }

    func testAPairNeverMixesTablesAndTakesTheOneWithTheNewerDay() {
        // Saved holds both currencies but is older for the pair than the built-in table: the built-in table answers, with its own rates.
        let b = RateBook(saved: ["USD": RateEntry(1.1, "2026-12-12"), "BRL": RateEntry(6.6, "2026-12-09")], builtIn: ["USD": RateEntry(1.0856, "2026-12-11"), "BRL": RateEntry(6.0, "2026-12-10")])
        let a = TextEngine.quick("100 usd to brl", now: noon, local: utc, rates: b)
        XCTAssertEqual(a.first?.title, "= 552.69 BRL")
        XCTAssertEqual(a.first?.detail, "100 USD · built-in rate, Dec 10")
        // Saved lacks the second currency: the table that has both answers.
        let c = RateBook(saved: ["USD": RateEntry(1.1, "2026-12-12")], builtIn: ["USD": RateEntry(1.0856, "2026-12-11"), "BRL": RateEntry(6.0, "2026-12-10")])
        XCTAssertEqual(TextEngine.quick("100 usd to brl", now: noon, local: utc, rates: c).first?.title, "= 552.69 BRL")
    }

    func testNewestDayIsWhatTheSettingsRowSays() {
        XCTAssertEqual(book(saved: ["USD": RateEntry(1.1, "2026-12-12")]).newestDay, "2026-12-12")
        XCTAssertEqual(book().newestDay, "2026-12-11")
        XCTAssertEqual(RateDay.short(book().newestDay), "Dec 11")
    }

    func testDaysAreCheckedAsCalendarDays() {
        XCTAssertTrue(RateFeed.isDay("2028-02-29"))
        XCTAssertFalse(RateFeed.isDay("2026-02-29"))
        XCTAssertFalse(RateFeed.isDay("2026-12-1x"))
        XCTAssertFalse(RateFeed.isDay("26-12-12"))
        XCTAssertEqual(RateDay.string(ISO8601DateFormatter().date(from: "2026-12-12T23:30:00Z")!, in: TimeZone(identifier: "Asia/Tokyo")!), "2026-12-13")
    }

    func testTodayIsTheLocalDay() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        let lateEvening = ISO8601DateFormatter().date(from: "2026-12-12T20:00:00Z")!   // Dec 13, 5 AM in Tokyo
        let b = RateBook(saved: ["USD": RateEntry(1.1, "2026-12-12")], builtIn: [:])
        XCTAssertEqual(TextEngine.quick("1 usd to eur", now: lateEvening, local: utc, rates: b.withEuro("2026-12-12")).first?.detail, "1 USD · today's rate")
        XCTAssertEqual(TextEngine.quick("1 usd to eur", now: lateEvening, local: tokyo, rates: b.withEuro("2026-12-12")).first?.detail, "1 USD · yesterday's rate")
    }

    func testAnUnknownCurrencyGivesNoAnswer() {
        XCTAssertTrue(TextEngine.quick("100 usd to xyz", now: noon, local: utc, rates: book()).isEmpty)
    }

    func testAgeIsRecognisedInTheDetailLineAndAmountIsNot() {
        XCTAssertEqual(TextEngine.rateAge(in: "100,000,000 USD · offline, rate of Dec 10"), "offline, rate of Dec 10")
        XCTAssertEqual(TextEngine.rateAge(in: "5 EUR · built-in rate, Dec 11"), "built-in rate, Dec 11")
        XCTAssertEqual(TextEngine.rateAge(in: "5 EUR · yesterday's rate"), "yesterday's rate")
        XCTAssertNil(TextEngine.rateAge(in: "Tokyo · UTC+9"))
        XCTAssertNil(TextEngine.rateAge(in: "Calculator · 19*2"))
    }

    func testOnlyAConversionOfTwoCurrencyCodesCountsAsOne() {
        XCTAssertTrue(TextEngine.isCurrencyQuery("100 usd to eur"))
        XCTAssertTrue(TextEngine.isCurrencyQuery("1,000.50 BRL in JPY"))
        XCTAssertFalse(TextEngine.isCurrencyQuery("100 usd to xyz"))
        XCTAssertFalse(TextEngine.isCurrencyQuery("5 km to mi"))
        XCTAssertFalse(TextEngine.isCurrencyQuery("12*3"))
        XCTAssertFalse(TextEngine.isCurrencyQuery("100 usd to btc"))
    }

    // MARK: the setting

    func testLiveRatesIsOnByDefaultAndSurvivesTheConfigFile() throws {
        XCTAssertTrue(Prefs().liveRates)
        var p = Prefs()
        p.liveRates = false
        XCTAssertTrue(p.toml().contains("live_exchange_rates = false"))
        XCTAssertFalse(try Prefs.parse(p.toml()).get().liveRates)
        XCTAssertTrue(try Prefs.parse("# nothing\n").get().liveRates)
    }

    // MARK: the saved file

    func testSavedFileRoundTripsAndAFileThatIsNotATableIsIgnored() throws {
        let dir = scratch()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let rates = try XCTUnwrap(RateFeed.parse(realResponse(), now: noon))
        let saved = SavedRates(fetchedAt: noon, etag: Self.etag, rates: rates)
        try saved.save(dir: dir)
        XCTAssertEqual(SavedRates.load(dir: dir), saved)
        try Data("{\"rates\":{}}".utf8).write(to: URL(fileURLWithPath: dir + "/rates.json"))
        XCTAssertNil(SavedRates.load(dir: dir))
        try Data("not json".utf8).write(to: URL(fileURLWithPath: dir + "/rates.json"))
        XCTAssertNil(SavedRates.load(dir: dir))
    }

    func scratch() -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-rates-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        return dir
    }
}

private extension RateBook {
    func withEuro(_ day: String) -> RateBook {
        var b = self
        b.saved?["EUR"] = RateEntry(1, day)
        return b
    }
}

/// Intent: fetch only when a currency conversion is typed and the saved table is older than 6 hours, never sooner than 15 minutes after a
/// failure, never at launch or on a timer, and never while Live exchange rates is off; keep what comes back in rates.json.
@MainActor
final class RateServiceTests: XCTestCase {
    var clock = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
    var requests: [URLRequest] = []
    var reply: (Data, Int, String?)?
    var enabled = true
    var dir = ""

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-rates-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    }
    override func tearDown() async throws { try? FileManager.default.removeItem(atPath: dir) }

    func real() throws -> Data {
        try RatesTests().realResponse()
    }

    func service() -> RateService {
        RateService(dir: dir, fetch: { [unowned self] req in
            self.requests.append(req)
            guard let (data, code, etag) = self.reply else { throw URLError(.notConnectedToInternet) }
            var headers: [String: String] = [:]
            if let etag { headers["ETag"] = etag }
            return (data, HTTPURLResponse(url: req.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: headers)!)
        }, now: { [unowned self] in self.clock }, zone: TimeZone(identifier: "UTC")!, enabled: { [unowned self] in self.enabled })
    }

    /// Asks for a refresh and waits for the fetch it starts to end; false when none started.
    @discardableResult func refresh(_ s: RateService) async -> Bool {
        let before = requests.count
        var ended = false
        s.onChange = { ended = true }
        s.refreshIfNeeded()
        for _ in 0..<15 where !ended { try? await Task.sleep(for: .milliseconds(20)) }
        return requests.count > before
    }

    func testNothingIsFetchedByCreatingTheService() async {
        let s = service()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(requests.isEmpty)
        XCTAssertNil(s.saved)
    }

    func testFirstConversionFetchesAndSavesTheFiatTableWithItsETag() async throws {
        reply = (try real(), 200, RatesTests.etag)
        let s = service()
        let fetched = await refresh(s)
        XCTAssertTrue(fetched)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(s.saved?.rates.count, 161)
        XCTAssertEqual(s.saved?.etag, RatesTests.etag)
        XCTAssertEqual(SavedRates.load(dir: dir)?.fetchedAt, clock)
        XCTAssertFalse(s.book.offline)
        XCTAssertEqual(TextEngine.quick("100 usd to eur", now: clock, local: TimeZone(identifier: "UTC")!, rates: s.book).first?.detail, "100 USD · today's rate")
    }

    func testASavedTableUnder6HoursOldIsNotFetchedAgainButOneOver6HoursIs() async throws {
        reply = (try real(), 200, RatesTests.etag)
        var s = service()
        await refresh(s)
        clock += 5 * 3600 + 59 * 60
        s = service()   // as after a relaunch: the file is read, nothing is fetched
        var fetched = await refresh(s)
        XCTAssertFalse(fetched)
        clock += 2 * 60
        fetched = await refresh(s)
        XCTAssertTrue(fetched)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), RatesTests.etag)
    }

    func testNotModifiedKeepsTheTableAndRestartsItsClock() async throws {
        reply = (try real(), 200, RatesTests.etag)
        let s = service()
        await refresh(s)
        let table = s.saved!.rates
        clock += 7 * 3600
        reply = (Data(), 304, nil)
        let fetched = await refresh(s)
        XCTAssertTrue(fetched)
        XCTAssertEqual(s.saved?.rates, table)
        XCTAssertEqual(s.saved?.fetchedAt, clock)
        XCTAssertEqual(s.saved?.etag, RatesTests.etag)
        XCTAssertEqual(SavedRates.load(dir: dir)?.fetchedAt, clock)
    }

    func testAfterAFailureNothingIsAskedFor15MinutesAndTheLabelSaysOffline() async throws {
        reply = (try real(), 200, RatesTests.etag)
        let s = service()
        await refresh(s)
        clock += 7 * 3600
        reply = nil
        var fetched = await refresh(s)
        XCTAssertTrue(fetched)
        XCTAssertTrue(s.book.offline)
        XCTAssertEqual(TextEngine.quick("100 usd to eur", now: clock, local: TimeZone(identifier: "UTC")!, rates: s.book).first?.detail, "100 USD · offline, today's rate")
        clock += 14 * 60 + 59
        fetched = await refresh(s)
        XCTAssertFalse(fetched)
        clock += 2
        reply = (try real(), 200, RatesTests.etag)
        fetched = await refresh(s)
        XCTAssertTrue(fetched)
        XCTAssertFalse(s.book.offline)
        XCTAssertEqual(requests.count, 3)
    }

    func testAnInvalidAnswerCountsAsAFailureAndKeepsTheSavedTable() async throws {
        reply = (try real(), 200, RatesTests.etag)
        let s = service()
        await refresh(s)
        let table = s.saved!
        clock += 7 * 3600
        reply = (Data("[{\"date\":\"2026-12-12\",\"base\":\"EUR\",\"quote\":\"USD\",\"rate\":-3}]".utf8), 200, "\"x\"")
        await refresh(s)
        XCTAssertEqual(s.saved, table)
        XCTAssertEqual(SavedRates.load(dir: dir), table)
        XCTAssertTrue(s.book.offline)
        reply = (Data(), 500, nil)
        clock += 16 * 60
        let fetched = await refresh(s)
        XCTAssertTrue(fetched)
        XCTAssertEqual(s.saved, table)
    }

    func testNothingIsFetchedWhileLiveExchangeRatesIsOff() async throws {
        reply = (try real(), 200, RatesTests.etag)
        enabled = false
        let s = service()
        let fetched = await refresh(s)
        XCTAssertFalse(fetched)
        XCTAssertFalse(s.book.offline)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/rates.json"))
    }

    func testOneRequestAtATimeWhileAFetchIsRunning() async throws {
        reply = (try real(), 200, RatesTests.etag)
        let s = service()
        s.refreshIfNeeded()
        s.refreshIfNeeded()
        s.refreshIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(requests.count, 1)
    }

    func testEraseRemovesTheFileAndAFetchUnderWayCannotWriteItBack() async throws {
        reply = (try real(), 200, RatesTests.etag)
        let s = service()
        await refresh(s)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/rates.json"))
        s.erase()
        XCTAssertNil(s.saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/rates.json"))
        clock += 7 * 3600
        s.refreshIfNeeded()
        s.erase()   // the fetch started above has not finished yet
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(s.saved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/rates.json"))
    }
}
