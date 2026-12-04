import AppKit
import CryptoKit

extension AppDelegate {
    /// LAUN-19 part 8, over a scratch data folder and scratch files: builds real signed DMGs of this app at other versions, serves them as
    /// files, and drives the updater through good and bad releases, the dialog, About and the menu. Needs LAUNCHER_UPDATE_FEED and
    /// LAUNCHER_UPDATE_KEY set to any file address and 32-byte key, so the menu item exists; the proof then swaps in its own.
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
            let sig = Data(repeating: 1, count: 64).base64EncodedString()
            let list = """
            {"stable": {"version": "0.2.0", "url": "https://example.org/Launcher-0.2.0.dmg", "signature": "\(sig)", "notes": "Fixes."},
             "beta": {"version": "0.3.0-beta.1", "url": "https://example.org/Launcher-0.3.0-beta.1.dmg", "signature": "\(sig)"}}
            """
            @MainActor func newest(_ text: String, _ c: UpdateChannel, from: String = "0.1.0", local: Bool = false) -> Result<UpdateRelease?, UpdateError> { UpdateFeed.newest(in: Data(text.utf8), channel: c, current: from, allowLocal: local) }
            check("Stable offers the stable release", (try? newest(list, .stable).get())??.version == "0.2.0")
            check("Beta offers the newest of both", (try? newest(list, .beta).get())??.version == "0.3.0-beta.1")
            check("a person already on the offered version is offered nothing", (try? newest(list, .stable, from: "0.2.0").get()) == .some(nil))
            check("an entry with an address that is not https is refused", { if case .failure = newest(list.replacingOccurrences(of: "https://example.org/Launcher-0.2.0", with: "http://example.org/Launcher-0.2.0"), .stable) { return true }; return false }())
            check("a file address is refused outside the proof and accepted inside it", { if case .failure = newest(list.replacingOccurrences(of: "https://example.org/Launcher-0.2.0", with: "file:///tmp/Launcher-0.2.0"), .stable) { if (try? newest(list.replacingOccurrences(of: "https://example.org/Launcher-0.2.0", with: "file:///tmp/Launcher-0.2.0"), .stable, local: true).get())??.version == "0.2.0" { return true } }; return false }())
            check("a list that is not JSON is refused", { if case .failure = newest("<html>", .stable) { return true }; return false }())
            check("the real configuration reads no feed outside the proof flag", UpdateConfig.fromBundle(proof: false).feed == nil || UpdateConfig.fromBundle(proof: false).feed?.scheme == "https")

            // MARK: real DMGs
            @MainActor func makeApp(_ version: String, id: String? = nil) -> URL {
                let out = root.appendingPathComponent("apps/\(version)/Launcher.app")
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
                Updater.run("/usr/bin/ditto", [app.path, stage.appendingPathComponent("Launcher.app").path])
                let dmg = root.appendingPathComponent("\(name).dmg")
                Updater.run("/usr/bin/hdiutil", ["create", "-quiet", "-volname", "Launcher", "-srcfolder", stage.path, "-format", "UDZO", "-ov", dmg.path])
                try? fm.removeItem(at: stage)
                return dmg
            }
            @MainActor func sign(_ f: URL, with k: Curve25519.Signing.PrivateKey) -> String { ((try? k.signature(for: Data(contentsOf: f))) ?? Data()).base64EncodedString() }
            @MainActor func writeFeed(_ name: String, version: String, dmg: URL, signature: String, notes: String? = nil) -> URL {
                let f = root.appendingPathComponent("\(name).json")
                let n = notes.map { ", \"notes\": \"\($0)\"" } ?? ""
                try? "{\"stable\": {\"version\": \"\(version)\", \"url\": \"\(dmg.absoluteString)\", \"signature\": \"\(signature)\"\(n)}}".write(to: f, atomically: true, encoding: .utf8)
                return f
            }
            let release0 = UpdateRelease(version: "", url: root, signature: Data(), notes: nil)
            let app99 = makeApp("9.9.9")
            let good = makeDMG(app99, name: "good")
            let goodSig = sign(good, with: key)
            check("the proof built a real DMG of a newer Launcher", fm.fileExists(atPath: good.path) && (try? fm.attributesOfItem(atPath: good.path)[.size] as? Int ?? 0) ?? 0 > 100_000)

            var asked: [(String, Bool)] = []
            var notices: [(String, String)] = []
            var answer = false
            updater.ask = { r, ready in asked.append((r.version, ready)); return answer }
            updater.notice = { notices.append(($0, $1)) }
            updater.quit = {}
            updater.installWaitPID = Int32.max
            updater.relaunchAfterInstall = false
            updater.config.key = key.publicKey
            updater.config.feed = writeFeed("good", version: "9.9.9", dmg: good, signature: goodSig, notes: "New look for Settings.")
            let stageApp = URL(fileURLWithPath: dataDir).appendingPathComponent("updates/Launcher.app")
            @MainActor func stagedVersion() -> String? { NSDictionary(contentsOf: stageApp.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
            @MainActor func reset(_ feed: URL) { asked = []; notices = []; updater.config.feed = feed }

            // MARK: checking, downloading and the dialog
            check("by default checking, downloading and the stable channel are on", prefs.checkForUpdates && prefs.autoDownloadUpdates && prefs.updateChannel == .stable)
            check("the three settings are written to config.toml and read back", { let t = prefs.toml(); guard case .success(let p) = Prefs.parse(t) else { return false }; return t.contains("check_for_updates = true") && t.contains("auto_download_updates = true") && t.contains("update_channel = \"stable\"") && p == prefs }())
            check("an update channel that does not exist is refused when settings are read", { if case .failure = Prefs.parse("update_channel = \"nightly\"\n") { return true }; return false }())
            await updater.checkAutomatically(); await pause(0.2)
            check("an automatic check finds 9.9.9, downloads it, checks it and shows the dialog once, already downloaded", asked.count == 1 && asked[0] == ("9.9.9", true) && updater.state == .ready(UpdateRelease(version: "9.9.9", url: good, signature: Data(base64Encoded: goodSig)!, notes: "New look for Settings.")) && stagedVersion() == "9.9.9", "\(asked) \(updater.state) \(stagedVersion() ?? "no app")")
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
            check("Check for Updates… still works with it off, and reports a feed it cannot reach", notices.first?.0 == "Launcher could not check for updates" && notices.first?.1 == "The update server could not be reached.", "\(notices)")
            change { $0.checkForUpdates = true }

            // A release that is not newer.
            reset(writeFeed("same", version: current, dmg: good, signature: goodSig))
            await updater.checkNow()
            check("on the newest version Check for Updates… says Launcher is up to date", notices.first?.0 == "Launcher is up to date" && asked.isEmpty, "\(notices)")

            // Bad releases are thrown away before anything is shown.
            @MainActor func bad(_ what: String, _ feed: URL, _ part: String) async {
                reset(feed)
                try? fm.removeItem(at: stageApp.deletingLastPathComponent())
                await updater.checkNow()
                let msg: String = { if case .failed(let m) = updater.state { return m }; return "" }()
                check("\(what): refused with “\(part)”, nothing shown, nothing kept", asked.isEmpty && msg.contains(part) && !fm.fileExists(atPath: stageApp.deletingLastPathComponent().path) && notices.first?.0 == "The update could not be downloaded", "\(msg) \(asked) \(notices)")
            }
            let tampered = root.appendingPathComponent("tampered.dmg")
            var raw = (try? Data(contentsOf: good)) ?? Data()
            raw[raw.count / 2] ^= 0xFF
            try? raw.write(to: tampered)
            await bad("a DMG changed after it was signed", writeFeed("tampered", version: "9.9.9", dmg: tampered, signature: goodSig), "not signed by Launcher's key")
            await bad("a DMG signed with another key", writeFeed("wrongkey", version: "9.9.9", dmg: good, signature: sign(good, with: otherKey)), "not signed by Launcher's key")
            await bad("a list that names a different version than the app inside", writeFeed("wrongversion", version: "9.9.8", dmg: good, signature: goodSig), "not the version the update list named")
            let old = makeDMG(makeApp("0.0.5"), name: "old")
            await bad("an old, validly signed DMG passed off as new", writeFeed("rollback", version: "9.9.9", dmg: old, signature: sign(old, with: key)), "not the version the update list named")
            let other = makeDMG(makeApp("9.9.9", id: "local.other.app"), name: "other")
            await bad("a signed DMG of a different app", writeFeed("otherapp", version: "9.9.9", dmg: other, signature: sign(other, with: key)), "not Launcher")
            let broken = makeApp("9.9.9")
            try? "x".write(to: broken.appendingPathComponent("Contents/Resources-extra.txt"), atomically: true, encoding: .utf8)
            let brokenDMG = makeDMG(broken, name: "broken")
            await bad("a signed DMG whose app was changed after it was signed", writeFeed("brokensig", version: "9.9.9", dmg: brokenDMG, signature: sign(brokenDMG, with: key)), "signature is not valid")
            await bad("a download that does not exist", writeFeed("missing", version: "9.9.9", dmg: root.appendingPathComponent("nothing.dmg"), signature: goodSig), "could not be downloaded")

            // MARK: install
            let target = root.appendingPathComponent("Applications/Launcher.app")
            try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            Updater.run("/usr/bin/ditto", [Bundle.main.bundleURL.path, target.path])
            updater.config.target = target
            reset(writeFeed("good2", version: "9.9.9", dmg: good, signature: goodSig))
            answer = true
            await updater.checkNow()
            updater.installer?.waitUntilExit()
            @MainActor func version(of app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
            let leftovers = ((try? fm.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)) ?? []).sorted()
            check("Restart to Update swaps the app: the installed copy is now 9.9.9 and passes codesign", version(of: target) == "9.9.9" && Updater.run("/usr/bin/codesign", ["--verify", "--strict", target.path]) && updater.installer?.terminationStatus == 0, "\(version(of: target) ?? "none")")
            check("the swap leaves only Launcher.app in its folder and removes the downloaded copy", leftovers == ["Launcher.app"] && !fm.fileExists(atPath: stageApp.deletingLastPathComponent().path), "\(leftovers)")
            check("the dialog said it was downloaded and the app was asked to quit once", asked.last?.1 == true)

            // A folder Launcher cannot write to is reported before it quits.
            let locked = root.appendingPathComponent("Locked")
            try? fm.createDirectory(at: locked, withIntermediateDirectories: true)
            Updater.run("/usr/bin/ditto", [Bundle.main.bundleURL.path, locked.appendingPathComponent("Launcher.app").path])
            try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
            updater.config.target = locked.appendingPathComponent("Launcher.app")
            reset(updater.config.feed!)
            await updater.checkNow()
            check("a folder it cannot write to is reported and the app is not replaced", notices.contains { $0.0 == "The update could not be installed" && $0.1.contains("cannot change") } && version(of: locked.appendingPathComponent("Launcher.app")) == "0.1.0", "\(notices)")
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            updater.config.target = Bundle.main.bundleURL

            // MARK: menu and About
            check("the menu has Check for Updates… after Settings…", item.menu!.items.map(\.title).contains("Check for Updates…") && item.menu!.items.map(\.title).firstIndex(of: "Check for Updates…") == item.menu!.items.map(\.title).firstIndex(of: "Settings…")! + 1, "\(item.menu!.items.map(\.title))")
            answer = false
            settings.show(.about); await pause(0.6)
            print("About page:\n\(settings.debugPageText)")
            check("About has the update controls", ["Check for updates", "Check automatically", "Automatically download updates", "Channel", "Check now"].allSatisfy { settings.debugPageText.contains($0) }, settings.debugPageText)
            settings.debugUse(row: "Check automatically"); await pause(0.2)
            check("switching Check automatically off is saved and says so under downloading", !prefs.checkForUpdates && settings.debugPageText.contains("Turn on Check automatically first."))
            asked = []
            settings.debugUse(row: "Check automatically")
            for _ in 0..<60 where updater.state != .ready(updater.state.release ?? release0) { await pause(0.25) }
            check("switching it back on looks for an update at once and finds it ready", asked.count == 1 && updater.state.release?.version == "9.9.9", "\(asked) \(updater.state)")
            for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                settings.window?.appearance = NSAppearance(named: appearance)
                settings.show(.about); await pause(0.6)
                settings.captureScreen(to: "\(dir)/about-\(appearance == .darkAqua ? "dark" : "light").png")
            }
            settings.window?.appearance = nil
            // The dialog itself, as a person sees it.
            let release = UpdateRelease(version: "9.9.9", url: good, signature: Data(), notes: "New look for Settings.")
            for ready in [false, true] {
                for appearance in [NSAppearance.Name.darkAqua, .aqua] {
                    let a = Updater.alert(for: release, current: current, ready: ready)
                    // As a sheet on the Settings window, the way every alert there is shown and captured.
                    let name = "dialog-\(ready ? "ready" : "download")-\(appearance == .darkAqua ? "dark" : "light")"
                    settings.window?.appearance = NSAppearance(named: appearance)
                    settings.show(.about); await pause(0.4)
                    a.beginSheetModal(for: settings.window!) { _ in }
                    await pause(0.8)
                    settings.captureScreen(to: "\(dir)/\(name).png")
                    settings.window?.endSheet(a.window)
                    if appearance == .darkAqua && !ready { print("dialog: \(a.messageText) | \(a.informativeText) | \(a.buttons.map(\.title))") }
                    check("the dialog (\(name)) reads Launcher 9.9.9 is available with \(ready ? "Restart to Update" : "Download and Restart") and Later", a.messageText == "Launcher 9.9.9 is available" && a.buttons.map(\.title) == [ready ? "Restart to Update" : "Download and Restart", "Later"])
                }
            }
            settings.window?.appearance = nil
            try? fm.removeItem(at: root.appendingPathComponent("Applications"))
            print(failed == 0 ? "ALL OK" : "\(failed) FAILED"); fflush(stdout)
            exit(failed == 0 ? 0 : 1)
        }
    }
}

extension Updater.State {
    var release: UpdateRelease? {
        switch self { case .available(let r), .downloading(let r), .ready(let r): return r; default: return nil }
    }
}
