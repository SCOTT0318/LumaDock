import AppKit
import CryptoKit
import Security

struct MacRelease: Decodable {
    struct Asset: Decodable {
        let name: String
        let size: Int
        let digest: String?
        let browser_download_url: URL
    }

    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let assets: [Asset]
    static let root = "https://github.com/SCOTT0318/LumaDock/releases/download/"

    var version: String { String(tag_name.dropFirst(tag_name.hasPrefix("macos-v") ? 7 : 1)) }
    var installer: Asset? {
        guard !draft, !prerelease,
              tag_name.range(of: #"\A(?:macos-)?v(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\z"#,
                             options: .regularExpression) != nil else { return nil }
        let filename = "LumaDock-\(version)-macOS-universal.dmg"
        return assets.first { $0.name == filename && $0.size > 0 && $0.size <= 200 * 1024 * 1024 &&
            $0.browser_download_url.absoluteString == Self.root + tag_name + "/" + filename &&
            $0.digest?.range(of: #"\Asha256:[a-fA-F0-9]{64}\z"#, options: .regularExpression) != nil }
    }

    var checksumSignature: Asset? {
        let filename = "SHA256SUMS-macOS.txt.sig"
        return assets.first { $0.name == filename && (88...128).contains($0.size) &&
            $0.browser_download_url.absoluteString == Self.root + tag_name + "/" + filename }
    }

    static func latest(in releases: [Self]) -> Self? {
        releases.filter { $0.installer != nil }.max {
            let order = $0.version.compare($1.version, options: .numeric)
            return order == .orderedSame ? !$0.tag_name.hasPrefix("v") && $1.tag_name.hasPrefix("v") : order == .orderedAscending
        }
    }
}

enum MacUpdateSignature {
    static func verifies(_ signature: Data, checksum: String, publicKey: String) -> Bool {
        guard checksum.range(of: #"\A[a-f0-9]{64}\z"#, options: .regularExpression) != nil,
              let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
              let text = String(data: signature, encoding: .utf8),
              let bytes = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), bytes.count == 64 else { return false }
        return key.isValidSignature(bytes, for: Data(checksum.utf8))
    }
}

@MainActor
final class ReleaseUpdater {
    private static let recheckInterval: TimeInterval = 24 * 60 * 60
    private static let retryInterval: TimeInterval = 60 * 60
    private let demo: Bool
    private var busy = false
    private var manual = false
    private var automatic = false
    private var nextCheck = Date.distantPast
    private var deferredVersion: String?
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    init(demo: Bool) { self.demo = demo }

    func setAutomaticChecks(_ enabled: Bool) {
        automatic = enabled && !demo
        checkAutomatically()
    }

    func checkAutomatically() {
        guard automatic, !busy, Date() >= nextCheck else { return }
        check(silent: true)
    }

    func check() { check(silent: false) }

    private func check(silent: Bool) {
        if !silent { manual = true }
        guard !busy else { return }
        if demo {
            if !silent { message("데모에서는 업데이트를 확인하지 않습니다.") }
            manual = false
            return
        }
        busy = true
        nextCheck = Date().addingTimeInterval(Self.retryInterval)
        Task {
            defer { busy = false; manual = false }
            do {
                let release = try await latest()
                nextCheck = Date().addingTimeInterval(Self.recheckInterval)
                guard release.version.compare(version, options: .numeric) == .orderedDescending else {
                    if manual { message("최신 버전입니다. (\(version))") }
                    return
                }
                guard manual || (automatic && deferredVersion != release.version) else { return }
                let installed = Bundle.main.bundleURL
                let authorization = await installationAuthorization(release, installed: installed)
                guard manual || automatic else { return }
                let alert = NSAlert()
                alert.messageText = "LumaDock \(release.version) 업데이트"
                alert.informativeText = authorization != nil
                    ? "다운로드와 서명 확인을 마치면 새 버전을 설치하고 LumaDock을 다시 엽니다."
                    : "다운로드와 SHA-256 확인을 마치면 설치 디스크를 엽니다. LumaDock을 종료하고 새 버전을 응용 프로그램 폴더로 옮기세요."
                alert.addButton(withTitle: authorization != nil ? "다운로드 및 설치" : "다운로드 및 열기")
                alert.addButton(withTitle: "나중에")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn {
                    manual = true
                    let image = try await download(release)
                    if let authorization {
                        let updateVersion = release.version
                        if try await Task.detached(operation: {
                            try MacUpdateInstallation.install(image, version: updateVersion, replacing: installed, authorization: authorization)
                        }).value {
                            NSApp.terminate(nil)
                            return
                        }
                    }
                    guard NSWorkspace.shared.open(image) else { throw CocoaError(.fileReadUnknown) }
                } else {
                    deferredVersion = release.version
                }
            } catch {
                if manual { message("업데이트를 완료하지 못했습니다.", details: error.localizedDescription) }
            }
        }
    }

    private func installationAuthorization(_ release: MacRelease, installed: URL) async -> MacUpdateInstallation.Authorization? {
        let eligibility = await Task.detached { MacUpdateInstallation.eligibility(for: installed) }.value
        switch eligibility {
        case .developerID(let team): return .developerID(team)
        case .adHoc:
            guard let key = Bundle.main.object(forInfoDictionaryKey: "LumaDockUpdatePublicKey") as? String,
                  let signature = release.checksumSignature, let digest = release.installer?.digest,
                  let (data, response) = try? await URLSession.shared.data(
                    for: URLRequest(url: signature.browser_download_url, timeoutInterval: 30)),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count == signature.size else { return nil }
            let checksum = String(digest.dropFirst("sha256:".count)).lowercased()
            return MacUpdateSignature.verifies(data, checksum: checksum, publicKey: key) ? .signedChecksum : nil
        case .unavailable: return nil
        }
    }

    private func latest() async throws -> MacRelease {
        let root = "https://api.github.com/repos/SCOTT0318/LumaDock/releases"
        let (data, status) = try await releaseData(from: root + "/latest")
        if status == 200 {
            let release = try JSONDecoder().decode(MacRelease.self, from: data)
            if release.installer != nil { return release }
        } else if status != 404 {
            throw URLError(.badServerResponse)
        }

        // Older releases and the compatibility release use a separate macOS tag.
        for page in 1...10 {
            let (data, status) = try await releaseData(from: root + "?per_page=50&page=\(page)")
            guard status == 200 else { throw URLError(.badServerResponse) }
            let releases = try JSONDecoder().decode([MacRelease].self, from: data)
            if let result = MacRelease.latest(in: releases) { return result }
            if releases.count < 50 { break }
        }
        throw MacUpdateError.noRelease
    }

    private func releaseData(from url: String) async throws -> (Data, Int) {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let response = response as? HTTPURLResponse, data.count < 8_000_000 else { throw URLError(.badServerResponse) }
        return (data, response.statusCode)
    }

    private func download(_ release: MacRelease) async throws -> URL {
        guard let asset = release.installer else { throw URLError(.badURL) }
        let (file, response) = try await URLSession.shared.download(from: asset.browser_download_url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size else { throw URLError(.badServerResponse) }
        return try await Task.detached {
            let data = try Data(contentsOf: file, options: .mappedIfSafe)
            let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard "sha256:" + hash == asset.digest?.lowercased() else { throw MacUpdateError.checksum }
            let files = FileManager.default
            let cache = try files.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
                .appendingPathComponent("io.github.scott0318.LumaDock/Updates/\(UUID().uuidString)", isDirectory: true)
            try files.createDirectory(at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let installer = cache.appendingPathComponent(asset.name)
            try files.moveItem(at: file, to: installer)
            return installer
        }.value
    }

    private func message(_ title: String, details: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

private enum MacUpdateError: LocalizedError {
    case noRelease, checksum, invalidApp, signature, diskImage, replacement

    var errorDescription: String? {
        switch self {
        case .noRelease: return "macOS 설치 파일이 포함된 공개 릴리스를 찾지 못했습니다."
        case .checksum: return "파일 체크섬이 일치하지 않습니다."
        case .invalidApp: return "설치 디스크의 앱 버전 또는 식별자가 올바르지 않습니다."
        case .signature: return "업데이트 앱의 서명을 확인할 수 없습니다."
        case .diskImage: return "설치 디스크를 마운트할 수 없습니다."
        case .replacement: return "현재 앱을 교체할 수 없습니다."
        }
    }
}

private enum MacUpdateInstallation {
    enum Eligibility {
        case developerID(String), adHoc, unavailable
    }

    enum Authorization {
        case developerID(String), signedChecksum
    }

    private static let identifier = "io.github.scott0318.LumaDock"
    private static let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)

    static func eligibility(for installed: URL) -> Eligibility {
        let files = FileManager.default
        guard files.isWritableFile(atPath: installed.deletingLastPathComponent().path),
              (try? installed.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let code = staticCode(at: installed) else { return .unavailable }
        if let team = developerTeam(of: code) { return .developerID(team) }
        let signatureFlags = signingInformation(for: code)?[kSecCodeInfoFlags as String] as? UInt32 ?? 0
        if SecCodeSignatureFlags(rawValue: signatureFlags).contains(.adhoc) { return .adHoc }
        return .unavailable
    }

    static func install(_ image: URL, version: String, replacing installed: URL, authorization: Authorization) throws -> Bool {
        let files = FileManager.default
        let mount = files.temporaryDirectory.appendingPathComponent("LumaDock-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: mount, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { _ = rmdir(mount.path) }
        guard try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", mount.path, image.path]) else {
            throw MacUpdateError.diskImage
        }
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path]) }

        let source = mount.appendingPathComponent("LumaDock.app", isDirectory: true)
        guard (try? source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let bundle = Bundle(url: source), bundle.bundleIdentifier == identifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version else {
            throw MacUpdateError.invalidApp
        }
        let stage = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: installed, create: true)
        let candidate = stage.appendingPathComponent("LumaDock.app", isDirectory: true)
        var preserveBackup = false
        defer { if !preserveBackup { try? files.removeItem(at: stage) } }
        try files.copyItem(at: source, to: candidate)
        guard let code = staticCode(at: candidate) else { throw MacUpdateError.signature }
        switch authorization {
        case .developerID(let trustedTeam):
            guard developerTeam(of: code) == trustedTeam else { throw MacUpdateError.signature }
        case .signedChecksum:
            guard SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw MacUpdateError.signature }
        }
        if let quarantine = try image.resourceValues(forKeys: [.quarantinePropertiesKey]).quarantineProperties {
            var stagedApp = candidate
            var resources = URLResourceValues()
            resources.quarantineProperties = quarantine
            try stagedApp.setResourceValues(resources)
        }
        guard swap(installed, candidate) else { return false }
        do {
            try relaunchAfterExit(installed, cleanup: stage)
            preserveBackup = true
        } catch {
            preserveBackup = !swap(installed, candidate)
            throw MacUpdateError.replacement
        }
        return true
    }

    private static func staticCode(at app: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private static func developerTeam(of code: SecStaticCode) -> String? {
        var requirement: SecRequirement?
        let rule = "identifier \"\(identifier)\" and anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { return nil }
        return signingInformation(for: code)?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    private static func signingInformation(for code: SecStaticCode) -> [String: Any]? {
        var information: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information) == errSecSuccess else { return nil }
        return information as? [String: Any]
    }

    private static func swap(_ installed: URL, _ candidate: URL) -> Bool {
        renamex_np(installed.path, candidate.path, UInt32(RENAME_SWAP)) == 0
    }

    private static func run(_ executable: String, _ arguments: [String]) throws -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func relaunchAfterExit(_ installed: URL, cleanup: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            tries=0
            while /bin/kill -0 "$1" 2>/dev/null; do
                [ "$tries" -lt 200 ] || exit 1
                /bin/sleep 0.1
                tries=$((tries + 1))
            done
            /usr/bin/open "$2" && /bin/rm -rf -- "$3"
            """, "LumaDock Update", String(ProcessInfo.processInfo.processIdentifier), installed.path, cleanup.path]
        try process.run()
    }
}
