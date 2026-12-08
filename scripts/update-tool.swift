// Signs updates. Run with: swift scripts/update-tool.swift <command>
//   keygen <private-key-file>        makes a signing key (the file is yours alone: keep it out of the project) and prints the
//                                    public key to give scripts/build.sh as QWERKY_UPDATE_PUBLIC_KEY
//   public <private-key-file>        prints the public key of a key file
//   sign <private-key-file> <file>   prints the signature of a file's bytes; sign the update list (feed.json) and serve it as feed.json.sig
//   verify <private-key-file> <file> <sig-file>
//                                    exits 0 when the signature file matches the file under that key's public half.
//                                    A second sign is not a check: CryptoKit's signature is not the same bytes twice.
import CryptoKit
import Foundation

let a = CommandLine.arguments
func fail(_ m: String) -> Never { FileHandle.standardError.write(Data((m + "\n").utf8)); exit(1) }
guard a.count >= 3 else { fail("usage: update-tool.swift keygen <key-file> | public <key-file> | sign <key-file> <file> | verify <key-file> <file> <sig-file>") }
switch a[1] {
case "keygen":
    guard !FileManager.default.fileExists(atPath: a[2]) else { fail("\(a[2]) already exists; it is not overwritten") }
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: a[2], contents: Data(key.rawRepresentation.base64EncodedString().utf8), attributes: [.posixPermissions: 0o600]) else { fail("cannot write \(a[2])") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "public" where a.count == 3:
    guard let text = try? String(contentsOfFile: a[2], encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read the key file") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "sign" where a.count == 4:
    guard let text = try? String(contentsOfFile: a[2], encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read the key file") }
    guard let file = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .alwaysMapped), let sig = try? key.signature(for: file) else { fail("cannot sign \(a[3])") }
    print(sig.base64EncodedString())
case "verify" where a.count == 5:
    guard let text = try? String(contentsOfFile: a[2], encoding: .utf8), let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("cannot read the key file") }
    guard let file = try? Data(contentsOf: URL(fileURLWithPath: a[3]), options: .alwaysMapped), let sigText = try? String(contentsOfFile: a[4], encoding: .utf8), let sig = Data(base64Encoded: sigText.trimmingCharacters(in: .whitespacesAndNewlines)) else { fail("cannot read the file or the signature") }
    guard key.publicKey.isValidSignature(sig, for: file) else { fail("signature does not verify") }
default: fail("usage: update-tool.swift keygen <key-file> | public <key-file> | sign <key-file> <file> | verify <key-file> <file> <sig-file>")
}
