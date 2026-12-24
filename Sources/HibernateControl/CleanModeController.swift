import AppKit
import ApplicationServices
import Combine
import Foundation

final class CleanModeController: ObservableObject {
    static let shared = CleanModeController()

    @Published private(set) var isActive = false
    @Published private(set) var statusText = "Screen and keyboard are unlocked"
    @Published private(set) var needsAccessibility = false

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var displayTimer: Timer?
    private var hintPanel: NSPanel?
    private var idleAssertion: Process?

    private init() {}

    func toggle() {
        if isActive {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard !isActive else { return }

        if !AXIsProcessTrusted() {
            needsAccessibility = true
            statusText = "Allow Accessibility access, then try again"
            promptForAccessibility()
            SettingsModel.shared.refreshSessionButtons()
            return
        }

        needsAccessibility = false
        showHintThenBlank()
        startIdleAssertion()
        guard installEventTap() else {
            stopIdleAssertion()
            hideHint()
            statusText = "Could not lock the keyboard"
            SettingsModel.shared.refreshSessionButtons()
            return
        }

        isActive = true
        statusText = "Locked — press Control + Option + Command + ] to unlock"
        startDisplayWatch()
        SettingsModel.shared.refreshSessionButtons()
        NSLog("Hibernate Control: clean mode started")
    }

    func stop() {
        guard isActive || eventTap != nil || hintPanel != nil else { return }
        stopDisplayWatch()
        removeEventTap()
        stopIdleAssertion()
        hideHint()
        wakeDisplay()
        isActive = false
        statusText = "Screen and keyboard are unlocked"
        SettingsModel.shared.refreshSessionButtons()
        NSLog("Hibernate Control: clean mode stopped")
    }

    func prepareForTermination() {
        stop()
    }

    private func promptForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showHintThenBlank() {
        hideHint()
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 160),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = NSColor.black.withAlphaComponent(0.88)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true

        let label = NSTextField(wrappingLabelWithString: "Screen and keyboard locked\nPress Control + Option + Command + ] to unlock")
        label.alignment = .center
        label.textColor = .white
        label.font = .boldSystemFont(ofSize: 20)
        label.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(label)
        panel.contentView = content
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: content.leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
        ])

        if let screen = NSScreen.main {
            let frame = screen.frame
            panel.setFrame(
                NSRect(
                    x: frame.midX - 260,
                    y: frame.midY - 80,
                    width: 520,
                    height: 160
                ),
                display: true
            )
        } else {
            panel.center()
        }
        panel.orderFrontRegardless()
        hintPanel = panel

        DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { [weak self] in
            guard let self, self.isActive || self.hintPanel != nil else { return }
            self.hideHint()
            self.sleepDisplays()
        }
    }

    private func hideHint() {
        hintPanel?.orderOut(nil)
        hintPanel = nil
    }

    private func sleepDisplays() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func wakeDisplay() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-u", "-t", "2"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func startDisplayWatch() {
        stopDisplayWatch()
        displayTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: true) { [weak self] _ in
            guard let self, self.isActive else { return }
            if self.displaysAreAwake() {
                self.sleepDisplays()
            }
            if let tap = self.eventTap, !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        }
        if let displayTimer {
            RunLoop.main.add(displayTimer, forMode: .common)
        }
    }

    private func stopDisplayWatch() {
        displayTimer?.invalidate()
        displayTimer = nil
    }

    private func displaysAreAwake() -> Bool {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return false }
        for index in 0..<Int(count) {
            if CGDisplayIsAsleep(ids[index]) == 0 {
                return true
            }
        }
        return false
    }

    private func startIdleAssertion() {
        stopIdleAssertion()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-i", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        idleAssertion = process
    }

    private func stopIdleAssertion() {
        if let idleAssertion, idleAssertion.isRunning {
            idleAssertion.terminate()
        }
        idleAssertion = nil
    }

    private func installEventTap() -> Bool {
        removeEventTap()
        let mask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue) |
            (1 << CGEventType.rightMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.tabletPointer.rawValue) |
            (1 << CGEventType.tabletProximity.rawValue) |
            (1 << 14)

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let controller = Unmanaged<CleanModeController>.fromOpaque(userInfo).takeUnretainedValue()
            return controller.handleTap(type: type, event: event)
        }

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: userInfo
        ) else {
            NSLog("Hibernate Control: failed to create keyboard lock event tap")
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func removeEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        runLoopSource = nil
        eventTap = nil
    }

    private func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown, isUnlockHotKey(event) {
            DispatchQueue.main.async { [weak self] in
                self?.stop()
            }
            return nil
        }

        return nil
    }

    private func isUnlockHotKey(_ event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        let needed: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand]
        return keyCode == 30
            && flags.contains(needed)
            && !flags.contains(.maskShift)
    }
}
