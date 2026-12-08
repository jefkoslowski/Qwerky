import Foundation

/// Reads `QWERKY_*` environment variables. The never-released `LAUNCHER_*` names are not read.
enum AppEnv {
    static func value(_ name: String, in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        env[name]
    }

    static func dataDir(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_DATA_DIR", in: env)
    }

    static func indexDirs(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_INDEX_DIRS", in: env)
    }

    static func logDir(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_LOG_DIR", in: env)
    }

    static func updateFeed(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_UPDATE_FEED", in: env)
    }

    static func updateKey(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_UPDATE_KEY", in: env)
    }

    static func updateOpener(in env: [String: String] = ProcessInfo.processInfo.environment) -> String? {
        value("QWERKY_UPDATE_OPENER", in: env)
    }
}

/// Copies preferences from the pre-release bundle identifier into the public one once, without overwriting keys already set.
enum Migration {
    static let newAppName = "Qwerky"
    /// Pre-release builds used this identifier. It was never shipped.
    static let oldBundleID = "local.qwerky.app"
    static let newBundleID = "io.github.jefkoslowski.qwerky"
    static let bundleMigrationMarker = "QwerkyMigratedFromBundleID"

    enum DataOutcome: Equatable, Sendable {
        case nothingToMigrate
        case skippedOverride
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

    /// Resolves the data folder. An explicit data-directory override skips the one-time preference copy.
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
        let newDir = base.appendingPathComponent(newAppName).path
        let targetBundle = (bundleID?.isEmpty == false ? bundleID! : newBundleID)
        let defaultsMigrated = migrateDefaults ? migrateBundleDefaults(from: oldBundleID, to: targetBundle, defaults: defaults) : false
        return (newDir, .nothingToMigrate, defaultsMigrated)
    }
}
