#if PROOFS
import AppKit

extension AppDelegate {
    /// LAUN-19 part 6, over a scratch data folder and a private pasteboard that a second process copies to, through the panel's own key dispatch
    /// and Settings' own controls. Each line says what it checked and whether it held. Paste is replaced by recorders, so no key reaches another app.
    func runClipboardProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            // The panel closes when another app takes the keyboard, and another app or another Qwerky's proof on the same Mac can take it
            // at any moment. No check here is about that, so the panel stays open, as in the other panel proofs.
            panel.staysOpen = true
            @MainActor func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
            @MainActor func type(_ s: String) async { for c in s { panel.debugKey(String(c), code: 0); try? await Task.sleep(for: .milliseconds(40)) } }
            @MainActor func key(_ c: String, _ code: UInt16, _ m: NSEvent.ModifierFlags = []) async { panel.debugKey(c, code: code, modifiers: m); await pause(0.25) }
            @MainActor func shot(_ n: String) { panel.captureScreen(to: "\(dir)/\(n).png") }
            /// A recording of the panel window across a theme swap, so the old theme fading out and the new one fading in are on film; evidence, nothing asserts on it. The recorder needs a moment to start, so the swap waits for it.
            @MainActor func swapRecording(_ n: String, _ swap: () -> Void) async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                p.arguments = ["-v", "-V", "2", "-l", "\(panel.debugWindowNumber)", "\(dir)/\(n).mov"]
                try? p.run()
                await pause(0.8)
                swap()
                // Suspending lets the swap's fade-out completion run on the main actor, which a nested run loop does not serve.
                await pause(1.2)
                while p.isRunning { await pause(0.05) }
            }
            @MainActor func fresh() async { panel.hide(); await pause(0.3); panel.toggle(); await pause(0.4) }
            @MainActor func rows() -> [String] { panel.debugListWithBadges }
            @MainActor func texts(_ h: ClipboardHistory) -> [String] { h.listed.map(\.text) }

            // A real second process does the copying, as another app would. It is compiled here from a few lines.
            let source = dir + "/copier.swift", tool = dir + "/copier"
            try? """
            import AppKit
            let a = CommandLine.arguments
            let pb = NSPasteboard(name: NSPasteboard.Name(a[1]))
            if a[2] == "--png" { pb.declareTypes([.png], owner: nil); pb.setData(try! Data(contentsOf: URL(fileURLWithPath: a[3])), forType: .png); exit(0) }
            var types: [NSPasteboard.PasteboardType] = [.string]
            if a.count > 3 { types.append(NSPasteboard.PasteboardType(a[3])) }
            pb.declareTypes(types, owner: nil)
            pb.setString(a[2], forType: .string)
            if a.count > 3 { pb.setData(Data(), forType: types[1]) }
            """.write(toFile: source, atomically: true, encoding: .utf8)
            let build = Process()
            build.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            build.arguments = ["swiftc", "-O", source, "-o", tool]
            try? build.run(); build.waitUntilExit()
            guard FileManager.default.isExecutableFile(atPath: tool) else { print("The copier could not be built."); exit(2) }

            // Named for this run: two clipboard proofs at once would otherwise share one pasteboard and each keep the other's copies.
            let name = "qwerky-clipboard-proof-\(ProcessInfo.processInfo.processIdentifier)"
            let pb = NSPasteboard(name: NSPasteboard.Name(name))
            pb.clearContents()
            let front = FrontBox()
            history.pasteboard = pb
            history.frontApp = { (front.id, front.name) }
            // macOS's answer about reading other apps' copies: the proof stands in for it, since a private pasteboard is never asked.
            var macOS = ClipboardHistory.Behavior.alwaysAllow
            history.behavior = { macOS }
            history.start()
            panel.pasteboard = pb
            var pasteAsked: [Bool] = []
            var pasteSent = 0
            panel.pasteGate = { prompt in pasteAsked.append(prompt); return false }
            panel.sendPaste = { pasteSent += 1 }
            @MainActor func copy(_ text: String, marker: String? = nil, app: String? = "Notes", id: String? = "com.apple.Notes") async {
                front.id = id; front.name = app
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = [name, text] + (marker.map { [$0] } ?? [])
                try? p.run(); p.waitUntilExit()
                await pause(0.8)
            }

            // opt-in: off until switched on in Settings, and then only where macOS allows it
            @MainActor func copyPicture(_ file: String, app: String? = "Preview", id: String? = "com.apple.Preview") async {
                front.id = id; front.name = app
                let p = Process()
                p.executableURL = URL(fileURLWithPath: tool)
                p.arguments = [name, "--png", file]
                try? p.run(); p.waitUntilExit()
                await pause(0.8)
            }
            let menuClip = item.menu?.items.first { $0.title == "Clipboard History" }
            check("while the history is off Qwerky holds no ⇧⌘V: no registration attempt, none held, no shortcut on the menu item", hotkeys.clipboardAttempts == 0 && !clipboardHotkeyOK && menuClip?.keyEquivalent == "", "\(hotkeys.clipboardAttempts) \(clipboardHotkeyOK) \(menuClip?.keyEquivalent ?? "nil")")
            settings.show(.keyboard); await pause(0.6)
            check("Settings › Keyboard says ⇧⌘V is held only while the history is on", settings.debugPageText.contains("Only while the clipboard history is on"), settings.debugPageText)
            settings.debugClose()
            check("the history starts switched off and the setting says so", !prefs.clipboardOn && !history.enabled && history.access == .off)
            await copy("while-off")
            check("a copy made while the history is off is not kept", history.entries.isEmpty, "\(texts(history))")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("Clipboard mode says the history is off and where to turn it on", rows() == ["Clipboard history is off. Turn it on in Settings › Clipboard."], "\(rows())")
            settings.show(.privacy); await pause(0.6)
            check("Settings › Privacy shows Clipboard permission as Asked when history is on", settings.debugRowControlText("Clipboard") == "Asked when history is on", settings.debugRowControlText("Clipboard"))
            settings.show(.clipboard); await pause(0.6)
            check("Settings › Clipboard has the history switch", settings.debugPageText.contains("Keep a clipboard history"), settings.debugPageText)
            macOS = .ask
            settings.debugUse(row: "Keep a clipboard history"); await pause(0.4)
            check("the switch turns the history on, in the setting, the history and config.toml", prefs.clipboardOn && history.enabled && ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("clipboard_history = true"))
            check("while macOS still asks, the history waits", history.access == .waiting)
            settings.show(.privacy); await pause(0.5)
            check("the Clipboard permission row reads Waiting for you", settings.debugRowControlText("Clipboard") == "Waiting for you", settings.debugRowControlText("Clipboard"))
            check("turning the history on tries to take ⇧⌘V once, and the menu item shows it only if the registration held", hotkeys.clipboardAttempts == 1 && clipboardHotkeyOK == (menuClip?.keyEquivalent == "v"), "\(hotkeys.clipboardAttempts) \(clipboardHotkeyOK) \(menuClip?.keyEquivalent ?? "nil")")
            await copy("asked-copy")
            check("a copy made while macOS asks is not kept", history.entries.isEmpty, "\(texts(history))")
            macOS = .alwaysDeny
            settings.debugBecomeKey(); await pause(0.3)
            check("coming back from System Settings, the Clipboard permission row reads Blocked after macOS's answer changed", settings.debugRowControlText("Clipboard") == "Blocked", settings.debugRowControlText("Clipboard"))
            check("when macOS blocks Qwerky the history says so", history.access == .denied)
            await copy("denied-copy")
            check("a copy made while macOS blocks Qwerky is not kept", history.entries.isEmpty, "\(texts(history))")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("Clipboard mode names the block", rows().first?.hasPrefix("macOS is blocking Qwerky") == true, "\(rows())")
            macOS = .alwaysAllow
            settings.debugBecomeKey(); await pause(0.3)
            check("and Allowed after it is set to Allow", settings.debugRowControlText("Clipboard") == "Allowed", settings.debugRowControlText("Clipboard"))
            await pause(1.0)
            check("allowing it later does not pick up what was copied earlier", history.entries.isEmpty, "\(texts(history))")
            settings.debugClose()

            // keeps-other-apps
            await copy("alpha"); await copy("beta"); await copy("alpha")
            check("three copies from another process, one repeated, give two entries, newest first", texts(history) == ["alpha", "beta"], "\(texts(history))")
            check("each entry knows the app that was in front", history.listed.map(\.app) == ["Notes", "Notes"], "\(history.listed.map(\.app))")
            let before = texts(history)
            await copy("   \n "); await copy(String(repeating: "x", count: ClipboardHistory.maxChars + 1))
            check("a blank copy and one over \(ClipboardHistory.maxChars) characters are not kept", texts(history) == before, "\(texts(history))")
            history.flush()
            let dataFile = dataDir + "/" + ClipboardHistory.fileName
            let mode = ((try? FileManager.default.attributesOfItem(atPath: dataFile)[.posixPermissions]) as? Int) ?? -1
            check("clipboard.json exists and only its owner can read it (mode \(String(mode, radix: 8)))", mode == 0o600, "\(mode)")
            check("a new store reads the same entries back", texts(ClipboardHistory(dir: dataDir)) == ["alpha", "beta"])

            // privacy-filters
            let hidden = texts(history)
            await copy("conceal-me", marker: "org.nspasteboard.ConcealedType")
            await copy("transient-me", marker: "org.nspasteboard.TransientType")
            check("a copy marked secret and one marked temporary are not kept", texts(history) == hidden, "\(texts(history))")
            await copy("one-password-type", marker: "com.agilebits.onepassword")
            check("a copy carrying 1Password's own marker is not kept", texts(history) == hidden, "\(texts(history))")
            for (n, id) in ["1Password": "com.1password.1password", "Bitwarden": "com.bitwarden.desktop", "Keychain Access": "com.apple.keychainaccess", "Passwords": "com.apple.Passwords"].sorted(by: { $0.key < $1.key }) {
                await copy("from-\(n)", app: n, id: id)
                check("a copy made in \(n) is not kept", texts(history) == hidden, "\(texts(history))")
            }
            history.ignoreManagers = false
            await copy("from-bitwarden-allowed", app: "Bitwarden", id: "com.bitwarden.desktop")
            check("with Ignore password managers off a copy from Bitwarden is kept", texts(history).first == "from-bitwarden-allowed", "\(texts(history))")
            await copy("conceal-again", marker: "org.nspasteboard.ConcealedType", app: "Bitwarden", id: "com.bitwarden.desktop")
            check("a copy marked secret is never kept, whatever the setting", !texts(history).contains("conceal-again"), "\(texts(history))")
            history.ignoreManagers = true
            history.delete("from-bitwarden-allowed")

            // retention
            let ret = dir + "/retention"
            try? FileManager.default.createDirectory(atPath: ret, withIntermediateDirectories: true)
            let day = 86_400.0, base = Date()
            @MainActor func kept(days: Int) -> [String] {
                try? FileManager.default.removeItem(atPath: ret + "/" + ClipboardHistory.fileName)
                let h = ClipboardHistory(dir: ret)
                h.days = 30
                for (text, age) in [("pinned-40d", 40.0), ("old-40d", 40), ("old-10d", 10), ("mid-3d", 3), ("new-12h", 0.5)] {
                    h.now = { base.addingTimeInterval(-age * day) }
                    h.days = 365
                    h.add(text, app: nil)
                }
                h.togglePin("pinned-40d")
                h.now = { base }
                h.days = days
                h.prune()
                return h.listed.map(\.text)
            }
            check("retention 1 day keeps the pinned entry and the last 12 hours", kept(days: 1) == ["pinned-40d", "new-12h"], "\(kept(days: 1))")
            check("retention 7 days adds the 3-day-old entry", kept(days: 7) == ["pinned-40d", "new-12h", "mid-3d"], "\(kept(days: 7))")
            check("retention 30 days adds the 10-day-old entry; 40-day-old unpinned is gone", kept(days: 30) == ["pinned-40d", "new-12h", "mid-3d", "old-10d"], "\(kept(days: 30))")
            var p = Prefs(); p.clipboardDays = 30; p.ignorePasswordManagers = false
            check("clipboard_days and ignore_password_managers are saved in config.toml and read back", { if case .success(let q) = Prefs.parse(p.toml()) { return q.clipboardDays == 30 && !q.ignorePasswordManagers && p.toml().contains("clipboard_days = 30") }; return false }())
            check("a retention of 5 days fails the import", { if case .failure = Prefs.parse("clipboard_days = 5\n") { return true }; return false }())
            check("ages read as now, 5 min ago, 3 h ago, 2 days ago", [0.0, 300, 3 * 3600, 2 * day].map { ClipboardHistory.age(base.addingTimeInterval(-$0), now: base) } == ["just now", "5 min ago", "3 h ago", "2 days ago"])

            // clipboard-mode
            await copy("gamma line one\n   line two", app: "Safari", id: "com.apple.Safari")
            await copy("delta", app: "Terminal", id: "com.apple.Terminal")
            await fresh()
            panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("⌘4 switches to Clipboard", panel.debugMode == .clipboard)
            check("right after ⌘4 the highlight reaches the row's right edge", abs(panel.debugHighlightShort) < 1.5, "\(panel.debugHighlightShort)")
            check("no outline around the panels: the window adds no shadow of its own and leaves the surfaces room for theirs", panel.debugNoWindowShadow())
            check("rows show the newest first with their count header, type and age", rows() == ["4 copies · newest first", "delta | text · just now", "gamma line one line two | text · just now", "alpha | text · just now", "beta | text · just now"], "\(rows())")
            check("Clipboard shows Paste on the Action tile", panel.debugActionTitle == "Paste", panel.debugActionTitle)
            shot("1-clipboard")
            await type("gam"); await pause(0.3)
            check("typing narrows the list to what holds the letters", rows().count == 2 && rows()[1].hasPrefix("gamma line one line two"), "\(rows())")
            await key("\u{7f}", 51); await key("\u{7f}", 51); await key("\u{7f}", 51)
            await key("\t", 48)
            check("Tab keeps focus on the Subject tile in Clipboard mode", panel.debugSummary.contains("focus=0"), panel.debugSummary)
            await type("zzzz"); await pause(0.3)
            check("a search with no match says so, hides the Paste tile and Preview panel and offers no alias", rows() == ["No results | Nothing copied matches “zzzz”"] && panel.debugSummary.hasPrefix("panes=subject ") && panel.debugPreviewFrame == nil, "\(rows()) \(panel.debugSummary) preview=\(String(describing: panel.debugPreviewFrame))")
            for _ in 0..<4 { await key("\u{7f}", 51) }

            let longCopy = String(repeating: "a very long copied sentence ", count: 8)
            await copy(longCopy, app: "Safari", id: "com.apple.Safari")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("a long copy is cut at the end of its title and its type and age still shows", panel.debugFirstTitleCut && panel.debugSubtitlesWhole && rows().dropFirst().first?.hasSuffix("| text · just now") == true, "\(rows())")
            check("its preview wraps it whole over several lines instead of cutting it to one", (3...9).contains(panel.debugPreviewText.lines), "\(panel.debugPreviewText.lines) lines")
            history.delete(longCopy)
            let tallCopy = (1...40).map { "item \($0) of a long copied list" }.joined(separator: "\n")
            await copy(tallCopy, app: "Notes", id: "com.apple.Notes")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("a copy longer than ten lines shows ten lines in the preview", panel.debugPreviewText.lines == 10, "\(panel.debugPreviewText.lines) lines")
            check("its text spans the pane's 266 points, so the ellipsis after the tenth line has room beside it", abs(panel.debugPreviewText.width - 266) < 0.5, "\(panel.debugPreviewText.width)")
            check("and the last key row still has at least 12 points under it", panel.debugPreviewBottomGap >= 12, "\(panel.debugPreviewBottomGap)")
            shot("7-clipboard-tall-preview")
            history.delete(tallCopy)
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)

            // preview and Copy again
            await key("\u{F701}", 125)
            let clock = DateFormatter(); clock.timeStyle = .short; clock.dateStyle = .none
            let gammaTime = clock.string(from: history.entries.first { $0.text.hasPrefix("gamma") }!.date)
            check("the preview pane has its PREVIEW heading and shows the whole copy with where it was made and the time of day under it", panel.debugPreview == "gamma line one\n   line two | Copied in Safari · \(gammaTime)" && panel.debugPreviewHeading == "PREVIEW", panel.debugPreview)
            check("a copy of two lines takes two lines in the preview", panel.debugPreviewText.lines == 2, "\(panel.debugPreviewText.lines) lines")
            check("the preview pane lists the four keys, Delete last", panel.debugPreviewKeys == ["Paste ↵", "Copy again ⌘C", "Pin ⌘P", "Delete ⌘⌫"], "\(panel.debugPreviewKeys)")
            let pf = panel.debugPreviewFrame, lf = panel.debugListFrame
            check("the preview is a 290-pt loose glass side panel 10 pt right of the list, sized to its own content", pf != nil && lf != nil && abs(pf!.width - 290) < 0.5 && abs(pf!.minX - lf!.maxX - 10) < 1.5 && abs(pf!.maxY - lf!.maxY) < 1.5 && abs(pf!.height - lf!.height) > 2, "preview=\(String(describing: pf)) list=\(String(describing: lf))")
            check("the last key row has at least 12 points under it on glass", panel.debugPreviewBottomGap >= 12, "\(panel.debugPreviewBottomGap)")
            panel.animates = true
            let glassTop = panel.debugGlassTop
            var fadingA = false, topA = CGFloat.nan
            await swapRecording("swap-glass-to-solid") { panel.apply(themes.load("retro-phosphor").theme) { [panel] in fadingA = panel!.debugCrossfading; topA = panel!.debugGlassTop } }
            check("every theme keeps the window's margin, so a swap crossfades with the drawn panel in place", fadingA)
            check("the moment a solid theme is applied, what the panel draws has not moved", abs(topA - glassTop) < 0.5, "\(glassTop) → \(topA)")
            panel.animates = false
            await pause(0.3)
            check("on a theme without glass, the window also adds no shadow and keeps the room for its surfaces' own", panel.debugNoWindowShadow())
            check("swapping glass for a solid theme on the open panel keeps what it draws where it was", abs(panel.debugGlassTop - glassTop) < 0.5, "\(glassTop) → \(panel.debugGlassTop)")
            panel.debugKey("\u{F701}", code: 125); await pause(0.3)
            check("and on a theme without glass", panel.debugPreviewBottomGap >= 12, "\(panel.debugPreviewBottomGap)")
            shot("6-clipboard-plain")
            check("after the panel widens, the highlight reaches the row's right edge", abs(panel.debugHighlightShort) < 1.5, "\(panel.debugHighlightShort)")
            panel.animates = true
            var fadingB = false, topB = CGFloat.nan
            await swapRecording("swap-solid-to-glass") { panel.apply(themes.load(themes.choice).theme) { [panel] in fadingB = panel!.debugCrossfading; topB = panel!.debugGlassTop } }
            check("and the swap back crossfades too", fadingB)
            check("the moment the glass theme comes back, what the panel draws has not moved", abs(topB - glassTop) < 0.5, "\(glassTop) → \(topB)")
            panel.animates = false
            await pause(0.3)
            check("and swapping back keeps it there too", abs(panel.debugGlassTop - glassTop) < 0.5, "\(glassTop) → \(panel.debugGlassTop)")
            let retro = themes.load("retro-phosphor").theme.name
            panel.animates = true
            panel.apply(themes.load("retro-phosphor").theme)
            panel.hide()
            await pause(0.6)
            check("a hide that comes right after a swap still leaves the panel on the new theme and its margin", panel.theme.name == retro && panel.debugNoWindowShadow())
            panel.animates = false
            panel.apply(themes.load(themes.choice).theme)
            await fresh()
            panel.animates = true
            panel.hide()
            await pause(0.4)
            panel.show()
            check("a panel that opens from hidden is fully opaque on its first frame, not fading in", panel.debugAlpha == 1, "alpha \(panel.debugAlpha)")
            panel.animates = false
            await fresh()
            panel.animates = true
            panel.apply(themes.load("retro-phosphor").theme)
            await pause(0.04)
            panel.show()
            await pause(0.8)
            check("a show that comes right after a swap leaves the panel on the new theme, and fully drawn", panel.theme.name == retro && panel.debugNoWindowShadow() && panel.debugAlpha > 0.99, "alpha \(panel.debugAlpha)")
            panel.animates = false
            panel.apply(themes.load(themes.choice).theme)
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            panel.debugKey("\u{F701}", code: 125); await pause(0.3)
            let wide = NSImage(size: NSSize(width: 1600, height: 400), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
            let widePNG = wide.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }!
            let wideFile = dir + "/wide.png"
            try? widePNG.write(to: URL(fileURLWithPath: wideFile))
            await key("c", 8, .command)
            check("⌘C puts the chosen copy back on the clipboard and says so", pb.string(forType: .string) == "gamma line one\n   line two" && panel.debugToast.contains("again"), "\(pb.string(forType: .string) ?? "nil") \(panel.debugToast)")
            check("copying again is not a new entry", texts(history).filter { $0.hasPrefix("gamma") }.count == 1 && texts(history).first == "delta", "\(texts(history))")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)

            // pictures
            let imageDir = dataDir + "/clipboard-images"
            let pic = NSImage(size: NSSize(width: 60, height: 30), flipped: false) { r in NSColor.systemOrange.setFill(); r.fill(); return true }
            let png = pic.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) }!
            let picFile = dir + "/pic.png"
            try? png.write(to: URL(fileURLWithPath: picFile))
            await copyPicture(picFile); await copyPicture(picFile)
            history.flush()
            check("a picture copied twice is one entry, with its size and the app", history.entries.filter { $0.image != nil }.count == 1 && history.listed.first?.width == 60 && history.listed.first?.app == "Preview", "\(history.entries.map(\.key))")
            check("its three files (picture, thumbnail, preview) are in clipboard-images, readable by their owner only", (try? FileManager.default.contentsOfDirectory(atPath: imageDir))?.count == 3 && (((try? FileManager.default.attributesOfItem(atPath: imageDir + "/" + history.listed[0].image!)[.posixPermissions]) as? Int) ?? 0) == 0o600)
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("the picture is the newest row and the preview shows it", rows()[1] == "Image · 60 × 30 | image · just now" && panel.debugPreview.hasPrefix("[picture 60x30] | Copied in Preview · "), "\(rows()) \(panel.debugPreview)")
            shot("5-clipboard-picture")
            await copyPicture(wideFile); history.flush()
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            let wideEntry = history.listed.first { $0.width == 1600 }
            let previewSide = wideEntry.flatMap { history.previewPath($0) }.flatMap { NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: $0))) ?? Data()) }
            let thumbSide = wideEntry.flatMap { history.thumbPath($0) }.flatMap { NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: $0))) ?? Data()) }
            check("a wide picture is kept shrunk: preview 560 wide, thumbnail 88 wide", previewSide?.pixelsWide == 560 && thumbSide?.pixelsWide == 88 && wideEntry?.height == 400, "\(previewSide?.pixelsWide ?? 0) \(thumbSide?.pixelsWide ?? 0)")
            check("its preview never passes the pane (266 wide for a 1600 × 400 picture) and a small one is not scaled up", panel.debugPreview.hasPrefix("[picture 266x66] | "), panel.debugPreview)
            history.delete(wideEntry!.key); history.flush()
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\r", 36); await pause(0.6)
            check("Paste puts the picture back on the clipboard", pb.data(forType: .png) == png && pb.string(forType: .string) == nil && pasteAsked.count == 1 && panel.debugToast.contains("the picture"), "\(pb.types ?? []) \(pasteAsked) \(panel.debugToast)")
            pasteAsked = []
            check("and the entry stays one, not a new copy", history.entries.filter { $0.image != nil }.count == 1, "\(history.entries.filter { $0.image != nil }.count)")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("p", 35, .command)
            check("a picture can be pinned", history.entries.first { $0.image != nil }?.pinned == true)
            history.flush()
            let orphan = imageDir + "/" + String(repeating: "0", count: 64) + ".png"
            FileManager.default.createFile(atPath: orphan, contents: png)
            _ = ClipboardHistory(dir: dataDir)
            await pause(0.5)
            check("a picture file no entry points to is removed when the history loads", !FileManager.default.fileExists(atPath: orphan) && (try? FileManager.default.contentsOfDirectory(atPath: imageDir))?.count == 3, "\((try? FileManager.default.contentsOfDirectory(atPath: imageDir)) ?? [])")
            await key("\u{7f}", 51, .command)
            check("⌘⌫ on a picture asks first and deletes nothing yet", panel.debugConfirm?.title == "Delete the picture?" && history.entries.contains { $0.image != nil }, "\(String(describing: panel.debugConfirm)) \(panel.debugSummary) mode=\(panel.debugMode) rows=\(rows())")
            await key("\r", 36)
            history.flush(); await pause(0.2); history.flush()
            check("deleting the picture removes its entry and its three files", !history.entries.contains { $0.image != nil } && ((try? FileManager.default.contentsOfDirectory(atPath: imageDir)) ?? []).isEmpty, "\((try? FileManager.default.contentsOfDirectory(atPath: imageDir)) ?? [])")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)

            // paste (the panel writes to the same private pasteboard the history watches)
            let order = texts(history)
            await key("\u{F701}", 125); await key("\u{F701}", 125)
            let target = panel.debugSelected
            await key("\r", 36); await pause(1.2)
            check("Enter on “\(target)” puts it on the clipboard and asks for the Accessibility permission", pb.string(forType: .string) == "alpha" && pasteAsked == [true] && pasteSent == 0 && panel.debugToast.contains("Accessibility"), "\(pb.string(forType: .string) ?? "nil") \(pasteAsked) \(panel.debugToast)")
            check("pasting an entry does not move it or count as a new copy", texts(history) == order, "\(texts(history)) vs \(order)")
            panel.pasteGate = { _ in true }
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\r", 36); await pause(0.6)
            check("with the permission Paste sends ⌘V once and shows a Pasted notice", pb.string(forType: .string) == "delta" && pasteSent == 1 && panel.debugToast.contains("text=Pasted "), "\(pb.string(forType: .string) ?? "nil") \(pasteSent) \(panel.debugToast)")
            await fresh()
            // A toggle can land while the panel is still closing; wait until it is really open, in Clipboard mode, before the key.
            for _ in 0..<5 where !panel.isVisible { panel.toggle(); await pause(0.4) }
            panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            let toastTextBefore = panel.debugToastFace.text
            await key("\r", 36, .command)
            check("⌘↵ does nothing to an entry (it is not a file to show in Finder)", panel.debugMode == .clipboard && panel.isVisible && panel.debugToastFace.text == toastTextBefore && pasteSent == 1, "\(panel.debugToastFace.text) \(pasteSent)")

            // pin-delete
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\u{F701}", 125); await key("\u{F701}", 125); await key("\u{F701}", 125)
            check("the last row (beta) is chosen", panel.debugSelected == "beta", panel.debugSelected)
            await key("p", 35, .command)
            // Its age is left out: beta was copied about a minute earlier, more on a busy Mac, and ages have their own check.
            check("⌘P pins it: it moves first and says Pinned", rows()[1].hasPrefix("beta | Pinned · text · ") && panel.debugSelected == "beta", "\(rows())")
            shot("2-clipboard-pinned")
            await copy("epsilon", app: "Mail", id: "com.apple.mail")
            check("a newer copy stays below the pinned entry", texts(history).first == "beta" && texts(history)[1] == "epsilon", "\(texts(history))")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\u{7f}", 51, .command)
            check("⌘⌫ asks in the strip and the entry stays until Return", panel.debugConfirm?.title == "Delete “beta”?" && texts(history).contains("beta"), "\(String(describing: panel.debugConfirm))")
            shot("2b-clipboard-confirm")
            await key("\u{1b}", 53)
            check("Esc keeps the entry and the panel", panel.isVisible && panel.debugConfirm == nil && texts(history).contains("beta"), "\(texts(history))")
            await key("\u{7f}", 51, .command); await key("\r", 36)
            check("⌘⌫ deletes the chosen entry (the pinned beta)", !texts(history).contains("beta") && !rows().contains { $0.hasPrefix("beta") }, "\(rows())")
            history.flush()
            check("the deleted entry is gone from the file too", !((try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? "").contains("\"beta\""))
            check("the other entries are still in the file", ((try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? "").contains("\"epsilon\""))

            // delete keeps the place
            await copy("p1"); await copy("p2"); await copy("p3")
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            await key("\u{F701}", 125)
            let second = panel.debugSelected
            await key("\u{7f}", 51, .command); await key("\r", 36)
            check("after ⌘⌫ the next entry takes the place of the deleted one (\(second) → \(panel.debugSelected))", panel.debugSelected == texts(history)[1] && !texts(history).contains(second), "\(panel.debugSelected) \(texts(history))")
            history.delete("p1"); history.delete("p3")

            // settings-clipboard and privacy
            settings.show(.clipboard); await pause(0.6)
            let clipText = settings.debugPageText
            check("Settings > Clipboard shows retention and Ignore password managers", clipText.contains("Keep copies for") && clipText.contains("Ignore password managers"), clipText)
            settings.debugUse(row: "Keep copies for", segment: 2); await pause(0.3)
            check("choosing 30 days changes the setting, the history and config.toml", prefs.clipboardDays == 30 && history.days == 30 && ((try? String(contentsOfFile: dataDir + "/config.toml", encoding: .utf8)) ?? "").contains("clipboard_days = 30"))
            settings.debugUse(row: "Ignore password managers"); await pause(0.3)
            check("turning Ignore password managers off reaches the history", !prefs.ignorePasswordManagers && !history.ignoreManagers)
            settings.show(.keyboard); await pause(0.5)
            check("Settings > Keyboard lists Clipboard history shortcut", settings.debugPageText.contains("Clipboard history"), settings.debugPageText)
            settings.show(.privacy); await pause(0.6)
            let text = settings.debugPageText
            check("Privacy says everything stays on this Mac", text.contains("Everything stays on this Mac") && text.contains("what you copy while the clipboard history is on"), text)
            settings.captureScreen(to: "\(dir)/3-settings-privacy.png")
            settings.debugClick("Delete…"); await pause(0.5)
            settings.debugClick("Cancel"); await pause(0.5)
            check("cancelling Delete all data keeps the history and the settings", !history.entries.isEmpty && prefs.clipboardDays == 30)
            await copyPicture(picFile); history.flush()
            settings.debugClick("Delete…"); await pause(0.5)
            settings.debugClick("Delete all data"); await pause(0.8)
            history.flush(); await pause(0.2); history.flush()
            check("Delete all data also removes the pictures", !FileManager.default.fileExists(atPath: imageDir))
            check("Delete all data empties the history and removes clipboard.json", history.entries.isEmpty && !FileManager.default.fileExists(atPath: dataFile), "\(history.entries.count) \(FileManager.default.fileExists(atPath: dataFile))")
            check("and puts retention, the filter and the switch back to 7 days, on, and off", prefs.clipboardDays == 7 && prefs.ignorePasswordManagers && history.days == 7 && history.ignoreManagers && !prefs.clipboardOn && !history.enabled)
            settings.show(.clipboard); await pause(0.6)
            settings.debugUse(row: "Keep a clipboard history"); await pause(0.3)
            settings.debugClose()
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("an empty history says so", rows() == ["Nothing copied yet. What you copy appears here."], "\(rows())")
            shot("4-clipboard-empty")
            history.holdWrites(for: 1.5)
            history.add("quit-test", app: nil)
            let early = (try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? ""
            applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            check("a write held back is not on disk until quitting flushes it", !early.contains("quit-test") && ((try? String(contentsOfFile: dataFile, encoding: .utf8)) ?? "").contains("quit-test"), "before quit: \(early.contains("quit-test"))")
            history.add("stale", app: nil)
            history.days = 1
            history.now = { Date().addingTimeInterval(3 * 86_400) }
            await fresh(); panel.debugKey("4", code: 21, modifiers: .command); await pause(0.4)
            check("with nothing copied since, entries older than the retention are gone when the list opens", rows() == ["Nothing copied yet. What you copy appears here."] && history.entries.isEmpty, "\(rows()) \(history.entries.count)")
            history.now = { Date() }
            history.days = 7

            // menu-hotkey
            panel.hide(); await pause(0.4)
            let clip = item.menu?.items.first { $0.title == "Clipboard History" }
            check("the menu bar menu has Clipboard History", clip != nil)
            let registered = clip?.keyEquivalent == "v"
            print("info shortcut ⇧⌘V registered=\(registered) (false only when another app holds it; then the item shows no shortcut: keyEquivalent=\"\(clip?.keyEquivalent ?? "")\")")
            if registered { check("it shows ⇧⌘V", clip?.keyEquivalentModifierMask == [.command, .shift]) }
            if let clip, let target = clip.target, let action = clip.action { _ = target.perform(action, with: clip) }
            await pause(0.5)
            check("choosing it opens the panel in Clipboard mode", panel.isVisible && panel.debugMode == .clipboard)
            try? await Task.sleep(for: .milliseconds(100))
            let releasesBefore = hotkeys.clipboardReleases
            change { $0.clipboardOn = false }
            check("turning the history off gives ⇧⌘V back: it is released, no shortcut on the menu item, and nothing more is kept", hotkeys.clipboardReleases == releasesBefore + 1 && !hotkeys.clipboardHeld && !clipboardHotkeyOK && menuClip?.keyEquivalent == "" && !history.enabled, "\(hotkeys.clipboardReleases) \(hotkeys.clipboardHeld)")
            // A named pasteboard outlives this process until it is released, and every run makes a new one.
            pb.releaseGlobally()
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED")
            exit(failed == 0 ? 0 : 1)
        }
    }
}

@MainActor
private final class FrontBox {
    var id: String? = "com.apple.Notes"
    var name: String? = "Notes"
}
#endif
