import Foundation
import Security

enum CodeSigning {
    /// Apple's Developer ID Application requirement. A self-signed certificate does not satisfy it.
    static let developerID = "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13]"

    static func staticCode(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    static func hasDeveloperID(_ code: SecStaticCode) -> Bool {
        var req: SecRequirement?
        guard SecRequirementCreateWithString(developerID as CFString, [], &req) == errSecSuccess, let req else { return false }
        return SecStaticCodeCheckValidity(code, [], req) == errSecSuccess
    }

    static func isAdHoc(_ code: SecStaticCode) -> Bool {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else { return false }
        let flags = ((info as? [String: Any])?[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        // kSecCodeSignatureAdhoc. The Swift overlay does not expose that C constant.
        return (flags & 0x2) != 0
    }

    /// A source build and an own-certificate release are both valid and not a Developer ID, so About names them apart.
    static func aboutLine(for code: SecStaticCode) -> String {
        if hasDeveloperID(code) { return "Signed with an Apple Developer ID certificate" }
        guard SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return "This copy is not signed" }
        if isAdHoc(code) { return "Ad-hoc signed (built from source)" }
        return "Signed by the developer · not notarized by Apple"
    }
}
