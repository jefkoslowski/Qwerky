#if PROOFS
import AppKit
import Carbon

extension AppDelegate {
    /// LAUN-130: proves Qwerky's bundle identity and end-to-end migration from an existing Launcher data folder and bundle identifier
    /// over scratch folders and scratch defaults domains (never touching real user data or preferences).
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

            // 1. Bundle identity.
            let info = Bundle.main.infoDictionary ?? [:]
            check("bundle identifier is local.qwerky.app", Bundle.main.bundleIdentifier == "local.qwerky.app", "\(Bundle.main.bundleIdentifier ?? "nil")")
            check("CFBundleName, CFBundleDisplayName and CFBundleExecutable are Qwerky",
                  (info["CFBundleName"] as? String) == "Qwerky"
                  && (info["CFBundleDisplayName"] as? String) == "Qwerky"
                  && (info["CFBundleExecutable"] as? String) == "Qwerky",
                  "name=\(info["CFBundleName"] ?? "nil") display=\(info["CFBundleDisplayName"] ?? "nil") exec=\(info["CFBundleExecutable"] ?? "nil")")

            // 2. Full existing-install data folder migration (config, learned.bin, clipboard text+images+permissions, themes, plugins, leader, emoji).
            let appSupport = root.appendingPathComponent("upgrade-support")
            let oldDir = appSupport.appendingPathComponent("Launcher").path
            let newDir = appSupport.appendingPathComponent("Qwerky").path
            try? fm.createDirectory(atPath: oldDir + "/themes", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: oldDir + "/plugins/hello", withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: oldDir + "/updates/Launcher.app", withIntermediateDirectories: true)
            fm.createFile(atPath: oldDir + "/updates/Launcher.dmg", contents: Data("stale".utf8))

            let legacyConfig = """
            # Launcher settings. Edit and use Import in Settings > Advanced, or change them in Settings.
            hotkey_key_code = \(kVK_Space)
            hotkey_modifiers = ["command"]
            panel_size = "large"
            clipboard_history = true
            clipboard_days = 30
            theme = "daylight"
            web_search = "google"
            pinned_items = ["/Applications/Safari.app"]
            """
            try? legacyConfig.write(toFile: oldDir + "/config.toml", atomically: true, encoding: .utf8)

            let safariPath = "/Applications/Safari.app"
            do {
                let seedCore = Core(storePath: oldDir + "/learned.bin")
                for _ in 0..<3 { seedCore.learn("sfi", path: safariPath) }
                seedCore.setAlias("sf", path: safariPath)
                try? await Task.sleep(for: .milliseconds(250))
            }

            let seedClip = ClipboardHistory(dir: oldDir)
            seedClip.add("migrated note", app: "Notes")
            seedClip.add("pinned secret-free snippet", app: "Safari")
            seedClip.togglePin("pinned secret-free snippet")
            let img = NSImage(size: NSSize(width: 48, height: 24), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
            let png = img.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }!
            seedClip.addImage(png, app: "Preview")
            for _ in 0..<40 where !seedClip.entries.contains(where: { $0.image != nil }) {
                try? await Task.sleep(for: .milliseconds(50))
            }
            seedClip.flush()

            try? "daylight\n".write(toFile: oldDir + "/theme.txt", atomically: true, encoding: .utf8)
            let customTheme = """
            name = "Ocean"
            material = "solid"
            font_family = "system"
            font_size = 13.0
            corner_radius = 16.0
            opacity = 0.95

            [colors]
            background = "#102030"
            pane = "#FFFFFF12"
            text = "#FFFFFF"
            secondary = "#AEAEB6"
            accent = "#0A84FF"
            border = "#FFFFFF1F"
            """
            try? customTheme.write(toFile: oldDir + "/themes/ocean.toml", atomically: true, encoding: .utf8)
            try? "name = \"Hello\"\nversion = \"1.0.0\"\npermissions = [\"clipboard\"]\n".write(toFile: oldDir + "/plugins/hello/plugin.toml", atomically: true, encoding: .utf8)
            try? "return { query = function(q) if q == \"hi\" then return { { title = \"Hello Qwerky\", subtitle = \"migrated\", action = { kind = \"copy\", text = \"Hello Qwerky\" } } } end return {} end }".write(toFile: oldDir + "/plugins/hello/main.luau", atomically: true, encoding: .utf8)
            try? "# Keep me\nz = Custom | open /Applications/Safari.app\n".write(toFile: oldDir + "/leader.txt", atomically: true, encoding: .utf8)
            try? "[\"🚀\",\"🔥\"]".write(toFile: oldDir + "/emoji-recent.json", atomically: true, encoding: .utf8)

            let pid = ProcessInfo.processInfo.processIdentifier
            let oldDomain = "local.qwerky.migration-proof-old.\(pid)"
            let newDomain = "local.qwerky.migration-proof-new.\(pid)"
            let defaults = UserDefaults.standard
            defaults.removePersistentDomain(forName: oldDomain)
            defaults.removePersistentDomain(forName: newDomain)
            defer {
                defaults.removePersistentDomain(forName: oldDomain)
                defaults.removePersistentDomain(forName: newDomain)
            }

            let resolved = Migration.resolveDataDir(env: [:], appSupport: appSupport, bundleID: newDomain, migrateDefaults: false)
            check("resolveDataDir migrates Launcher to Qwerky and removes the old folder",
                  resolved.path == newDir && resolved.dataOutcome == .migrated && fm.fileExists(atPath: newDir) && !fm.fileExists(atPath: oldDir),
                  "path=\(resolved.path) outcome=\(resolved.dataOutcome) oldExists=\(fm.fileExists(atPath: oldDir))")

            let migratedPrefs = Prefs.load(dir: newDir)
            check("config.toml migrates with saved shortcut, panel size, clipboard, theme, engine and pins",
                  fm.fileExists(atPath: Prefs.path(in: newDir))
                  && migratedPrefs.hotkey == Hotkey.spotlight
                  && migratedPrefs.panelSize == .large
                  && migratedPrefs.clipboardOn
                  && migratedPrefs.clipboardDays == 30
                  && migratedPrefs.webEngine == .google
                  && migratedPrefs.items.pinned == ["/Applications/Safari.app"],
                  "\(migratedPrefs)")

            let migratedCore = Core(storePath: newDir + "/learned.bin")
            check("learned.bin migrates with abbreviations and aliases intact",
                  migratedCore.uses("sfi", path: safariPath) == 3
                  && migratedCore.aliases.contains { $0.alias == "sf" && $0.path == safariPath },
                  "uses=\(migratedCore.uses("sfi", path: safariPath)) aliases=\(migratedCore.aliases)")

            let migratedClip = ClipboardHistory(dir: newDir)
            let clipMode = ((try? fm.attributesOfItem(atPath: newDir + "/" + ClipboardHistory.fileName)[.posixPermissions]) as? Int) ?? 0
            let imgDirMode = ((try? fm.attributesOfItem(atPath: newDir + "/clipboard-images")[.posixPermissions]) as? Int) ?? 0
            let imgFiles = (try? fm.contentsOfDirectory(atPath: newDir + "/clipboard-images")) ?? []
            check("clipboard history migrates text, pin, image and 0600/0700 permissions",
                  migratedClip.listed.first?.text == "pinned secret-free snippet"
                  && migratedClip.listed.first?.pinned == true
                  && migratedClip.entries.contains { $0.text == "migrated note" }
                  && migratedClip.entries.contains { $0.image != nil && $0.width == 48 }
                  && clipMode == 0o600
                  && imgDirMode == 0o700
                  && imgFiles.count == 3,
                  "count=\(migratedClip.entries.count) clipMode=\(String(clipMode, radix: 8)) imgMode=\(String(imgDirMode, radix: 8)) imgs=\(imgFiles.count)")

            let migratedThemes = ThemeStore(dataDir: newDir)
            check("theme choice and custom themes migrate",
                  migratedThemes.choice == "daylight" && migratedThemes.list().contains { $0.id == "ocean" && $0.name == "Ocean" },
                  "choice=\(migratedThemes.choice) list=\(migratedThemes.list().map(\.id))")

            let migratedPlugins = Plugins(userDir: newDir + "/plugins")
            check("user plugins migrate and answer queries",
                  migratedPlugins.search("hi").hits.first?.name == "Hello Qwerky",
                  "\(migratedPlugins.search("hi").hits)")

            let migratedLeaderText = (try? String(contentsOfFile: newDir + "/" + Leader.fileName, encoding: .utf8)) ?? ""
            let migratedLeader = Leader.load(dir: newDir)
            check("leader.txt migrates with comments and custom keys",
                  migratedLeaderText.contains("# Keep me") && migratedLeader.roots.contains { $0.key == "z" && $0.label == "Custom" },
                  "\(migratedLeader.roots.map(\.label))")

            EmojiCatalog.clearRecent(dir: nil)
            check("emoji-recent.json migrates",
                  EmojiCatalog.search("", dir: newDir).first?.glyph == "🚀",
                  "\(EmojiCatalog.search("", dir: newDir).first?.glyph ?? "nil")")

            check("stale Launcher updates stage is cleaned up during migration",
                  !fm.fileExists(atPath: newDir + "/updates/Launcher.app") && !fm.fileExists(atPath: newDir + "/updates/Launcher.dmg"))

            // 3. Bundle identifier UserDefaults migration: copies missing keys, preserves existing keys, and runs once.
            defaults.setPersistentDomain([
                "NSWindow Frame Settings": "100 100 820 600",
                "LegacyFlag": true,
                "SharedKey": "from-launcher",
            ], forName: oldDomain)
            defaults.setPersistentDomain([
                "SharedKey": "from-qwerky",
            ], forName: newDomain)
            defaults.synchronize()

            let firstBundleMove = Migration.migrateBundleDefaults(from: oldDomain, to: newDomain, defaults: defaults)
            let migratedDefaults = defaults.persistentDomain(forName: newDomain) ?? [:]
            check("bundle defaults migrate missing keys without overwriting existing Qwerky keys",
                  firstBundleMove
                  && (migratedDefaults["NSWindow Frame Settings"] as? String) == "100 100 820 600"
                  && (migratedDefaults["LegacyFlag"] as? Bool) == true
                  && (migratedDefaults["SharedKey"] as? String) == "from-qwerky"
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

            // 4. Existing populated Qwerky directory is never overwritten.
            let bothBase = root.appendingPathComponent("both-exist")
            let bothOld = bothBase.appendingPathComponent("Launcher").path
            let bothNew = bothBase.appendingPathComponent("Qwerky").path
            try? fm.createDirectory(atPath: bothOld, withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: bothNew, withIntermediateDirectories: true)
            try? "panel_size = \"compact\"\n".write(toFile: bothOld + "/config.toml", atomically: true, encoding: .utf8)
            try? "panel_size = \"large\"\n".write(toFile: bothNew + "/config.toml", atomically: true, encoding: .utf8)
            let bothOutcome = Migration.migrateDataDirectory(from: bothOld, to: bothNew)
            check("existing Qwerky data is preserved and Launcher data is left untouched",
                  bothOutcome == .alreadyPresent
                  && Prefs.load(dir: bothNew).panelSize == .large
                  && Prefs.load(dir: bothOld).panelSize == .compact,
                  "outcome=\(bothOutcome)")

            // 5. Empty or .DS_Store-only Qwerky directory still migrates Launcher data.
            let emptyNewBase = root.appendingPathComponent("empty-new")
            let emptyOld = emptyNewBase.appendingPathComponent("Launcher").path
            let emptyNew = emptyNewBase.appendingPathComponent("Qwerky").path
            try? fm.createDirectory(atPath: emptyOld, withIntermediateDirectories: true)
            try? fm.createDirectory(atPath: emptyNew, withIntermediateDirectories: true)
            fm.createFile(atPath: emptyNew + "/.DS_Store", contents: Data())
            try? "panel_size = \"compact\"\n".write(toFile: emptyOld + "/config.toml", atomically: true, encoding: .utf8)
            let emptyOutcome = Migration.migrateDataDirectory(from: emptyOld, to: emptyNew)
            check("empty/.DS_Store-only Qwerky folder still receives migrated Launcher data",
                  emptyOutcome == .migrated && Prefs.load(dir: emptyNew).panelSize == .compact && !fm.fileExists(atPath: emptyOld),
                  "outcome=\(emptyOutcome)")

            // 6. Fresh install leaves Qwerky uncreated so first run opens.
            let freshBase = root.appendingPathComponent("fresh-install")
            let freshOutcome = Migration.resolveDataDir(env: [:], appSupport: freshBase, bundleID: newDomain, migrateDefaults: false)
            check("fresh install reports nothingToMigrate and writes no config.toml",
                  freshOutcome.dataOutcome == .nothingToMigrate && !fm.fileExists(atPath: Prefs.path(in: freshOutcome.path)),
                  "\(freshOutcome)")

            // 7. Legacy learned.json inside Launcher migrates through folder move and Core binary migration.
            let jsonBase = root.appendingPathComponent("legacy-json")
            let jsonOld = jsonBase.appendingPathComponent("Launcher").path
            let jsonNew = jsonBase.appendingPathComponent("Qwerky").path
            try? fm.createDirectory(atPath: jsonOld, withIntermediateDirectories: true)
            let legacyJSON = #"{"aliases":{"calc":"/System/Applications/Calculator.app"},"abbrev":{"sfi":{"/Applications/Safari.app":4}},"usage":{"/Applications/Safari.app":{"count":4,"last":1760000000}}}"#
            try? legacyJSON.write(toFile: jsonOld + "/learned.json", atomically: true, encoding: .utf8)
            let jsonOutcome = Migration.migrateDataDirectory(from: jsonOld, to: jsonNew)
            let jsonCore = Core(storePath: jsonNew + "/learned.bin")
            check("legacy learned.json migrates with the folder and converts to learned.bin",
                  jsonOutcome == .migrated
                  && jsonCore.uses("sfi", path: safariPath) == 4
                  && jsonCore.aliases.contains { $0.alias == "calc" }
                  && fm.fileExists(atPath: jsonNew + "/learned.bin")
                  && !fm.fileExists(atPath: jsonNew + "/learned.json"),
                  "outcome=\(jsonOutcome) uses=\(jsonCore.uses("sfi", path: safariPath))")

            // 8. Explicit QWERKY_DATA_DIR / LAUNCHER_DATA_DIR override skips migration and preserves fallback priority.
            let overrideBase = root.appendingPathComponent("override-guard")
            let overrideOld = overrideBase.appendingPathComponent("Launcher").path
            try? fm.createDirectory(atPath: overrideOld, withIntermediateDirectories: true)
            try? "panel_size = \"compact\"\n".write(toFile: overrideOld + "/config.toml", atomically: true, encoding: .utf8)
            let overrideOut = Migration.resolveDataDir(env: ["QWERKY_DATA_DIR": dir + "/explicit"], appSupport: overrideBase, bundleID: newDomain, migrateDefaults: true)
            check("explicit QWERKY_DATA_DIR skips migration and leaves Launcher folder alone",
                  overrideOut.path == dir + "/explicit" && overrideOut.dataOutcome == .skippedOverride && fm.fileExists(atPath: overrideOld + "/config.toml"))
            check("AppEnv prefers QWERKY_* and falls back to LAUNCHER_*",
                  AppEnv.dataDir(in: ["QWERKY_DATA_DIR": "/q", "LAUNCHER_DATA_DIR": "/l"]) == "/q"
                  && AppEnv.dataDir(in: ["LAUNCHER_DATA_DIR": "/l"]) == "/l"
                  && AppEnv.indexDirs(in: ["QWERKY_INDEX_DIRS": "/qi", "LAUNCHER_INDEX_DIRS": "/li"]) == "/qi"
                  && AppEnv.indexDirs(in: ["LAUNCHER_INDEX_DIRS": "/li"]) == "/li"
                  && AppEnv.logDir(in: ["QWERKY_LOG_DIR": "/ql", "LAUNCHER_LOG_DIR": "/ll"]) == "/ql"
                  && AppEnv.logDir(in: ["LAUNCHER_LOG_DIR": "/ll"]) == "/ll")

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
