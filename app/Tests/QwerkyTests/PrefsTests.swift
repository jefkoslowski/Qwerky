import XCTest
@testable import Qwerky

/// Intent: settings a person changes survive a restart, and a damaged config.toml never crashes the app.
final class PrefsTests: XCTestCase {
    func testChangedSettingsRoundTripThroughConfigToml() throws {
        var p = Prefs()
        p.showDockIcon = true
        p.keepDays = 365
        p.switchModes = false
        p.clipboardOn = true
        p.disabledPlugins = ["emoji"]
        p.theme = "daylight"
        let back = try Prefs.parse(p.toml()).get()
        XCTAssertEqual(back, p)
    }

    func testSaveThenLoadUsesTheFileInTheDataFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-prefs-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: dir) }
        var p = Prefs()
        p.learn = false
        p.save(dir: dir)
        XCTAssertFalse(Prefs.load(dir: dir).learn)
    }

    func testMissingFileLoadsDefaults() {
        XCTAssertEqual(Prefs.load(dir: "/nonexistent-qwerky-\(UUID().uuidString)"), Prefs())
    }

    func testGarbageTextIsReportedNotCrashed() {
        if case .success = Prefs.parse("hotkey_key_code = [[[") { XCTFail("garbage parsed as settings") }
    }
}
