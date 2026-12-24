import AppKit
import Carbon

final class HotKeyManager {
    struct Registration {
        let id: UInt32
        var binding: HotKeyBinding
        let callback: () -> Void
        var ref: EventHotKeyRef?
    }

    private var handlerRef: EventHandlerRef?
    private var eventHandler: EventHandlerUPP!
    private var registrations: [UInt32: Registration] = [:]
    private let signature = OSType(0x4849424E) // 'HIBN'

    init() {
        eventHandler = { _, event, userData -> OSStatus in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            let manager = Unmanaged<HotKeyManager>.fromOpaque(userData).takeUnretainedValue()
            var receivedID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &receivedID
            )
            if status == noErr,
               receivedID.signature == manager.signature,
               let registration = manager.registrations[receivedID.id] {
                DispatchQueue.main.async {
                    NSLog("Hibernate Control: hotkey \(receivedID.id) pressed")
                    registration.callback()
                }
            }
            return noErr
        }
        installHandler()
    }

    deinit {
        unregisterAll()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
        }
    }

    func set(_ id: UInt32, binding: HotKeyBinding?, callback: @escaping () -> Void) {
        unregister(id)
        guard let binding, binding.keyCode != 0 else {
            registrations.removeValue(forKey: id)
            return
        }
        registrations[id] = Registration(id: id, binding: binding, callback: callback, ref: nil)
        register(id)
    }

    func reregister() {
        let ids = Array(registrations.keys)
        for id in ids {
            unregister(id)
            register(id)
        }
    }

    func unregisterAll() {
        for id in Array(registrations.keys) {
            unregister(id)
        }
        registrations.removeAll()
    }

    private func register(_ id: UInt32) {
        guard var registration = registrations[id] else { return }
        let flags = NSEvent.ModifierFlags(rawValue: registration.binding.modifierFlags)
        let modifiers = HotKeyFormatter.carbonModifiers(from: flags)
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: signature, id: id)
        let status = RegisterEventHotKey(
            UInt32(registration.binding.keyCode),
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            registration.ref = ref
            registrations[id] = registration
            NSLog(
                "Hibernate Control: registered hotkey id=\(id) \(HotKeyFormatter.displayString(for: registration.binding))"
            )
        } else {
            NSLog(
                "Hibernate Control: failed to register hotkey id=\(id) status=\(status)"
            )
        }
    }

    private func unregister(_ id: UInt32) {
        guard var registration = registrations[id] else { return }
        if let ref = registration.ref {
            UnregisterEventHotKey(ref)
            registration.ref = nil
            registrations[id] = registration
        }
    }

    private func installHandler() {
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            eventHandler,
            1,
            &spec,
            selfPtr,
            &handlerRef
        )
        if status != noErr {
            NSLog("Hibernate Control: InstallEventHandler failed status=\(status)")
        }
    }
}

enum SessionHotKey {
    static let hibernate: UInt32 = 1
    static let keepAwake: UInt32 = 2
    static let cleanMode: UInt32 = 3

    static let keepAwakeBinding = HotKeyBinding(
        keyCode: 33, // [
        modifierFlags: HotKeyFormatter.normalizedModifiers(
            from: NSEvent.ModifierFlags([.control, .option, .command]).rawValue
        ).rawValue
    )

    static let cleanModeBinding = HotKeyBinding(
        keyCode: 30, // ]
        modifierFlags: HotKeyFormatter.normalizedModifiers(
            from: NSEvent.ModifierFlags([.control, .option, .command]).rawValue
        ).rawValue
    )
}
