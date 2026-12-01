import AppKit
import Carbon

// Register only our shortcut. macOS keeps control of the system brightness keys.
final class BrightnessKeys {
    private var eventHandler: EventHandlerRef?
    private var registrations: [EventHotKeyRef] = []
    private let step: (Int) -> Void
    private static let signature: OSType = 0x4C446F63 // LD oc

    init(step: @escaping (Int) -> Void) { self.step = step }

    @discardableResult
    func setEnabled(_ enabled: Bool) -> Bool {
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
            guard status == noErr, key.signature == BrightnessKeys.signature else { return OSStatus(eventNotHandledErr) }
            Unmanaged<BrightnessKeys>.fromOpaque(context).takeUnretainedValue().step(key.id == 1 ? 1 : -1)
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &eventHandler)
        guard result == noErr else { return false }
        for (index, key) in [kVK_UpArrow, kVK_DownArrow].enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
            guard RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey), id,
                                      GetApplicationEventTarget(), 0, &ref) == noErr, let ref else {
                setEnabled(false)
                return false
            }
            registrations.append(ref)
        }
        return true
    }

    deinit { setEnabled(false) }
}
