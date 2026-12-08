import XCTest
@testable import Qwerky

/// Intent (LAUN-198): a calculation switches Qwerky to Text, ":" or the word "emoji" switches to Emoji, and everything else stays in Search.
/// The answers come from the real built-in Calculator and Unit converter plugins and the text engine, as the panel asks them.
final class ModeGuessTests: XCTestCase {
    private var dir = ""
    private var plugins: Plugins!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-guess-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        plugins = Plugins(userDir: dir)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    private func guess(_ text: String) -> Mode {
        ModeGuess.mode(for: text) { q in
            plugins.search(q).hits.contains { $0.subtitle?.hasPrefix("Emoji") != true } || !TextEngine.quick(q).isEmpty
        }
    }

    func testCalculationsOpenText() {
        for q in ["12*3", "(2+3)^2/5", "100/7", "5 km to mi", "100 usd to eur", "3pm london to tokyo", "2 + 2", "19*2"] {
            XCTAssertEqual(guess(q), .text, q)
        }
    }

    func testEmojiOpensWithAColonOrTheWord() {
        for q in [":", ":he", ":heart", "heart emoji", "emoji heart", "Emoji"] { XCTAssertEqual(guess(q), .emoji, q) }
        XCTAssertEqual(ModeGuess.emojiQuery(":heart"), "heart")
        XCTAssertEqual(ModeGuess.emojiQuery("heart emoji"), "heart")
    }

    func testOrdinarySearchStaysInSearch() {
        for q in ["safari", "2048", "2024-12-01", "2024-1", "1.2.3", "1p", "12*", "time in tokyo", "upper hello", "pizza", "calendar", "5 apples"] {
            XCTAssertEqual(guess(q), .search, q)
        }
    }

    func testAnAutomaticTextSwitchHoldsWhileTheTextStartsWithANumber() {
        XCTAssertTrue(ModeGuess.startsWithNumber("12*"))
        XCTAssertFalse(ModeGuess.startsWithNumber("safari"))
    }
}
