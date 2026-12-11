import CryptoKit
import Foundation

enum SigningError: Error {
    case invalidInputs
    case invalidChecksum
    case unexpectedPublicKey
}

func signUpdate() throws {
    let arguments = CommandLine.arguments
    guard arguments.count == 3,
          let seedText = ProcessInfo.processInfo.environment["MACOS_UPDATE_SIGNING_KEY"],
          let seed = Data(base64Encoded: seedText), seed.count == 32 else {
        throw SigningError.invalidInputs
    }

    let manifest = try String(contentsOfFile: arguments[1], encoding: .ascii)
    let fields = manifest.split(whereSeparator: \.isWhitespace)
    guard fields.count == 2, let digest = fields.first, digest.utf8.count == 64,
          digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
        throw SigningError.invalidChecksum
    }

    let plistData = try Data(contentsOf: URL(fileURLWithPath: arguments[2]))
    let plist = try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    guard let expectedKeyText = plist?["LumaDockUpdatePublicKey"] as? String,
          let expectedKey = Data(base64Encoded: expectedKeyText),
          expectedKey == key.publicKey.rawRepresentation else {
        throw SigningError.unexpectedPublicKey
    }

    print(try key.signature(for: Data(digest.utf8)).base64EncodedString())
}

do {
    try signUpdate()
} catch {
    FileHandle.standardError.write(Data("Unable to sign the macOS update checksum (\(error)).\n".utf8))
    exit(EXIT_FAILURE)
}
