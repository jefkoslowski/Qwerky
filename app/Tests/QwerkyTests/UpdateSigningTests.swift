import XCTest
import Security
@testable import Qwerky

/// Intent: the approved launch plan's signing part. The updater compares the developer only when the running copy
/// has an Apple Developer ID, so an own-certificate or ad-hoc copy accepts a later Developer ID release. The signed
/// list remains the other check. About names an own certificate and an ad-hoc build in that plan's words.
final class UpdateSigningTests: XCTestCase {
    private var root: URL!
    private var keychain: URL!
    private var savedList: [String] = []
    private var savedDefault = ""

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("qwerky-signing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        keychain = root.appendingPathComponent("scratch.keychain-db")
        savedList = try keychainPaths(run("/usr/bin/security", ["list-keychains", "-d", "user"]))
        savedDefault = try keychainPaths(run("/usr/bin/security", ["default-keychain", "-d", "user"])).first ?? ""
        try run("/usr/bin/security", ["create-keychain", "-p", "scratch", keychain.path])
        // create-keychain may add the new file to the search list. Put the list back at once; signedApp adds it only while codesign runs.
        try restoreKeychains()
        try run("/usr/bin/security", ["set-keychain-settings", keychain.path])
        try run("/usr/bin/security", ["unlock-keychain", "-p", "scratch", keychain.path])
        try makeIdentity("Qwerky Fixture A")
        try makeIdentity("Qwerky Fixture B")
    }

    override func tearDownWithError() throws {
        if let keychain { _ = try? run("/usr/bin/security", ["delete-keychain", keychain.path]) }
        try? restoreKeychains()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    /// Intent: the signing review. A keychain path with a space must stay one path, or restoring the search list drops that keychain.
    func testKeychainPathParserKeepsASpace() throws {
        let sample = "    \"/Volumes/My Drive/Work Keys.keychain-db\"\n    \"/Library/Keychains/System.keychain\"\n"
        XCTAssertEqual(try keychainPaths(sample), ["/Volumes/My Drive/Work Keys.keychain-db", "/Library/Keychains/System.keychain"])
    }

    func testOwnCertificateCopyAcceptsADifferentValidSignature() throws {
        let running = try signedApp(name: "running", binary: "/usr/bin/true", identity: "Qwerky Fixture A")
        let other = try signedApp(name: "other", binary: "/usr/bin/false", identity: "Qwerky Fixture B")
        XCTAssertNil(Updater.codeProblem(other, running: try code(running)))
    }

    func testAdHocCopyAcceptsACertificateSignature() throws {
        let running = try adHocApp(name: "adhoc", binary: "/usr/bin/true")
        let other = try signedApp(name: "cert", binary: "/usr/bin/false", identity: "Qwerky Fixture A")
        XCTAssertNil(Updater.codeProblem(other, running: try code(running)))
    }

    func testABrokenSignatureIsRejected() throws {
        let running = try signedApp(name: "kept", binary: "/usr/bin/true", identity: "Qwerky Fixture A")
        let broken = try signedApp(name: "broken", binary: "/usr/bin/false", identity: "Qwerky Fixture A")
        try Data("x".utf8).write(to: broken.appendingPathComponent("Contents/extra.txt"))
        XCTAssertEqual(Updater.codeProblem(broken, running: try code(running)), "The new app's signature is not valid.")
    }

    func testAboutLineNamesOwnCertificateAndAdHoc() throws {
        let own = try signedApp(name: "about-own", binary: "/usr/bin/true", identity: "Qwerky Fixture A")
        let adHoc = try adHocApp(name: "about-adhoc", binary: "/usr/bin/true")
        XCTAssertEqual(CodeSigning.aboutLine(for: try code(own)), "Signed by the developer · not notarized by Apple")
        XCTAssertEqual(CodeSigning.aboutLine(for: try code(adHoc)), "Ad-hoc signed (built from source)")
    }

    /// A Developer ID app already in /Applications stands in for a later Developer ID release. A machine with none skips; the live check runs where one is installed.
    func testOwnCertificateCopyAcceptsADeveloperIDSignature() throws {
        let developerID = try developerIDApp()
        let running = try signedApp(name: "before-developer-id", binary: "/usr/bin/true", identity: "Qwerky Fixture A")
        XCTAssertNil(Updater.codeProblem(developerID, running: try code(running)))
    }

    func testDeveloperIDCopyRejectsADifferentDeveloper() throws {
        let developerID = try developerIDApp()
        let other = try signedApp(name: "not-that-developer", binary: "/usr/bin/true", identity: "Qwerky Fixture A")
        XCTAssertEqual(Updater.codeProblem(other, running: try code(developerID)), "The new app is not signed by the same developer as this one.")
    }

    private func developerIDApp() throws -> URL {
        let apps = (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"), includingPropertiesForKeys: nil)) ?? []
        for app in apps where app.pathExtension == "app" {
            guard let signed = CodeSigning.staticCode(at: app), CodeSigning.hasDeveloperID(signed) else { continue }
            guard Updater.codeProblem(app, running: nil) == nil else { continue }
            return app
        }
        throw XCTSkip("This Mac has no Developer ID app in /Applications, so this case is the live check's.")
    }

    private func makeIdentity(_ name: String) throws {
        let key = root.appendingPathComponent("\(name).key")
        let cert = root.appendingPathComponent("\(name).pem")
        let p12 = root.appendingPathComponent("\(name).p12")
        try run("/usr/bin/openssl", ["req", "-x509", "-newkey", "rsa:2048", "-keyout", key.path, "-out", cert.path, "-days", "2", "-nodes", "-subj", "/CN=\(name)", "-addext", "extendedKeyUsage=codeSigning", "-addext", "keyUsage=digitalSignature"])
        try run("/usr/bin/openssl", ["pkcs12", "-export", "-inkey", key.path, "-in", cert.path, "-out", p12.path, "-passout", "pass:scratch"])
        try run("/usr/bin/security", ["import", p12.path, "-k", keychain.path, "-P", "scratch", "-T", "/usr/bin/codesign"])
        try run("/usr/bin/security", ["set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", "scratch", keychain.path])
    }

    private func signedApp(name: String, binary: String, identity: String) throws -> URL {
        let app = try bundle(name: name, binary: binary)
        // On macOS 26, codesign finds no identity in a keychain that is off the search list, even when --keychain names it.
        // The scratch keychain joins the list for this one command, so the person's list differs only while codesign runs.
        try run("/usr/bin/security", ["list-keychains", "-d", "user", "-s", keychain.path] + savedList)
        let signing = Result { try run("/usr/bin/codesign", ["--force", "--keychain", keychain.path, "--sign", identity, app.path]) }
        try restoreKeychains()
        _ = try signing.get()
        return app
    }

    private func adHocApp(name: String, binary: String) throws -> URL {
        let app = try bundle(name: name, binary: binary)
        try run("/usr/bin/codesign", ["--force", "--sign", "-", app.path])
        return app
    }

    private func bundle(name: String, binary: String) throws -> URL {
        let app = root.appendingPathComponent("\(name).app")
        let mac = app.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: binary, toPath: mac.appendingPathComponent("probe").path)
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>CFBundleIdentifier</key><string>test.qwerky.\(name)</string>
        <key>CFBundleExecutable</key><string>probe</string>
        <key>CFBundlePackageType</key><string>APPL</string>
        <key>CFBundleShortVersionString</key><string>0.0.1</string>
        </dict></plist>
        """
        try plist.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        return app
    }

    private func code(_ app: URL) throws -> SecStaticCode {
        let signed = try XCTUnwrap(CodeSigning.staticCode(at: app))
        return signed
    }

    @discardableResult
    private func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if p.terminationStatus != 0 {
            let why = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "UpdateSigningTests", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "\(tool) failed: \(why)"])
        }
        return text
    }

    private func keychainPaths(_ output: String) throws -> [String] {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("scripts/keychain-paths.sh")
        let p = Process()
        p.executableURL = script
        let input = Pipe()
        let out = Pipe()
        let err = Pipe()
        p.standardInput = input
        p.standardOutput = out
        p.standardError = err
        try p.run()
        input.fileHandleForWriting.write(Data(output.utf8))
        input.fileHandleForWriting.closeFile()
        p.waitUntilExit()
        let text = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        if p.terminationStatus != 0 {
            let why = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw NSError(domain: "UpdateSigningTests", code: Int(p.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "keychain-paths.sh failed: \(why)"])
        }
        return text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
    }

    private func restoreKeychains() throws {
        guard !savedList.isEmpty else { return }
        try run("/usr/bin/security", ["list-keychains", "-d", "user", "-s"] + savedList)
        if !savedDefault.isEmpty {
            try run("/usr/bin/security", ["default-keychain", "-d", "user", "-s", savedDefault])
        }
    }
}
