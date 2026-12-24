import AppKit
import Carbon
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let loginLaunch: Bool

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var hotKeyManager: HotKeyManager?
    private var settingsWindow: NSWindow?
    private var settingsObserver: NSObjectProtocol?
    private var showSettingsObserver: NSObjectProtocol?
    private var hideSettingsObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var becomeActiveObserver: NSObjectProtocol?
    private var screenUnlockObserver: NSObjectProtocol?
    private var stopServiceObserver: NSObjectProtocol?
    private var startServiceObserver: NSObjectProtocol?
    private var powerOffObserver: NSObjectProtocol?
    private var wakeRewireWorkItem: DispatchWorkItem?
    private var systemPoweringOff = false
    private var terminationCleanupStarted = false
    private var terminationReplied = false

    init(loginLaunch: Bool) {
        self.loginLaunch = loginLaunch
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installAppMenu()
        if BackgroundAgentManager.isBackgroundServiceActive() {
            startBackgroundService()
        }
        installHotKeyRefreshObservers()
        KeepAwakeController.shared.restorePersistedState()

        showSettingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: BackgroundAgentManager.showSettingsNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.presentSettingsWindow()
        }

        hideSettingsObserver = DistributedNotificationCenter.default().addObserver(
            forName: BackgroundAgentManager.hideSettingsNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hideSettingsWindow()
        }

        stopServiceObserver = DistributedNotificationCenter.default().addObserver(
            forName: BackgroundAgentManager.stopBackgroundServiceNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.stopBackgroundService()
        }

        startServiceObserver = DistributedNotificationCenter.default().addObserver(
            forName: BackgroundAgentManager.startBackgroundServiceNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.startBackgroundService()
        }

        let store = SettingsStore.shared
        if store.launchAtLogin {
            BackgroundAgentManager.syncLaunchAgent(enabled: true)
        }

        if loginLaunch {
            NSApp.setActivationPolicy(.accessory)
        } else {
            presentSettingsWindow()
        }

        NSLog("Hibernate Control: started (pid \(ProcessInfo.processInfo.processIdentifier), login=\(loginLaunch))")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if systemPoweringOff || isSystemInitiatedQuit() || BackgroundAgentManager.consumeTerminationAllowed() {
            return beginTerminationCleanup()
        }
        if BackgroundAgentManager.isBackgroundServiceActive() {
            hideSettingsWindow()
            return .terminateCancel
        }
        return beginTerminationCleanup()
    }

    func applicationWillTerminate(_ notification: Notification) {
        CleanModeController.shared.prepareForTermination()
        KeepAwakeController.shared.prepareForTermination()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        presentSettingsWindow()
        return true
    }

    private func beginTerminationCleanup() -> NSApplication.TerminateReply {
        if terminationCleanupStarted {
            return .terminateLater
        }
        terminationCleanupStarted = true
        ProcessInfo.processInfo.enableSuddenTermination()
        CleanModeController.shared.prepareForTermination()
        KeepAwakeController.shared.prepareForTermination { [weak self] in
            self?.replyToTermination()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            self?.replyToTermination()
        }
        return .terminateLater
    }

    private func replyToTermination() {
        guard !terminationReplied else { return }
        terminationReplied = true
        NSApp.reply(toApplicationShouldTerminate: true)
    }

    private func isSystemInitiatedQuit() -> Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        let quitReasonKeyword = AEKeyword(0x7768793F) // 'why?'
        let reason = event.attributeDescriptor(forKeyword: quitReasonKeyword)?.enumCodeValue
        switch reason {
        case 0x71756961, // 'quia' quit all
             0x73687574, // 'shut' shut down
             0x72657374, // 'rest' restart
             0x726C676F, // 'rlgo' really log out
             0x6C6F676F: // 'logo' log out
            return true
        default:
            return false
        }
    }

    private func presentSettingsWindow() {
        if settingsWindow == nil {
            createSettingsWindow()
        }
        guard let window = settingsWindow else { return }

        NSApp.setActivationPolicy(.regular)
        window.deminiaturize(nil)
        window.setIsVisible(true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        hotKeyManager?.reregister()
    }

    private func createSettingsWindow() {
        let hosting = NSHostingController(rootView: SettingsView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "Hibernate Control"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 520, height: 760))
        window.center()
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self
        settingsWindow = window
    }

    private func hideSettingsWindow() {
        settingsWindow?.orderOut(nil)
        if BackgroundAgentManager.isBackgroundServiceActive() {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func resetSettingsWindow() {
        settingsWindow?.orderOut(nil)
        settingsWindow = nil
    }

    private func startBackgroundService() {
        if statusItem == nil {
            installStatusItem()
        } else {
            rewireStatusItemButton()
        }
        registerHotKeys()
        ProcessInfo.processInfo.disableAutomaticTermination("Hibernate Control background service")
        ProcessInfo.processInfo.disableSuddenTermination()
        NSLog("Hibernate Control: background service started")
    }

    private func stopBackgroundService() {
        hotKeyManager?.unregisterAll()
        removeStatusItem()
        ProcessInfo.processInfo.enableAutomaticTermination("Hibernate Control background service")
        NSLog("Hibernate Control: background service stopped")
    }

    private func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        statusMenu = nil
    }

    private func buildStatusMenu() -> NSMenu {
        let menu = NSMenu()
        addMenuAction(menu, title: "Open Settings", action: #selector(openSettings))
        menu.addItem(.separator())
        addMenuAction(menu, title: "Keep Awake", action: #selector(toggleKeepAwake))
        addMenuAction(menu, title: "Screen & Keyboard Lock", action: #selector(toggleCleanMode))
        addMenuAction(menu, title: "Hibernate Now", action: #selector(hibernateNow))
        menu.addItem(.separator())
        addMenuAction(menu, title: "Quit", action: #selector(quit))
        return menu
    }

    private func installStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.autosaveName = "com.hibernatecontrol.statusitem"
        guard statusItem != nil else { return }
        statusMenu = buildStatusMenu()
        rewireStatusItemButton()
    }

    private func rewireStatusItemButton() {
        guard let item = statusItem else { return }
        StatusBarSupport.makeVisible(item)
        guard let button = item.button else { return }
        if statusMenu == nil {
            statusMenu = buildStatusMenu()
        }
        StatusBarSupport.configure(button: button)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.target = self
        button.action = #selector(statusBarButtonClicked(_:))
    }

    @objc private func statusBarButtonClicked(_ sender: NSStatusBarButton) {
        rewireStatusItemButton()

        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control),
           let menu = statusMenu {
            let location = NSPoint(x: 0, y: sender.bounds.height + 4)
            menu.popUp(positioning: nil, at: location, in: sender)
            return
        }
        presentSettingsWindow()
    }

    private func installAppMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu()
        appMenuItem.submenu = appMenu
        let settingsItem = appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        let hideItem = appMenu.addItem(
            withTitle: "Hide to Menu Bar",
            action: #selector(hideToMenuBar),
            keyEquivalent: "q"
        )
        hideItem.target = self

        NSApp.mainMenu = mainMenu
    }

    private func addMenuAction(
        _ menu: NSMenu,
        title: String,
        action: Selector,
        keyEquivalent: String = ""
    ) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
    }

    func windowWillClose(_ notification: Notification) {
        hideSettingsWindow()
    }

    @objc private func openSettings() {
        presentSettingsWindow()
    }

    @objc private func hibernateNow() {
        SessionActions.hibernate()
    }

    @objc private func toggleKeepAwake() {
        SessionActions.toggleKeepAwake()
    }

    @objc private func toggleCleanMode() {
        SessionActions.toggleCleanMode()
    }

    @objc private func hideToMenuBar() {
        hideSettingsWindow()
    }

    @objc private func quit() {
        BackgroundAgentManager.markTerminationAllowed()
        NSApp.terminate(nil)
    }

    private func registerHotKeys() {
        if hotKeyManager == nil {
            hotKeyManager = HotKeyManager()
        }
        let store = SettingsStore.shared
        if store.hibernateEnabled {
            hotKeyManager?.set(SessionHotKey.hibernate, binding: store.hotKey) {
                SessionActions.hibernate()
            }
        } else {
            hotKeyManager?.set(SessionHotKey.hibernate, binding: nil) {}
        }
        hotKeyManager?.set(SessionHotKey.keepAwake, binding: SessionHotKey.keepAwakeBinding) {
            SessionActions.toggleKeepAwake()
        }
        hotKeyManager?.set(SessionHotKey.cleanMode, binding: SessionHotKey.cleanModeBinding) {
            // Backup unlock path if the event tap is disabled and keys pass through.
            SessionActions.toggleCleanMode()
        }

        if settingsObserver == nil {
            settingsObserver = DistributedNotificationCenter.default().addObserver(
                forName: BackgroundAgentManager.settingsChangedNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.registerHotKeys()
            }
        }
    }

    private func installHotKeyRefreshObservers() {
        let workspace = NSWorkspace.shared.notificationCenter
        wakeObserver = workspace.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleSystemWake()
        }

        powerOffObserver = workspace.addObserver(
            forName: NSWorkspace.willPowerOffNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.systemPoweringOff = true
            NSLog("Hibernate Control: system powering off")
        }

        becomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hotKeyManager?.reregister()
            CleanModeController.shared.refreshTrust()
        }

        screenUnlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.hotKeyManager?.reregister()
        }
    }

    private func handleSystemWake() {
        NSLog("Hibernate Control: system wake detected")
        resetSettingsWindow()
        if SettingsStore.shared.restoreAfterWake {
            if PowerStateMonitor.currentHibernateMode() == 25 || PowerStateMonitor.isSleepDisabled() {
                NSLog("Hibernate Control: restoring normal sleep after wake")
                PowerSettingsRunner.restoreNormalSleepAfterWake()
            }
        }
        if SettingsStore.shared.keepAwakeActive {
            KeepAwakeController.shared.enable(persist: false)
        }
        guard BackgroundAgentManager.isBackgroundServiceActive() else { return }

        rewireStatusItemButton()
        hotKeyManager?.reregister()

        wakeRewireWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rewireStatusItemButton()
            self.hotKeyManager?.reregister()
        }
        wakeRewireWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}
