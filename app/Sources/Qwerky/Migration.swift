import Foundation

/// Reads `QWERKY_*` environment variables, falling back to legacy `LAUNCHER_*` names for existing test scripts.
enum AppEnv {
    static func value(_ primary: String, legacy: String, in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        env[primary] ?? env[legacy]
    }

    static func dataDir(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_DATA_DIR", legacy: "LAUNCHER_DATA_DIR", in: env)
    }

    static func indexDirs(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_INDEX_DIRS", legacy: "LAUNCHER_INDEX_DIRS", in: env)
    }

    static func logDir(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_LOG_DIR", legacy: "LAUNCHER_LOG_DIR", in: env)
    }

    static func updateFeed(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_UPDATE_FEED", legacy: "LAUNCHER_UPDATE_FEED", in: env)
    }

    static func updateKey(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_UPDATE_KEY", legacy: "LAUNCHER_UPDATE_KEY", in: env)
    }

    static func updateOpener(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_UPDATE_OPENER", legacy: "LAUNCHER_UPDATE_OPENER", in: env)
    }
}

/// Moves an existing Launcher install's data folder (`~/Library/Application Support/Launcher`) and preferences domain
/// (`local.launcher.app`) to Qwerky on first launch, without overwriting data already created under Qwerky.
enum Migration {
    static let oldAppName = "Launcher"
    static let newAppName = "Qwerky"
    static let oldBundleID = "local.launcher.app"
    static let newBundleID = "local.qwerky.app"
    static let bundleMigrationMarker = "QwerkyMigratedFromBundleID"

    enum DataOutcome: Equatable, Sendable {
        case migrated
        case alreadyPresent
        case nothingToMigrate
        case skippedOverride
        case failed(String)
    }

    static func hasUserData(at path: String, fileManager fm: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return false }
        let entries = (try? fm.contentsOfDirectory(atPath: path)) ?? []
        return entries.contains { $0 != ".DS_Store" }
    }

    /// Moves `oldDir` to `newDir` when `newDir` holds no user data yet.
    /// Moving instead of copying avoids leaving sensitive clipboard files behind and prevents deleted Qwerky data from resurrecting.
    @discardableResult
    static func migrateDataDirectory(from oldDir: String, to newDir: String, fileManager fm: FileManager = .default) -> DataOutcome {
        guard oldDir != newDir else { return .nothingToMigrate }
        if hasUserData(at: newDir, fileManager: fm) { return .alreadyPresent }
        guard hasUserData(at: oldDir, fileManager: fm) else { return .nothingToMigrate }

        let parent = (newDir as NSString).deletingLastPathComponent
        do {
            try fm.createDirectory(atPath: parent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: newDir) {
                try fm.removeItem(atPath: newDir)
            }
            do {
                try fm.moveItem(atPath: oldDir, toPath: newDir)
            } catch {
                // Cross-volume fallback: stage into a sibling directory before moving into place so an interrupted copy leaves oldDir intact.
                let staging = newDir + ".migrating-\(UUID().uuidString)"
                defer { try? fm.removeItem(atPath: staging) }
                try fm.copyItem(atPath: oldDir, toPath: staging)
                try fm.moveItem(atPath: staging, toPath: newDir)
                try? fm.removeItem(atPath: oldDir)
            }
            cleanLegacyUpdateStage(in: newDir, fileManager: fm)
            return .migrated
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Copies UserDefaults keys from the old bundle identifier once, without overwriting keys already set in the new domain.
    @discardableResult
    static func migrateBundleDefaults(
        from oldBundleID: String = Self.oldBundleID,
        to newBundleID: String,
        defaults: UserDefaults = .standard
    ) -> Bool {
        guard !oldBundleID.isEmpty, !newBundleID.isEmpty, oldBundleID != newBundleID else { return false }
        var newDomain = defaults.persistentDomain(forName: newBundleID) ?? [:]
        if (newDomain[bundleMigrationMarker] as? String) == oldBundleID { return false }
        guard let oldDomain = defaults.persistentDomain(forName: oldBundleID), !oldDomain.isEmpty else { return false }
        for (key, value) in oldDomain where newDomain[key] == nil {
            newDomain[key] = value
        }
        newDomain[bundleMigrationMarker] = oldBundleID
        defaults.setPersistentDomain(newDomain, forName: newBundleID)
        defaults.synchronize()
        return true
    }

    /// Resolves the active data folder and runs one-time migration when no explicit data-directory override is set.
    static func resolveDataDir(
        env: [String: String] = ProcessInfo.processInfo.environment,
        appSupport: URL? = nil,
        bundleID: String? = Bundle.main.bundleIdentifier,
        migrateDefaults: Bool = true,
        defaults: UserDefaults = .standard,
        fileManager fm: FileManager = .default
    ) -> (path: String, dataOutcome: DataOutcome, defaultsMigrated: Bool) {
        if let explicit = AppEnv.dataDir(in: env) {
            return (explicit, .skippedOverride, false)
        }
        let base = appSupport ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let oldDir = base.appendingPathComponent(oldAppName).path
        let newDir = base.appendingPathComponent(newAppName).path
        let dataOutcome = migrateDataDirectory(from: oldDir, to: newDir, fileManager: fm)
        let targetBundle = (bundleID?.isEmpty == false ? bundleID! : newBundleID)
        let defaultsMigrated = migrateDefaults ? migrateBundleDefaults(from: oldBundleID, to: targetBundle, defaults: defaults) : false
        return (newDir, dataOutcome, defaultsMigrated)
    }

    private static func cleanLegacyUpdateStage(in dataDir: String, fileManager fm: FileManager) {
        let updatesDir = dataDir + "/updates"
        for stale in ["Launcher.app", "Launcher.dmg"] {
            let p = updatesDir + "/" + stale
            if fm.fileExists(atPath: p) {
                try? fm.removeItem(atPath: p)
            }
        }
        if let rest = try? fm.contentsOfDirectory(atPath: updatesDir), rest.isEmpty {
            try? fm.removeItem(atPath: updatesDir)
        }
    }
}
