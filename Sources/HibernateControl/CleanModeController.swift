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
    private var watchdog: Timer?
    private var hintClearWork: DispatchWorkItem?
    private var blackoutWindows: [NSWindow] = []
    private var idleAssertion: Process?
    private var screenObserver: NSObjectProtocol?
    private var screenWakeObserver: NSObjectProtocol?
    private var systemWakeObserver: NSObjectProtocol?
    private var cursorHidden = false
    private var previousPresentationOptions: NSApplication.PresentationOptions = []
    private var unlockLatched = false
    private var liveFlags: CGEventFlags = []
    private var displaysShouldStayAsleep = false
    private var pendingResleep: DispatchWorkItem?
    private let resleepDelay: TimeInterval = 7.0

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

        refreshTrust()
        if needsAccessibility {
            statusText = "Allow Hibernate Control in Accessibility, then quit and reopen the app"
            promptForAccessibility()
            SettingsModel.shared.refreshSessionButtons()
            return
        }

        needsAccessibility = false
        unlockLatched = false
        liveFlags = []
        // Keep Awake can stay on. The lock covers the screen and blocks input.
        startIdleAssertion()
        guard installEventTap() else {
            stopIdleAssertion()
            statusText = "Could not lock the keyboard and trackpad"
            SettingsModel.shared.refreshSessionButtons()
            return
        }

        isActive = true
        displaysShouldStayAsleep = true
        showBlackout(showHint: true)
        hideCursor()
        sleepDisplays()
        scheduleResleepIfLocked()
        statusText = "Locked — press Control + Option + Command + ] to unlock"
        startWatchdog()
        SettingsModel.shared.refreshSessionButtons()
        NSLog("Hibernate Control: clean mode started")
    }

    func stop() {
        guard isActive || eventTap != nil || !blackoutWindows.isEmpty else { return }
        unlockLatched = false
        displaysShouldStayAsleep = false
        pendingResleep?.cancel()
        pendingResleep = nil
        stopWatchdog()
        hintClearWork?.cancel()
        hintClearWork = nil
        removeEventTap()
        stopIdleAssertion()
        hideBlackout()
        // Safety restore in case a previous build left the pointer disconnected.
        CGAssociateMouseAndMouseCursorPosition(1)
        showCursor()
        wakeDisplayIfNeeded()
        isActive = false
        statusText = "Screen and keyboard are unlocked"
        SettingsModel.shared.refreshSessionButtons()
        NSLog("Hibernate Control: clean mode stopped")
    }

    func prepareForTermination() {
        stop()
    }

    func refreshTrust() {
        let trusted = AXIsProcessTrusted()
        needsAccessibility = !trusted
        if trusted, !isActive, statusText.contains("Accessibility") {
            statusText = "Screen and keyboard are unlocked"
        }
        SettingsModel.shared.refreshSessionButtons()
    }

    private func promptForAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    private func showBlackout(showHint: Bool) {
        hideBlackoutWindowsOnly()
        previousPresentationOptions = NSApp.presentationOptions
        NSApp.presentationOptions = [.hideDock, .hideMenuBar, .disableProcessSwitching]

        for screen in NSScreen.screens {
            let window = NSWindow(
                contentRect: screen.frame,
                styleMask: .borderless,
                backing: .buffered,
                defer: false
            )
            window.backgroundColor = .black
            window.isOpaque = true
            window.hasShadow = false
            window.ignoresMouseEvents = true
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.setFrame(screen.frame, display: true)

            let content = NSView(frame: screen.frame)
            content.wantsLayer = true
            content.layer?.backgroundColor = NSColor.black.cgColor

            if showHint, screen == NSScreen.main {
                let label = NSTextField(wrappingLabelWithString: "Locked\nPress Control + Option + Command + ] to unlock")
                label.alignment = .center
                label.textColor = NSColor.white.withAlphaComponent(0.55)
                label.font = .systemFont(ofSize: 22, weight: .medium)
                label.translatesAutoresizingMaskIntoConstraints = false
                content.addSubview(label)
                NSLayoutConstraint.activate([
                    label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                    label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
                ])
            }

            window.contentView = content
            window.orderFrontRegardless()
            blackoutWindows.append(window)
        }

        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self, self.isActive else { return }
                self.showBlackout(showHint: false)
            }
        }

        hintClearWork?.cancel()
        if showHint {
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.isActive else { return }
                self.showBlackout(showHint: false)
            }
            hintClearWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
        }

        scheduleResleepIfLocked()
    }

    private func hideBlackout() {
        hintClearWork?.cancel()
        hintClearWork = nil
        hideBlackoutWindowsOnly()
        NSApp.presentationOptions = previousPresentationOptions
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }

    private func hideBlackoutWindowsOnly() {
        for window in blackoutWindows {
            window.orderOut(nil)
        }
        blackoutWindows.removeAll()
    }

    private func sleepDisplays() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["displaysleepnow"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func wakeDisplayIfNeeded() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-u", "-t", "1"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    private func startWatchdog() {
        stopWatchdog()
        // Light check only: keep the input tap and black cover alive.
        // Display sleep is scheduled separately so this timer never hammers pmset.
        watchdog = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.watchdogTick()
        }
        if let watchdog {
            RunLoop.main.add(watchdog, forMode: .common)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        screenWakeObserver = workspace.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleDisplayWake()
        }
        systemWakeObserver = workspace.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleDisplayWake()
        }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
        let workspace = NSWorkspace.shared.notificationCenter
        if let screenWakeObserver {
            workspace.removeObserver(screenWakeObserver)
            self.screenWakeObserver = nil
        }
        if let systemWakeObserver {
            workspace.removeObserver(systemWakeObserver)
            self.systemWakeObserver = nil
        }
    }

    private func watchdogTick() {
        guard isActive else { return }
        if let tap = eventTap, !CGEvent.tapIsEnabled(tap: tap) {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        for window in blackoutWindows where !window.isVisible {
            window.orderFrontRegardless()
        }
        if displaysShouldStayAsleep, !unlockLatched, displaysAreAwake() {
            scheduleResleepIfLocked()
        }
    }

    private func handleDisplayWake() {
        guard isActive, displaysShouldStayAsleep, !unlockLatched else { return }
        for window in blackoutWindows {
            window.orderFrontRegardless()
        }
        scheduleResleepIfLocked()
    }

    private func scheduleResleepIfLocked() {
        guard isActive, displaysShouldStayAsleep, !unlockLatched else { return }
        if pendingResleep != nil { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingResleep = nil
            self.resleepDisplaysIfLocked()
            if self.isActive, self.displaysShouldStayAsleep, !self.unlockLatched, self.displaysAreAwake() {
                self.scheduleResleepIfLocked()
            }
        }
        pendingResleep = work
        // Leave the black cover up, then sleep the panel after a short pause.
        // The delay also leaves the unlock shortcut a clear window.
        DispatchQueue.main.asyncAfter(deadline: .now() + resleepDelay, execute: work)
    }

    private func resleepDisplaysIfLocked() {
        guard isActive, displaysShouldStayAsleep, !unlockLatched, displaysAreAwake() else { return }
        NSLog("Hibernate Control: display woke while locked, sleeping it again")
        sleepDisplays()
    }

    private func currentModifierFlags() -> CGEventFlags {
        liveFlags
            .union(CGEventSource.flagsState(.hidSystemState))
            .union(CGEventSource.flagsState(.combinedSessionState))
    }

    private func displaysAreAwake() -> Bool {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        // Online displays stay listed while the panel is asleep; the active
        // list can drop to zero and hide a wake that already lit the screen.
        let listError = CGGetOnlineDisplayList(16, &ids, &count)
        if listError != .success || count == 0 {
            guard CGGetActiveDisplayList(16, &ids, &count) == .success, count > 0 else { return false }
        }
        for index in 0..<Int(count) {
            if CGDisplayIsAsleep(ids[index]) == 0 {
                return true
            }
        }
        return false
    }

    private func hideCursor() {
        guard !cursorHidden else { return }
        NSCursor.hide()
        cursorHidden = true
    }

    private func showCursor() {
        guard cursorHidden else { return }
        NSCursor.unhide()
        cursorHidden = false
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

        let mask: CGEventMask =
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
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.tabletPointer.rawValue) |
            (1 << CGEventType.tabletProximity.rawValue) |
            (1 << 14) | // system-defined / media / trackpad HID
            (1 << 18) | (1 << 19) | (1 << 20) | // rotate / begin / end gesture
            (1 << 29) | (1 << 30) | (1 << 31) | (1 << 32) | (1 << 33) | (1 << 34) // gesture family
            | (1 << 37)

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
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) else {
            NSLog("Hibernate Control: failed to create input lock event tap")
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

        // Only flagsChanged carries the live modifier state. keyDown for ]
        // often arrives with empty flags, and overwriting liveFlags here
        // made Control+Option+Command+] impossible to recognize.
        if type == .flagsChanged {
            liveFlags = event.flags
        }

        if (type == .keyDown || type == .keyUp), isUnlockHotKey(event) {
            if type == .keyDown, !unlockLatched {
                unlockLatched = true
                displaysShouldStayAsleep = false
                pendingResleep?.cancel()
                pendingResleep = nil
                DispatchQueue.main.async { [weak self] in
                    self?.stop()
                }
            }
            return nil
        }

        // Trackpad and keyboard HID can wake the panel even though the tap
        // swallows the events. Queue a delayed sleep instead of fighting wake
        // on every movement.
        DispatchQueue.main.async { [weak self] in
            self?.scheduleResleepIfLocked()
        }

        return nil
    }

    private func isUnlockHotKey(_ event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        guard keyCode == 30 else { return false }

        let flags = event.flags.union(currentModifierFlags())
        let control = flags.contains(.maskControl)
        let option = flags.contains(.maskAlternate)
        let command = flags.contains(.maskCommand)
        let shift = flags.contains(.maskShift)
        return control && option && command && !shift
    }
}
