import AppKit
import CryptoKit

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
    static let prefix = "macos-v"

    var version: String { String(tag_name.dropFirst(Self.prefix.count)) }
    var installer: Asset? {
        guard !draft, !prerelease, tag_name.hasPrefix(Self.prefix),
              version.range(of: #"^[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil else { return nil }
        let filename = "LumaDock-\(version)-macOS-universal.dmg"
        return assets.first { $0.name == filename && $0.size > 0 && $0.size <= 200 * 1024 * 1024 &&
            $0.browser_download_url.absoluteString == Self.root + tag_name + "/" + filename &&
            $0.digest?.range(of: #"^sha256:[a-fA-F0-9]{64}$"#, options: .regularExpression) != nil }
    }
}

@MainActor
final class ReleaseUpdater {
    private let demo: Bool
    private var busy = false
    private var manual = false
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    init(demo: Bool) { self.demo = demo }

    func check(silent: Bool = false) {
        if !silent { manual = true }
        guard !busy else { return }
        if demo {
            if !silent { message("데모에서는 업데이트를 확인하지 않습니다.") }
            manual = false
            return
        }
        busy = true
        Task {
            defer { busy = false; manual = false }
            do {
                let release = try await latest()
                guard release.version.compare(version, options: .numeric) == .orderedDescending else {
                    if manual { message("최신 버전입니다. (\(version))") }
                    return
                }
                let alert = NSAlert()
                alert.messageText = "LumaDock \(release.version) 업데이트"
                alert.informativeText = "다운로드와 SHA-256 확인을 마치면 설치 디스크를 엽니다. 실행 중인 앱을 종료하고 새 버전을 응용 프로그램 폴더로 옮기세요."
                alert.addButton(withTitle: "다운로드 및 열기")
                alert.addButton(withTitle: "나중에")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn {
                    manual = true
                    try await download(release)
                }
            } catch {
                if manual { message("업데이트를 완료하지 못했습니다.", details: error.localizedDescription) }
            }
        }
    }

    private func latest() async throws -> MacRelease {
        // Windows and macOS use separate tags in this repository.
        for page in 1...10 {
            let url = URL(string: "https://api.github.com/repos/SCOTT0318/LumaDock/releases?per_page=50&page=\(page)")!
            var request = URLRequest(url: url, timeoutInterval: 30)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200, data.count < 8_000_000 else { throw URLError(.badServerResponse) }
            let releases = try JSONDecoder().decode([MacRelease].self, from: data)
            if let result = releases.filter({ $0.installer != nil }).max(by: {
                $0.version.compare($1.version, options: .numeric) == .orderedAscending
            }) { return result }
            if releases.count < 50 { break }
        }
        throw NSError(domain: "LumaDock", code: 1, userInfo: [NSLocalizedDescriptionKey: "macOS 설치 파일이 포함된 공개 릴리스를 찾지 못했습니다."])
    }

    private func download(_ release: MacRelease) async throws {
        guard let asset = release.installer else { throw URLError(.badURL) }
        let (file, response) = try await URLSession.shared.download(from: asset.browser_download_url)
        defer { try? FileManager.default.removeItem(at: file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == asset.size else { throw URLError(.badServerResponse) }
        let data = try Data(contentsOf: file, options: .mappedIfSafe)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard "sha256:" + hash == asset.digest?.lowercased() else {
            throw NSError(domain: "LumaDock", code: 2, userInfo: [NSLocalizedDescriptionKey: "파일 체크섬이 일치하지 않습니다."])
        }
        let cache = try FileManager.default.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("io.github.scott0318.LumaDock/Updates", isDirectory: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let installer = cache.appendingPathComponent(asset.name)
        try data.write(to: installer, options: .atomic)
        guard NSWorkspace.shared.open(installer) else { throw CocoaError(.fileReadUnknown) }
    }

    private func message(_ title: String, details: String = "") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = details
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
