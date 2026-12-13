import XCTest
@testable import Qwerky

/// Intent (bug fix): the In words row under Also understood in Text mode says the number the answer shows, or is left out. It said
/// 18,014,398,509,481,984 for every answer from 2^55 (about 3.6e16) on, and Return on the row copied those words.
/// Sums come from the real built-in Calculator plugin and conversions from the text engine, turned into rows as the panel does.
final class InWordsTests: XCTestCase {
    private var dir = ""
    private var plugins: Plugins!
    private let noon = ISO8601DateFormatter().date(from: "2026-12-12T12:00:00Z")!
    private let rates = RateBook(saved: nil, builtIn: ["EUR": RateEntry(1, "2026-12-11"), "USD": RateEntry(1.0856, "2026-12-11"), "BRL": RateEntry(6.0, "2026-12-10")])

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-words-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        plugins = Plugins(userDir: dir)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    private func sum(_ q: String) throws -> Hit { try XCTUnwrap(plugins.search(q).hits.first, q) }

    private func conversion(_ q: String) throws -> Hit {
        let a = try XCTUnwrap(TextEngine.quick(q, now: noon, local: TimeZone(identifier: "UTC")!, rates: rates).first, q)
        return Hit(name: a.title, path: "", score: 0, reason: "text", subtitle: a.detail, copy: a.copy)
    }

    /// The In words row's text, after checking that Return on it copies the same words.
    private func inWords(_ hit: Hit, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard let row = TextEngine.alsoUnderstood(for: hit).first(where: { $0.label == "In words" }) else { return nil }
        XCTAssertEqual(row.copy, row.value, file: file, line: line)
        return row.value
    }

    func testSumOf2To55IsSpelledAsShown() throws {
        // 2^55 shows as 3.602879702e+16, which is 36,028,797,020,000,000.
        let hit = try sum("2^55")
        XCTAssertEqual(hit.name, "= 3.602879702e+16")
        XCTAssertEqual(inWords(hit), "thirty-six quadrillion twenty-eight trillion seven hundred ninety-seven billion twenty million")
        XCTAssertEqual(inWords(try sum("10^17")), "one hundred quadrillion")
    }

    func testConversionAbove2To55IsSpelledAsShown() throws {
        // 10,000,000,000,000,000 EUR at 6 BRL to the euro is 60,000,000,000,000,000 BRL.
        let hit = try conversion("10000000000000000 eur to brl")
        XCTAssertEqual(hit.name, "= 60,000,000,000,000,000.00 BRL")
        XCTAssertEqual(inWords(hit), "sixty quadrillion")
    }

    func testAnswersOfAQuintillionOrMoreHaveNoInWordsRow() throws {
        // The spell-out style writes digits from 10^18, so the row would not be in words.
        XCTAssertNil(inWords(try sum("10^18")))
        // 10^24 USD at 1.0856 USD to the euro is 921,149,594,694,178,334,… EUR.
        let big = try conversion("1000000000000000000000000 usd to eur")
        XCTAssertTrue(big.name.hasPrefix("= 921,149,594,694,178,"), big.name)
        XCTAssertNil(inWords(big))
    }

    func testFractionsAreSpelledDigitByDigitAfterThePoint() throws {
        XCTAssertEqual(inWords(try conversion("100 usd to eur")), "ninety-two point one one")
        XCTAssertEqual(inWords(try sum("2-2.5")), "minus zero point five")
        XCTAssertEqual(inWords(try sum("1/8")), "zero point one two five")
    }
}
