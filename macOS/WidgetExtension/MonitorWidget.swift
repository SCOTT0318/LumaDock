import AppIntents
import SwiftUI
import WidgetKit

struct WidgetDisplayOption: AppEntity {
    static var typeDisplayRepresentation: TypeDisplayRepresentation = "모니터"
    static var defaultQuery = WidgetDisplayQuery()

    let id: String
    let name: String
    var number: Int?

    var displayRepresentation: DisplayRepresentation {
        if let number {
            return DisplayRepresentation(title: "\(name)", subtitle: "디스플레이 \(number)", image: .init(systemName: "display"))
        }
        return DisplayRepresentation(title: "\(name)", image: .init(systemName: "display"))
    }
}

struct WidgetDisplayQuery: EntityQuery {
    func suggestedEntities() async throws -> [WidgetDisplayOption] {
        (WidgetSnapshotStore.read()?.monitors ?? []).enumerated().map { index, reading in
            WidgetDisplayOption(id: reading.id, name: reading.name, number: index + 1)
        }
    }

    func entities(for identifiers: [String]) async throws -> [WidgetDisplayOption] {
        let options = try await suggestedEntities()
        return identifiers.map { id in
            // Preserve a disconnected selection so reconnecting its monitor restores the same widget.
            options.first { $0.id == id } ?? WidgetDisplayOption(id: id, name: "선택한 모니터")
        }
    }
}

struct ChooseWidgetDisplay: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "LumaDock 모니터"
    static var description = IntentDescription("이 위젯에 표시할 모니터를 선택합니다.")
    @Parameter(title: "모니터") var monitor: WidgetDisplayOption?
}

struct DisplayWidgetEntry: TimelineEntry {
    let date: Date
    let selection: WidgetDisplayOption?
    let snapshot: WidgetMonitorSnapshot?
    var preview = false

    var monitor: WidgetMonitorReading? {
        if let selection { return snapshot?.monitors.first { $0.id == selection.id } }
        return snapshot?.monitors.first
    }

    var destination: URL? {
        guard !preview else { return nil }
        var parts = URLComponents()
        parts.scheme = "lumadock"
        parts.host = "monitor"
        if let id = selection?.id ?? monitor?.id { parts.queryItems = [URLQueryItem(name: "id", value: id)] }
        return parts.url
    }

    static func previewEntry() -> Self {
        let now = Date()
        let reading = WidgetMonitorReading(id: "preview", name: "작업용 모니터", brightness: 72, contrast: 65, volume: 30)
        return Self(date: now, selection: nil, snapshot: WidgetMonitorSnapshot(updatedAt: now, monitors: [reading]), preview: true)
    }
}

struct DisplayWidgetProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> DisplayWidgetEntry { .previewEntry() }

    func snapshot(for configuration: ChooseWidgetDisplay, in context: Context) async -> DisplayWidgetEntry {
        if context.isPreview { return .previewEntry() }
        return entry(configuration)
    }

    func timeline(for configuration: ChooseWidgetDisplay, in context: Context) async -> Timeline<DisplayWidgetEntry> {
        let current = entry(configuration)
        var entries = [current]
        if let expiry = current.snapshot?.staleAfter, expiry > current.date {
            entries.append(DisplayWidgetEntry(date: expiry, selection: current.selection, snapshot: current.snapshot))
        }
        return Timeline(entries: entries, policy: .after(current.date.addingTimeInterval(30 * 60)))
    }

    private func entry(_ configuration: ChooseWidgetDisplay) -> DisplayWidgetEntry {
        DisplayWidgetEntry(date: Date(), selection: configuration.monitor, snapshot: WidgetSnapshotStore.read())
    }
}

struct DisplayWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    let entry: DisplayWidgetEntry

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var fullColor: Bool { renderingMode == .fullColor && showsBackground }
    private var accent: Color {
        guard fullColor else { return .primary }
        return scheme == .dark ? Color(red: 0.53, green: 0.94, blue: 0.83) : Color(red: 0.00, green: 0.39, blue: 0.33)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(entry.monitor?.name ?? entry.selection?.name ?? "LumaDock", systemImage: "display")
                .font(.subheadline.weight(.semibold)).lineLimit(1)
            if let monitor = entry.monitor {
                readings(monitor)
            } else {
                Spacer(minLength: 0)
                Text(emptyTitle).font(.headline)
                Text(emptyDetail).font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .containerBackground(for: .widget) {
            // WidgetKit owns the backdrop in clear, accented and vibrant appearances.
            // All custom decoration stays inside the removable container.
            if fullColor {
                if reduceTransparency || contrast == .increased {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.regularMaterial).overlay {
                        LinearGradient(colors: [accent.opacity(0.13), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
            }
        }
        .widgetURL(entry.destination)
    }

    private var emptyTitle: String {
        if entry.snapshot == nil { return "모니터 정보가 없습니다" }
        return entry.selection == nil ? "연결된 모니터가 없습니다" : "모니터 연결 해제"
    }

    private var emptyDetail: String {
        if entry.snapshot == nil { return "위젯을 눌러 LumaDock을 여세요." }
        if entry.selection != nil { return "다시 연결하면 이 위젯에 표시됩니다." }
        return "모니터를 연결한 후 LumaDock에서 다시 검색하세요."
    }

    @ViewBuilder
    private func readings(_ monitor: WidgetMonitorReading) -> some View {
        if let brightness = monitor.brightness {
            Spacer(minLength: 0)
            if family == .systemMedium {
                HStack(alignment: .center, spacing: 18) {
                    brightnessValue(brightness)
                    Spacer(minLength: 0)
                    otherValues(monitor)
                }
            } else { brightnessValue(brightness) }
            adjustments(monitor)
            Spacer(minLength: 0)
        } else {
            Spacer(minLength: 0)
            if monitor.contrast != nil || monitor.volume != nil { otherValues(monitor) }
            else { Text("조회된 조절 항목 없음").font(.subheadline) }
            Spacer(minLength: 0)
        }
    }

    private func brightnessValue(_ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Label("밝기", systemImage: "sun.max").font(.caption).foregroundStyle(.secondary)
            Text("\(value)%")
                .font(.system(size: family == .systemSmall ? 29 : 33, weight: .medium, design: .rounded))
                .monospacedDigit().foregroundStyle(accent).widgetAccentable()
        }
        .accessibilityElement(children: .combine)
    }

    private func otherValues(_ monitor: WidgetMonitorReading) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let contrast = monitor.contrast {
                Label("명암 \(contrast)%", systemImage: "circle.lefthalf.filled")
            }
            if let volume = monitor.volume {
                Label("볼륨 \(volume)%", systemImage: "speaker.wave.2")
            }
        }
        .font(.subheadline).monospacedDigit()
    }

    @ViewBuilder private func adjustments(_ monitor: WidgetMonitorReading) -> some View {
        HStack(spacing: 8) {
            adjustment(-5, monitor: monitor)
            adjustment(5, monitor: monitor)
        }
    }

    private func adjustment(_ delta: Int, monitor: WidgetMonitorReading) -> some View {
        Button(intent: AdjustWidgetBrightness(monitorID: monitor.id, delta: delta)) {
            Image(systemName: delta < 0 ? "minus" : "plus")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 39, height: 25)
                .background {
                    if #available(macOS 26.0, *), fullColor, !reduceTransparency, contrast == .standard {
                        Capsule().fill(.primary.opacity(0.06)).glassEffect(.regular, in: Capsule())
                    } else {
                        Capsule().fill(.primary.opacity(contrast == .increased ? 0.18 : 0.11))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(entry.preview)
        .accessibilityLabel(delta < 0 ? "밝기 5% 내리기" : "밝기 5% 올리기")
    }

    @ViewBuilder private var footer: some View {
        if entry.preview {
            Text("미리보기").font(.caption2).foregroundStyle(.secondary)
        } else if let snapshot = entry.snapshot {
            let date = snapshot.updatedAt
            let style: Date.FormatStyle = Calendar.current.isDateInToday(date)
                ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
            let label = snapshot.isStale(at: entry.date) ? "이전 기록" : "확인"
            Text("\(label) \(date.formatted(style))")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                .accessibilityLabel("마지막 확인 \(date.formatted(date: .abbreviated, time: .shortened))")
        }
    }
}

@main
struct LumaDockMonitorWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetSnapshotStore.kind, intent: ChooseWidgetDisplay.self, provider: DisplayWidgetProvider()) { entry in
            DisplayWidgetView(entry: entry)
        }
        .configurationDisplayName("모니터 조절")
        .description("모니터의 밝기를 조절하고 LumaDock이 마지막으로 확인한 값을 봅니다.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}
