import AppKit
import CryptoKit
import Foundation
import Security

enum UpdateChannel: String, CaseIterable {
    case stable = "Stable", beta = "Beta"
    var configName: String { rawValue.lowercased() }
}

struct UpdateRelease: Equatable, Sendable {
    let version: String
    let url: URL
    /// Lowercase hex SHA-256 of the DMG, taken from the signed list.
    let sha256: String
    let notes: String?
}

struct UpdateError: Error, Equatable {
    let message: String
    init(_ m: String) { message = m }
}

enum UpdateVersion {
    /// Dotted numbers compare by value ("0.10.0" is newer than "0.9.0"); "-beta.1" after the numbers ranks below the same numbers without it.
    static func isNewer(_ a: String, than b: String) -> Bool {
        func split(_ v: String) -> ([Int], String?) {
            let parts = v.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
            return (parts[0].split(separator: ".").map { Int($0) ?? 0 }, parts.count > 1 ? String(parts[1]) : nil)
        }
        let (na, sa) = split(a), (nb, sb) = split(b)
        for i in 0..<max(na.count, nb.count) {
            let x = i < na.count ? na[i] : 0, y = i < nb.count ? nb[i] : 0
            if x != y { return x > y }
        }
        switch (sa, sb) {
        case (nil, nil), (nil, .some): return sa == nil && sb != nil
        case (.some, nil): return false
        case (.some(let p), .some(let q)): return p.compare(q, options: .numeric) == .orderedDescending
        }
    }

    static func isValid(_ v: String) -> Bool {
        v.range(of: #"^[0-9]+(\.[0-9]+){0,3}(-[0-9A-Za-z.]+)?$"#, options: .regularExpression) != nil
    }
}

/// The feed is one JSON file, `{"stable": {"version", "url", "sha256", "notes"}, "beta": {...}}` (`beta` is optional), served beside a
/// signature of its bytes at the same address plus `.sig`. The signature is checked before the list is read, so the version, the address,
/// the notes and the DMG's hash all come from the key's owner.
enum UpdateFeed {
    private struct Entry: Decodable { let version: String; let url: String; let sha256: String; let notes: String? }
    private struct File: Decodable { let stable: Entry?; let beta: Entry? }

    /// The newest release the channel offers that is newer than `current`, or nil when there is none.
    /// `allowLocal` lets a proof use file: and http: addresses; a real build takes https only.
    static func newest(in data: Data, channel: UpdateChannel, current: String, allowLocal: Bool) -> Result<UpdateRelease?, UpdateError> {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return .failure(UpdateError("The update list could not be read.")) }
        var best: UpdateRelease?
        for entry in [file.stable] + (channel == .beta ? [file.beta] : []) {
            guard let e = entry else { continue }
            guard UpdateVersion.isValid(e.version), let url = URL(string: e.url), isAllowed(url, allowLocal: allowLocal), e.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
                return .failure(UpdateError("The update list has an entry that is not valid."))
            }
            guard UpdateVersion.isNewer(e.version, than: current) else { continue }
            if let b = best, !UpdateVersion.isNewer(e.version, than: b.version) { continue }
            best = UpdateRelease(version: e.version, url: url, sha256: e.sha256, notes: e.notes)
        }
        return .success(best)
    }

    static func isAllowed(_ url: URL, allowLocal: Bool) -> Bool {
        url.scheme == "https" || (allowLocal && (url.scheme == "file" || url.scheme == "http"))
    }
}

/// Where updates come from and who signs them. Both are set when the app is built (Info.plist); without them the app has no update code path to run.
struct UpdateConfig {
    var feed: URL?
    var key: Curve25519.Signing.PublicKey?
    var allowLocal = false
    var current: String
    var bundleID: String
    /// The app that is replaced.
    var target: URL

    var isConfigured: Bool { feed != nil && key != nil }

    /// `proof` lets the update proof point at scratch files and use its own key; a normal run reads only what the build holds.
    static func fromBundle(proof: Bool) -> UpdateConfig {
        let info = Bundle.main.infoDictionary ?? [:]
        let env = proof ? ProcessInfo.processInfo.environment : [:]
        let feedText = AppEnv.updateFeed(in: env) ?? (info["QwerkyUpdateFeed"] as? String) ?? (info["LauncherUpdateFeed"] as? String) ?? ""
        let keyText = AppEnv.updateKey(in: env) ?? (info["QwerkyUpdatePublicKey"] as? String) ?? (info["LauncherUpdatePublicKey"] as? String) ?? ""
        let url = URL(string: feedText).flatMap { UpdateFeed.isAllowed($0, allowLocal: proof) ? $0 : nil }
        let key = Data(base64Encoded: keyText).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
        return UpdateConfig(feed: url, key: key, allowLocal: proof, current: (info["CFBundleShortVersionString"] as? String) ?? "0", bundleID: Bundle.main.bundleIdentifier ?? "", target: Bundle.main.bundleURL)
    }
}

/// Looks for, downloads, checks and installs new versions of Qwerky. Nothing is sent but the requests for the list and the DMG.
@MainActor
final class Updater {
    enum State: Equatable {
        case idle, checking, upToDate
        case available(UpdateRelease)
        case downloading(UpdateRelease)
        case ready(UpdateRelease)
        case failed(String)
    }

    var config: UpdateConfig
    private let prefs: () -> Prefs
    private let stageDir: URL
    /// Written by the new app once it is running; the helper reads it. Both files sit in the data folder, outside the app being swapped.
    let confirmFile: URL
    let rollbackFile: URL
    private(set) var state = State.idle { didSet { if state != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    /// Shows the dialog and answers whether the person chose to update now. The proofs replace it.
    var ask: ((UpdateRelease, Bool) -> Bool)?
    /// Shows a short result (up to date, a failure); the proofs record it instead.
    var notice: ((String, String) -> Void)?
    /// Quits the app once the helper is waiting to swap it; the proof replaces it, and the process the helper waits for.
    var quit: () -> Void = { NSApp.terminate(nil) }
    var installWaitPID: Int32 = getpid()
    /// How long the helper waits for the new app to confirm it launched before putting the old one back.
    var confirmSeconds = 60
    var relaunchAfterInstall = true
    /// What opens an app after the swap; the proof records instead of opening a second copy.
    var opener = "/usr/bin/open"
    private(set) var installer: Process?
    private var dismissed: String?
    private var staged: URL?
    /// The release whose checked app is in `staged`, so a later check that finds it again does not download it twice.
    private var stagedRelease: UpdateRelease?
    private var busy = false
    /// Set when a person asked while a round was already running: that round then reports its result as if they had started it.
    private var askedByPerson = false
    /// Shows an alert the way the rest of the app does (a sheet on Settings when it is open); nil means a standalone dialog.
    var present: ((NSAlert, @escaping (NSApplication.ModalResponse) -> Void) -> Void)?
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "Qwerky"]
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }()

    init(config: UpdateConfig, dataDir: String, prefs: @escaping () -> Prefs) {
        self.config = config
        self.prefs = prefs
        stageDir = URL(fileURLWithPath: dataDir).appendingPathComponent("updates")
        confirmFile = URL(fileURLWithPath: dataDir).appendingPathComponent("update-confirmed")
        rollbackFile = URL(fileURLWithPath: dataDir).appendingPathComponent("update-rolled-back")
    }

    /// Called by a running app a few seconds after it started: tells the install helper of the update that launched it that this version works.
    func confirmLaunch() {
        try? Data(config.current.utf8).write(to: confirmFile, options: .atomic)
    }

    /// When the helper had to put the previous version back, the version that failed to launch (the marker is removed so it is said once).
    func takeRollback() -> String? {
        guard let v = (try? String(contentsOf: rollbackFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
        try? FileManager.default.removeItem(at: rollbackFile)
        return UpdateVersion.isValid(v) ? v : nil
    }

    /// Says so when the version just before this one was rolled back, and does not offer that version again until the next start or Check for Updates….
    func reportRollbackIfAny() async {
        guard let v = takeRollback() else { return }
        dismissed = v
        Log.shared.error("Update to \(v) did not launch within \(confirmSeconds) s and was rolled back.")
        await info("Qwerky \(v) could not start", "The update did not open correctly, so Qwerky went back to version \(config.current).")
    }

    var isConfigured: Bool { config.isConfigured }

    /// Starts checking 15 s after launch and then every day; each round does nothing while checking is off.
    func startSchedule() {
        guard isConfigured else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(15))
            while let self {
                await self.checkAutomatically()
                try? await Task.sleep(for: .seconds(24 * 3600))
            }
        }
    }

    func checkAutomatically() async {
        guard isConfigured, prefs().checkForUpdates, !busy else { return }
        await run(userInitiated: false)
    }

    /// The menu item and the About button: always answers, with the dialog, an "up to date" note or what went wrong.
    func checkNow() async {
        guard isConfigured else { return }
        dismissed = nil
        if busy { askedByPerson = true; return }
        await run(userInitiated: true)
    }

    private func run(userInitiated: Bool) async {
        busy = true
        askedByPerson = userInitiated
        defer { busy = false }
        state = .checking
        let release: UpdateRelease?
        switch await fetchNewest() {
        case .failure(let e):
            state = .failed(e.message)
            Log.shared.error("Update check: \(e.message)")
            if askedByPerson { await info("Qwerky could not check for updates", e.message) }
            return
        case .success(let r): release = r
        }
        guard let release else {
            state = .upToDate
            if askedByPerson { await info("Qwerky is up to date", "You have the newest \(prefs().updateChannel.rawValue.lowercased()) version, \(config.current).") }
            return
        }
        if stagedRelease == release, let staged, FileManager.default.fileExists(atPath: staged.path) {
            state = .ready(release)
        } else {
            state = .available(release)
        }
        if prefs().autoDownloadUpdates, state != .ready(release) {
            if case .failure(let e) = await download(release) { state = .failed(e.message); Log.shared.error("Update download: \(e.message)"); if askedByPerson { await info("The update could not be downloaded", e.message) }; return }
        }
        guard askedByPerson || dismissed != release.version else { return }
        await offer(release)
    }

    /// For the proof: forget the downloaded copy as a person deleting the data folder would.
    func forgetStaged() { staged = nil; stagedRelease = nil }

    private func offer(_ release: UpdateRelease) async {
        let isReady = state == .ready(release)
        let go: Bool
        if let ask { go = ask(release, isReady) } else { go = await show(Updater.alert(for: release, current: config.current, ready: isReady)) == .alertFirstButtonReturn }
        guard go else { dismissed = release.version; return }
        if !isReady, case .failure(let e) = await download(release) { state = .failed(e.message); await info("The update could not be downloaded", e.message); return }
        do { installer = try install(waitFor: installWaitPID, relaunch: relaunchAfterInstall); quit() } catch let e as UpdateError {
            // A copy that failed its second check, or could not be installed, is not offered again: the next check downloads a fresh one.
            stagedRelease = nil
            state = .failed(e.message)
            await info("The update could not be installed", e.message)
        } catch {}
    }

    /// The dialog: "Qwerky 0.2.0 is available" with Download and Restart, and Later.
    static func alert(for r: UpdateRelease, current: String, ready: Bool) -> NSAlert {
        let a = NSAlert()
        a.icon = AppIcon.make()
        a.messageText = "Qwerky \(r.version) is available"
        a.informativeText = "You have \(current)." + (r.notes.map { " " + $0 } ?? "") + (ready ? " It is downloaded and checked." : "")
        a.addButton(withTitle: ready ? "Restart to Update" : "Download and Restart")
        a.addButton(withTitle: "Later")
        return a
    }

    /// The app is an accessory app, so a dialog it opens by itself must bring it to the front to be seen, as Settings and the first run do.
    private func show(_ a: NSAlert) async -> NSApplication.ModalResponse {
        NSApp.activate(ignoringOtherApps: true)
        guard let present else { return a.runModal() }
        return await withCheckedContinuation { c in present(a) { c.resume(returning: $0) } }
    }

    private func info(_ title: String, _ text: String) async {
        if let notice { notice(title, text); return }
        let a = NSAlert()
        a.icon = AppIcon.make()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        _ = await show(a)
    }

    // MARK: Network

    private func fetchNewest() async -> Result<UpdateRelease?, UpdateError> {
        guard let feed = config.feed else { return .failure(UpdateError("This build has no update address.")) }
        do {
            let (data, resp) = try await session.data(from: feed)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { return .failure(UpdateError("The update server answered \(h.statusCode).")) }
            guard data.count <= 256 * 1024 else { return .failure(UpdateError("The update list is too large.")) }
            let (sigText, sigResp) = try await session.data(from: URL(string: feed.absoluteString + ".sig")!)
            if let h = sigResp as? HTTPURLResponse, h.statusCode != 200 { return .failure(UpdateError("The update list has no signature.")) }
            guard let key = config.key, let sig = Data(base64Encoded: String(decoding: sigText, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), key.isValidSignature(sig, for: data) else {
                return .failure(UpdateError("The update list is not signed by Qwerky's key."))
            }
            return UpdateFeed.newest(in: data, channel: prefs().updateChannel, current: config.current, allowLocal: config.allowLocal)
        } catch {
            return .failure(UpdateError("The update server could not be reached."))
        }
    }

    static let maxDownload = 300 * 1024 * 1024

    /// Downloads the DMG, checks its hash against the signed list, opens it, checks the app inside and keeps a copy of that app ready to install.
    func download(_ r: UpdateRelease) async -> Result<Void, UpdateError> {
        state = .downloading(r)
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: stageDir); staged = nil; stagedRelease = nil
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let (tmp, resp) = try await session.download(from: r.url)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw UpdateError("The download server answered \(h.statusCode).") }
            let dmg = stageDir.appendingPathComponent("Qwerky.dmg")
            try fm.moveItem(at: tmp, to: dmg)
            let size = (try? fm.attributesOfItem(atPath: dmg.path)[.size] as? Int) ?? 0
            guard size > 0, size <= Self.maxDownload else { throw UpdateError("The download has an unexpected size.") }
            let bytes = try Data(contentsOf: dmg, options: .alwaysMapped)
            guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == r.sha256 else { throw UpdateError("The download does not match the signed update list, so it was thrown away.") }
            let app = try await Self.extractApp(from: dmg, into: stageDir, release: r, config: config)
            try? fm.removeItem(at: dmg)
            staged = app
            stagedRelease = r
            state = .ready(r)
            return .success(())
        } catch let e as UpdateError {
            try? fm.removeItem(at: stageDir); staged = nil; stagedRelease = nil
            return .failure(e)
        } catch {
            try? fm.removeItem(at: stageDir); staged = nil; stagedRelease = nil
            return .failure(UpdateError("The update could not be downloaded."))
        }
    }

    // MARK: Checking and installing

    /// Opens the signed DMG read-only, copies the app out and checks that it is Qwerky at the version the list promised.
    nonisolated static func extractApp(from dmg: URL, into dir: URL, release: UpdateRelease, config: UpdateConfig) async throws -> URL {
        try await Task.detached {
            let fm = FileManager.default
            let mount = dir.appendingPathComponent("mount")
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]) else { throw UpdateError("The download could not be opened.") }
            defer { _ = run("/usr/bin/hdiutil", ["detach", "-force", mount.path]); try? fm.removeItem(at: mount) }
            let source = mount.appendingPathComponent("Qwerky.app")
            let out = dir.appendingPathComponent("Qwerky.app")
            guard fm.fileExists(atPath: source.path), run("/usr/bin/ditto", [source.path, out.path]) else { throw UpdateError("The download has no Qwerky app.") }
            if let why = appProblem(out, release: release, config: config) { throw UpdateError(why) }
            return out
        }.value
    }

    /// nil when the app is Qwerky, at exactly the version the signed list named and newer than the running one (so an old, validly built DMG
    /// cannot pass as a new one), with an intact code signature.
    nonisolated static func appProblem(_ app: URL, release: UpdateRelease, config: UpdateConfig) -> String? {
        let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard (plist?["CFBundleIdentifier"] as? String) == config.bundleID else { return "The download is not Qwerky." }
        guard (plist?["CFBundleShortVersionString"] as? String) == release.version, UpdateVersion.isNewer(release.version, than: config.current) else {
            return "The download is not the version the update list named."
        }
        return codeProblem(app)
    }

    /// nil when the app's signature is intact and, if this copy is signed by a developer, is by the same one.
    nonisolated static func codeProblem(_ app: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return "The new app's signature could not be read." }
        let strict = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCheckValidity(code, strict, nil) == errSecSuccess else { return "The new app's signature is not valid." }
        var me: SecCode?, mine: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine else { return nil }
        var infoRef: CFDictionary?
        SecCodeCopySigningInformation(mine, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef)
        let flags = ((infoRef as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        // An ad-hoc copy (a build from source) has no developer to compare with; the signed list's hash is the check then.
        guard flags & 0x2 == 0 else { return nil }
        var req: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(mine, [], &req) == errSecSuccess, let req else { return nil }
        return SecStaticCodeCheckValidity(code, strict, req) == errSecSuccess ? nil : "The new app is not signed by the same developer as this one."
    }

    @discardableResult
    nonisolated static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Puts the checked app next to the running one, then starts a helper that swaps them once this process has quit and opens the new one.
    /// The copy happens first so a folder Qwerky cannot write to is reported while the person can still read it.
    func install(waitFor pid: Int32, relaunch: Bool) throws -> Process {
        guard let staged, case .ready(let release) = state else { throw UpdateError("There is no downloaded update to install.") }
        let parent = config.target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError("Qwerky cannot change \(parent.path). Open the downloaded DMG from the website and drag Qwerky over the old one.")
        }
        let incoming = parent.appendingPathComponent(".Qwerky-incoming.app")
        try? FileManager.default.removeItem(at: incoming)
        guard Self.run("/usr/bin/ditto", [staged.path, incoming.path]) else { throw UpdateError("The update could not be copied next to Qwerky.") }
        // The staged copy sat in the data folder since the download, so it is checked again where it will run from.
        if let why = Self.appProblem(incoming, release: release, config: config) {
            try? FileManager.default.removeItem(at: incoming)
            throw UpdateError(why)
        }
        // A failed swap puts the old app back and opens it, so Qwerky is never left closed. After a swap that opens the new app, the old one is
        // kept until the new one writes the confirmation file with its version; without it within $9 seconds the new app is quit and the old one
        // put back and opened, with the failed version written to $10 for the old app to report.
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        old="$2"; new="$3"; bak="$(dirname "$old")/.Qwerky-old.app"; bad="$(dirname "$old")/.Qwerky-failed.app"
        conf="$7"; want="$8"; limit="$9"; gone="${10}"
        rm -rf "$bak" "$bad"; rm -f "$conf"
        if mv "$old" "$bak" && mv "$new" "$old"; then
          rm -rf "$5"
          if [ "$4" != 1 ]; then rm -rf "$bak"; exit 0; fi
          "$6" "$old"
          t=0
          while [ "$t" -lt "$limit" ]; do
            [ "$(cat "$conf" 2>/dev/null)" = "$want" ] && { rm -rf "$bak"; exit 0; }
            sleep 1; t=$((t + 1))
          done
          pkill -f "$old/Contents/MacOS/" 2>/dev/null; sleep 1
          if mv "$old" "$bad" && mv "$bak" "$old"; then rm -rf "$bad"; printf '%s' "$want" > "$gone"; ok=2; else ok=3; fi
        else
          [ -e "$bak" ] && mv "$bak" "$old"; rm -rf "$new"; ok=1
        fi
        [ "$4" = 1 ] && "$6" "$old"
        exit $ok
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", String(pid), config.target.path, incoming.path, relaunch ? "1" : "0", stageDir.path, opener, confirmFile.path, release.version, String(confirmSeconds), rollbackFile.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch {
            try? FileManager.default.removeItem(at: incoming)
            throw UpdateError("The update could not be started.")
        }
        return p
    }

    /// One line for About: what the last check found.
    var statusLine: String {
        switch state {
        case .idle: return "Not checked yet."
        case .checking: return "Checking…"
        case .upToDate: return "Qwerky is up to date."
        case .available(let r): return "Version \(r.version) is available."
        case .downloading(let r): return "Downloading version \(r.version)…"
        case .ready(let r): return "Version \(r.version) is downloaded and ready."
        case .failed(let m): return m
        }
    }
}

/// A placeholder icon for the update alerts and About (a purple bolt); the app has no icon file yet, and without
/// one the alerts show macOS's blank placeholder. Drawn as macOS app icons are: a rounded square inset in its canvas (824 of 1024) with a soft shadow.
enum AppIcon {
    static func make(size: CGFloat = 128) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let body = rect.insetBy(dx: size * 0.098, dy: size * 0.098)
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = size * 0.03
            shadow.shadowOffset = NSSize(width: 0, height: -size * 0.01)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            NSColor.systemPurple.setFill()
            NSBezierPath(roundedRect: body, xRadius: body.width * 0.225, yRadius: body.width * 0.225).fill()
            NSGraphicsContext.restoreGraphicsState()
            let config = NSImage.SymbolConfiguration(pointSize: body.width * 0.5, weight: .semibold).applying(.init(paletteColors: [.white]))
            if let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: "Qwerky")?.withSymbolConfiguration(config) {
                bolt.draw(in: NSRect(x: rect.midX - bolt.size.width / 2, y: rect.midY - bolt.size.height / 2, width: bolt.size.width, height: bolt.size.height))
            }
            return true
        }
    }
}
