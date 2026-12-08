#if PROOFS
import AppKit

extension AppDelegate {
    /// Proves the public bundle identifier, that a leftover Launcher folder is not moved, and that preferences copy once
    /// without overwriting keys. Scratch folders and scratch defaults domains only.
    func runMigrationProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            let fm = FileManager.default
            let root = URL(fileURLWithPath: dir)
            try? fm.removeItem(at: root)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)

            let info = Bundle.main.infoDictionary ?? [:]
            check("bundle identifier is io.github.jefkoslowski.qwerky",
                  Bundle.main.bundleIdentifier == "io.github.jefkoslowski.qwerky",
                  "\(Bundle.main.bundleIdentifier ?? "nil")")
            check("Migration.newBundleID matches the built identifier",
                  Migration.newBundleID == "io.github.jefkoslowski.qwerky"
                  && Migration.newBundleID == Bundle.main.bundleIdentifier)
            check("preference copy source is local.qwerky.app", Migration.oldBundleID == "local.qwerky.app")
            check("CFBundleName, CFBundleDisplayName and CFBundleExecutable are Qwerky",
                  (info["CFBundleName"] as? String) == "Qwerky"
                  && (info["CFBundleDisplayName"] as? String) == "Qwerky"
                  && (info["CFBundleExecutable"] as? String) == "Qwerky",
                  "name=\(info["CFBundleName"] ?? "nil") display=\(info["CFBundleDisplayName"] ?? "nil") exec=\(info["CFBundleExecutable"] ?? "nil")")

            let appSupport = root.appendingPathComponent("upgrade-support")
            let oldDir = appSupport.appendingPathComponent("Launcher").path
            let newDir = appSupport.appendingPathComponent("Qwerky").path
            try? fm.createDirectory(atPath: oldDir, withIntermediateDirectories: true)
            try? "panel_size = \"compact\"\n".write(toFile: oldDir + "/config.toml", atomically: true, encoding: .utf8)
            let resolved = Migration.resolveDataDir(env: [:], appSupport: appSupport, bundleID: "io.github.jefkoslowski.qwerky.proof", migrateDefaults: false)
            check("a leftover Launcher folder is left in place and no Qwerky config is created from it",
                  resolved.path == newDir
                  && fm.fileExists(atPath: oldDir + "/config.toml")
                  && !fm.fileExists(atPath: newDir + "/config.toml"),
                  "path=\(resolved.path)")

            let oldDomain = "io.github.jefkoslowski.qwerky.migration-proof-old"
            let newDomain = "io.github.jefkoslowski.qwerky.migration-proof-new"
            let defaults = UserDefaults.standard
            removeProofDomain(oldDomain, defaults: defaults, fm: fm)
            removeProofDomain(newDomain, defaults: defaults, fm: fm)
            defaults.setPersistentDomain([
                "NSWindow Frame Settings": "100 100 820 600",
                "LegacyFlag": true,
                "SharedKey": "from-old",
            ], forName: oldDomain)
            defaults.setPersistentDomain([
                "SharedKey": "from-new",
            ], forName: newDomain)
            defaults.synchronize()

            let firstBundleMove = Migration.migrateBundleDefaults(from: oldDomain, to: newDomain, defaults: defaults)
            let migratedDefaults = defaults.persistentDomain(forName: newDomain) ?? [:]
            check("bundle defaults migrate missing keys without overwriting existing keys",
                  firstBundleMove
                  && (migratedDefaults["NSWindow Frame Settings"] as? String) == "100 100 820 600"
                  && (migratedDefaults["LegacyFlag"] as? Bool) == true
                  && (migratedDefaults["SharedKey"] as? String) == "from-new"
                  && (migratedDefaults[Migration.bundleMigrationMarker] as? String) == oldDomain,
                  "\(migratedDefaults)")

            var edited = migratedDefaults
            edited.removeValue(forKey: "LegacyFlag")
            defaults.setPersistentDomain(edited, forName: newDomain)
            defaults.synchronize()
            let secondBundleMove = Migration.migrateBundleDefaults(from: oldDomain, to: newDomain, defaults: defaults)
            let afterSecond = defaults.persistentDomain(forName: newDomain) ?? [:]
            check("bundle defaults migration is one-shot and does not re-import removed keys",
                  !secondBundleMove && afterSecond["LegacyFlag"] == nil,
                  "second=\(secondBundleMove) flag=\(String(describing: afterSecond["LegacyFlag"]))")

            let freshBase = root.appendingPathComponent("fresh-install")
            let freshOutcome = Migration.resolveDataDir(env: [:], appSupport: freshBase, bundleID: newDomain, migrateDefaults: false)
            check("fresh install writes no config.toml",
                  !fm.fileExists(atPath: Prefs.path(in: freshOutcome.path)),
                  "\(freshOutcome.path)")

            let overrideBase = root.appendingPathComponent("override-guard")
            let overrideOld = overrideBase.appendingPathComponent("Launcher").path
            try? fm.createDirectory(atPath: overrideOld, withIntermediateDirectories: true)
            try? "panel_size = \"compact\"\n".write(toFile: overrideOld + "/config.toml", atomically: true, encoding: .utf8)
            let overrideOut = Migration.resolveDataDir(env: ["QWERKY_DATA_DIR": dir + "/explicit"], appSupport: overrideBase, bundleID: newDomain, migrateDefaults: true)
            check("explicit QWERKY_DATA_DIR skips migration and leaves the Launcher folder alone",
                  overrideOut.path == dir + "/explicit"
                  && overrideOut.defaultsMigrated == false
                  && fm.fileExists(atPath: overrideOld + "/config.toml"))
            check("AppEnv reads QWERKY_* and ignores LAUNCHER_*",
                  AppEnv.dataDir(in: ["QWERKY_DATA_DIR": "/q", "LAUNCHER_DATA_DIR": "/l"]) == "/q"
                  && AppEnv.dataDir(in: ["LAUNCHER_DATA_DIR": "/l"]) == nil
                  && AppEnv.indexDirs(in: ["QWERKY_INDEX_DIRS": "/qi", "LAUNCHER_INDEX_DIRS": "/li"]) == "/qi"
                  && AppEnv.indexDirs(in: ["LAUNCHER_INDEX_DIRS": "/li"]) == nil
                  && AppEnv.logDir(in: ["QWERKY_LOG_DIR": "/ql", "LAUNCHER_LOG_DIR": "/ll"]) == "/ql"
                  && AppEnv.logDir(in: ["LAUNCHER_LOG_DIR": "/ll"]) == nil
                  && AppEnv.updateFeed(in: ["LAUNCHER_UPDATE_FEED": "https://old.example"]) == nil
                  && AppEnv.updateKey(in: ["LAUNCHER_UPDATE_KEY": "k"]) == nil
                  && AppEnv.updateOpener(in: ["LAUNCHER_UPDATE_OPENER": "/bin/true"]) == nil)

            removeProofDomain(oldDomain, defaults: defaults, fm: fm)
            removeProofDomain(newDomain, defaults: defaults, fm: fm)
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }

    /// `exit` skips `defer`, and `removePersistentDomain` leaves the plist, so both have to happen before the process ends.
    private func removeProofDomain(_ name: String, defaults: UserDefaults, fm: FileManager) {
        defaults.removePersistentDomain(forName: name)
        defaults.synchronize()
        let plist = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/\(name).plist")
        try? fm.removeItem(at: plist)
    }
}
#endif
