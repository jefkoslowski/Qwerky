// Signs updates. Run with: swift scripts/update-tool.swift <command>
//   keygen <private-key-file>        makes a signing key (the file is yours alone: keep it out of the project) and prints the
//                                    public key to give scripts/build.sh as LAUNCHER_UPDATE_PUBLIC_KEY
//   sign <private-key-file> <dmg>    prints the signature to put in the update list for that DMG
import CryptoKit
import Foundation

let a = CommandLine.arguments
func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
guard a.count >= 3 else { fail("usage: update-tool.swift keygen <key-file> | sign <key-file> <dmg>") }
switch a[1] {
case "keygen":
    guard !FileManager.default.fileExists(atPath: a[2]) else { fail("\(a[2]) already exists; it is not overwritten") }
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: a[2], contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600]) else { fail("cannot write \(a[2])") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign" where a.count == 4:
    guard let text = try? String(contentsOfFile: a[2], encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read the key file") }
    guard let dmg = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .alwaysMapped), let sig = try? key.signature(for: dmg) else { fail("cannot sign \(a[3])") }
    print(sig.base64EncodedString())
default: fail("usage: update-tool.swift keygen <key-file> | sign <key-file> <dmg>")
}
