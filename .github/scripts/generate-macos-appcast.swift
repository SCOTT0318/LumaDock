import CryptoKit
import Foundation

enum AppcastError: LocalizedError {
    case usage, invalidVersion, invalidArchive, invalidInfo, invalidSigningKey, unexpectedPublicKey

    var errorDescription: String? {
        switch self {
        case .usage:
            return "Usage: generate-macos-appcast.swift <DMG> <Info.plist> <version> --release <owner/repo> | --local <loopback DMG URL>"
        case .invalidVersion:
            return "Expected a stable three-component release version."
        case .invalidArchive:
            return "The release disk image is missing, misnamed, or outside the supported size limit."
        case .invalidInfo:
            return "The app's version, deployment target, or Sparkle feed does not match the release."
        case .invalidSigningKey:
            return "MACOS_UPDATE_SIGNING_KEY must contain a base64-encoded Ed25519 seed."
        case .unexpectedPublicKey:
            return "The signing key does not match both macOS update public keys."
        }
    }
}

func appcast() throws -> String {
    let arguments = CommandLine.arguments
    guard arguments.count == 6 else { throw AppcastError.usage }
    let archiveURL = URL(fileURLWithPath: arguments[1])
    let infoURL = URL(fileURLWithPath: arguments[2])
    let version = arguments[3]
    let environment = ProcessInfo.processInfo.environment
    guard version.range(of: #"\A(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\z"#,
                        options: .regularExpression) != nil else { throw AppcastError.invalidVersion }

    let archiveName = "LumaDock-\(version)-macOS-universal.dmg"
    let releasePage: String
    let download: String
    switch arguments[4] {
    case "--release":
        let repository = arguments[5]
        guard repository.range(of: #"\A[A-Za-z0-9-]+/[A-Za-z0-9_.-]+\z"#, options: .regularExpression) != nil,
              !(repository.hasSuffix("/.") || repository.hasSuffix("/..")),
              archiveURL.lastPathComponent == archiveName else { throw AppcastError.invalidArchive }
        releasePage = "https://github.com/\(repository)/releases/tag/v\(version)"
        download = "https://github.com/\(repository)/releases/download/v\(version)/\(archiveName)"
    case "--local":
        guard environment["GITHUB_ACTIONS"] != "true",
              let url = URLComponents(string: arguments[5]), url.scheme == "http", url.host == "127.0.0.1",
              let port = url.port, (1...65_535).contains(port), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, url.path == "/\(archiveName)",
              archiveURL.lastPathComponent == archiveName else { throw AppcastError.invalidArchive }
        releasePage = "http://127.0.0.1:\(port)/"
        download = releasePage + archiveName
    default:
        throw AppcastError.usage
    }

    let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil) as? [String: Any]
    guard info?["CFBundleVersion"] as? String == version,
          info?["CFBundleShortVersionString"] as? String == version,
          let deploymentTarget = info?["LSMinimumSystemVersion"] as? String,
          deploymentTarget.range(of: #"\A[0-9]+\.[0-9]+(\.[0-9]+)?\z"#, options: .regularExpression) != nil else {
        throw AppcastError.invalidInfo
    }
    if arguments[4] == "--release", arguments[5] == "SCOTT0318/LumaDock" {
        guard info?["SUFeedURL"] as? String == "https://github.com/SCOTT0318/LumaDock/releases/latest/download/appcast.xml" else {
            throw AppcastError.invalidInfo
        }
    }
    let minimumSystemVersion = deploymentTarget.split(separator: ".").count == 2 ? deploymentTarget + ".0" : deploymentTarget

    guard let seedText = environment["MACOS_UPDATE_SIGNING_KEY"],
          let seed = Data(base64Encoded: seedText), seed.count == 32 else { throw AppcastError.invalidSigningKey }
    let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed)
    for keyName in ["SUPublicEDKey", "LumaDockUpdatePublicKey"] {
        guard let keyText = info?[keyName] as? String,
              Data(base64Encoded: keyText) == key.publicKey.rawRepresentation else { throw AppcastError.unexpectedPublicKey }
    }

    let resources = try archiveURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard resources.isRegularFile == true, resources.isSymbolicLink == false,
          let size = resources.fileSize, (1...200 * 1024 * 1024).contains(size) else { throw AppcastError.invalidArchive }
    let archive = try Data(contentsOf: archiveURL, options: .mappedIfSafe)
    guard archive.count == size else { throw AppcastError.invalidArchive }
    let signature = try key.signature(for: archive).base64EncodedString()
    return """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>LumaDock Updates</title>
        <link>\(releasePage)</link>
        <item>
          <title>LumaDock \(version)</title>
          <link>\(releasePage)</link>
          <sparkle:version>\(version)</sparkle:version>
          <sparkle:shortVersionString>\(version)</sparkle:shortVersionString>
          <sparkle:minimumSystemVersion>\(minimumSystemVersion)</sparkle:minimumSystemVersion>
          <enclosure url="\(download)" sparkle:edSignature="\(signature)" length="\(size)" type="application/octet-stream" />
        </item>
      </channel>
    </rss>
    """
}

do {
    print(try appcast())
} catch {
    FileHandle.standardError.write(Data("Unable to generate the Sparkle appcast. \(error.localizedDescription)\n".utf8))
    exit(EXIT_FAILURE)
}
