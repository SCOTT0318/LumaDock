import AppKit
import Carbon

enum BrightnessShortcut: String, CaseIterable {
    case controlOption, controlShift, commandOption

    var modifiers: UInt32 {
        switch self {
        case .controlOption: return UInt32(controlKey | optionKey)
        case .controlShift: return UInt32(controlKey | shiftKey)
        case .commandOption: return UInt32(cmdKey | optionKey)
        }
    }
    var title: String {
        switch self {
        case .controlOption: return "⌃⌥ ↑ / ↓ (Control + Option)"
        case .controlShift: return "⌃⇧ ↑ / ↓ (Control + Shift)"
        case .commandOption: return "⌘⌥ ↑ / ↓ (Command + Option)"
        }
    }
}
final class BrightnessKeys {
    private var eventHandler: EventHandlerRef?
    private var registrations: [EventHotKeyRef] = []
    private let step: (Int) -> Void
    private static let signature: OSType = 0x4C446F63 // LD oc

    init(step: @escaping (Int) -> Void) { self.step = step }

    @discardableResult
    func setEnabled(_ enabled: Bool, shortcut: BrightnessShortcut = .controlOption) -> Bool {
        registrations.forEach { UnregisterEventHotKey($0) }
        registrations.removeAll()
        if let eventHandler { RemoveEventHandler(eventHandler) }
        eventHandler = nil
        guard enabled else { return true }
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var key = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            guard status == noErr, key.signature == BrightnessKeys.signature, key.id == 1 || key.id == 2 else { return OSStatus(eventNotHandledErr) }
            Unmanaged<BrightnessKeys>.fromOpaque(context).takeUnretainedValue().step(key.id == 1 ? 1 : -1)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard result == noErr else { return false }
        for (index, key) in [kVK_UpArrow, kVK_DownArrow].enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
            guard RegisterEventHotKey(UInt32(key), shortcut.modifiers, id,
                                      GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &ref) == noErr, let ref else {
                setEnabled(false)
                return false
            }
            registrations.append(ref)
        }
        return true
    }

    deinit { setEnabled(false) }
}

// One media key press can also surface as a change to the native panel level.
struct NativeBrightnessKeyEcho {
    private var panelID: String?
    private var keyTimes: [Int: TimeInterval] = [:]
    private var sampleTimes: [Int: TimeInterval] = [:]

    mutating func applyKey(_ direction: Int, on panelID: String, at uptime: TimeInterval) -> Bool {
        selectPanel(panelID)
        keyTimes[direction] = uptime
        guard let sampleTime = sampleTimes.removeValue(forKey: direction) else { return true }
        // A sample already on the main run loop can arrive just before the key callback.
        return !(0...0.03).contains(uptime - sampleTime)
    }

    mutating func applySample(_ delta: Int, on panelID: String, at uptime: TimeInterval) -> Bool {
        selectPanel(panelID)
        let direction = delta.signum()
        if let keyTime = keyTimes[direction], (0...0.25).contains(uptime - keyTime) { return false }
        sampleTimes[direction] = uptime
        return true
    }

    private mutating func selectPanel(_ id: String) {
        guard panelID != id else { return }
        panelID = id
        keyTimes.removeAll()
        sampleTimes.removeAll()
    }
}

// Brightness keys from Apple and PC keyboards can arrive as consumer events.
final class BrightnessMediaKeys {
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var lastPress: (direction: Int, type: CGEventType, timestamp: CGEventTimestamp)?
    private let step: (Int) -> Void

    init(step: @escaping (Int) -> Void) { self.step = step }

    static func direction(subtype: Int16, data: Int) -> Int? {
        guard subtype == 8, (data >> 8) & 0xff == 0x0a else { return nil }
        switch (data >> 16) & 0xffff {
        case 2: return 1       // NX_KEYTYPE_BRIGHTNESS_UP
        case 3: return -1      // NX_KEYTYPE_BRIGHTNESS_DOWN
        default: return nil
        }
    }

    static func direction(keyCode: Int64) -> Int? {
        switch keyCode {
        case 144: return 1    // Display brightness up virtual key
        case 145: return -1   // Display brightness down virtual key
        default: return nil
        }
    }

    func setEnabled(_ enabled: Bool) -> Bool {
        guard enabled else { stop(); return true }
        if tap != nil { return true }
        guard CGPreflightListenEventAccess() else { return false }
        let systemDefined = NSEvent.EventType.systemDefined.rawValue
        let mask = (CGEventMask(1) << systemDefined) | (CGEventMask(1) << CGEventType.keyDown.rawValue)
        guard let created = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let listener = Unmanaged<BrightnessMediaKeys>.fromOpaque(context).takeUnretainedValue()
            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = listener.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            } else if type == .keyDown,
                      let direction = BrightnessMediaKeys.direction(keyCode: event.getIntegerValueField(.keyboardEventKeycode)) {
                listener.enqueue(direction, from: type, at: event.timestamp)
            } else if type.rawValue == NSEvent.EventType.systemDefined.rawValue,
                      let key = NSEvent(cgEvent: event), key.type == .systemDefined,
                      let direction = BrightnessMediaKeys.direction(subtype: key.subtype.rawValue, data: key.data1) {
                listener.enqueue(direction, from: type, at: event.timestamp)
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, created, 0) else {
            CFMachPortInvalidate(created)
            return false
        }
        tap = created
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
        return true
    }

    private func enqueue(_ direction: Int, from type: CGEventType, at timestamp: CGEventTimestamp) {
        if let lastPress, lastPress.direction == direction, lastPress.type != type,
           max(lastPress.timestamp, timestamp) - min(lastPress.timestamp, timestamp) <= 5_000_000 {
            self.lastPress = nil
            return
        }
        lastPress = (direction, type, timestamp)
        // Window updates run after the event tap has returned to WindowServer.
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            guard let self, self.tap != nil else { return }
            self.step(direction)
        }
    }

    private func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        source = nil
        tap = nil
        lastPress = nil
    }

    deinit { stop() }
}
