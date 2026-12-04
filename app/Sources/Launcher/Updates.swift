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
    /// Ed25519 signature over the DMG's bytes.
    let signature: Data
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

/// The feed is one JSON file: `{"stable": {"version", "url", "signature", "notes"}, "beta": {...}}`; `beta` is optional.
enum UpdateFeed {
    private struct Entry: Decodable { let version: String; let url: String; let signature: String; let notes: String? }
    private struct File: Decodable { let stable: Entry?; let beta: Entry? }

    /// The newest release the channel offers that is newer than `current`, or nil when there is none.
    /// `allowLocal` lets a proof use file: and http: addresses; a real build takes https only.
    static func newest(in data: Data, channel: UpdateChannel, current: String, allowLocal: Bool) -> Result<UpdateRelease?, UpdateError> {
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { return .failure(UpdateError("The update list could not be read.")) }
        var best: UpdateRelease?
        for entry in [file.stable] + (channel == .beta ? [file.beta] : []) {
            guard let e = entry else { continue }
            guard UpdateVersion.isValid(e.version), let url = URL(string: e.url), isAllowed(url, allowLocal: allowLocal), let sig = Data(base64Encoded: e.signature), sig.count == 64 else {
                return .failure(UpdateError("The update list has an entry that is not valid."))
            }
            guard UpdateVersion.isNewer(e.version, than: current) else { continue }
            if let b = best, !UpdateVersion.isNewer(e.version, than: b.version) { continue }
            best = UpdateRelease(version: e.version, url: url, signature: sig, notes: e.notes)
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
        let feedText = env["LAUNCHER_UPDATE_FEED"] ?? (info["LauncherUpdateFeed"] as? String) ?? ""
        let keyText = env["LAUNCHER_UPDATE_KEY"] ?? (info["LauncherUpdatePublicKey"] as? String) ?? ""
        let url = URL(string: feedText).flatMap { UpdateFeed.isAllowed($0, allowLocal: proof) ? $0 : nil }
        let key = Data(base64Encoded: keyText).flatMap { try? Curve25519.Signing.PublicKey(rawRepresentation: $0) }
        return UpdateConfig(feed: url, key: key, allowLocal: proof, current: (info["CFBundleShortVersionString"] as? String) ?? "0", bundleID: Bundle.main.bundleIdentifier ?? "", target: Bundle.main.bundleURL)
    }
}

/// Looks for, downloads, checks and installs new versions of Launcher. Nothing is sent but the requests for the list and the DMG.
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
    private(set) var state = State.idle { didSet { if state != oldValue { onChange?() } } }
    var onChange: (() -> Void)?
    /// Shows the dialog and answers whether the person chose to update now. The proofs replace it.
    var ask: ((UpdateRelease, Bool) -> Bool)?
    /// Shows a short result (up to date, a failure); the proofs record it instead.
    var notice: ((String, String) -> Void)?
    /// Quits the app once the helper is waiting to swap it; the proof replaces it, and the process the helper waits for.
    var quit: () -> Void = { NSApp.terminate(nil) }
    var installWaitPID: Int32 = getpid()
    var relaunchAfterInstall = true
    private(set) var installer: Process?
    private var dismissed: String?
    private var staged: URL?
    private(set) var lastChecked: Date?
    private var busy = false

    init(config: UpdateConfig, dataDir: String, prefs: @escaping () -> Prefs) {
        self.config = config
        self.prefs = prefs
        stageDir = URL(fileURLWithPath: dataDir).appendingPathComponent("updates")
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
        guard isConfigured, !busy else { return }
        dismissed = nil
        await run(userInitiated: true)
    }

    private func run(userInitiated: Bool) async {
        busy = true
        defer { busy = false }
        state = .checking
        let release: UpdateRelease?
        switch await fetchNewest() {
        case .failure(let e):
            state = .failed(e.message)
            Log.shared.error("Update check: \(e.message)")
            if userInitiated { info("Launcher could not check for updates", e.message) }
            return
        case .success(let r): release = r
        }
        lastChecked = Date()
        guard let release else {
            state = .upToDate
            if userInitiated { info("Launcher is up to date", "You have the newest \(prefs().updateChannel.rawValue.lowercased()) version, \(config.current).") }
            return
        }
        state = .available(release)
        if prefs().autoDownloadUpdates {
            if case .failure(let e) = await download(release) { state = .failed(e.message); Log.shared.error("Update download: \(e.message)"); if userInitiated { info("The update could not be downloaded", e.message) }; return }
        }
        guard userInitiated || dismissed != release.version else { return }
        await offer(release)
    }

    private func offer(_ release: UpdateRelease) async {
        let isReady = state == .ready(release)
        let go = ask.map { $0(release, isReady) } ?? (Updater.alert(for: release, current: config.current, ready: isReady).runModal() == .alertFirstButtonReturn)
        guard go else { dismissed = release.version; return }
        if !isReady, case .failure(let e) = await download(release) { state = .failed(e.message); info("The update could not be downloaded", e.message); return }
        do { installer = try install(waitFor: installWaitPID, relaunch: relaunchAfterInstall); quit() } catch let e as UpdateError {
            state = .failed(e.message)
            info("The update could not be installed", e.message)
        } catch {}
    }

    /// The dialog: the prototype's "Launcher 0.2.0 is available" with Download and Restart, and Later.
    static func alert(for r: UpdateRelease, current: String, ready: Bool) -> NSAlert {
        let a = NSAlert()
        a.messageText = "Launcher \(r.version) is available"
        a.informativeText = "You have \(current)." + (r.notes.map { " " + $0 } ?? "") + (ready ? " It is downloaded and checked." : "")
        a.addButton(withTitle: ready ? "Restart to Update" : "Download and Restart")
        a.addButton(withTitle: "Later")
        return a
    }

    private func info(_ title: String, _ text: String) {
        if let notice { notice(title, text); return }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: "OK")
        a.runModal()
    }

    // MARK: Network

    private func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        c.httpAdditionalHeaders = ["User-Agent": "Launcher"]
        c.httpCookieStorage = nil
        return URLSession(configuration: c)
    }

    private func fetchNewest() async -> Result<UpdateRelease?, UpdateError> {
        guard let feed = config.feed else { return .failure(UpdateError("This build has no update address.")) }
        do {
            let (data, resp) = try await session().data(from: feed)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { return .failure(UpdateError("The update server answered \(h.statusCode).")) }
            guard data.count <= 256 * 1024 else { return .failure(UpdateError("The update list is too large.")) }
            return UpdateFeed.newest(in: data, channel: prefs().updateChannel, current: config.current, allowLocal: config.allowLocal)
        } catch {
            return .failure(UpdateError("The update server could not be reached."))
        }
    }

    static let maxDownload = 300 * 1024 * 1024

    /// Downloads the DMG, checks its signature, opens it, checks the app inside and keeps a copy of that app ready to install.
    func download(_ r: UpdateRelease) async -> Result<Void, UpdateError> {
        guard let key = config.key else { return .failure(UpdateError("This build has no update key.")) }
        state = .downloading(r)
        let fm = FileManager.default
        do {
            try? fm.removeItem(at: stageDir)
            try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
            let (tmp, resp) = try await session().download(from: r.url)
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 { throw UpdateError("The download server answered \(h.statusCode).") }
            let dmg = stageDir.appendingPathComponent("Launcher.dmg")
            try fm.moveItem(at: tmp, to: dmg)
            let size = (try? fm.attributesOfItem(atPath: dmg.path)[.size] as? Int) ?? 0
            guard size > 0, size <= Self.maxDownload else { throw UpdateError("The download has an unexpected size.") }
            let bytes = try Data(contentsOf: dmg, options: .alwaysMapped)
            guard key.isValidSignature(r.signature, for: bytes) else { throw UpdateError("The download is not signed by Launcher's key, so it was thrown away.") }
            let app = try await Self.extractApp(from: dmg, into: stageDir, release: r, config: config)
            try? fm.removeItem(at: dmg)
            staged = app
            state = .ready(r)
            return .success(())
        } catch let e as UpdateError {
            try? fm.removeItem(at: stageDir)
            return .failure(e)
        } catch {
            try? fm.removeItem(at: stageDir)
            return .failure(UpdateError("The update could not be downloaded."))
        }
    }

    // MARK: Checking and installing

    /// Opens the signed DMG read-only, copies the app out and checks that it is Launcher at the version the list promised.
    nonisolated static func extractApp(from dmg: URL, into dir: URL, release: UpdateRelease, config: UpdateConfig) async throws -> URL {
        try await Task.detached {
            let fm = FileManager.default
            let mount = dir.appendingPathComponent("mount")
            try fm.createDirectory(at: mount, withIntermediateDirectories: true)
            guard run("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]) else { throw UpdateError("The download could not be opened.") }
            defer { _ = run("/usr/bin/hdiutil", ["detach", "-force", mount.path]); try? fm.removeItem(at: mount) }
            let source = mount.appendingPathComponent("Launcher.app")
            let out = dir.appendingPathComponent("Launcher.app")
            guard fm.fileExists(atPath: source.path), run("/usr/bin/ditto", [source.path, out.path]) else { throw UpdateError("The download has no Launcher app.") }
            let plist = NSDictionary(contentsOf: out.appendingPathComponent("Contents/Info.plist"))
            guard (plist?["CFBundleIdentifier"] as? String) == config.bundleID else { throw UpdateError("The download is not Launcher.") }
            // The list is not signed, so the version it names is confirmed against the app: an old signed DMG cannot pass as a new one.
            guard (plist?["CFBundleShortVersionString"] as? String) == release.version, UpdateVersion.isNewer(release.version, than: config.current) else {
                throw UpdateError("The download is not the version the update list named.")
            }
            guard let why = codeProblem(out) else { return out }
            throw UpdateError(why)
        }.value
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
        // An ad-hoc copy (a build from source) has no developer to compare with; the list's signature is the check then.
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
    /// The copy happens first so a folder Launcher cannot write to is reported while the person can still read it.
    func install(waitFor pid: Int32, relaunch: Bool) throws -> Process {
        guard let staged, case .ready = state else { throw UpdateError("There is no downloaded update to install.") }
        let parent = config.target.deletingLastPathComponent()
        guard FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateError("Launcher cannot change \(parent.path). Open the downloaded DMG from the website and drag Launcher over the old one.")
        }
        let incoming = parent.appendingPathComponent(".Launcher-incoming.app")
        try? FileManager.default.removeItem(at: incoming)
        guard Self.run("/usr/bin/ditto", [staged.path, incoming.path]) else { throw UpdateError("The update could not be copied next to Launcher.") }
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        old="$2"; new="$3"; bak="$(dirname "$old")/.Launcher-old.app"
        rm -rf "$bak"
        if mv "$old" "$bak" && mv "$new" "$old"; then rm -rf "$bak"; else mv "$bak" "$old" 2>/dev/null; rm -rf "$new"; exit 1; fi
        rm -rf "$5"
        [ "$4" = 1 ] && open "$old"
        exit 0
        """
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", String(pid), config.target.path, incoming.path, relaunch ? "1" : "0", stageDir.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { throw UpdateError("The update could not be started.") }
        return p
    }

    /// One line for About: what the last check found.
    var statusLine: String {
        switch state {
        case .idle: return lastChecked == nil ? "Not checked yet." : "Checked."
        case .checking: return "Checking…"
        case .upToDate: return "Launcher is up to date."
        case .available(let r): return "Version \(r.version) is available."
        case .downloading(let r): return "Downloading version \(r.version)…"
        case .ready(let r): return "Version \(r.version) is downloaded and ready."
        case .failed(let m): return m
        }
    }
}
