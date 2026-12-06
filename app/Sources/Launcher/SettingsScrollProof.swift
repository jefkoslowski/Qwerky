import AppKit
import Carbon

extension AppDelegate {
    /// In-page changes and refreshes across Settings leave each scrollable page where it was (clamped when a list shrinks),
    /// while switching tabs or reopening a closed Settings window starts at the top. Runs over scratch data, index and log folders.
    func runSettingsScrollProof(dir: String) {
        let env = ProcessInfo.processInfo.environment
        if env["LAUNCHER_DATA_DIR"] == nil || env["LAUNCHER_INDEX_DIRS"] == nil || env["LAUNCHER_LOG_DIR"] == nil {
            print("The Settings scroll proof needs LAUNCHER_DATA_DIR, LAUNCHER_INDEX_DIRS and LAUNCHER_LOG_DIR, so it never touches real data.")
            exit(2)
        }
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.3) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func shot(_ name: String) async { await pause(0.4); settings.captureScreen(to: "\(dir)/\(name).png") }
            @MainActor func same(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.5 }

            let apps = [
                "/Applications/Safari.app",
                "/System/Applications/Notes.app",
                "/System/Applications/Calendar.app",
                "/System/Applications/Mail.app",
                "/System/Applications/Maps.app",
                "/System/Applications/Photos.app",
                "/System/Applications/Preview.app",
                "/System/Applications/Reminders.app",
            ]
            let extraApps = [
                "/System/Applications/Calculator.app",
                "/System/Applications/Clock.app",
                "/System/Applications/Dictionary.app",
                "/System/Applications/Font Book.app",
                "/System/Applications/Image Capture.app",
                "/System/Applications/Music.app",
                "/System/Applications/Podcasts.app",
                "/System/Applications/Weather.app",
            ]

            // 1. Keyboard: unpinning a lower item keeps the scrolled rows in view.
            core.setAlias("web", path: apps[0])
            _ = setItems(ItemPrefs(pinned: apps, hidden: [], hotkeys: []))
            settings.show(.keyboard); await pause(0.5)
            settings.debugScroll(to: 180); await pause(0.2)
            let pinnedBefore = settings.debugScrollY
            check("Keyboard scrolls when items fill the page", settings.debugMaxScrollY >= 200 && same(pinnedBefore, 180), "y=\(pinnedBefore) max=\(settings.debugMaxScrollY)")
            check("Unpin button on Mail is clicked", settings.debugClick(row: "Mail", button: "Unpin"))
            await pause(0.3)
            check("unpinning a lower item removes it and leaves Keyboard scrolled where it was", !prefs.items.pinned.contains("/System/Applications/Mail.app") && same(settings.debugScrollY, pinnedBefore), "before=\(pinnedBefore) got=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            await shot("after-keyboard-dark")
            settings.window?.appearance = NSAppearance(named: .aqua); settings.rebuildPage(); await pause(0.2)
            await shot("after-keyboard-light")
            settings.window?.appearance = nil; settings.rebuildPage(); await pause(0.2)

            // 2. Keyboard: removing an alias, adding and removing an item hotkey, showing a hidden item, and clamping at the bottom.
            for (i, path) in extraApps.enumerated() { core.setAlias("a\(i + 1)", path: path) }
            _ = setItems(ItemPrefs(pinned: prefs.items.pinned, hidden: ["/System/Applications/TextEdit.app"], hotkeys: []))
            settings.show(.keyboard); await pause(0.4)
            let scY: CGFloat = 220
            settings.debugScroll(to: scY); await pause(0.15)
            check("Remove button on Calculator alias is clicked", settings.debugClick(row: "Calculator", button: "Remove"))
            await pause(0.25)
            check("removing an alias leaves Keyboard scrolled where it was", !core.aliases.contains { $0.alias == "a1" } && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            let itemKey = Hotkey(key: UInt32(kVK_F11), mods: UInt32(controlKey | optionKey))
            settings.debugScroll(to: scY); await pause(0.15)
            settings.assignItemHotkey(itemKey, to: "/System/Applications/Utilities/Terminal.app")
            await pause(0.25)
            check("adding an item shortcut leaves Keyboard scrolled where it was", prefs.items.hotkeys.contains { $0.path.hasSuffix("Terminal.app") } && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            settings.debugScroll(to: scY); await pause(0.15)
            check("Remove button on Terminal shortcut is clicked", settings.debugClick(row: "Terminal", button: "Remove"))
            await pause(0.25)
            check("removing an item shortcut leaves Keyboard scrolled where it was", prefs.items.hotkeys.isEmpty && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            settings.debugScroll(to: scY); await pause(0.15)
            check("Show again button on TextEdit is clicked", settings.debugClick(row: "TextEdit", button: "Show again"))
            await pause(0.25)
            check("showing a hidden item again leaves Keyboard scrolled where it was", prefs.items.hidden.isEmpty && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            let bottomMax = settings.debugMaxScrollY
            settings.debugScroll(to: bottomMax); await pause(0.2)
            let atBottom = settings.debugScrollY
            check("Unpin button on Reminders at the bottom is clicked", settings.debugClick(row: "Reminders", button: "Unpin"))
            await pause(0.25)
            let newMax = settings.debugMaxScrollY
            check("removing an item while scrolled to the bottom clamps to the new bottom instead of jumping to the top", atBottom > 200 && newMax < atBottom && same(settings.debugScrollY, newMax), "atBottom=\(atBottom) newMax=\(newMax) got=\(settings.debugScrollY)")

            // 3. Switching tabs through the sidebar resets scroll to the top.
            let learnSpecs: [(String, String, Int)] = [
                ("sfi", apps[0], 9), ("not", apps[1], 8), ("cal", apps[2], 7), ("mai", apps[3], 6),
                ("map", apps[4], 5), ("pho", apps[5], 4), ("pre", apps[6], 3), ("rem", apps[7], 2),
            ]
            for (abbr, path, n) in learnSpecs { for _ in 0..<n { core.learn(abbr, path: path) } }
            settings.debugScroll(to: scY); await pause(0.15)
            settings.sidebar.selectRowIndexes(IndexSet(integer: SettingsTab.search.rawValue), byExtendingSelection: false)
            await pause(0.3)
            check("switching to another tab in the sidebar starts at the top", settings.tab == .search && settings.debugScrollY == 0, "tab=\(settings.tab) y=\(settings.debugScrollY)")

            // 4. Search (Folders + Learning): forgetting one abbreviation, Rebuild Index, background refreshIndex(), and Forget All keep/clamp scroll.
            let searchY: CGFloat = 140
            settings.debugScroll(to: searchY); await pause(0.2)
            check("Search scrolls when folders and learned items fill the page", settings.debugMaxScrollY >= 200 && same(settings.debugScrollY, searchY), "y=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            check("Forget button on rem → Reminders is clicked", settings.debugClick(row: "rem → Reminders", button: "Forget"))
            await pause(0.25)
            check("forgetting an abbreviation leaves Search scrolled where it was", !core.learning().top.contains { $0.abbreviation == "rem" } && same(settings.debugScrollY, searchY), "want=\(searchY) got=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            check("Rebuild Index button is clicked", settings.debugClick("Rebuild Index"))
            let idxImmediate = settings.debugScrollY
            check("clicking Rebuild Index leaves Search scrolled where it was", settings.debugStatus == "Reading the folders again…" && same(idxImmediate, searchY), "status=\(settings.debugStatus) want=\(searchY) got=\(idxImmediate)")
            await pause(1.0)
            settings.debugScroll(to: searchY); await pause(0.15)
            settings.refreshIndex()
            await pause(0.2)
            check("finishing the background index read leaves Search scrolled where it was", same(settings.debugScrollY, searchY), "want=\(searchY) got=\(settings.debugScrollY)")
            settings.debugScroll(to: searchY); await pause(0.15)
            let extraDir = dir + "/scroll-extra-folder"
            try? FileManager.default.createDirectory(atPath: extraDir, withIntermediateDirectories: true)
            self.change { $0.indexFolders = ($0.indexFolders ?? core.indexRoots) + [extraDir] }
            settings.rebuildPage(); await pause(0.2)
            settings.debugScroll(to: searchY); await pause(0.15)
            check("Remove button on scroll-extra-folder is clicked", settings.debugClick(row: "scroll-extra-folder", button: "Remove"))
            await pause(0.3)
            check("removing an indexed folder leaves Search scrolled where it was", !core.indexRoots.contains(extraDir) && same(settings.debugScrollY, min(searchY, settings.debugMaxScrollY)), "want=\(min(searchY, settings.debugMaxScrollY)) got=\(settings.debugScrollY)")
            settings.debugScroll(to: searchY); await pause(0.15)
            check("Forget All… opens its confirmation sheet", settings.debugClick("Forget All…"))
            await pause(0.4)
            check("Forget All confirms", settings.debugClick("Forget All"))
            await pause(0.3)
            let expectedAfterForget = min(searchY, settings.debugMaxScrollY)
            check("forgetting all learned data clamps Search to the expected offset", core.learning().abbreviations == 0 && same(settings.debugScrollY, expectedAfterForget), "want=\(expectedAfterForget) max=\(settings.debugMaxScrollY) y=\(settings.debugScrollY)")

            // 5. Appearance: choosing a custom theme card in a lower row and Reload keep scroll.
            let customThemes: [(String, String, String, String, String)] = [
                ("amber", "Amber", "#2A2118", "#FF9F0A", "solid"),
                ("cedar", "Cedar", "#281D1A", "#D97757", "solid"),
                ("cobalt", "Cobalt", "#162032", "#3B82F6", "glass"),
                ("coral", "Coral", "#2D1C1F", "#FF6B6B", "solid"),
                ("forest", "Forest", "#16261E", "#34C759", "solid"),
                ("indigo", "Indigo", "#1E1B33", "#6366F1", "glass"),
                ("mint", "Mint", "#152624", "#2DD4BF", "solid"),
                ("slate", "Slate", "#1F242B", "#94A3B8", "glass"),
                ("sunset", "Sunset", "#2B1B24", "#F97316", "solid"),
                ("violet", "Violet", "#251A30", "#A855F7", "glass"),
            ]
            try? FileManager.default.createDirectory(atPath: themes.themesDir, withIntermediateDirectories: true)
            for (id, name, bg, accent, mat) in customThemes {
                let toml = """
                name = "\(name)"
                material = "\(mat)"
                font_family = "system"
                font_size = 13.0
                corner_radius = 22.0
                opacity = 0.92

                [colors]
                background = "\(bg)"
                pane = "#FFFFFF12"
                text = "#FFFFFF"
                secondary = "#AEAEB6"
                accent = "\(accent)"
                border = "#FFFFFF1F"
                """
                try? toml.write(toFile: themes.themesDir + "/\(id).toml", atomically: true, encoding: .utf8)
            }
            let themeY: CGFloat = 140
            themes.setChoice("liquid")
            settings.show(.appearance); await pause(0.4)
            settings.debugScroll(to: themeY); await pause(0.2)
            check("Appearance scrolls when custom themes fill lower rows", settings.debugMaxScrollY >= 180 && same(settings.debugScrollY, themeY), "y=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            settings.debugPick("sunset"); await pause(0.3)
            check("choosing a theme leaves Appearance scrolled where it was", themes.choice == "sunset" && same(settings.debugScrollY, themeY), "choice=\(themes.choice) want=\(themeY) got=\(settings.debugScrollY)")
            await shot("after-appearance-dark")
            settings.window?.appearance = NSAppearance(named: .aqua); settings.rebuildPage(); await pause(0.2)
            await shot("after-appearance-light")
            settings.window?.appearance = nil; settings.rebuildPage(); await pause(0.2)
            settings.debugScroll(to: themeY); await pause(0.15)
            check("Reload button is clicked", settings.debugClick("Reload"))
            await pause(0.25)
            check("reloading themes leaves Appearance scrolled where it was", same(settings.debugScrollY, themeY), "want=\(themeY) got=\(settings.debugScrollY)")
            themes.setChoice("liquid")

            // 6. Bringing a visible Settings window forward keeps scroll; reopening a closed one starts at top.
            settings.show(.appearance); await pause(0.3)
            settings.debugScroll(to: 120); await pause(0.15)
            let beforeReopen = settings.debugScrollY
            settings.show(); await pause(0.2)
            check("calling show() while Settings is already visible keeps the scroll position", same(settings.debugScrollY, beforeReopen), "want=\(beforeReopen) got=\(settings.debugScrollY)")

            settings.debugClose(); await pause(0.3)
            settings.show(); await pause(0.3)
            check("reopening Settings after closing it starts at the top", settings.debugScrollY == 0, "y=\(settings.debugScrollY)")

            // 7. Overscroll above zero never restores a negative offset.
            settings.debugScroll(to: -20)
            let overscrolled = settings.debugScrollY
            settings.rebuildPage(); await pause(0.1)
            check("rebuilding during negative overscroll clamps scroll to zero", overscrolled < 0 && settings.debugScrollY == 0, "overscrolled=\(overscrolled) after=\(settings.debugScrollY)")

            settings.debugClose()
            print(failed == 0 ? "ALL OK" : "FAILED: \(failed)")
            exit(failed == 0 ? 0 : 1)
        }
    }
}
