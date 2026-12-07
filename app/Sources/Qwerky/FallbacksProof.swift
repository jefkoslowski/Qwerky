#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-91 piece 4 (`--fallbacks-proof <dir>`): when nothing matches the tray narrows to the Subject tile over 220 ms and the list offers
    /// Create alias, Search inside files and Search the web under “Use … with”; Return runs the chosen one; Settings' choices set which show,
    /// in what order, and the web engine. The browser and Finder are replaced by recorders, so no window opens.
    func runFallbacksProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func wait(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(40)) } }
            @MainActor func clear(_ n: Int) { for _ in 0..<n { panel.debugKey("\u{7f}", code: 51) } }
            @MainActor func key(_ c: String, _ code: UInt16) async { panel.debugKey(c, code: code); await wait(0.25) }
            @MainActor func fresh() async { panel.hide(); await wait(0.4); panel.toggle(); await wait(0.5) }

            // An empty folder in the scratch index, for the empty-folder case below.
            if let root = AppEnv.indexDirs()?.split(separator: ":").first {
                try? FileManager.default.createDirectory(atPath: "\(root)/vacantdir", withIntermediateDirectories: true)
            }
            var urls: [URL] = [], searched: [String] = []
            panel.openURL = { urls.append($0) }
            panel.searchInsideFiles = { searched.append($0) }
            panel.staysOpen = true
            panel.toggle(); await wait(0.6)
            await wait(1.5)

            // The empty state and its three rows, the first chosen.
            await type("zqxv"); await wait(0.3)
            check("nothing matching shows the empty state, then “Use … with” and the three fallbacks",
                  panel.debugListWithBadges == ["No results | Nothing matches “zqxv”", "USE “zqxv” WITH", "Create alias “zqxv”…", "Search inside files", "Search the web"], "\(panel.debugListWithBadges)")
            check("Create alias is chosen first", panel.debugFallback == .alias)
            check("the tray holds the Subject tile alone", panel.debugSummary.hasPrefix("panes=subject "), panel.debugSummary)
            panel.captureScreen(to: "\(dir)/fallbacks-empty.png")

            // ↓ and ↑ walk the three and wrap; the list keeps its rows.
            await key("\u{F701}", 125)
            check("↓ chooses Search inside files", panel.debugFallback == .files)
            await key("\u{F701}", 125); await key("\u{F701}", 125)
            check("↓ past the last wraps to Create alias", panel.debugFallback == .alias)
            await key("\u{F700}", 126)
            check("↑ from the first wraps to Search the web", panel.debugFallback == .web)
            panel.captureScreen(to: "\(dir)/fallbacks-web-chosen.png")

            // Return on Search the web: the engine's results page for the typed words, nothing opened for real.
            await key("\r", 36); await wait(0.5)
            check("Return on Search the web opens DuckDuckGo with the words", urls.map(\.absoluteString) == ["https://duckduckgo.com/?q=zqxv"], "\(urls)")
            check("the panel closes afterwards", !panel.panel.isVisible)

            // Words that would end or change a query are escaped.
            await fresh()
            await type("c++ & a=b #1"); await wait(0.3)
            await key("\u{F700}", 126); await key("\r", 36); await wait(0.5)
            check("+, &, = and # are escaped in the address", urls.last?.absoluteString == "https://duckduckgo.com/?q=c%2B%2B%20%26%20a%3Db%20%231", "\(String(describing: urls.last))")

            // Return on Search inside files hands the words to the Finder search.
            await fresh()
            await type("zqxv"); await wait(0.3)
            await key("\u{F701}", 125); await key("\r", 36); await wait(0.5)
            check("Return on Search inside files hands “zqxv” to the Finder search", searched == ["zqxv"], "\(searched)")
            check("the panel closes afterwards", !panel.panel.isVisible)

            // The saved search Finder opens: a Contents query for the words, quotes escaped, over the whole computer.
            let saved = InsideFilesSearch.savedSearch(for: "say \"hi\"").flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
            check("the saved search queries file contents for the words, with quotes escaped", saved?["RawQuery"] as? String == "(kMDItemTextContent = \"say \\\"hi\\\"*\"cd)", "\(String(describing: saved?["RawQuery"]))")
            check("the saved search covers the whole computer", (saved?["RawQueryDict"] as? [String: Any])?["SearchScopes"] as? [String] == ["kMDQueryScopeComputer"])

            // The saved-search file on disk: named after the words, trimmed, old searches kept while recent, stale ones pruned.
            let scratch = URL(fileURLWithPath: dir).appendingPathComponent("saved-searches")
            try? FileManager.default.removeItem(at: scratch)
            let first = InsideFilesSearch.write(words: "tax\\2024 \"q\" !", folder: scratch)
            check("the saved search is written under a trimmed name", first?.lastPathComponent == "tax2024 q.savedSearch", "\(String(describing: first))")
            let onDisk = first.flatMap { try? Data(contentsOf: $0) }.flatMap { try? PropertyListSerialization.propertyList(from: $0, options: [], format: nil) as? [String: Any] }
            check("backslashes and quotes are escaped in the file's query", onDisk?["RawQuery"] as? String == "(kMDItemTextContent = \"tax\\\\2024 \\\"q\\\" !*\"cd)", "\(String(describing: onDisk?["RawQuery"]))")
            if let first { try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90_000)], ofItemAtPath: first.path) }
            let older = InsideFilesSearch.write(words: "old", folder: scratch)
            if let older { try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90_000)], ofItemAtPath: older.path) }
            let recent = InsideFilesSearch.write(words: "!!!", folder: scratch)
            let remaining = ((try? FileManager.default.contentsOfDirectory(atPath: scratch.path)) ?? []).sorted()
            check("a second search keeps a recent file and prunes stale ones; punctuation alone is named Search", remaining == ["Search.savedSearch"] && recent?.lastPathComponent == "Search.savedSearch", "\(remaining)")
            let again = InsideFilesSearch.write(words: "next", folder: scratch)
            check("the earlier recent file is not deleted by the next search", FileManager.default.fileExists(atPath: recent?.path ?? "") && again != nil)
            try? FileManager.default.removeItem(at: scratch)

            // Return on Create alias asks what it opens; the next result chosen gets the alias.
            await fresh()
            await type("zqxv"); await wait(0.3)
            await key("\r", 36)
            check("Return on Create alias asks what “zqxv” opens", panel.debugPlaceholder == "What does “zqxv” open?", panel.debugPlaceholder)
            await type("saf"); await wait(0.4); await key("\r", 36); await wait(0.5)
            check("the alias works: “zqxv” now finds Safari", core.searchAll("zqxv").contains { $0.name == "Safari" }, "\(core.searchAll("zqxv").map(\.name))")

            // The choices: hide one, reorder, pick another engine.
            var p = prefs
            p.fallbacks = [.web, .alias]
            p.webEngine = .google
            panel.fallbacks = p.fallbacks; panel.webEngine = p.webEngine
            await fresh()
            await type("zqxw"); await wait(0.3)
            check("a hidden fallback leaves the list and the order follows the setting", panel.debugListWithBadges == ["No results | Nothing matches “zqxw”", "USE “zqxw” WITH", "Search the web", "Create alias “zqxw”…"], "\(panel.debugListWithBadges)")
            await key("\r", 36); await wait(0.5)
            check("the web search uses the chosen engine", urls.last?.absoluteString == "https://www.google.com/search?q=zqxw", "\(String(describing: urls.last))")
            check("Bing has its own address", WebEngine.bing.url(for: "a b")?.absoluteString == "https://www.bing.com/search?q=a%20b")

            panel.fallbacks = []
            await fresh()
            await type("zqxw"); await wait(0.3)
            check("with every fallback hidden only the empty state shows", panel.debugListWithBadges == ["No results | Nothing matches “zqxw”"], "\(panel.debugListWithBadges)")
            let opened = urls.count
            await key("\r", 36)
            check("Return then does nothing and the panel stays", urls.count == opened && panel.panel.isVisible)
            panel.fallbacks = Fallback.allCases; panel.webEngine = .duckDuckGo

            // LAUN-137: a key typed while No results shows keeps those rows until the file search and the plugins answer the new words; it
            // used to swap them for one blank line meanwhile. Their answers reach the panel on a later turn of the main queue, so the list
            // read right after the key is the one drawn before they arrive.
            @MainActor func noResults(_ q: String) -> [String] { ["No results | Nothing matches “\(q)”", "USE “\(q)” WITH", "Create alias “\(q)”…", "Search inside files", "Search the web"] }
            await fresh()
            await type("zqxj"); await wait(0.4)
            check("“zqxj” shows No results and its fallbacks", panel.debugListWithBadges == noResults("zqxj"), "\(panel.debugListWithBadges)")
            panel.debugKey("p", code: 0)
            let atKey = (pending: panel.debugPendingAnswers, list: panel.debugListWithBadges)
            check("right after the next key its searches have not answered yet", atKey.pending > 0, "\(atKey.pending) pending")
            check("meanwhile the No results rows for “zqxj” stay drawn", atKey.list == noResults("zqxj"), "\(atKey.list)")
            await wait(0.4)
            check("the answers bring the rows for “zqxjp”", panel.debugListWithBadges == noResults("zqxjp"), "\(panel.debugListWithBadges)")
            // The kept rows give way when an answer does arrive: "12*" is no sum yet, "12*3" is one the calculator plugin answers.
            await fresh()
            await type("12*"); await wait(0.4)
            check("“12*” shows No results", panel.debugListWithBadges.first == "No results | Nothing matches “12*”", "\(panel.debugListWithBadges)")
            panel.debugKey("3", code: 0)
            check("right after 3 the rows for “12*” stay", panel.debugPendingAnswers > 0 && panel.debugListWithBadges == noResults("12*"), "\(panel.debugPendingAnswers) \(panel.debugListWithBadges)")
            await wait(0.4)
            check("then the calculator's answer replaces them", panel.debugListWithBadges.contains("= 36 | Calculator · 12*3") && !panel.debugListWithBadges.contains { $0.hasPrefix("No results") }, "\(panel.debugListWithBadges)")

            // Not offered where they make no sense (“zqxv” now has an alias, so these use “zqxk”): a folder, the other modes, a search that has results.
            await fresh()
            await type("saf"); await wait(0.4)
            check("a search with results offers none", !panel.debugListWithBadges.contains { $0.hasPrefix("USE") })
            check("Search lists its result and shows the Action tile", panel.debugSummary.contains("subject+action"), panel.debugSummary)
            let wide = panel.debugTrayWidth
            clear(3); await wait(0.3)
            await type("zqxk"); await wait(0.5)
            check("the tray narrowed from two tiles to the Subject tile", panel.debugTrayWidth < wide && panel.debugTrayWidth == 164, "\(wide) -> \(panel.debugTrayWidth)")
            panel.debugKey("2", code: 19, modifiers: .command); await wait(0.3)
            await type("zqxk"); await wait(0.4)
            check("Text mode with a query nothing answers shows “No answer” and no fallbacks", panel.debugMode == .text && panel.debugListWithBadges.first == "No answer for “zqxk”" && !panel.debugListWithBadges.contains { $0.hasPrefix("USE") }, "\(panel.debugMode) \(panel.debugListWithBadges)")
            panel.debugKey("1", code: 18, modifiers: .command); await wait(0.3)

            // An empty folder opened with → shows its own empty state, without the rows.
            await fresh()
            await type("vacantdir"); await wait(0.5)
            await key("\u{F703}", 124); await wait(0.5)
            check("an empty folder shows “Empty folder” and no fallbacks", panel.debugListWithBadges.contains("Empty folder | Nothing inside to show") && !panel.debugListWithBadges.contains { $0.hasPrefix("USE") }, "\(panel.debugListWithBadges)")

            // The tray narrows over 220 ms, sampled every 4 ms, and at once under Reduce Motion.
            for reduced in [false, true] {
                Motion.forced = reduced
                await fresh()
                await type("saf"); await wait(0.6)
                let start = panel.debugTrayWidth
                var widths: [CGFloat] = []
                // One more letter ("safx") leaves nothing to match.
                panel.debugKey("x", code: 0); widths.append(panel.debugTrayWidth)
                let t0 = Date()
                var settledAt = -1.0
                while Date().timeIntervalSince(t0) < 0.6 {
                    let w = panel.debugTrayWidth
                    widths.append(w)
                    if settledAt < 0 && w == 164 { settledAt = Date().timeIntervalSince(t0) }
                    try? await Task.sleep(for: .milliseconds(4))
                }
                let between = widths.filter { $0 > 164.5 && $0 < start - 0.5 }
                if reduced {
                    check("Reduce Motion: the tray narrows at once, with nothing between", between.isEmpty && widths.contains(164), "\(widths.prefix(8))")
                } else {
                    check("the tray starts at \(Int(start)) pt and glides to 164 pt, passing widths between", start > 164 && between.count >= 5 && widths.last == 164, "start \(start), between \(between.count), last \(String(describing: widths.last))")
                    check("it is narrow by 280 ms (220 ms glide)", settledAt >= 0 && settledAt <= 0.28, "settled at \(settledAt)")
                }
                Motion.forced = false
            }

            // Settings' Search page: a switch hides a fallback, the arrows reorder them, a pop-up picks the engine; each reaches the panel and config.toml.
            panel.hide(); await wait(0.3)
            settings.show(.search); await wait(0.8)
            settings.captureScreen(to: "\(dir)/settings-fallbacks.png")
            check("the Search page lists the three fallbacks and the engine", ["Create alias", "Search inside files", "Search the web", "Web search engine"].allSatisfy { settings.debugRow($0) != nil })
            settings.debugUse(row: "Search inside files"); await wait(0.4)
            check("switching Search inside files off hides it in the panel and in config.toml", prefs.fallbacks == [.alias, .web] && panel.fallbacks == [.alias, .web] && (try? String(contentsOfFile: Prefs.path(in: dataDir), encoding: .utf8))?.contains("fallbacks = [\"alias\", \"web\"]") == true, "\(prefs.fallbacks)")
            settings.debugPress(row: "Search the web", label: "Move up Search the web"); await wait(0.4)
            check("the up arrow moves Search the web above Create alias", prefs.fallbacks == [.web, .alias], "\(prefs.fallbacks)")
            check("the first row's up arrow is disabled", !settings.debugPress(row: "Search the web", label: "Move up Search the web"))
            settings.debugUse(row: "Search inside files"); await wait(0.4)
            check("switching it on again puts it last", prefs.fallbacks == [.web, .alias, .files], "\(prefs.fallbacks)")
            settings.debugPick(row: "Web search engine", item: "Bing"); await wait(0.3)
            check("picking Bing reaches the panel", prefs.webEngine == .bing && panel.webEngine == .bing, "\(prefs.webEngine)")
            settings.debugPick(row: "Web search engine", item: "DuckDuckGo")
            settings.debugPress(row: "Search the web", label: "Move down Search the web"); await wait(0.4)
            check("the down arrow moves Search the web below Create alias", prefs.fallbacks == [.alias, .web, .files], "\(prefs.fallbacks)")
            settings.debugPress(row: "Search the web", label: "Move up Search the web"); await wait(0.4)
            check("the last row's down arrow is disabled", !settings.debugPress(row: "Search inside files", label: "Move down Search inside files"))

            // Settings text: the choices survive a round trip and a wrong value is refused.
            var q = Prefs(); q.fallbacks = [.files, .web]; q.webEngine = .bing
            if case .success(let r) = Prefs.parse(q.toml()) { check("fallbacks and web_search are saved in config.toml and read back", r.fallbacks == [.files, .web] && r.webEngine == .bing && q.toml().contains("fallbacks = [\"files\", \"web\"]") && q.toml().contains("web_search = \"bing\"")) } else { check("config round trip", false) }
            for bad in ["fallbacks = [\"alias\", \"alias\"]", "fallbacks = [\"mail\"]", "fallbacks = \"alias\"", "web_search = \"yahoo\""] {
                if case .failure = Prefs.parse(bad + "\n") { check("“\(bad)” fails the import", true) } else { check("“\(bad)” fails the import", false) }
            }
            if case .success(let r) = Prefs.parse("fallbacks = []\n") { check("an empty list hides every fallback", r.fallbacks.isEmpty) } else { check("an empty list is allowed", false) }
            check("a config without the keys keeps all three, DuckDuckGo", { if case .success(let r) = Prefs.parse("show_menu_icon = true\n") { return r.fallbacks == Fallback.allCases && r.webEngine == .duckDuckGo }; return false }())

            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}
#endif
