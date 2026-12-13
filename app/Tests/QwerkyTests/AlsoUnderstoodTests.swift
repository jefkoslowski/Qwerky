import XCTest
@testable import Qwerky

/// Intent (bug fixes): the In hex, In words and Rounded rows under Also understood in Text mode name the number the answer shows, or
/// are left out. In words said 18,014,398,509,481,984 for every answer from 2^55 (about 3.6e16) on; In hex and Rounded named the
/// Double nearest the answer, so 924,043,614,858,621,300.00 EUR was Rounded 924043614858621312. Return on a row copied the same.
/// Sums come from the real built-in Calculator plugin and conversions from the text engine, turned into rows as the panel does.
final class AlsoUnderstoodTests: XCTestCase {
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

    /// The text of the row with this label, after checking that Return on it copies the same text.
    private func row(_ label: String, _ hit: Hit, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard let row = TextEngine.alsoUnderstood(for: hit).first(where: { $0.label == label }) else { return nil }
        XCTAssertEqual(row.copy, row.value, file: file, line: line)
        return row.value
    }

    func testSumOf2To55IsSpelledAsShown() throws {
        // 2^55 shows as 3.602879702e+16, which is 36,028,797,020,000,000.
        let hit = try sum("2^55")
        XCTAssertEqual(hit.name, "= 3.602879702e+16")
        XCTAssertEqual(row("In words", hit), "thirty-six quadrillion twenty-eight trillion seven hundred ninety-seven billion twenty million")
        XCTAssertEqual(row("In words", try sum("10^17")), "one hundred quadrillion")
    }

    func testConversionAbove2To55IsSpelledAsShown() throws {
        // 10,000,000,000,000,000 EUR at 6 BRL to the euro is 60,000,000,000,000,000 BRL.
        let hit = try conversion("10000000000000000 eur to brl")
        XCTAssertEqual(hit.name, "= 60,000,000,000,000,000.00 BRL")
        XCTAssertEqual(row("In words", hit), "sixty quadrillion")
    }

    func testAnswersOfAQuintillionOrMoreHaveNoInWordsRow() throws {
        // The spell-out style writes digits from 10^18, so the row would not be in words.
        XCTAssertNil(row("In words", try sum("10^18")))
        // 10^24 USD at 1.0856 USD to the euro is 921,149,594,694,178,334,… EUR.
        let big = try conversion("1000000000000000000000000 usd to eur")
        XCTAssertTrue(big.name.hasPrefix("= 921,149,594,694,178,"), big.name)
        XCTAssertNil(row("In words", big))
    }

    func testFractionsAreSpelledDigitByDigitAfterThePoint() throws {
        XCTAssertEqual(row("In words", try conversion("100 usd to eur")), "ninety-two point one one")
        XCTAssertEqual(row("In words", try sum("2-2.5")), "minus zero point five")
        XCTAssertEqual(row("In words", try sum("1/8")), "zero point one two five")
    }

    func testRoundedAndInHexNameTheConversionAsShown() throws {
        // 10^18 USD at 1.0856 USD to the euro shows as 921,149,594,694,178,400.00 EUR; in hex, 921149594694178400 is CC894AD08BDD660.
        let hit = try conversion("1000000000000000000 usd to eur")
        XCTAssertEqual(hit.name, "= 921,149,594,694,178,400.00 EUR")
        XCTAssertEqual(row("Rounded", hit), "921149594694178400")
        XCTAssertEqual(row("In hex", hit), "0xCC894AD08BDD660")
    }

    func testRoundedAndInHexRoundHalfAwayFromZero() throws {
        // 92.11 EUR rounds to 92 (0x5C), and -2.5 to -3, not to the even -2.
        let euros = try conversion("100 usd to eur")
        XCTAssertEqual(row("Rounded", euros), "92")
        XCTAssertEqual(row("In hex", euros), "0x5C")
        let half = try sum("2-4.5")
        XCTAssertEqual(row("Rounded", half), "-3")
        XCTAssertEqual(row("In hex", half), "-0x3")
    }

    func testAnswersPastTheRowsRangeHaveNoRoundedOrInHexRow() throws {
        // 921,149,594,694,178,334,… EUR is past Int64.max / 2, about 4.6 quintillion, where these rows end.
        let big = try conversion("1000000000000000000000000 usd to eur")
        XCTAssertNil(row("Rounded", big))
        XCTAssertNil(row("In hex", big))
    }
}
