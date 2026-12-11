import AppKit
import SwiftUI
import WidgetKit

@MainActor
final class MainInterface: NSObject, NSPopoverDelegate {
    private let controller: DisplayController
    private let preferences: AppPreferences
    private let showWidgets: (String?) -> Void
    private let toggleWidgets: () -> Void
    private let checkUpdates: () -> Void
    private let isDemo: Bool
    private let selection = MonitorSelection()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private var popoverDismissalMonitors: [Any] = []
    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var systemWidgetWindow: NSWindow?
    private var identifier: NSPanel?
    private var brightnessHUDs: [CGDirectDisplayID: BrightnessHUDPanel] = [:]

    var selectedMonitorID: String? { selection.current(in: controller.monitors)?.id }

    init(controller: DisplayController, preferences: AppPreferences, showWidgets: @escaping (String?) -> Void,
         toggleWidgets: @escaping () -> Void, checkUpdates: @escaping () -> Void, isDemo: Bool = false) {
        self.controller = controller
        self.preferences = preferences
        self.showWidgets = showWidgets
        self.toggleWidgets = toggleWidgets
        self.checkUpdates = checkUpdates
        self.isDemo = isDemo
        super.init()
        if let button = statusItem.button {
            let image = Bundle.main.url(forResource: "LumaDock", withExtension: "icns").flatMap(NSImage.init(contentsOf:))
                ?? NSImage(systemSymbolName: "display", accessibilityDescription: "LumaDock")
            image?.size = NSSize(width: 20, height: 20)
            button.image = image
            button.toolTip = "LumaDock"
            button.target = self
            button.action = #selector(statusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        popover.behavior = .transient
        popover.delegate = self
        if NSApp.mainMenu == nil { installAppMenu() }
    }

    @objc private func statusItemClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            popover.performClose(nil)
            guard let button = statusItem.button else { return }
            let menu = NSMenu()
            add("LumaDock 열기", #selector(showMainWindow), to: menu)
            add("밝기", #selector(togglePopover), to: menu)
            add("설정…", #selector(showSettings), to: menu)
            add("업데이트 확인…", #selector(update), to: menu)
            menu.addItem(.separator())
            if #available(macOS 14, *) { add("macOS 위젯…", #selector(widgets), to: menu) }
            add("플로팅 패널 설정…", #selector(panelSettings), to: menu)
            add("플로팅 패널 표시 / 숨기기", #selector(togglePanels), to: menu)
            menu.addItem(.separator())
            add("모니터 다시 검색", #selector(rescan), to: menu)
            menu.addItem(.separator())
            add("LumaDock 종료", #selector(quit), to: menu)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 3), in: button)
        } else {
            togglePopover()
        }
    }

    private func add(_ title: String, _ selector: Selector, key: String = "", to menu: NSMenu) {
        menu.addItem(withTitle: title, action: selector, keyEquivalent: key).target = self
    }

    private func installAppMenu() {
        let bar = NSMenu()
        let application = NSMenu(title: "LumaDock")
        bar.addItem(withTitle: "LumaDock", action: nil, keyEquivalent: "").submenu = application
        add("LumaDock 열기", #selector(showMainWindow), key: "0", to: application)
        add("설정…", #selector(showSettings), key: ",", to: application)
        add("업데이트 확인…", #selector(update), to: application)
        application.addItem(.separator())
        add("LumaDock 종료", #selector(quit), key: "q", to: application)

        let edit = NSMenu(title: "편집")
        bar.addItem(withTitle: "편집", action: nil, keyEquivalent: "").submenu = edit
        for (title, selector, key) in [("실행 취소", "undo:", "z"), ("잘라내기", "cut:", "x"),
                                       ("복사", "copy:", "c"), ("붙여넣기", "paste:", "v"), ("모두 선택", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        }
        NSApp.mainMenu = bar
    }

    @objc func showMainWindow() {
        popover.performClose(nil)
        if mainWindow == nil {
            let view = MonitorDashboard(controller: controller, preferences: preferences, selection: selection, isDemo: isDemo,
                                        showSettings: { [weak self] in self?.showSettings() },
                                        showWidgets: { [weak self] in self?.widgets() },
                                        hide: { [weak self] in self?.mainWindow?.orderOut(nil) })
            mainWindow = makeWindow("LumaDock", size: NSSize(width: 1144, height: 781), minimum: NSSize(width: 780, height: 470), view: view)
            mainWindow?.setFrameAutosaveName("LumaDock.Main")
        }
        present(mainWindow)
    }

    @objc func showSettings() {
        popover.performClose(nil)
        if settingsWindow?.isVisible != true {
            let view = DisplayPreferencesView(controller: controller, preferences: preferences,
                                              identify: { [weak self] in self?.identify($0) },
                                              checkUpdates: checkUpdates,
                                              close: { [weak self] in self?.settingsWindow?.close() })
            settingsWindow = makeWindow("LumaDock 설정", size: NSSize(width: 804, height: 811),
                                        minimum: NSSize(width: 450, height: 440), view: view)
            settingsWindow?.setFrameAutosaveName("LumaDock.Settings")
        }
        present(settingsWindow)
    }

    private func makeWindow<Content: View>(_ title: String, size: NSSize, minimum: NSSize, view: Content) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = title
        LumaGlass.configure(window, fullSize: true)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentMinSize = minimum
        let available = (NSScreen.main?.visibleFrame.size ?? size)
        window.setContentSize(NSSize(width: min(size.width, available.width - 12), height: min(size.height, available.height - 42)))
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        NSApp.activate(ignoringOtherApps: true)
        window?.deminiaturize(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        let available = (button.window?.screen?.visibleFrame.height ?? 700) - 30
        let height = min(available, CGFloat(251 + 135 * max(1, controller.monitors.count)), 652)
        let view = BrightnessPopover(controller: controller, preferences: preferences, height: height,
                                     open: { [weak self] in self?.showMainWindow() },
                                     settings: { [weak self] in self?.showSettings() },
                                     close: { [weak self] in self?.popover.performClose(nil) })
        popover.contentViewController = NSHostingController(rootView: view)
        popover.contentSize = NSSize(width: 390, height: height)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        monitorPopoverDismissal()
    }

    private func monitorPopoverDismissal() {
        guard popover.isShown, popoverDismissalMonitors.isEmpty else { return }
        // A menu bar app can show the popover while another app remains active.
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let local = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            if let window = event.window, window === self.popover.contentViewController?.view.window {
                return event
            }
            if let button = self.statusItem.button, let window = event.window, window === button.window,
               button.bounds.contains(button.convert(event.locationInWindow, from: nil)) {
                return event
            }
            self.popover.performClose(nil)
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            self?.popover.performClose(nil)
        }
        popoverDismissalMonitors = [local, global].compactMap { $0 }
    }

    func popoverDidClose(_ notification: Notification) {
        for monitor in popoverDismissalMonitors { NSEvent.removeMonitor(monitor) }
        popoverDismissalMonitors.removeAll()
    }

    func openWidgetMonitor(_ id: String?) {
        if let id, !controller.monitors.contains(where: { $0.id == id }) {
            showMainWindow()
            let alert = NSAlert()
            alert.messageText = "위젯에 선택한 모니터가 연결되어 있지 않습니다."
            if let mainWindow { alert.beginSheetModal(for: mainWindow) }
            return
        }
        if let id { selection.id = id }
        showMainWindow()
    }

    @objc private func widgets() {
        guard #available(macOS 14, *) else { panelSettings(); return }
        if systemWidgetWindow == nil {
            let view = SystemWidgetSettings(openPanels: { [weak self] in self?.panelSettings() })
            systemWidgetWindow = makeWindow("macOS 위젯 · LumaDock", size: NSSize(width: 494, height: 320),
                                            minimum: NSSize(width: 415, height: 280), view: view)
        }
        present(systemWidgetWindow)
    }
    @objc private func panelSettings() { showWidgets(selectedMonitorID) }
    @objc private func togglePanels() { toggleWidgets() }
    @objc private func update() { checkUpdates() }
    @objc private func rescan() { controller.refresh() }
    @objc private func quit() { NSApp.terminate(nil) }

    func showBrightnessHUD(_ levels: [(monitor: DockMonitor, value: Int)]) {
        let screens = NSScreen.screens
        for (monitor, value) in levels {
            let displayID = monitor.displayID
            guard let screen = screens.first(where: {
                ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
            }) else { continue }
            let hud = brightnessHUDs[displayID] ?? BrightnessHUDPanel()
            brightnessHUDs[displayID] = hud
            hud.show(value: value, in: screen.visibleFrame) { [weak self] in
                self?.brightnessHUDs[displayID] = nil
            }
        }
    }

    private func identify(_ monitor: DockMonitor) {
        let frame = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == monitor.displayID
        })?.visibleFrame
        guard let frame = frame ?? (isDemo ? NSScreen.main?.visibleFrame : nil) else { return }
        let number = DisplayLayout.number(monitor, in: controller.monitors)
        let label = DisplayLayout.name(monitor, preferences)
        let overlay = VStack(spacing: 8) {
            Text(String(number)).font(.system(size: 65, weight: .medium)).foregroundColor(DockStyle.mint)
            Text(label).font(.headline).foregroundStyle(.primary).lineLimit(1)
        }.frame(width: 240, height: 145).lumaGlassSurface(radius: 24)
        identifier?.orderOut(nil)
        let panel = NSPanel(contentRect: NSRect(x: frame.midX - 120, y: frame.midY - 72, width: 240, height: 145),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: overlay)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.orderFrontRegardless()
        identifier = panel
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7) { [weak self, weak panel] in
            panel?.orderOut(nil)
            if self?.identifier === panel { self?.identifier = nil }
        }
    }
}

@MainActor
private final class BrightnessHUDPanel {
    private let panel: NSPanel
    private let content = NSHostingView(rootView: BrightnessHUD(value: 0))
    private var hideTask: Task<Void, Never>?

    init() {
        panel = NSPanel(contentRect: NSRect(origin: .zero, size: BrightnessHUD.size),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = content
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
    }

    func show(value: Int, in frame: NSRect, onHide: @escaping () -> Void) {
        content.rootView = BrightnessHUD(value: value)
        let origin = NSPoint(x: frame.midX - BrightnessHUD.size.width / 2, y: frame.minY + 66)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if !panel.isVisible { panel.orderFrontRegardless() }

        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.25))
            guard !Task.isCancelled, let self else { return }
            self.panel.orderOut(nil)
            onHide()
        }
    }
}

private struct BrightnessHUD: View {
    static let size = NSSize(width: 242, height: 74)
    let value: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Label("밝기", systemImage: "sun.max.fill").font(.callout.weight(.semibold))
                Spacer()
                Text("\(value)%").font(.title2.weight(.medium)).monospacedDigit()
            }
            levelBar
        }
        .padding(.horizontal, 17)
        .frame(width: Self.size.width, height: Self.size.height)
        .lumaGlassSurface(radius: 18)
        .transaction { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("밝기")
        .accessibilityValue("\(value)%")
    }

    private var levelBar: some View {
        GeometryReader { geometry in
            Capsule().fill(.primary.opacity(0.16))
                .overlay(alignment: .leading) {
                    Capsule().fill(DockStyle.mint)
                        .frame(width: geometry.size.width * CGFloat(value) / 100)
                }
        }
        .frame(height: 7)
    }
}

private enum DockStyle {
    static let mint = LumaGlass.accent
    static let secondary = Color(nsColor: .secondaryLabelColor)
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
}

private final class MonitorSelection: ObservableObject {
    @Published var id: String?
    func current(in monitors: [DockMonitor]) -> DockMonitor? {
        monitors.first { $0.id == id } ?? monitors.first
    }
}

enum DisplayLayout {
    static func number(_ monitor: DockMonitor, in monitors: [DockMonitor]) -> Int {
        (monitors.firstIndex { $0.id == monitor.id } ?? 0) + 1
    }
    @MainActor static func name(_ monitor: DockMonitor, _ preferences: AppPreferences) -> String {
        guard let alias = preferences.aliases[monitor.id], !alias.isEmpty else { return monitor.name }
        return alias
    }
    static func position(_ monitor: DockMonitor, in monitors: [DockMonitor]) -> String {
        guard let main = monitors.first(where: { $0.displayID == CGMainDisplayID() }) ?? monitors.first else { return "" }
        if main.id == monitor.id { return "주 모니터" }
        let dx = monitor.frame.midX - main.frame.midX
        let dy = monitor.frame.midY - main.frame.midY
        if dx == 0 && dy == 0 { return "복제 화면" }
        if abs(dx) >= abs(dy) { return dx > 0 ? "오른쪽" : "왼쪽" }
        return dy > 0 ? "위쪽" : "아래쪽"
    }
    static func subtitle(_ monitor: DockMonitor, in monitors: [DockMonitor]) -> String {
        "디스플레이 \(number(monitor, in: monitors))  ·  \(position(monitor, in: monitors))"
    }
    static func resolution(_ monitor: DockMonitor) -> String {
        if let mode = CGDisplayCopyDisplayMode(monitor.displayID) { return "\(mode.pixelWidth) × \(mode.pixelHeight)" }
        return "\(Int(monitor.frame.width)) × \(Int(monitor.frame.height))"
    }
}

private struct DisplayArrangement: View {
    var monitors: [DockMonitor]
    let selected: String?
    let select: (DockMonitor) -> Void

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size
            let valid = monitors.filter { $0.frame.width > 0 && $0.frame.height > 0 }
            let bounds = valid.reduce(CGRect.null) { $0.union($1.frame) }
            let scale = min((available.width - 26) / max(1, bounds.width), (available.height - 24) / max(1, bounds.height))
            ZStack {
                if valid.isEmpty {
                    Text("배치 정보 없음").font(.caption).foregroundColor(DockStyle.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                ForEach(valid) { monitor in
                    let active = selected == monitor.id
                    let width = max(10, monitor.frame.width * scale - 5)
                    let height = max(10, monitor.frame.height * scale - 5)
                    Button { select(monitor) } label: {
                        Text(String(DisplayLayout.number(monitor, in: monitors)))
                            .font(.system(size: min(20, max(9, height * 0.32)), weight: .semibold))
                            .foregroundColor(active ? DockStyle.mint : DockStyle.secondary)
                            .frame(width: width, height: height)
                            .lumaGlassSurface(selected: active, interactive: true, radius: 8)
                    }.buttonStyle(.plain)
                        .accessibilityLabel("\(monitor.name), 디스플레이 \(DisplayLayout.number(monitor, in: monitors))")
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .position(x: available.width / 2 + (monitor.frame.midX - bounds.midX) * scale,
                                  y: available.height / 2 - (monitor.frame.midY - bounds.midY) * scale)
                }
            }
        }.background(.quaternary.opacity(0.38), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct MonitorDashboard: View {
    @ObservedObject var controller: DisplayController
    @ObservedObject var preferences: AppPreferences
    @ObservedObject var selection: MonitorSelection
    let isDemo: Bool
    let showSettings: () -> Void
    let showWidgets: () -> Void
    let hide: () -> Void

    private var selected: DockMonitor? { selection.current(in: controller.monitors) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                sidebar.frame(width: 228)
                Divider()
                VStack(spacing: 0) {
                    toolbar
                    Divider()
                    if let monitor = selected {
                        VStack(alignment: .leading, spacing: 16) {
                            header(monitor)
                            ScrollView {
                                VStack(alignment: .leading, spacing: 13) {
                                    DisplayArrangement(monitors: controller.monitors, selected: monitor.id) { selection.id = $0.id }
                                        .frame(height: 140)
                                    featureSections(monitor)
                                }.padding(.bottom, 10)
                            }
                        }.padding(.horizontal, 26).padding(.top, 18)
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "display").font(.system(size: 36)).foregroundColor(DockStyle.mint)
                            Text(controller.isScanning ? "모니터를 찾고 있습니다" : "연결된 모니터가 없습니다").font(.title3)
                            if !controller.isScanning { Text("모니터를 연결한 다음 다시 검색해 주세요.").foregroundColor(DockStyle.secondary) }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            Divider()
            HStack {
                Text(controller.isScanning ? "모니터 검색 중…" : selected?.status ?? "연결 대기").lineLimit(1)
                Spacer()
                Text("LumaDock  \(DockStyle.version)")
            }.font(.caption).foregroundColor(DockStyle.secondary).padding(.horizontal, 20).frame(height: 30)
        }.foregroundStyle(.primary).tint(DockStyle.mint).lumaWindowBackdrop()
    }

    private var toolbar: some View {
        HStack(spacing: 7) {
            Label("디스플레이", systemImage: "display.2").font(.headline)
            Spacer()
            if isDemo {
                Text("DEMO").font(.caption2.bold()).foregroundColor(DockStyle.mint)
                    .padding(5).background(DockStyle.mint.opacity(0.14), in: Capsule())
            }
            Button { controller.refresh() } label: { Label("다시 검색", systemImage: "arrow.clockwise") }.disabled(controller.isScanning)
            Button(action: hide) { Image(systemName: "menubar.arrow.up.rectangle") }.accessibilityLabel("메뉴 막대로").help("메뉴 막대로")
            Button(action: showSettings) { Label("설정", systemImage: "slider.horizontal.3") }
            Button(action: showWidgets) { Label("위젯", systemImage: "square.grid.2x2.fill") }
                .lumaGlassButton(prominent: true)
        }.lumaGlassButton().controlSize(.large).padding(.horizontal, 24).frame(height: 58)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                DockMonitorGlyph(.brand).frame(width: 35, height: 35)
                Text("LumaDock").font(.system(size: 19, weight: .semibold))
            }.padding(.vertical, 13)
            HStack {
                Text("연결된 디스플레이")
                Spacer()
                Text(String(format: "%02d", controller.monitors.count)).monospacedDigit()
                    .padding(.horizontal, 6).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }.font(.caption.weight(.semibold)).foregroundColor(DockStyle.secondary)
            ScrollView {
                VStack(spacing: 9) {
                    ForEach(controller.monitors) { monitor in
                        let active = monitor.id == selected?.id
                        Button { selection.id = monitor.id } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    DockMonitorGlyph(.list(active)).frame(width: 29, height: 19)
                                    Spacer()
                                    Text(String(format: "%02d", DisplayLayout.number(monitor, in: controller.monitors)))
                                        .font(.caption2.monospacedDigit())
                                }.foregroundColor(active ? DockStyle.mint : DockStyle.secondary).padding(.bottom, 6)
                                Text(DisplayLayout.name(monitor, preferences)).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                Text(DisplayLayout.subtitle(monitor, in: controller.monitors)).font(.caption2)
                                    .foregroundColor(DockStyle.secondary).lineLimit(1)
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .lumaGlassSurface(selected: active, interactive: true, radius: 15)
                        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
        }.padding(16).background(.quaternary.opacity(0.32))
    }

    private func header(_ monitor: DockMonitor) -> some View {
        HStack(spacing: 13) {
            DockMonitorGlyph(.device).frame(width: 58, height: 58)
            VStack(alignment: .leading, spacing: 5) {
                Text(DisplayLayout.name(monitor, preferences)).font(.system(size: 27, weight: .semibold)).lineLimit(1)
                    .help(monitor.name)
                Text("\(DisplayLayout.resolution(monitor))  ·  \(DisplayLayout.subtitle(monitor, in: controller.monitors))")
                    .font(.caption).foregroundColor(DockStyle.secondary)
            }
            Spacer(minLength: 4)
            Text(isDemo ? "데모 모니터" : (monitor.isBuiltin ? "내장 화면" : "외장 화면"))
                .font(.caption2.weight(.medium)).foregroundColor(DockStyle.mint)
                .padding(.horizontal, 9).padding(.vertical, 5).lumaGlassSurface(selected: true, radius: 8)
        }
    }

    @ViewBuilder private func featureSections(_ monitor: DockMonitor) -> some View {
        let basic = monitor.features.filter { $0.kind == .brightness || $0.kind == .contrast }
        let extra = monitor.features.filter { $0.kind != .brightness && $0.kind != .contrast }
        if !basic.isEmpty {
            Text("기본 설정").font(.subheadline.weight(.semibold)).padding(.top, 4)
            ForEach(basic) { control(monitor, $0) }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("밝기·명암을 사용할 수 없습니다").font(.headline)
                Text(monitor.isBuiltin ? "macOS 디스플레이 설정에서 밝기 옵션을 확인하세요." :
                        "모니터 메뉴에서 DDC/CI를 켜고 다시 검색하세요. 케이블이나 어댑터에 따라 제어가 제한될 수 있습니다.")
                    .font(.callout).foregroundColor(DockStyle.secondary).fixedSize(horizontal: false, vertical: true)
                Button("macOS 디스플레이 설정 열기") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                        NSWorkspace.shared.open(url)
                    }
                }.lumaGlassButton()
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16).lumaGlassSurface()
        }
        if !extra.isEmpty {
            Text("추가 설정").font(.subheadline.weight(.semibold)).padding(.top, 4)
            ForEach(extra) { control(monitor, $0) }
        }
        if !monitor.reportedCodes.isEmpty {
            DisclosureGroup("지원 기능 정보") {
                VStack(alignment: .leading, spacing: 5) {
                    Text("보고된 기능 \(monitor.reportedCodes.count)개  ·  조작 메뉴 \(monitor.features.count)개")
                    Text("VCP  " + monitor.reportedCodes.map { String(format: "%02X", $0) }.joined(separator: "  "))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
            }.font(.caption).foregroundColor(DockStyle.secondary).padding(4)
        }
    }

    private func control(_ monitor: DockMonitor, _ feature: DisplayFeature) -> some View {
        DisplayControlRow(feature: feature, compact: false) { controller.set(feature.kind, value: $0, on: monitor.id) }
            .id("\(monitor.id)-\(feature.kind.rawValue)").disabled(controller.isScanning)
    }
}

private struct DisplayControlRow: View {
    var feature: DisplayFeature
    let compact: Bool
    let apply: (Int) -> Void
    private final class SelectionDraft: ObservableObject {
        @Published var value: Int?
        @Published var confirmInput = false
    }
    @StateObject private var edit = SelectionDraft()

    private var discrete: Bool { feature.kind == .input || feature.kind == .preset }
    private var choices: [Int] { feature.choices.contains(feature.current) ? feature.choices : [feature.current] + feature.choices }
    private var choice: Int {
        guard let draft = edit.value, choices.contains(draft) else { return feature.current }
        return draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 10) {
            HStack {
                Text(feature.title).font(.system(size: compact ? 12 : 15, weight: .semibold))
                Spacer()
                Text(discrete ? feature.label(for: feature.current) : "\(feature.current)%")
                    .font(.system(size: discrete ? 15 : (compact ? 25 : 34), weight: .light)).monospacedDigit().foregroundColor(DockStyle.mint)
            }
            if discrete {
                HStack {
                    Picker(feature.title, selection: Binding(get: { choice }, set: { edit.value = $0 })) {
                        ForEach(choices, id: \.self) { Text(feature.label(for: $0)).tag($0) }
                    }.labelsHidden().disabled(feature.choices.isEmpty)
                    Button("적용") {
                        if feature.kind == .input { edit.confirmInput = true } else { apply(choice); edit.value = nil }
                    }.lumaGlassButton().disabled(choice == feature.current || !feature.choices.contains(choice))
                }.alert("입력 소스 전환", isPresented: $edit.confirmInput) {
                    Button("취소", role: .cancel) { }
                    Button("전환") { apply(choice); edit.value = nil }
                } message: {
                    Text("\(feature.label(for: choice)) 입력으로 전환하면 현재 Mac 화면이 사라질 수 있습니다.")
                }
            } else {
                LumaSlider(feature.title, value: Binding(get: { feature.current }, set: apply)).frame(height: 30)
            }
        }.padding(compact ? 12 : 18).lumaGlassSurface(radius: compact ? 14 : 20)
    }
}

private struct BrightnessPopover: View {
    @ObservedObject var controller: DisplayController
    @ObservedObject var preferences: AppPreferences
    let height: CGFloat
    let open: () -> Void
    let settings: () -> Void
    let close: () -> Void

    private var targets: [(DockMonitor, DisplayFeature)] {
        controller.monitors.compactMap { monitor in
            monitor.features.first(where: { $0.kind == .brightness }).map { (monitor, $0) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("밝기", systemImage: "sun.max").font(.title3.weight(.semibold))
                Spacer()
                Button(action: close) { Image(systemName: "xmark") }.lumaGlassButton().accessibilityLabel("밝기 팝업 닫기")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 13) {
                    allBrightness
                    if controller.monitors.isEmpty {
                        Text(controller.isScanning ? "모니터 검색 중…" : "연결된 모니터 없음")
                            .font(.caption).foregroundColor(DockStyle.secondary)
                    }
                    ForEach(controller.monitors) { monitor in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(DisplayLayout.name(monitor, preferences)).font(.subheadline.bold()).lineLimit(1)
                            Text(DisplayLayout.subtitle(monitor, in: controller.monitors)).font(.caption2).foregroundColor(DockStyle.secondary)
                            if let brightness = monitor.features.first(where: { $0.kind == .brightness }) {
                                DisplayControlRow(feature: brightness, compact: true) { controller.set(.brightness, value: $0, on: monitor.id) }
                                    .disabled(controller.isScanning)
                            } else {
                                Text(monitor.status).font(.caption).foregroundColor(DockStyle.secondary).padding(.top, 3)
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button(action: settings) { Text("설정").frame(maxWidth: .infinity) }
                Button(action: open) { Text("LumaDock 열기").frame(maxWidth: .infinity) }
            }.lumaGlassButton()
        }.padding(16).frame(width: 390, height: height).tint(DockStyle.mint).lumaWindowBackdrop()
    }

    private var allBrightness: some View {
        let values = targets.map { $0.1.current }
        let mean = Int((Double(values.reduce(0, +)) / Double(max(1, values.count))).rounded())
        let label = values.first.map { Set(values).count == 1 ? "\($0)%" : "서로 다름" } ?? "지원 없음"
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("전체 밝기").font(.headline)
                Spacer()
                Text(label).foregroundColor(DockStyle.mint).monospacedDigit()
            }
            Text("연결된 모니터를 같은 밝기로 조절합니다").font(.caption).foregroundColor(DockStyle.secondary)
            LumaSlider("전체 밝기", value: Binding(get: { mean }, set: { value in
                for (monitor, _) in targets { controller.set(.brightness, value: value, on: monitor.id) }
            })).frame(height: 30).disabled(targets.isEmpty || controller.isScanning).accessibilityValue(label)
        }.padding(13).lumaGlassSurface(selected: true, radius: 18)
    }
}

private final class PreferenceDraft: ObservableObject {
    @Published var aliases: [String: String]
    @Published var login: Bool
    @Published var menuOnly: Bool
    @Published var safeMode: Bool
    @Published var followSystemBrightness: Bool
    @Published var mediaKeys: Bool
    @Published var target: String
    @Published var targets: Set<String>
    @Published var step: Int
    @Published var highlighted: String?
    @Published var message = ""

    init(_ preferences: AppPreferences) {
        aliases = preferences.aliases
        login = preferences.loginEnabled
        menuOnly = preferences.startHidden
        safeMode = preferences.hdmiSafeMode
        followSystemBrightness = preferences.followSystemBrightness
        mediaKeys = preferences.externalMediaKeys
        target = preferences.brightnessTarget
        targets = preferences.selectedTargets
        step = preferences.brightnessStep
    }
}

private struct DisplayPreferencesView: View {
    @ObservedObject var controller: DisplayController
    @ObservedObject var preferences: AppPreferences
    @StateObject private var draft: PreferenceDraft
    let identify: (DockMonitor) -> Void
    let checkUpdates: () -> Void
    let close: () -> Void

    init(controller: DisplayController, preferences: AppPreferences, identify: @escaping (DockMonitor) -> Void,
         checkUpdates: @escaping () -> Void, close: @escaping () -> Void) {
        self.controller = controller
        self.preferences = preferences
        _draft = StateObject(wrappedValue: PreferenceDraft(preferences))
        self.identify = identify
        self.checkUpdates = checkUpdates
        self.close = close
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("모니터 및 밝기").font(.system(size: 23, weight: .semibold))
                Spacer()
                Text("LumaDock \(DockStyle.version)").font(.caption).foregroundColor(DockStyle.secondary)
            }.padding(.horizontal, 28).padding(.vertical, 18)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("모니터 이름과 배치").font(.headline)
                    DisplayArrangement(monitors: controller.monitors, selected: draft.highlighted ?? controller.monitors.first?.id,
                                       select: highlight).frame(height: 175)
                    ForEach(controller.monitors) { aliasEditor($0) }
                    Divider().padding(.vertical, 6)
                    Text("HDMI 연결 안정성").font(.headline)
                    Toggle("HDMI 안정 모드", isOn: $draft.safeMode)
                    Text("HDMI 모니터에서 밝기와 명암만 조회하고 제어 요청 사이에 간격을 둡니다.")
                        .font(.caption).foregroundColor(DockStyle.secondary)
                    Divider().padding(.vertical, 6)
                    keyboardSection
                    Divider().padding(.vertical, 6)
                    Text("실행").font(.headline)
                    Toggle("Mac 로그인 시 자동 실행", isOn: $draft.login)
                    Toggle("메뉴 막대에서 시작", isOn: $draft.menuOnly)
                    Divider().padding(.vertical, 6)
                    HStack {
                        Text("업데이트").font(.headline)
                        Spacer()
                        Button("업데이트 확인", action: checkUpdates).lumaGlassButton()
                    }
                }.toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading).padding(25)
            }
            Divider()
            HStack {
                Text(draft.message).font(.caption).foregroundColor(DockStyle.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("닫기", action: close).lumaGlassButton()
                Button("저장", action: save).lumaGlassButton(prominent: true)
            }.padding(.horizontal, 25).padding(.vertical, 13)
        }.foregroundStyle(.primary).tint(DockStyle.mint).lumaWindowBackdrop()
    }

    private func highlight(_ monitor: DockMonitor) {
        draft.highlighted = monitor.id
        identify(monitor)
    }

    private func aliasEditor(_ monitor: DockMonitor) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(String(DisplayLayout.number(monitor, in: controller.monitors))).font(.subheadline.weight(.semibold))
                .foregroundColor(DockStyle.mint).frame(width: 28, height: 28).lumaGlassSurface(selected: true, radius: 8)
            VStack(alignment: .leading, spacing: 5) {
                TextField(monitor.name, text: Binding(get: { draft.aliases[monitor.id] ?? "" },
                                                      set: { draft.aliases[monitor.id] = String($0.prefix(80)) }))
                    .textFieldStyle(.roundedBorder).accessibilityLabel("\(monitor.name) 별칭")
                Text("\(monitor.name)  ·  \(DisplayLayout.subtitle(monitor, in: controller.monitors))")
                    .font(.caption2).foregroundColor(DockStyle.secondary)
            }
            Button("식별") { highlight(monitor) }.lumaGlassButton()
        }.padding(13).lumaGlassSurface()
    }

    private var keyboardSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("키보드 밝기 조절").font(.headline)
            Toggle("키보드 밝기 키로 외장 모니터 조절", isOn: $draft.mediaKeys)
            Text("MacBook에서는 밝기 아이콘이 있는 F1·F2를 누르세요. 표준 기능 키를 사용하는 경우 Fn(🌐)과 함께 누르세요. Windows 배열 키보드에서는 Fn과 밝기 아이콘이 있는 기능 키를 함께 누르세요.")
                .font(.caption).foregroundColor(DockStyle.secondary)
            if draft.mediaKeys && !preferences.mediaKeyStatus.isEmpty {
                Text(preferences.mediaKeyStatus).font(.caption)
                Button("입력 모니터링 설정 열기", action: preferences.requestMediaKeyAccess).lumaGlassButton()
            }
            Toggle("내장 화면 밝기 변경도 연동", isOn: $draft.followSystemBrightness)
            Text("macOS에서 내장 화면 밝기가 바뀌면 선택한 외장 모니터에도 변경 폭을 적용합니다.")
                .font(.caption).foregroundColor(DockStyle.secondary)
            VStack(alignment: .leading, spacing: 9) {
                Picker("조절 대상", selection: $draft.target) {
                    Text("모두 함께").tag("all")
                    Text("마우스가 있는 모니터").tag("cursor")
                    Text("선택한 모니터만").tag("selected")
                }.pickerStyle(.menu)
                if draft.target == "selected" {
                    ForEach(controller.monitors.filter { $0.features.contains { $0.kind == .brightness } }) { monitor in
                        Toggle(DisplayLayout.name(monitor, preferences), isOn: Binding(get: { draft.targets.contains(monitor.id) }, set: {
                            if $0 { draft.targets.insert(monitor.id) } else { draft.targets.remove(monitor.id) }
                        }))
                    }
                }
                HStack {
                    Text("키 입력 한 번당 밝기 변화량").font(.caption)
                    Spacer()
                    Text("\(draft.step)%").foregroundColor(DockStyle.mint).monospacedDigit()
                }
                LumaSlider("키 입력 한 번당 밝기 변화량", value: $draft.step, range: 1...20)
                    .frame(height: 30).disabled(!draft.mediaKeys)
            }.padding(14).lumaGlassSurface().disabled(!hasBrightnessInput)
        }
    }

    private var hasBrightnessInput: Bool { draft.mediaKeys || draft.followSystemBrightness }

    private func save() {
        if hasBrightnessInput && draft.target == "selected" && draft.targets.isEmpty {
            draft.message = "밝기를 조절할 모니터를 선택해 주세요."
            return
        }
        do {
            try preferences.setLoginEnabled(draft.login)
            preferences.aliases = draft.aliases.compactMapValues {
                let name = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return name.isEmpty ? nil : name
            }
            preferences.startHidden = draft.menuOnly
            preferences.followSystemBrightness = draft.followSystemBrightness
            if draft.mediaKeys && !preferences.externalMediaKeys { preferences.requestMediaKeyAccess() }
            preferences.externalMediaKeys = draft.mediaKeys
            preferences.brightnessTarget = draft.target
            preferences.selectedTargets = draft.targets
            preferences.brightnessStep = draft.step
            if preferences.hdmiSafeMode != draft.safeMode { preferences.hdmiSafeMode = draft.safeMode }
            draft.message = "저장됨"
        } catch {
            draft.message = "설정을 저장하지 못했습니다. \(error.localizedDescription)"
        }
    }
}

// The native control supplies tracking, keyboard actions, accessibility and the current macOS appearance.
struct LumaSlider: NSViewRepresentable {
    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    @Environment(\.isEnabled) private var enabled

    init(_ label: String, value: Binding<Int>, range: ClosedRange<Int> = 0...100) {
        self.label = label
        _value = value
        self.range = range
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSlider {
        let slider = NSSlider()
        slider.trackFillColor = LumaGlass.appearanceAccent
        slider.sliderType = .linear
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.isContinuous = true
        slider.isVertical = false
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.assign = { self.value = $0 }
        slider.minValue = Double(range.lowerBound)
        slider.maxValue = Double(range.upperBound)
        slider.integerValue = value
        slider.isEnabled = enabled
        slider.setAccessibilityLabel(label)
        slider.setAccessibilityValueDescription("\(value)%")
    }

    final class Coordinator: NSObject {
        var assign: ((Int) -> Void)?
        @objc func changed(_ sender: NSSlider) { assign?(Int(sender.doubleValue.rounded())) }
    }
}

private struct DockMonitorGlyph: View {
    enum Role { case brand, device, list(Bool) }
    let role: Role
    init(_ role: Role) { self.role = role }

    @ViewBuilder var body: some View {
        switch role {
        case .brand:
            Image(systemName: "display.2").font(.system(size: 19, weight: .medium))
                .foregroundStyle(DockStyle.mint).frame(maxWidth: .infinity, maxHeight: .infinity)
                .lumaGlassSurface(radius: 10).accessibilityHidden(true)
        case .device:
            Image(systemName: "display").font(.system(size: 28, weight: .medium))
                .foregroundStyle(DockStyle.mint).frame(maxWidth: .infinity, maxHeight: .infinity)
                .lumaGlassSurface(radius: 17).accessibilityHidden(true)
        case .list(let active):
            Image(systemName: "display").font(.system(size: 16, weight: .medium))
                .foregroundColor(active ? DockStyle.mint : DockStyle.secondary)
                .accessibilityHidden(true)
        }
    }
}

@available(macOS 14, *)
private struct SystemWidgetSettings: View {
    let openPanels: () -> Void
    @State private var status = "추가된 위젯 확인 중…"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("macOS 위젯", systemImage: "rectangle.3.group").font(.title2.bold())
            Text("데스크탑을 보조 클릭하고 ‘위젯 편집’을 선택하세요. LumaDock을 검색해 원하는 크기의 위젯을 추가할 수 있습니다.")
            Text("추가한 위젯을 보조 클릭하고 ‘위젯 편집’에서 표시할 모니터를 고르세요.")
                .foregroundStyle(.secondary)
            HStack {
                Text(status).font(.callout)
                Spacer()
                Button("다시 확인") { Task { await checkInstalled() } }
            }
            .padding(14).lumaGlassSurface()
            Button("플로팅 패널 설정…", action: openPanels)
        }
        .lumaGlassButton()
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .tint(DockStyle.mint).lumaWindowBackdrop()
        .task { await checkInstalled() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await checkInstalled() }
        }
    }

    @MainActor private func checkInstalled() async {
        do {
            let installed: [WidgetInfo] = try await withCheckedThrowingContinuation { continuation in
                WidgetCenter.shared.getCurrentConfigurations { result in continuation.resume(with: result) }
            }
            let count = installed.filter { $0.kind == WidgetSnapshotStore.kind }.count
            status = count == 0 ? "추가된 위젯이 없습니다." : "추가된 위젯 \(count)개"
        } catch {
            status = "추가된 위젯을 확인할 수 없습니다."
        }
    }
}
