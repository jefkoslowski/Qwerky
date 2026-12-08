#if PROOFS
import AppKit
import CryptoKit

extension AppDelegate {
    /// LAUN-19 part 8, over a scratch data folder and scratch files: builds real signed DMGs of this app at other versions, serves them as
    /// files, and drives the updater through good and bad releases, the dialog, About and the menu. Needs an https QWERKY_UPDATE_FEED and
    /// a 32-byte base64 QWERKY_UPDATE_KEY, so the menu item exists; the proof then swaps in its own. The feed must be https: a file
    /// address is dropped outside the proof anyway, so it could not show whether the environment leaked into a normal run.
    func runUpdateProof(dir: String) {
        Task { @MainActor in
            var failed = 0
            @MainActor func check(_ what: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
                if !ok { failed += 1 }
                print("\(ok ? "ok  " : "FAIL") \(what)\(ok ? "" : " — " + detail())"); fflush(stdout)
            }
            @MainActor func pause(_ s: Double = 0.4) async { try? await Task.sleep(for: .seconds(s)) }
            let fm = FileManager.default
            let root = URL(fileURLWithPath: dir)
            try? fm.removeItem(at: root)
            try? fm.createDirectory(at: root, withIntermediateDirectories: true)
            let key = Curve25519.Signing.PrivateKey()
            let otherKey = Curve25519.Signing.PrivateKey()
            let current = updater.config.current

            // MARK: versions and the list
            check("0.10.0 is newer than 0.9.0, and 1.0 than 0.99.9", UpdateVersion.isNewer("0.10.0", than: "0.9.0") && UpdateVersion.isNewer("1.0", than: "0.99.9"))
            check("the same version, or an older one, is not newer", !UpdateVersion.isNewer("0.2.0", than: "0.2.0") && !UpdateVersion.isNewer("0.1.9", than: "0.2.0"))
            check("0.2.0 is newer than 0.2.0-beta.3, and beta.10 than beta.9", UpdateVersion.isNewer("0.2.0", than: "0.2.0-beta.3") && UpdateVersion.isNewer("0.2.0-beta.10", than: "0.2.0-beta.9") && !UpdateVersion.isNewer("0.2.0-beta.3", than: "0.2.0"))
            let sig = String(repeating: "ab", count: 32)
            let list = """
            {"stable": {"version": "0.2.0", "url": "https://example.org/Qwerky-0.2.0.dmg", "sha256": "\(sig)", "notes": "Fixes."},
             "beta": {"version": "0.3.0-beta.1", "url": "https://example.org/Qwerky-0.3.0-beta.1.dmg", "sha256": "\(sig)"}}
            """
            @MainActor func newest(_ text: String, _ c: UpdateChannel, from: String = "0.1.0", local: Bool = false) -> Result<UpdateRelease?, UpdateError> { UpdateFeed.newest(in: Data(text.utf8), channel: c, current: from, allowLocal: local) }
            check("Stable offers the stable release", (try? newest(list, .stable).get())??.version == "0.2.0")
            check("Beta offers the newest of both", (try? newest(list, .beta).get())??.version == "0.3.0-beta.1")
            check("a person already on the offered version is offered nothing", (try? newest(list, .stable, from: "0.2.0").get()) == .some(nil))
            check("an entry with an address that is not https is refused", { if case .failure = newest(list.replacingOccurrences(of: "https://example.org/Qwerky-0.2.0", with: "http://example.org/Qwerky-0.2.0"), .stable) { return true }; return false }())
            check("a file address is refused outside the proof and accepted inside it", { if case .failure = newest(list.replacingOccurrences(of: "https://example.org/Qwerky-0.2.0", with: "file:///tmp/Qwerky-0.2.0"), .stable) { if (try? newest(list.replacingOccurrences(of: "https://example.org/Qwerky-0.2.0", with: "file:///tmp/Qwerky-0.2.0"), .stable, local: true).get())??.version == "0.2.0" { return true } }; return false }())
            check("a list that is not JSON is refused", { if case .failure = newest("<html>", .stable) { return true }; return false }())
            check("outside the proof flag the configuration ignores the environment's feed and reads only the build's", UpdateConfig.fromBundle(proof: false).feed?.absoluteString == (Bundle.main.infoDictionary?["QwerkyUpdateFeed"] as? String) && UpdateConfig.fromBundle(proof: true).feed != nil)

            // MARK: real DMGs
            @MainActor func makeApp(_ version: String, id: String? = nil) -> URL {
                let out = root.appendingPathComponent("apps/\(version)/Qwerky.app")
                try? fm.removeItem(at: out)
                try? fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
                Updater.run("/usr/bin/ditto", [Bundle.main.bundleURL.path, out.path])
                let plist = out.appendingPathComponent("Contents/Info.plist").path
                Updater.run("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleShortVersionString \(version)", plist])
                if let id { Updater.run("/usr/libexec/PlistBuddy", ["-c", "Set :CFBundleIdentifier \(id)", plist]) }
                Updater.run("/usr/bin/codesign", ["--force", "--sign", "-", out.path])
                return out
            }
            @MainActor func makeDMG(_ app: URL, name: String) -> URL {
                let stage = root.appendingPathComponent("stage-\(name)")
                try? fm.removeItem(at: stage)
                try? fm.createDirectory(at: stage, withIntermediateDirectories: true)
                Updater.run("/usr/bin/ditto", [app.path, stage.appendingPathComponent("Qwerky.app").path])
                let dmg = root.appendingPathComponent("\(name).dmg")
                Updater.run("/usr/bin/hdiutil", ["create", "-quiet", "-volname", "Qwerky", "-srcfolder", stage.path, "-format", "UDZO", "-ov", dmg.path])
                try? fm.removeItem(at: stage)
                return dmg
            }
            @MainActor func sha(_ f: URL) -> String { SHA256.hash(data: (try? Data(contentsOf: f)) ?? Data()).map { String(format: "%02x", $0) }.joined() }
            /// Writes a list and, beside it, its signature; `signed: false` leaves an empty signature file, `afterSigning` edits the list after it was signed.
            @MainActor func writeFeed(_ name: String, version: String, dmg: URL, sha256: String? = nil, signer: Curve25519.Signing.PrivateKey? = nil, signed: Bool = true, notes: String? = nil, afterSigning: ((String) -> String)? = nil) -> URL {
                let f = root.appendingPathComponent("\(name).json")
                let n = notes.map { ", \"notes\": \"\($0)\"" } ?? ""
                let text = "{\"stable\": {\"version\": \"\(version)\", \"url\": \"\(dmg.absoluteString)\", \"sha256\": \"\(sha256 ?? sha(dmg))\"\(n)}}"
                let sigText = signed ? ((try? (signer ?? key).signature(for: Data(text.utf8))) ?? Data()).base64EncodedString() : ""
                try? (afterSigning?(text) ?? text).write(to: f, atomically: true, encoding: .utf8)
                try? sigText.write(to: URL(fileURLWithPath: f.path + ".sig"), atomically: true, encoding: .utf8)
                return f
            }
            let app99 = makeApp("9.9.9")
            let good = makeDMG(app99, name: "good")
            check("the proof built a real DMG of a newer Qwerky", fm.fileExists(atPath: good.path) && (try? fm.attributesOfItem(atPath: good.path)[.size] as? Int ?? 0) ?? 0 > 100_000)

            var asked: [(String, Bool)] = []
            var notices: [(String, String)] = []
            var answer = false
            updater.ask = { r, ready in asked.append((r.version, ready)); return answer }
            updater.notice = { notices.append(($0, $1)) }
            var quits = 0
            updater.quit = { quits += 1 }
            updater.config.key = key.publicKey
            updater.config.feed = writeFeed("good", version: "9.9.9", dmg: good, notes: "New look for Settings.")
            let stageApp = URL(fileURLWithPath: dataDir).appendingPathComponent("updates/Qwerky.app")
            @MainActor func stagedVersion() -> String? { NSDictionary(contentsOf: stageApp.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
            @MainActor func reset(_ feed: URL) { asked = []; notices = []; updater.config.feed = feed }

            // MARK: checking, downloading and the dialog
            check("by default checking, downloading and the stable channel are on", prefs.checkForUpdates && prefs.autoDownloadUpdates && prefs.updateChannel == .stable)
            check("the three settings are written to config.toml and read back", { let t = prefs.toml(); guard case .success(let p) = Prefs.parse(t) else { return false }; return t.contains("check_for_updates = true") && t.contains("auto_download_updates = true") && t.contains("update_channel = \"stable\"") && p == prefs }())
            check("an update channel that does not exist is refused when settings are read", { if case .failure = Prefs.parse("update_channel = \"nightly\"\n") { return true }; return false }())
            await updater.checkAutomatically(); await pause(0.2)
            check("an automatic check finds 9.9.9, downloads it, checks it and shows the dialog once, already downloaded", asked.count == 1 && asked[0] == ("9.9.9", true) && updater.state == .ready(UpdateRelease(version: "9.9.9", url: good, sha256: sha(good), notes: "New look for Settings.")) && stagedVersion() == "9.9.9", "\(asked) \(updater.state) \(stagedVersion() ?? "no app")")
            check("Later keeps the download and installs nothing", updater.installer == nil && stagedVersion() == "9.9.9")
            await updater.checkAutomatically()
            check("after Later the same version is not offered again by an automatic check", asked.count == 1, "\(asked)")
            await updater.checkNow()
            check("Check for Updates… asks again", asked.count == 2)

            change { $0.autoDownloadUpdates = false }
            reset(updater.config.feed!)
            try? fm.removeItem(at: stageApp.deletingLastPathComponent())
            await updater.checkNow()
            check("with downloading off the dialog offers Download and Restart and nothing is downloaded", asked.count == 1 && asked[0] == ("9.9.9", false) && stagedVersion() == nil && updater.state == .available(updater.state.release!), "\(asked) \(updater.state)")
            change { $0.autoDownloadUpdates = true }

            change { $0.checkForUpdates = false }
            reset(root.appendingPathComponent("absent.json"))
            await updater.checkAutomatically()
            check("with checking off an automatic check does not touch the network", asked.isEmpty && notices.isEmpty && updater.state != .checking)
            await updater.checkNow()
            check("Check for Updates… still works with it off, and reports a feed it cannot reach", notices.first?.0 == "Qwerky could not check for updates" && notices.first?.1 == "The update server could not be reached.", "\(notices)")
            change { $0.checkForUpdates = true }

            // A release that is not newer.
            reset(writeFeed("same", version: current, dmg: good))
            await updater.checkNow()
            check("on the newest version Check for Updates… says Qwerky is up to date", notices.first?.0 == "Qwerky is up to date" && asked.isEmpty, "\(notices)")

            // Bad releases are thrown away before anything is shown.
            @MainActor func bad(_ what: String, _ feed: URL, _ part: String, title: String = "The update could not be downloaded") async {
                reset(feed)
                try? fm.removeItem(at: stageApp.deletingLastPathComponent())
                await updater.checkNow()
                let msg: String = { if case .failed(let m) = updater.state { return m }; return "" }()
                check("\(what): refused with “\(part)”, nothing shown, nothing kept", asked.isEmpty && msg.contains(part) && !fm.fileExists(atPath: stageApp.deletingLastPathComponent().path) && notices.first?.0 == title, "\(msg) \(asked) \(notices)")
            }
            let tampered = root.appendingPathComponent("tampered.dmg")
            var raw = (try? Data(contentsOf: good)) ?? Data()
            raw[raw.count / 2] ^= 0xFF
            try? raw.write(to: tampered)
            await bad("a DMG changed after the list was signed", writeFeed("tampered", version: "9.9.9", dmg: tampered, sha256: sha(good)), "does not match the signed update list")
            await bad("a list signed with another key", writeFeed("wrongkey", version: "9.9.9", dmg: good, signer: otherKey), "not signed by Qwerky's key", title: "Qwerky could not check for updates")
            await bad("a list with an empty signature", writeFeed("unsigned", version: "9.9.9", dmg: good, signed: false), "not signed by Qwerky's key", title: "Qwerky could not check for updates")
            await bad("a list whose notes were edited after it was signed", writeFeed("edited", version: "9.9.9", dmg: good, notes: "Fine.", afterSigning: { $0.replacingOccurrences(of: "Fine.", with: "Visit evil.example.") }), "not signed by Qwerky's key", title: "Qwerky could not check for updates")
            await bad("a list that names a different version than the app inside", writeFeed("wrongversion", version: "9.9.8", dmg: good), "not the version the update list named")
            let old = makeDMG(makeApp("0.0.5"), name: "old")
            await bad("an old DMG, listed and hashed correctly, passed off as new", writeFeed("rollback", version: "9.9.9", dmg: old), "not the version the update list named")
            let other = makeDMG(makeApp("9.9.9", id: "local.other.app"), name: "other")
            await bad("a DMG of a different app, listed and hashed correctly", writeFeed("otherapp", version: "9.9.9", dmg: other), "not Qwerky")
            let broken = makeApp("9.9.9")
            try? "x".write(to: broken.appendingPathComponent("Contents/Resources-extra.txt"), atomically: true, encoding: .utf8)
            let brokenDMG = makeDMG(broken, name: "broken")
            await bad("a listed DMG whose app was changed after it was code-signed", writeFeed("brokensig", version: "9.9.9", dmg: brokenDMG), "signature is not valid")
            await bad("a download that does not exist", writeFeed("missing", version: "9.9.9", dmg: root.appendingPathComponent("nothing.dmg"), sha256: String(repeating: "0", count: 64)), "could not be downloaded")

            // MARK: install
            @MainActor func version(of app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
            @MainActor func freshTarget() {
                try? fm.removeItem(at: target)
                Updater.run("/usr/bin/ditto", [Bundle.main.bundleURL.path, target.path])
            }
            let target = root.appendingPathComponent("Applications/Qwerky.app")
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            freshTarget()
            updater.config.target = target
            let good2 = writeFeed("good2", version: "9.9.9", dmg: good)
            reset(good2)
            answer = false
            await updater.checkNow()
            let marker = stageApp.deletingLastPathComponent().appendingPathComponent("marker.txt")
            try? "kept".write(to: marker, atomically: true, encoding: .utf8)
            asked = []
            await updater.checkNow()
            check("a check that finds the version already downloaded and ready offers it without downloading it again", fm.fileExists(atPath: marker.path) && asked.count == 1 && asked[0] == ("9.9.9", true), "\(asked)")

            // A check asked for while another is running answers when that one ends.
            reset(writeFeed("same2", version: current, dmg: good))
            let automatic = Task { await updater.checkAutomatically() }
            await Task.yield()
            await updater.checkNow()
            await automatic.value
            check("Check for Updates… asked during an automatic check still gets its answer", notices.first?.0 == "Qwerky is up to date", "\(notices)")
            reset(good2)

            // The downloaded copy is checked again where it will run from.
            try? "x".write(to: stageApp.appendingPathComponent("Contents/Resources-extra.txt"), atomically: true, encoding: .utf8)
            answer = true
            await updater.checkNow()
            let parentList = { ((try? fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []).sorted() }
            check("a downloaded copy altered before Restart is refused at install and nothing is replaced or left behind", notices.contains { $0.0 == "The update could not be installed" && $0.1.contains("signature is not valid") } && version(of: target) == current && parentList() == ["Qwerky.app"] && quits == 0, "\(notices) \(parentList())")

            // The real swap: the helper waits for Qwerky to quit, swaps, and opens the new app.
            let opened = root.appendingPathComponent("opened.txt")
            let opener = root.appendingPathComponent("opener.sh")
            // Stands in for the new app: it opens, and a working one confirms its version once it is running.
            @MainActor func setOpener(confirming: Bool) {
                try? "#!/bin/sh\necho \"$1\" >> \"\(opened.path)\"\n\(confirming ? "(sleep 1; printf '%s' 9.9.9 > \"\(updater.confirmFile.path)\") >/dev/null 2>&1 &" : "")\n".write(to: opener, atomically: true, encoding: .utf8)
            }
            setOpener(confirming: true)
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: opener.path)
            updater.opener = opener.path
            @MainActor func startWaiter() -> Process { let w = Process(); w.executableURL = URL(fileURLWithPath: "/bin/sleep"); w.arguments = ["60"]; try? w.run(); updater.installWaitPID = w.processIdentifier; return w }
            var waiter = startWaiter()
            reset(good2)
            await updater.checkNow()
            check("Restart to Update quits Qwerky once, and until it has quit nothing is swapped", quits == 1 && version(of: target) == current && updater.installer?.isRunning == true, "quits=\(quits) asked=\(asked) notices=\(notices) state=\(updater.state)")
            waiter.terminate(); waiter.waitUntilExit(); updater.installer?.waitUntilExit()
            check("after Qwerky quits the installed copy is 9.9.9 and passes codesign", version(of: target) == "9.9.9" && Updater.run("/usr/bin/codesign", ["--verify", "--strict", target.path]) && updater.installer?.terminationStatus == 0, "\(version(of: target) ?? "none")")
            check("the swap opens the new app, leaves only Qwerky.app in its folder and removes the downloaded copy", ((try? String(contentsOf: opened, encoding: .utf8)) ?? "") == target.path + "\n" && parentList() == ["Qwerky.app"] && !fm.fileExists(atPath: stageApp.deletingLastPathComponent().path), "\(parentList())")

            // A new app that opens but never confirms is quit and replaced by the old one, and the old one says what happened.
            freshTarget()
            try? fm.removeItem(at: opened); try? fm.removeItem(at: updater.confirmFile)
            setOpener(confirming: false)
            updater.confirmSeconds = 2
            waiter = startWaiter()
            reset(good2)
            await updater.checkNow()
            let t0 = Date()
            waiter.terminate(); waiter.waitUntilExit(); updater.installer?.waitUntilExit()
            let waited = Date().timeIntervalSince(t0)
            let opens = ((try? String(contentsOf: opened, encoding: .utf8)) ?? "")
            check("a new app that never confirms is replaced by the old one after the wait, which is opened again", version(of: target) == current && updater.installer?.terminationStatus == 2 && waited >= 2 && opens == target.path + "\n" + target.path + "\n" && parentList() == ["Qwerky.app"], "\(version(of: target) ?? "none") status=\(String(describing: updater.installer?.terminationStatus)) waited=\(waited) opens=\(opens) \(parentList())")
            notices = []
            await updater.reportRollbackIfAny()
            check("the old app reports the failed version once and does not offer it again", notices.first?.0 == "Qwerky 9.9.9 could not start" && updater.takeRollback() == nil, "\(notices)")

            // A new app that confirms in time keeps its place, and the old copy is removed.
            freshTarget()
            try? fm.removeItem(at: opened)
            setOpener(confirming: true)
            updater.confirmSeconds = 10
            waiter = startWaiter()
            reset(good2)
            await updater.checkNow()
            waiter.terminate(); waiter.waitUntilExit(); updater.installer?.waitUntilExit()
            check("a new app that confirms within the wait stays, and nothing is left beside it", version(of: target) == "9.9.9" && updater.installer?.terminationStatus == 0 && parentList() == ["Qwerky.app"] && updater.takeRollback() == nil, "\(version(of: target) ?? "none") \(parentList())")
            updater.confirmSeconds = 60

            // A swap that fails puts the old app back and opens it, so Qwerky is not left closed.
            freshTarget()
            try? fm.removeItem(at: opened)
            waiter = startWaiter()
            reset(good2)
            await updater.checkNow()
            try? fm.removeItem(at: target.deletingLastPathComponent().appendingPathComponent(".Qwerky-incoming.app"))
            waiter.terminate(); waiter.waitUntilExit(); updater.installer?.waitUntilExit()
            check("a swap that fails restores the old app, opens it and leaves nothing behind", version(of: target) == current && updater.installer?.terminationStatus == 1 && ((try? String(contentsOf: opened, encoding: .utf8)) ?? "") == target.path + "\n" && parentList() == ["Qwerky.app"], "\(version(of: target) ?? "none") \(parentList())")

            // A folder Qwerky cannot write to is reported before it quits.
            quits = 0
            let locked = root.appendingPathComponent("Locked")
            try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
            Updater.run("/usr/bin/ditto", [Bundle.main.bundleURL.path, locked.appendingPathComponent("Qwerky.app").path])
            try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
            updater.config.target = locked.appendingPathComponent("Qwerky.app")
            reset(good2)
            await updater.checkNow()
            check("a folder it cannot write to is reported, the app is not replaced and Qwerky does not quit", notices.contains { $0.0 == "The update could not be installed" && $0.1.contains("cannot change") } && version(of: locked.appendingPathComponent("Qwerky.app")) == current && quits == 0, "\(notices)")
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            updater.config.target = Bundle.main.bundleURL

            // MARK: menu and About
            let menuTitles = item.menu!.items.map(\.title)
            check("the menu has Check for Updates… after Settings…", menuTitles.contains("Check for Updates…") && menuTitles.firstIndex(of: "Check for Updates…") == menuTitles.firstIndex(of: "Support Qwerky…").map { $0 + 1 } && menuTitles.firstIndex(of: "Support Qwerky…") == menuTitles.firstIndex(of: "Settings…").map { $0 + 1 }, "\(menuTitles)")
            answer = false
            settings.show(.general); await pause(0.6)
            check("General has the update controls", ["Check for updates automatically", "Channel"].allSatisfy { settings.debugPageText.contains($0) }, settings.debugPageText)
            settings.debugUse(row: "Check for updates automatically"); await pause(0.2)
            check("switching Check for updates automatically off is saved", !prefs.checkForUpdates)
            asked = []
            settings.debugUse(row: "Check for updates automatically")
            for _ in 0..<60 where !updater.state.isReady { await pause(0.25) }
            check("switching it back on looks for an update at once and finds it ready", asked.count == 1 && updater.state.release?.version == "9.9.9", "\(asked) \(updater.state)")
            settings.show(.about); await pause(0.6)
            print("About page:\n\(settings.debugPageText)")
            check("About has Check for Updates and Licenses", ["Check for Updates", "Licenses"].allSatisfy { settings.debugPageText.contains($0) }, settings.debugPageText)
            // Launch plan, part B: About names this copy's signature. The words are pinned in UpdateSigningTests.
            let signingLine = CodeSigning.staticCode(at: Bundle.main.bundleURL).map { CodeSigning.aboutLine(for: $0) } ?? ""
            check("About states this copy's signature", !signingLine.isEmpty && settings.debugPageText.contains(signingLine), settings.debugPageText)
            let offered = Updater.alert(for: UpdateRelease(version: "9.9.9", url: good, sha256: sha(good), notes: nil), current: current, ready: true)
            check("the update dialog uses the app icon, not a stand-in", Self.iconPixels(offered.icon) == Self.iconPixels(NSApp.applicationIconImage))
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                settings.window?.appearance = NSAppearance(named: appearance)
                settings.show(.about); await pause(0.6)
                settings.captureScreen(to: "\(dir)/about-\(appearance == .darkAqua ? "dark" : "light").png")
            }
            settings.window?.appearance = nil
            // The dialog itself, through the real path (no test hooks): standalone from the menu or the daily check, and as a sheet while Settings is open.
            updater.ask = nil
            updater.notice = nil
            let settings: SettingsController = self.settings
            let version999 = "Qwerky 9.9.9 is available"
            @MainActor func buttons(in w: NSWindow?) -> [String] {
                func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
                return w?.contentView.map { walk($0).compactMap { ($0 as? NSButton)?.title }.filter { !$0.isEmpty } } ?? []
            }
            @MainActor func texts(in w: NSWindow?) -> [String] {
                func walk(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(walk) }
                return w?.contentView.map { walk($0).compactMap { ($0 as? NSTextField)?.stringValue }.filter { !$0.isEmpty } } ?? []
            }
            // The alert is translucent, so a plain window of this app sits behind it. Another app's window is not part of the dialog.
            @MainActor func plainBackdrop(for appearance: NSAppearance.Name) -> NSWindow {
                let w = NSWindow(contentRect: NSScreen.screens[0].frame, styleMask: .borderless, backing: .buffered, defer: false)
                w.level = .floating
                w.isOpaque = true
                w.backgroundColor = appearance == .darkAqua ? NSColor(calibratedWhite: 0.12, alpha: 1) : NSColor(calibratedWhite: 0.96, alpha: 1)
                w.ignoresMouseEvents = true
                w.collectionBehavior = [.canJoinAllSpaces, .stationary]
                w.orderFrontRegardless()
                return w
            }
            for sheet in [false, true] {
                for ready in [true, false] {
                    for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                        let name = "dialog-\(sheet ? "sheet-" : "")\(ready ? "ready" : "download")-\(appearance == .darkAqua ? "dark" : "light")"
                        if sheet && !ready { continue }
                        NSApp.appearance = NSAppearance(named: appearance)
                        settings.window?.appearance = NSAppearance(named: appearance)
                        let backdrop = plainBackdrop(for: appearance)
                        if sheet {
                            settings.show(.about)
                            settings.window?.level = .floating
                            settings.window?.orderFrontRegardless()
                        } else { settings.window?.orderOut(nil) }
                        change { $0.autoDownloadUpdates = ready }
                        if !ready { try? fm.removeItem(at: stageApp.deletingLastPathComponent()); updater.forgetStaged() }
                        reset(good2)
                        if sheet { updater.ask = { _, _ in false }; await updater.checkNow(); updater.ask = nil; reset(good2) }
                        var seen: (active: Bool, buttons: [String], texts: [String]) = (false, [], [])
                        // Waits for the dialog to be on screen, lets it settle, captures it and answers Later.
                        var settled = 0, tries = 0
                        var covered = ""
                        let timer = Timer(timeInterval: 0.3, repeats: true) { _ in
                            MainActor.assumeIsolated {
                                let w = sheet ? settings.window?.attachedSheet : NSApp.modalWindow
                                guard let w else { return }
                                settled += 1
                                guard settled == 3 else { return }
                                seen = (NSApp.isActive, buttons(in: w), texts(in: w))
                                // A modal alert's own window comes out of `screencapture -l` blank, so the screen region is captured, and only
                                // while this app's window is the topmost one at the region's centre (another app's panel would show in the picture).
                                let f = (sheet ? settings.window?.frame : w.frame) ?? .zero
                                let top = NSScreen.screens[0].frame.maxY
                                let centre = CGPoint(x: f.midX, y: top - f.midY)
                                let front = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).first {
                                    guard let b = $0[kCGWindowBounds as String] as? [String: CGFloat], let alpha = $0[kCGWindowAlpha as String] as? Double, alpha > 0, !(["Dock", "Window Server"].contains($0[kCGWindowOwnerName as String] as? String ?? "")) else { return false }
                                    return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(centre)
                                }
                                guard front?[kCGWindowOwnerPID as String] as? Int32 == getpid() else {
                                    // Bounded: another app's window over the dialog fails the check, naming its owner, instead of hanging the proof.
                                    tries += 1; settled = 2
                                    if tries > 100 { covered = front?[kCGWindowOwnerName as String] as? String ?? "unknown"; settled = 3 } else { return }
                                    seen = (NSApp.isActive, buttons(in: w), texts(in: w))
                                    if sheet { settings.window?.endSheet(w, returnCode: .alertSecondButtonReturn) } else { w.orderOut(nil); NSApp.stopModal(withCode: .alertSecondButtonReturn) }
                                    return
                                }
                                let m: CGFloat = sheet ? 0 : 24
                                let p = Process()
                                p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                                p.arguments = ["-x", "-R", "\(Int(f.minX - m)),\(Int(top - f.maxY - m)),\(Int(f.width + 2 * m)),\(Int(f.height + 2 * m))", "\(dir)/\(name).png"]
                                try? p.run(); p.waitUntilExit()
                                if sheet { settings.window?.endSheet(w, returnCode: .alertSecondButtonReturn) } else { w.orderOut(nil); NSApp.stopModal(withCode: .alertSecondButtonReturn) }
                            }
                        }
                        RunLoop.main.add(timer, forMode: .common)
                        await updater.checkNow()
                        timer.invalidate()
                        backdrop.orderOut(nil)
                        settings.window?.level = .normal
                        await pause(0.6)
                        check("\(name) was not covered by another app's window", covered.isEmpty, "covered by \(covered)")
                        print("\(name): \(seen.texts) \(seen.buttons)")
                        check("the real dialog (\(name)) is in front, reads \(version999) with \(ready ? "Restart to Update" : "Download and Restart") and Later", seen.active && seen.texts.contains(version999) && seen.buttons == [ready ? "Restart to Update" : "Download and Restart", "Later"], "\(seen)")
                    }
                }
            }
            NSApp.appearance = nil
            settings.window?.appearance = nil
            // One notice, through the same info() path as an up-to-date answer. The proof stub is off, so the alert is the real one.
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                let name = "notice-uptodate-\(appearance == .darkAqua ? "dark" : "light")"
                NSApp.appearance = NSAppearance(named: appearance)
                let backdrop = plainBackdrop(for: appearance)
                settings.window?.orderOut(nil)
                reset(writeFeed("current", version: current, dmg: good))
                updater.notice = nil
                var seen: (active: Bool, buttons: [String], texts: [String]) = (false, [], [])
                var settled = 0
                let timer = Timer(timeInterval: 0.3, repeats: true) { _ in
                    MainActor.assumeIsolated {
                        guard let w = NSApp.modalWindow else { return }
                        settled += 1
                        guard settled == 3 else { return }
                        seen = (NSApp.isActive, buttons(in: w), texts(in: w))
                        let f = w.frame
                        let top = NSScreen.screens[0].frame.maxY
                        let m: CGFloat = 24
                        let p = Process()
                        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                        p.arguments = ["-x", "-R", "\(Int(f.minX - m)),\(Int(top - f.maxY - m)),\(Int(f.width + 2 * m)),\(Int(f.height + 2 * m))", "\(dir)/\(name).png"]
                        try? p.run(); p.waitUntilExit()
                        w.orderOut(nil)
                        NSApp.stopModal(withCode: .alertFirstButtonReturn)
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
                await updater.checkNow()
                timer.invalidate()
                backdrop.orderOut(nil)
                await pause(0.4)
                check("the update notice (\(name)) shows the up-to-date answer", seen.active && seen.texts.contains("Qwerky is up to date") && seen.buttons == ["OK"], "\(seen)")
            }
            try? fm.removeItem(at: root.appendingPathComponent("Applications"))
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }

    private static func iconPixels(_ image: NSImage?) -> [UInt8] {
        guard let image, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 16, pixelsHigh: 16, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        rep.size = NSSize(width: 16, height: 16)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
        NSGraphicsContext.restoreGraphicsState()
        guard let bytes = rep.bitmapData else { return [] }
        return Array(UnsafeBufferPointer(start: bytes, count: 16 * 16 * 4))
    }
}

extension Updater.State {
    var isReady: Bool { if case .ready = self { return true }; return false }
    var release: UpdateRelease? {
        switch self { case .available(let r), .downloading(let r), .ready(let r): return r; default: return nil }
    }
}
#endif
