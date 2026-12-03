import CryptoKit
import Foundation

do {
    let arguments = CommandLine.arguments
    guard arguments.count == 4,
          let publicKeyData = Data(base64Encoded: arguments[2]),
          let signature = Data(base64Encoded: arguments[3]) else {
        throw VerificationError.invalidInput
    }

    let publicKey = try Curve25519.Signing.PublicKey(rawRepresentation: publicKeyData)
    let archive = try Data(contentsOf: URL(fileURLWithPath: arguments[1]), options: .mappedIfSafe)
    guard publicKey.isValidSignature(signature, for: archive) else {
        throw VerificationError.invalidSignature
    }
    print("Verified the DMG signature with the app's SUPublicEDKey.")
} catch {
    fputs("Sparkle verification failed with the app's SUPublicEDKey. Check the signing key and the DMG.\n", stderr)
    exit(1)
}

enum VerificationError: Error {
    case invalidInput
    case invalidSignature
}
