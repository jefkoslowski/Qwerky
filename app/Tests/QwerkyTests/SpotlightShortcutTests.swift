import XCTest
@testable import Qwerky

/// Intent: a person who chose Replace Spotlight can get Spotlight's ⌘ Space back, and nothing else in the system shortcuts changes.
final class SpotlightShortcutTests: XCTestCase {
    private func scratchPlist() throws -> String {
        let path = NSTemporaryDirectory() + "spotlight-\(UUID().uuidString).plist"
        let seed: [String: Any] = ["AppleSymbolicHotKeys": [
            "64": ["enabled": true, "value": ["parameters": [32, 49, 1048576], "type": "standard"]],
            "65": ["enabled": true, "value": ["parameters": [32, 49, 1572864], "type": "standard"]],
        ]]
        try PropertyListSerialization.data(fromPropertyList: seed, format: .binary, options: 0).write(to: URL(fileURLWithPath: path))
        addTeardownBlock { try? FileManager.default.removeItem(atPath: path) }
        return path
    }

    func testDisableThenEnableRestoresSpotlightAndKeepsItsKeyAndNeighbour() throws {
        let path = try scratchPlist()
        XCTAssertFalse(SpotlightShortcut.isDisabled(plistPath: path))
        XCTAssertTrue(SpotlightShortcut.disable(plistPath: path))
        XCTAssertTrue(SpotlightShortcut.isDisabled(plistPath: path))
        XCTAssertTrue(SpotlightShortcut.enable(plistPath: path))
        XCTAssertFalse(SpotlightShortcut.isDisabled(plistPath: path))

        let root = try PropertyListSerialization.propertyList(from: Data(contentsOf: URL(fileURLWithPath: path)), options: [], format: nil) as? [String: Any]
        let keys = root?["AppleSymbolicHotKeys"] as? [String: Any]
        let spotlight = keys?["64"] as? [String: Any]
        XCTAssertEqual(((spotlight?["value"] as? [String: Any])?["parameters"] as? [Int]), [32, 49, 1048576])
        XCTAssertEqual((keys?["65"] as? [String: Any])?["enabled"] as? Bool, true)
    }

    func testMissingEntryCountsAsEnabled() {
        XCTAssertFalse(SpotlightShortcut.isDisabled(plistPath: NSTemporaryDirectory() + "no-such-\(UUID().uuidString).plist"))
    }
}
