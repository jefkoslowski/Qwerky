import XCTest
@testable import Qwerky

/// Intent: approved bundle-id part: a leftover Launcher data folder is not moved, and an explicit data directory is left untouched.
final class MigrationTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("qwerky-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? fm.removeItem(at: root) }

    private func write(_ text: String, to dir: String, name: String) throws {
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try text.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8)
    }

    func testLauncherFolderIsLeftInPlace() throws {
        let old = root.appendingPathComponent("Launcher").path
        let qwerky = root.appendingPathComponent("Qwerky").path
        try write("theme = \"daylight\"\n", to: old, name: "config.toml")
        let r = Migration.resolveDataDir(env: [:], appSupport: root, migrateDefaults: false)
        XCTAssertEqual(r.path, qwerky)
        XCTAssertEqual(try String(contentsOfFile: old + "/config.toml", encoding: .utf8), "theme = \"daylight\"\n")
        XCTAssertFalse(fm.fileExists(atPath: qwerky + "/config.toml"), "no Qwerky folder is created from the leftover")
    }

    func testDataDirOverrideSkipsMigration() throws {
        let old = root.appendingPathComponent("Launcher").path
        try write("old", to: old, name: "config.toml")
        let r = Migration.resolveDataDir(env: ["QWERKY_DATA_DIR": "/scratch/data"], appSupport: root, migrateDefaults: false)
        XCTAssertEqual(r.path, "/scratch/data")
        XCTAssertFalse(r.defaultsMigrated)
        XCTAssertTrue(fm.fileExists(atPath: old + "/config.toml"), "an override never touches the real folder")
    }

    func testBundleDefaultsMoveOnceAndKeepNewValues() throws {
        let defaults = UserDefaults.standard
        let old = "local.qwerky.tests.old"
        let new = "local.qwerky.tests.new"
        defer { Self.removeScratchDomain(old, defaults: defaults); Self.removeScratchDomain(new, defaults: defaults) }
        Self.removeScratchDomain(old, defaults: defaults)
        Self.removeScratchDomain(new, defaults: defaults)
        defaults.setPersistentDomain(["a": 1, "b": 2], forName: old)
        defaults.setPersistentDomain(["b": 9], forName: new)
        XCTAssertTrue(Migration.migrateBundleDefaults(from: old, to: new, defaults: defaults))
        let moved = defaults.persistentDomain(forName: new)
        XCTAssertEqual(moved?["a"] as? Int, 1)
        XCTAssertEqual(moved?["b"] as? Int, 9)
        XCTAssertFalse(Migration.migrateBundleDefaults(from: old, to: new, defaults: defaults), "the second launch migrates nothing")
    }

    /// `removePersistentDomain` leaves an empty plist, so the file has to go too or each run adds one.
    private static func removeScratchDomain(_ name: String, defaults: UserDefaults) {
        defaults.removePersistentDomain(forName: name)
        defaults.synchronize()
        let plist = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences/\(name).plist")
        try? FileManager.default.removeItem(at: plist)
    }

    func testPreferenceCopySourceIsThePreReleaseIdentifier() {
        XCTAssertEqual(Migration.oldBundleID, "local.qwerky.app")
        XCTAssertEqual(Migration.newBundleID, "io.github.jefkoslowski.qwerky")
    }
}

/// Intent: approved bundle-id part: `LAUNCHER_*` environment names are not read, and `QWERKY_*` still is.
final class AppEnvTests: XCTestCase {
    func testLegacyNameIsIgnored() {
        XCTAssertNil(AppEnv.dataDir(in: ["LAUNCHER_DATA_DIR": "/old"]))
        XCTAssertEqual(AppEnv.dataDir(in: ["LAUNCHER_DATA_DIR": "/old", "QWERKY_DATA_DIR": "/new"]), "/new")
        XCTAssertNil(AppEnv.indexDirs(in: ["LAUNCHER_INDEX_DIRS": "/li"]))
        XCTAssertNil(AppEnv.logDir(in: [:]))
    }
}
