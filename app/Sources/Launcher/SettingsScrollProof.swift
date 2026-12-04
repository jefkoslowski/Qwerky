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

            // Shortcuts & aliases: unpinning a lower item keeps the scrolled rows in view.
            core.setAlias("web", path: apps[0])
            _ = setItems(ItemPrefs(pinned: apps, hidden: [], hotkeys: []))
            settings.show(.shortcuts); await pause(0.5)
            settings.debugScroll(to: 180); await pause(0.2)
            let pinnedBefore = settings.debugScrollY
            check("Shortcuts & aliases scrolls when items fill the page", settings.debugMaxScrollY >= 200 && same(pinnedBefore, 180), "y=\(pinnedBefore) max=\(settings.debugMaxScrollY)")
            check("Unpin button on Mail is clicked", settings.debugClick(row: "Mail", button: "Unpin"))
            await pause(0.3)
            check("unpinning a lower item removes it and leaves Shortcuts & aliases scrolled where it was", !prefs.items.pinned.contains("/System/Applications/Mail.app") && same(settings.debugScrollY, pinnedBefore), "before=\(pinnedBefore) got=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            await shot("after-shortcuts-dark")
            settings.window?.appearance = NSAppearance(named: .aqua); settings.rebuildPage(); await pause(0.2)
            await shot("after-shortcuts-light")
            settings.window?.appearance = nil; settings.rebuildPage(); await pause(0.2)

            // 2. Shortcuts & aliases: removing an alias, adding and removing an item hotkey, showing a hidden item, and clamping at the bottom.
            for (i, path) in extraApps.enumerated() { core.setAlias("a\(i + 1)", path: path) }
            _ = setItems(ItemPrefs(pinned: prefs.items.pinned, hidden: ["/System/Applications/TextEdit.app"], hotkeys: []))
            settings.show(.shortcuts); await pause(0.4)
            let scY: CGFloat = 220
            settings.debugScroll(to: scY); await pause(0.15)
            check("Remove button on Calculator alias is clicked", settings.debugClick(row: "Calculator", button: "Remove"))
            await pause(0.25)
            check("removing an alias leaves Shortcuts & aliases scrolled where it was", !core.aliases.contains { $0.alias == "a1" } && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            let itemKey = Hotkey(key: UInt32(kVK_F11), mods: UInt32(controlKey | optionKey))
            settings.debugScroll(to: scY); await pause(0.15)
            settings.assignItemHotkey(itemKey, to: "/System/Applications/Utilities/Terminal.app")
            await pause(0.25)
            check("adding an item shortcut leaves Shortcuts & aliases scrolled where it was", prefs.items.hotkeys.contains { $0.path.hasSuffix("Terminal.app") } && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            settings.debugScroll(to: scY); await pause(0.15)
            check("Remove button on Terminal shortcut is clicked", settings.debugClick(row: "Terminal", button: "Remove"))
            await pause(0.25)
            check("removing an item shortcut leaves Shortcuts & aliases scrolled where it was", prefs.items.hotkeys.isEmpty && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

            settings.debugScroll(to: scY); await pause(0.15)
            check("Show again button on TextEdit is clicked", settings.debugClick(row: "TextEdit", button: "Show again"))
            await pause(0.25)
            check("showing a hidden item again leaves Shortcuts & aliases scrolled where it was", prefs.items.hidden.isEmpty && same(settings.debugScrollY, scY), "want=\(scY) got=\(settings.debugScrollY)")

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
            settings.sidebar.selectRowIndexes(IndexSet(integer: SettingsTab.learning.rawValue), byExtendingSelection: false)
            await pause(0.3)
            check("switching to another tab in the sidebar starts at the top", settings.tab == .learning && settings.debugScrollY == 0, "tab=\(settings.tab) y=\(settings.debugScrollY)")

            // 4. Learning: forgetting one abbreviation keeps scroll; Forget everything clamps cleanly to 0.
            let learnY: CGFloat = 80
            settings.debugScroll(to: learnY); await pause(0.2)
            check("Learning scrolls when eight abbreviations are listed", settings.debugMaxScrollY >= 120 && same(settings.debugScrollY, learnY), "y=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            check("Forget button on rem is clicked", settings.debugClick(row: "rem", button: "Forget"))
            await pause(0.25)
            check("forgetting an abbreviation leaves Learning scrolled where it was", !core.learning().top.contains { $0.abbreviation == "rem" } && same(settings.debugScrollY, learnY), "want=\(learnY) got=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            settings.debugScroll(to: learnY); await pause(0.15)
            check("Forget everything… opens its confirmation sheet", settings.debugClick("Forget everything…"))
            await pause(0.4)
            check("Forget everything confirms", settings.debugClick("Forget everything"))
            await pause(0.3)
            check("forgetting everything clamps Learning cleanly to the top when the list empties", core.learning().abbreviations == 0 && settings.debugMaxScrollY == 0 && settings.debugScrollY == 0, "max=\(settings.debugMaxScrollY) y=\(settings.debugScrollY)")

            // 5. Themes: choosing a theme card in a lower row and Reload themes keep scroll.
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
            let themeY: CGFloat = 115
            themes.setChoice("liquid-dark")
            settings.show(.themes); await pause(0.4)
            settings.debugScroll(to: themeY); await pause(0.2)
            check("Themes scrolls when custom themes fill lower rows", settings.debugMaxScrollY >= 180 && same(settings.debugScrollY, themeY), "y=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            settings.debugPick("sunset"); await pause(0.3)
            check("choosing a theme leaves Themes scrolled where it was", themes.choice == "sunset" && same(settings.debugScrollY, themeY), "choice=\(themes.choice) want=\(themeY) got=\(settings.debugScrollY)")
            await shot("after-themes-dark")
            settings.window?.appearance = NSAppearance(named: .aqua); settings.rebuildPage(); await pause(0.2)
            await shot("after-themes-light")
            settings.window?.appearance = nil; settings.rebuildPage(); await pause(0.2)
            panel.endPreview()
            settings.debugScroll(to: themeY); await pause(0.15)
            check("Reload themes button is clicked", settings.debugClick("Reload themes"))
            await pause(0.25)
            check("reloading themes leaves Themes scrolled where it was", same(settings.debugScrollY, themeY), "want=\(themeY) got=\(settings.debugScrollY)")
            themes.setChoice("liquid-dark")

            // 6. Index: Rebuild index, background refreshIndex(), and removing a folder keep scroll.
            let idxY: CGFloat = 100
            await pause(1.0)
            settings.show(.index); await pause(0.4)
            settings.debugScroll(to: idxY); await pause(0.2)
            check("Index scrolls when folders fill the page", settings.debugMaxScrollY >= 140 && same(settings.debugScrollY, idxY), "y=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            check("Rebuild index button is clicked", settings.debugClick("Rebuild index"))
            let idxImmediate = settings.debugScrollY
            check("clicking Rebuild index leaves Index scrolled where it was", settings.debugStatus == "Reading the folders again…" && same(idxImmediate, idxY), "status=\(settings.debugStatus) want=\(idxY) got=\(idxImmediate)")
            await pause(1.0)
            settings.debugScroll(to: idxY); await pause(0.15)
            settings.refreshIndex()
            await pause(0.2)
            check("finishing the background index read leaves Index scrolled where it was", same(settings.debugScrollY, idxY), "want=\(idxY) got=\(settings.debugScrollY)")
            let lastFolder = core.indexRoots.last!
            settings.debugScroll(to: idxY); await pause(0.15)
            check("Remove button on the last indexed folder is clicked", settings.debugClick(row: settings.tilde(lastFolder), button: "Remove"))
            await pause(0.3)
            check("removing an indexed folder leaves Index scrolled where it was", !core.indexRoots.contains(lastFolder) && same(settings.debugScrollY, idxY), "want=\(idxY) got=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")

            // 7. Privacy: Delete all data keeps scroll; bringing a visible Settings window forward keeps scroll; reopening a closed one starts at top.
            let privY: CGFloat = 150
            settings.show(.privacy); await pause(0.4)
            settings.debugScroll(to: privY); await pause(0.2)
            check("Privacy scrolls below the fold", settings.debugMaxScrollY >= 180 && same(settings.debugScrollY, privY), "y=\(settings.debugScrollY) max=\(settings.debugMaxScrollY)")
            check("Delete all data… opens its confirmation sheet", settings.debugClick("Delete all data…"))
            await pause(0.4)
            check("Delete all data confirms", settings.debugClick("Delete all data"))
            await pause(0.4)
            check("Delete all data leaves Privacy scrolled where it was", same(settings.debugScrollY, privY), "want=\(privY) got=\(settings.debugScrollY)")

            settings.debugScroll(to: privY); await pause(0.15)
            settings.show(); await pause(0.2)
            check("calling show() while Settings is already visible keeps the scroll position", same(settings.debugScrollY, privY), "want=\(privY) got=\(settings.debugScrollY)")

            settings.debugScroll(to: privY); await pause(0.15)
            settings.debugClose(); await pause(0.3)
            settings.show(); await pause(0.3)
            check("reopening Settings after closing it starts at the top", settings.debugScrollY == 0, "y=\(settings.debugScrollY)")

            // 8. Overscroll above zero never restores a negative offset.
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
