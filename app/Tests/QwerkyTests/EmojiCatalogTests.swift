import XCTest
@testable import Qwerky

/// Intent: “Frequently used” holds only frequently used emoji, and symbols such as ™ stay visible on a dark theme.
@MainActor
final class EmojiCatalogTests: XCTestCase {
    func testEmptyQueryListsOnlyTheDefaultFrequentEmoji() {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-emoji-\(UUID().uuidString)").path
        defer { EmojiCatalog.clearRecent(dir: nil) }
        let shown = EmojiCatalog.search("", dir: dir).map(\.glyph)
        XCTAssertEqual(shown.count, EmojiCatalog.defaultFrequent.count)
        XCTAssertFalse(shown.contains { $0.hasPrefix("™") || $0.hasPrefix("‼") })
        XCTAssertGreaterThan(EmojiCatalog.all.count, 1000)
    }

    func testTrademarkIsDarkAndTheGrinningFaceIsNot() {
        XCTAssertTrue(EmojiCatalog.isDarkGlyph("™\u{FE0F}"))
        XCTAssertFalse(EmojiCatalog.isDarkGlyph("😀"))
    }
}
