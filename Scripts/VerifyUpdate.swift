// Authenticate the original signed bytes with the client's public key.
// Sparkle's sign_update --verify also needs the signer's private key.
import CryptoKit
import Foundation

let arguments = CommandLine.arguments
guard arguments.count == 4,
      let publicBytes = Data(base64Encoded: arguments[1]),
      let signature = Data(base64Encoded: arguments[2]),
      let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: publicBytes)
else { exit(1) }

let bytes: Data
if arguments[3] == "-" {
    bytes = FileHandle.standardInput.readDataToEndOfFile()
} else {
    let file = URL(fileURLWithPath: arguments[3])
    guard let archive = try? Data(contentsOf: file, options: .mappedIfSafe) else { exit(1) }
    bytes = archive
}
guard publicKey.isValidSignature(signature, for: bytes) else { exit(1) }
