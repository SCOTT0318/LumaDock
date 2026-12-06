import AppKit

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
        guard CGPreflightListenEventAccess() else { stop(); return false }
        if let tap, CFMachPortIsValid(tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }
        stop()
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
