import AppKit
import Combine
import SwiftUI

private let widgetControls: [DisplayFeatureKind] = [.brightness, .contrast, .volume]

private extension DisplayFeatureKind {
    var widgetLabel: String {
        switch self {
        case .brightness: return "밝기"
        case .contrast: return "명암"
        case .volume: return "볼륨"
        default: return rawValue
        }
    }
}

// The layout contains only appearance, identity and position. Hardware values come from the controller.
private struct WidgetPlacement: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var controls: Set<DisplayFeatureKind>
    var light = false
    var pinned = false
    var locked = false
    var left: Double?
    var top: Double?
}

private extension Color {
    init(widgetRGB rgb: Int) {
        self.init(.sRGB, red: Double(rgb >> 16 & 0xff) / 255, green: Double(rgb >> 8 & 0xff) / 255,
                  blue: Double(rgb & 0xff) / 255)
    }
}

private enum WidgetColor {
    static let canvas = Color(widgetRGB: 0x0E171F)
    static let surface = Color(widgetRGB: 0x121F29)
    static let card = Color(widgetRGB: 0x182833)
    static let line = Color(widgetRGB: 0x314754)
    static let mint = Color(widgetRGB: 0x8CE8D3)
    static let muted = Color(widgetRGB: 0x93AABA)
    static let darkText = Color(widgetRGB: 0x142D38)
    static let lightAccent = Color(widgetRGB: 0x197E6E)
}

@MainActor
final class WidgetManager: ObservableObject {
    fileprivate let controller: DisplayController
    private let defaults: UserDefaults
    private let displayName: (String) -> String?
    @Published fileprivate private(set) var placements: [WidgetPlacement]
    @Published fileprivate var selectedID = ""
    @Published fileprivate var restore: Bool {
        didSet { defaults.set(restore, forKey: "widgets.restore") }
    }
    private var panels: [String: NSPanel] = [:]
    private var visibleIDs: Set<String>
    private var settings: NSWindow?
    private var observations: Set<AnyCancellable> = []

    init(controller: DisplayController, defaults: UserDefaults = .standard,
         displayName: @escaping (String) -> String? = { _ in nil }) {
        self.controller = controller
        self.defaults = defaults
        self.displayName = displayName
        restore = defaults.object(forKey: "widgets.restore") as? Bool ?? true
        let data = defaults.data(forKey: "widgets.layout.v1") ?? Data()
        let saved = data.count <= 262_144 ? (try? JSONDecoder().decode([WidgetPlacement].self, from: data)) ?? [] : []
        var ids = Set<String>()
        placements = saved.compactMap { item in
            var result = item
            result.controls.formIntersection(widgetControls)
            guard !result.controls.isEmpty, !item.id.isEmpty, ids.count < 32, ids.insert(item.id).inserted else { return nil }
            return result
        }
        visibleIDs = []
        if restore { visibleIDs = Set(placements.map(\.id)) }
        controller.$monitors
            .map { $0.map { MonitorLayout(id: $0.id, name: $0.name, frame: $0.frame, controls: $0.features.map(\.kind)) } }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &observations)
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &observations)
        refresh()
    }

    // A changed slider value refreshes its SwiftUI row without rebuilding the panel while dragging.
    private struct MonitorLayout: Equatable {
        let id: String
        let name: String
        let frame: CGRect
        let controls: [DisplayFeatureKind]
    }

    fileprivate func monitor(_ id: String) -> DockMonitor? { controller.monitors.first { $0.id == id } }
    fileprivate func placement(_ id: String) -> WidgetPlacement? { placements.first { $0.id == id } }
    fileprivate func name(_ id: String) -> String {
        if let alias = displayName(id), !alias.isEmpty { return alias }
        return monitor(id)?.name ?? placement(id)?.name ?? id
    }
    fileprivate var availableIDs: [String] {
        let online = controller.monitors.map(\.id)
        return online + placements.map(\.id).filter { !online.contains($0) }
    }
    fileprivate func supported(_ id: String) -> Set<DisplayFeatureKind> {
        Set(monitor(id)?.features.map(\.kind) ?? []).intersection(widgetControls)
    }
    fileprivate func draft(for id: String) -> WidgetPlacement {
        if let saved = placement(id) { return saved }
        let first = widgetControls.first(where: supported(id).contains)
        return WidgetPlacement(id: id, name: name(id), controls: Set([first].compactMap { $0 }))
    }

    func showSettings(for displayID: String? = nil) {
        if let displayID, availableIDs.contains(displayID) { selectedID = displayID }
        else if !availableIDs.contains(selectedID) { selectedID = availableIDs.first ?? "" }
        if settings?.isVisible != true && settings?.isMiniaturized != true {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 644, height: 720),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            window.title = "위젯 · LumaDock"
            window.appearance = NSAppearance(named: .darkAqua)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: WidgetSettingsView(manager: self, controller: controller))
            window.minSize = NSSize(width: 500, height: 460)
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        if settings?.isMiniaturized == true { settings?.deminiaturize(nil) }
        settings?.makeKeyAndOrderFront(nil)
    }

    func toggleVisibility() {
        if visibleIDs.isEmpty {
            visibleIDs = Set(placements.map(\.id))
            refresh()
        } else {
            visibleIDs.removeAll()
            for panel in panels.values { panel.orderOut(nil) }
        }
    }

    func refresh() {
        if !availableIDs.contains(selectedID) { selectedID = availableIDs.first ?? "" }
        for item in placements where visibleIDs.contains(item.id) { showPanel(item) }
        objectWillChange.send()
    }

    func shutdown() {
        observations.removeAll()
        settings?.close()
        settings = nil
        for panel in panels.values { panel.close() }
        panels.removeAll()
    }

    fileprivate func save(_ draft: WidgetPlacement) {
        guard !draft.id.isEmpty, !draft.controls.isEmpty else { return }
        var item = draft
        item.name = name(draft.id)
        if let index = placements.firstIndex(where: { $0.id == draft.id }) {
            item.left = placements[index].left
            item.top = placements[index].top
            placements[index] = item
        } else {
            guard placements.count < 32, !supported(item.id).isDisjoint(with: item.controls) else { return }
            let frame = monitor(item.id)?.frame ?? NSScreen.main?.visibleFrame ?? .zero
            let offset = CGFloat(placements.count % 6) * 24
            item.left = frame.maxX - 380 - offset
            item.top = frame.maxY - 56 - offset
            placements.append(item)
            visibleIDs.insert(item.id)
        }
        persist()
        if visibleIDs.contains(item.id) { showPanel(item) }
    }

    fileprivate func change(_ id: String, flag: WritableKeyPath<WidgetPlacement, Bool>, value: Bool) {
        guard var item = placement(id) else { return }
        item[keyPath: flag] = value
        save(item)
    }

    fileprivate func remove(_ id: String) {
        visibleIDs.remove(id)
        panels.removeValue(forKey: id)?.close()
        placements.removeAll { $0.id == id }
        persist()
        if !availableIDs.contains(selectedID) { selectedID = availableIDs.first ?? "" }
    }

    fileprivate func reveal(_ id: String) {
        guard let item = placement(id) else { return }
        visibleIDs.insert(id)
        showPanel(item)
        panels[id]?.orderFrontRegardless()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(placements) { defaults.set(data, forKey: "widgets.layout.v1") }
    }

    private func showPanel(_ item: WidgetPlacement) {
        let panel = panels[item.id] ?? NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                              backing: .buffered, defer: false)
        if panels[item.id] == nil {
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.hasShadow = true
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            panels[item.id] = panel
        }
        panel.title = "LumaDock 위젯 · " + name(item.id)
        panel.level = item.pinned ? .floating : .normal
        panel.appearance = NSAppearance(named: item.light ? .aqua : .darkAqua)
        let view = DesktopWidgetView(manager: self, controller: controller, item: item)
        let host: NSHostingView<DesktopWidgetView>
        if let existing = panel.contentView as? NSHostingView<DesktopWidgetView> {
            existing.rootView = view
            host = existing
        } else {
            host = NSHostingView(rootView: view)
            panel.contentView = host
        }
        let size = host.fittingSize
        let preferred = monitor(item.id)?.frame ?? NSScreen.main?.visibleFrame ?? .zero
        let proposed = NSRect(x: item.left ?? (preferred.maxX - size.width - 32),
                              y: (item.top ?? preferred.maxY - 56) - size.height, width: size.width, height: size.height)
        panel.setFrame(clamped(proposed), display: true)
        if !panel.isVisible { panel.orderFront(nil) }
    }

    private func clamped(_ frame: NSRect) -> NSRect {
        let areas = NSScreen.screens.map(\.visibleFrame)
        let overlapped = areas.filter { $0.intersects(frame) }
        func area(_ rect: NSRect) -> CGFloat { rect.width * rect.height }
        guard let best = overlapped.max(by: { area($0.intersection(frame)) < area($1.intersection(frame)) }) ?? NSScreen.main?.visibleFrame else { return frame }
        let x = max(best.minX, min(frame.minX, best.maxX - frame.width))
        let top = min(best.maxY, max(frame.maxY, best.minY + frame.height))
        return NSRect(x: x, y: top - frame.height, width: frame.width, height: frame.height)
    }

    fileprivate func finishDrag(_ id: String, panel: NSWindow) {
        guard let index = placements.firstIndex(where: { $0.id == id }), !placements[index].locked else { return }
        // AppKit hands the drag to WindowServer and returns before the mouse is released.
        if NSEvent.pressedMouseButtons & 1 != 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak panel] in
                if let panel { self?.finishDrag(id, panel: panel) }
            }
            return
        }
        let frame = clamped(panel.frame)
        panel.setFrame(frame, display: true)
        placements[index].left = frame.minX
        placements[index].top = frame.maxY
        persist()
    }
}

private struct DragHeader: NSViewRepresentable {
    var locked: Bool
    var finish: (NSWindow) -> Void

    final class Handle: NSView {
        var finish: ((NSWindow) -> Void)?
        var locked = false
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() {
            super.resetCursorRects()
            if !locked { addCursorRect(bounds, cursor: .openHand) }
        }
        override func mouseDown(with event: NSEvent) {
            guard !locked, let window else { return }
            window.performDrag(with: event)
            finish?(window)
        }
    }
    func makeNSView(context: Context) -> Handle { Handle() }
    func updateNSView(_ view: Handle, context: Context) {
        view.locked = locked
        view.finish = finish
        view.window?.invalidateCursorRects(for: view)
    }
}

private struct DesktopWidgetView: View {
    let manager: WidgetManager
    @ObservedObject var controller: DisplayController
    let item: WidgetPlacement

    var body: some View {
        let monitor = controller.monitors.first { $0.id == item.id }
        let rows = widgetControls.compactMap { kind in
            item.controls.contains(kind) ? monitor?.features.first(where: { $0.kind == kind }) : nil
        }
        let accent = item.light ? WidgetColor.lightAccent : WidgetColor.mint
        let muted = item.light ? WidgetColor.darkText.opacity(0.78) : WidgetColor.muted
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(manager.name(item.id)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(monitor.map { DisplayLayout.subtitle($0, in: controller.monitors) } ?? "연결 대기")
                        .font(.system(size: 10)).foregroundStyle(muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(DragHeader(locked: item.locked) { manager.finishDrag(item.id, panel: $0) })
                widgetButton(item.pinned ? "pin.fill" : "pin", "항상 위에 표시", color: item.pinned ? accent : muted) {
                    manager.change(item.id, flag: \.pinned, value: !item.pinned)
                }
                widgetButton("ellipsis", "위젯 설정", color: muted) { manager.showSettings(for: item.id) }
                widgetButton("xmark", "위젯 제거", color: muted) { manager.remove(item.id) }
            }
            ForEach(rows, id: \.kind) { feature in
                VStack(spacing: 7) {
                    HStack {
                        Text(feature.kind.widgetLabel).font(.system(size: 12, weight: .semibold))
                        Spacer()
                        Text("\(feature.current)%").font(.system(size: 24, weight: .light)).monospacedDigit().foregroundStyle(accent)
                    }
                    LumaSlider(feature.kind.widgetLabel, value: Binding(get: { feature.current }, set: {
                        controller.set(feature.kind, value: $0, on: item.id)
                    })).frame(height: 26).disabled(controller.isScanning)
                }
                .padding(.horizontal, 14).padding(.vertical, 17)
                .background(item.light ? Color(widgetRGB: 0xE7F0F2) : Color(widgetRGB: 0x18232E),
                            in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(widgetRGB: item.light ? 0xCCDEE2 : 0x2D3D49)))
            }
            if rows.isEmpty {
                Text(monitor.map { $0.status.isEmpty ? "지원하는 조절 항목이 없습니다." : $0.status } ?? "모니터 연결을 확인하세요.")
                    .font(.caption).foregroundStyle(muted).padding(.vertical, 10)
            }
            if item.locked { Label("위치 잠김", systemImage: "lock.fill").font(.caption2).foregroundStyle(muted) }
        }
        .padding(16).frame(width: 348).fixedSize(horizontal: true, vertical: true)
        .foregroundStyle(item.light ? WidgetColor.darkText : Color.white)
        .tint(accent)
        .background(item.light ? Color(widgetRGB: 0xF2F7F8) : Color(widgetRGB: 0x111E29),
                    in: RoundedRectangle(cornerRadius: 17))
        .overlay(RoundedRectangle(cornerRadius: 17).strokeBorder(Color(widgetRGB: item.light ? 0xD1DEE4 : 0x34505B)))
        .environment(\.colorScheme, item.light ? .light : .dark)
    }

    private func widgetButton(_ image: String, _ label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image).font(.system(size: 12, weight: .medium)).foregroundStyle(color).frame(width: 24, height: 26)
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
}

private struct WidgetMonitorPicker: NSViewRepresentable {
    let ids: [String]
    @Binding var selection: String
    let label: (String) -> String

    final class Coordinator: NSObject {
        var select: (String) -> Void = { _ in }
        @objc func changed(_ sender: NSPopUpButton) {
            if let id = sender.selectedItem?.representedObject as? String { select(id) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSPopUpButton {
        let picker = NSPopUpButton(frame: .zero, pullsDown: false)
        picker.isBordered = false
        picker.setContentHuggingPriority(.defaultLow, for: .horizontal)
        picker.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        picker.setAccessibilityLabel("위젯 대상 모니터")
        picker.target = context.coordinator
        picker.action = #selector(Coordinator.changed(_:))
        return picker
    }
    func updateNSView(_ picker: NSPopUpButton, context: Context) {
        context.coordinator.select = { selection = $0 }
        let titles = ids.map(label)
        if picker.itemTitles != titles || picker.itemArray.compactMap({ $0.representedObject as? String }) != ids {
            picker.removeAllItems()
            for (id, title) in zip(ids, titles) {
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.representedObject = id
                picker.menu?.addItem(item)
            }
        }
        if let index = ids.firstIndex(of: selection) { picker.selectItem(at: index) }
    }
}

private final class WidgetForm: ObservableObject {
    @Published var draft = WidgetPlacement(id: "", name: "", controls: [])
    @Published var message = ""
}

private struct WidgetSettingsView: View {
    @ObservedObject var manager: WidgetManager
    @ObservedObject var controller: DisplayController
    @StateObject private var form = WidgetForm()
    private var saved: WidgetPlacement? { manager.placement(manager.selectedID) }
    private var supported: Set<DisplayFeatureKind> { manager.supported(manager.selectedID) }
    private var canSave: Bool {
        guard !form.draft.controls.isEmpty, form.draft.id == manager.selectedID, !form.draft.id.isEmpty else { return false }
        return saved != nil || (!supported.isDisjoint(with: form.draft.controls) && manager.placements.count < 32 && !controller.isScanning)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("위젯").font(.system(size: 24, weight: .semibold))
                Spacer()
                Image(systemName: "square.grid.2x2.fill").font(.system(size: 24)).foregroundStyle(WidgetColor.mint)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 26).padding(.vertical, 18).background(WidgetColor.surface)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 19) {
                        Text(saved == nil ? "새 위젯" : "위젯 설정").font(.headline).id("form")
                        VStack(alignment: .leading, spacing: 7) {
                            caption("모니터")
                            if manager.availableIDs.isEmpty {
                                Text(controller.isScanning ? "모니터 검색 중…" : "연결된 모니터가 없습니다.").foregroundStyle(WidgetColor.muted)
                            } else {
                                WidgetMonitorPicker(ids: manager.availableIDs, selection: $manager.selectedID, label: optionLabel)
                                    .padding(.horizontal, 8).frame(maxWidth: .infinity).frame(height: 35)
                                    .background(WidgetColor.card, in: RoundedRectangle(cornerRadius: 6))
                                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(WidgetColor.line).allowsHitTesting(false))
                            }
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            caption("표시할 조절 항목")
                            HStack(spacing: 8) {
                                ForEach(widgetControls, id: \.self) { kind in
                                    Toggle(kind.widgetLabel, isOn: Binding(get: { form.draft.controls.contains(kind) }, set: { checked in
                                        if checked { form.draft.controls.insert(kind) } else { form.draft.controls.remove(kind) }
                                    }))
                                    .disabled(!supported.contains(kind)).padding(11).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(WidgetColor.card, in: RoundedRectangle(cornerRadius: 8))
                                }
                            }
                            if manager.monitor(manager.selectedID) == nil, saved != nil { caption("연결 대기") }
                            else if supported.isEmpty, !manager.selectedID.isEmpty { caption("사용 가능한 조절 항목이 없습니다.") }
                        }
                        HStack(alignment: .top, spacing: 26) {
                            VStack(alignment: .leading, spacing: 8) {
                                caption("테마")
                                Picker("테마", selection: $form.draft.light) { Text("다크").tag(false); Text("라이트").tag(true) }
                                    .pickerStyle(.segmented).labelsHidden().accessibilityLabel("위젯 테마")
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                caption("옵션")
                                Toggle("항상 위에 표시", isOn: $form.draft.pinned)
                                Toggle("위치 잠금", isOn: $form.draft.locked)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("배치한 위젯").font(.headline)
                                Spacer()
                                Text("\(manager.placements.count)개").font(.caption).foregroundStyle(WidgetColor.mint)
                            }
                            if manager.placements.isEmpty {
                                Text("배치한 위젯이 없습니다.").font(.callout).foregroundStyle(WidgetColor.muted)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                                    .background(WidgetColor.card, in: RoundedRectangle(cornerRadius: 9))
                            }
                            ForEach(manager.placements) { item in
                                row(item) { manager.selectedID = item.id; proxy.scrollTo("form", anchor: .top) }
                            }
                        }
                        Toggle("앱 실행 시 복원", isOn: $manager.restore)
                    }
                    .padding(26).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Text(form.message).font(.caption).foregroundStyle(WidgetColor.muted)
                Spacer()
                if saved != nil { Button("되돌리기") { load() } }
                Button(saved == nil ? "위젯 추가" : "변경 저장") {
                    let adding = saved == nil
                    if saved == nil { form.draft.controls.formIntersection(supported) }
                    manager.save(form.draft)
                    load()
                    form.message = adding ? "위젯 추가됨" : "저장됨"
                }.buttonStyle(.borderedProminent).disabled(!canSave)
            }
            .padding(.horizontal, 26).padding(.vertical, 15).background(WidgetColor.surface)
        }
        .toggleStyle(.checkbox).tint(WidgetColor.mint).background(WidgetColor.canvas)
        .environment(\.colorScheme, .dark)
        .onAppear { load() }
        .onChange(of: manager.selectedID) { _ in load() }
        .onChange(of: saved?.id) { _ in load() }
        .onChange(of: saved?.pinned) { if let value = $0 { form.draft.pinned = value } }
        .onChange(of: saved?.locked) { if let value = $0 { form.draft.locked = value } }
        .onChange(of: supported) { available in
            guard saved == nil else { return }
            form.draft.controls.formIntersection(available)
            if form.draft.controls.isEmpty, let first = widgetControls.first(where: available.contains) { form.draft.controls.insert(first) }
        }
    }

    private func optionLabel(_ id: String) -> String {
        let state = manager.monitor(id) == nil ? "연결 대기" : manager.placement(id) != nil ? "추가됨" : ""
        let displays = manager.controller.monitors
        let numbered = displays.firstIndex { $0.id == id }.map { "\(manager.name(id)) · 디스플레이 \($0 + 1)" } ?? manager.name(id)
        return state.isEmpty ? numbered : "\(numbered) · \(state)"
    }

    private func load() {
        form.draft = manager.draft(for: manager.selectedID)
        form.message = ""
    }

    private func caption(_ text: String) -> some View { Text(text).font(.caption).foregroundStyle(WidgetColor.muted) }

    private func row(_ item: WidgetPlacement, edit: @escaping () -> Void) -> some View {
        let selected = manager.selectedID == item.id
        let labels = widgetControls.filter(item.controls.contains).map(\.widgetLabel)
        let detail = (labels + (manager.monitor(item.id) == nil ? ["연결 대기"] : [])).joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(manager.name(item.id)).lineLimit(1).font(.system(size: 13, weight: .semibold))
                    caption(detail)
                }
                Spacer()
                Button("설정", action: edit)
                Button("보기") { manager.reveal(item.id) }
                Button("삭제") { manager.remove(item.id); form.message = "위젯 삭제됨" }
            }
            HStack(spacing: 18) {
                Toggle("위치 잠금", isOn: quick(item, \.locked))
                Toggle("항상 위", isOn: quick(item, \.pinned))
            }.font(.caption)
        }
        .padding(13).controlSize(.small)
        .background(selected ? Color(widgetRGB: 0x19352F) : WidgetColor.card, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? WidgetColor.mint.opacity(0.52) : WidgetColor.line))
    }

    private func quick(_ item: WidgetPlacement, _ flag: WritableKeyPath<WidgetPlacement, Bool>) -> Binding<Bool> {
        Binding(get: { item[keyPath: flag] }, set: { manager.change(item.id, flag: flag, value: $0) })
    }
}
