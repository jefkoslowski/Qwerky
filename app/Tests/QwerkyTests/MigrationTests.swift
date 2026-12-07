import XCTest
@testable import Qwerky

/// Intent: an existing Launcher install keeps its data when the app became Qwerky, and never loses Qwerky data to that move.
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

    func testLauncherFolderMovesToQwerkyWithItsFiles() throws {
        let old = root.appendingPathComponent("Launcher").path, new = root.appendingPathComponent("Qwerky").path
        try write("theme = \"daylight\"\n", to: old, name: "config.toml")
        XCTAssertEqual(Migration.migrateDataDirectory(from: old, to: new), .migrated)
        XCTAssertEqual(try String(contentsOfFile: new + "/config.toml", encoding: .utf8), "theme = \"daylight\"\n")
        XCTAssertFalse(fm.fileExists(atPath: old), "the old folder is moved, not copied, so no clipboard file is left behind")
    }

    func testExistingQwerkyDataIsNeverOverwritten() throws {
        let old = root.appendingPathComponent("Launcher").path, new = root.appendingPathComponent("Qwerky").path
        try write("old", to: old, name: "config.toml")
        try write("kept", to: new, name: "config.toml")
        XCTAssertEqual(Migration.migrateDataDirectory(from: old, to: new), .alreadyPresent)
        XCTAssertEqual(try String(contentsOfFile: new + "/config.toml", encoding: .utf8), "kept")
        XCTAssertTrue(fm.fileExists(atPath: old + "/config.toml"))
    }

    func testFolderHoldingOnlyDSStoreCountsAsEmpty() throws {
        let old = root.appendingPathComponent("Launcher").path, new = root.appendingPathComponent("Qwerky").path
        try write("", to: old, name: ".DS_Store")
        XCTAssertEqual(Migration.migrateDataDirectory(from: old, to: new), .nothingToMigrate)
        XCTAssertFalse(fm.fileExists(atPath: new))
    }

    func testDataDirOverrideSkipsMigration() throws {
        let old = root.appendingPathComponent("Launcher").path
        try write("old", to: old, name: "config.toml")
        let r = Migration.resolveDataDir(env: ["QWERKY_DATA_DIR": "/scratch/data"], appSupport: root, migrateDefaults: false)
        XCTAssertEqual(r.path, "/scratch/data")
        XCTAssertEqual(r.dataOutcome, .skippedOverride)
        XCTAssertTrue(fm.fileExists(atPath: old + "/config.toml"), "an override never touches the real folder")
    }

    func testBundleDefaultsMoveOnceAndKeepNewValues() throws {
        let suite = "qwerky.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.setPersistentDomain(["a": 1, "b": 2], forName: "local.launcher.test")
        defaults.setPersistentDomain(["b": 9], forName: "local.qwerky.test")
        XCTAssertTrue(Migration.migrateBundleDefaults(from: "local.launcher.test", to: "local.qwerky.test", defaults: defaults))
        let moved = defaults.persistentDomain(forName: "local.qwerky.test")
        XCTAssertEqual(moved?["a"] as? Int, 1)
        XCTAssertEqual(moved?["b"] as? Int, 9)
        XCTAssertFalse(Migration.migrateBundleDefaults(from: "local.launcher.test", to: "local.qwerky.test", defaults: defaults), "the second launch migrates nothing")
        defaults.removePersistentDomain(forName: "local.launcher.test")
        defaults.removePersistentDomain(forName: "local.qwerky.test")
    }
}

/// Intent: scripts written for the app's old name keep working, and the new name wins when both are set.
final class AppEnvTests: XCTestCase {
    func testLegacyNameIsUsedOnlyWhenNewNameIsMissing() {
        XCTAssertEqual(AppEnv.dataDir(in: ["LAUNCHER_DATA_DIR": "/old"]), "/old")
        XCTAssertEqual(AppEnv.dataDir(in: ["LAUNCHER_DATA_DIR": "/old", "QWERKY_DATA_DIR": "/new"]), "/new")
        XCTAssertNil(AppEnv.indexDirs(in: [:]))
    }
}
