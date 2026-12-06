import CoreFoundation
import Foundation

struct WidgetMonitorReading: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let brightness: Int?
    let contrast: Int?
    let volume: Int?
}

struct WidgetMonitorSnapshot: Codable, Equatable, Sendable {
    let updatedAt: Date
    let monitors: [WidgetMonitorReading]

    var staleAfter: Date { updatedAt.addingTimeInterval(30 * 60) }
    func isStale(at date: Date) -> Bool { date >= staleAfter }
}

enum WidgetSnapshotStore {
    static let kind = "LumaDockMonitorWidget"
    private static let domain = "io.github.scott0318.LumaDock.WidgetSnapshot" as CFString
    private static let key = "monitorSnapshot.v1" as CFString

    // The extension has a read-only sandbox entitlement for this single domain.
    // Storing all readings in one value keeps timestamps and measurements together.
    static func read() -> WidgetMonitorSnapshot? {
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              let data = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Data else { return nil }
        return try? PropertyListDecoder().decode(WidgetMonitorSnapshot.self, from: data)
    }

    static func write(_ snapshot: WidgetMonitorSnapshot) throws {
        let data = try PropertyListEncoder().encode(snapshot)
        CFPreferencesSetValue(key, data as CFData, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }
}
