import AppKit
import Combine
import Darwin
import Foundation
import IOKit.ps

final class KeepAwakeController: ObservableObject {
    static let shared = KeepAwakeController()

    @Published private(set) var isActive = false
    @Published private(set) var statusText = "Computer can sleep normally"

    private var caffeinateProcess: Process?
    private var watchdog: Timer?
    private var releasingForHibernate = false
    private var lowBatteryHibernateStarted = false
    static let lowBatteryHibernatePercent = 10

    private init() {}

    func restorePersistedState() {
        let currentBoot = PowerStateMonitor.bootTime()
        let storedBoot = SettingsStore.shared.keepAwakeBootTime
        let startedAfterReboot = storedBoot != 0 && storedBoot != currentBoot

        if startedAfterReboot {
            NSLog("Hibernate Control: reboot detected, leaving Keep Awake off")
            releaseAfterPowerTransition(reason: "reboot")
            return
        }

        if SettingsStore.shared.keepAwakeActive {
            if storedBoot == 0 {
                SettingsStore.shared.keepAwakeBootTime = currentBoot
            }
            enable(persist: false)
        } else if SettingsStore.shared.sleepDisabledByApp {
            disable(persist: false, completion: nil)
        }
    }

    func releaseAfterPowerTransition(reason: String) {
        NSLog("Hibernate Control: restoring normal power state after \(reason)")
        SettingsStore.shared.keepAwakeActive = false
        SettingsStore.shared.keepAwakeBootTime = 0
        disable(persist: true) {
            if SettingsStore.shared.restoreAfterWake {
                PowerSettingsRunner.restoreNormalSleepAfterWake()
            }
        }
    }

    func toggle() {
        if CleanModeController.shared.isActive {
            NSLog("Hibernate Control: ignoring keep-awake toggle while screen lock is active")
            return
        }
        if isActive {
            disable(persist: true, completion: nil)
        } else {
            enable(persist: true)
        }
    }

    func enable(persist: Bool) {
        releasingForHibernate = false
        startCaffeinate()
        PowerSettingsRunner.setSleepDisabled(true) { [weak self] success in
            DispatchQueue.main.async {
                guard let self else { return }
                if success {
                    SettingsStore.shared.sleepDisabledByApp = true
                    self.isActive = true
                    self.statusText = "Awake with lid closed — caffeinate + sleep disabled"
                    if persist {
                        SettingsStore.shared.keepAwakeActive = true
                    }
                    SettingsStore.shared.keepAwakeBootTime = PowerStateMonitor.bootTime()
                    self.lowBatteryHibernateStarted = false
                    self.startWatchdog()
                    NSLog("Hibernate Control: keep-awake enabled")
                    self.checkLowBatteryHibernate()
                } else {
                    self.stopCaffeinate()
                    self.isActive = false
                    self.statusText = "Could not disable lid-close sleep"
                    NSLog("Hibernate Control: keep-awake failed to set disablesleep")
                }
                SettingsModel.shared.refreshSessionButtons()
            }
        }
    }

    func disable(persist: Bool, completion: (() -> Void)?) {
        stopWatchdog()
        stopCaffeinate()
        PowerSettingsRunner.setSleepDisabled(false) { [weak self] success in
            DispatchQueue.main.async {
                guard let self else { return }
                if success {
                    SettingsStore.shared.sleepDisabledByApp = false
                }
                self.isActive = false
                self.statusText = success
                    ? "Computer can sleep normally"
                    : "Keep-awake stopped, but sleep restore failed"
                if persist {
                    SettingsStore.shared.keepAwakeActive = false
                    SettingsStore.shared.keepAwakeBootTime = 0
                }
                SettingsModel.shared.refreshSessionButtons()
                NSLog("Hibernate Control: keep-awake disabled (sleep restore \(success))")
                completion?()
            }
        }
    }

    func releaseForHibernate(completion: @escaping () -> Void) {
        releasingForHibernate = true
        let wasActive = isActive || SettingsStore.shared.keepAwakeActive || SettingsStore.shared.sleepDisabledByApp
        if !wasActive && !PowerStateMonitor.isSleepDisabled() && caffeinateProcess == nil {
            completion()
            return
        }

        NSLog("Hibernate Control: releasing keep-awake before hibernate")
        disable(persist: true) {
            self.waitUntilSleepAllowed(attemptsLeft: 20, completion: completion)
        }
    }

    func prepareForTermination(completion: (() -> Void)? = nil) {
        stopWatchdog()
        stopCaffeinate()
        isActive = false
        guard SettingsStore.shared.sleepDisabledByApp else {
            completion?()
            return
        }
        PowerSettingsRunner.setSleepDisabled(false) { success in
            if success {
                SettingsStore.shared.sleepDisabledByApp = false
            }
            completion?()
        }
    }

    private func waitUntilSleepAllowed(attemptsLeft: Int, completion: @escaping () -> Void) {
        let stillBlocked = PowerStateMonitor.isSleepDisabled()
            || PowerStateMonitor.hasCaffeinateAssertion()
            || caffeinateProcess?.isRunning == true
        if !stillBlocked || attemptsLeft <= 0 {
            if stillBlocked {
                NSLog("Hibernate Control: sleep still blocked after keep-awake release")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: completion)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.waitUntilSleepAllowed(attemptsLeft: attemptsLeft - 1, completion: completion)
        }
    }

    private func startCaffeinate() {
        stopCaffeinate()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate")
        process.arguments = ["-ims", "-w", String(ProcessInfo.processInfo.processIdentifier)]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            caffeinateProcess = process
            NSLog("Hibernate Control: caffeinate started pid \(process.processIdentifier)")
        } catch {
            NSLog("Hibernate Control: failed to start caffeinate: \(error)")
        }
    }

    private func stopCaffeinate() {
        guard let process = caffeinateProcess else { return }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        caffeinateProcess = nil
        NSLog("Hibernate Control: caffeinate stopped")
    }

    private func startWatchdog() {
        stopWatchdog()
        watchdog = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.watchdogTick()
        }
        if let watchdog {
            RunLoop.main.add(watchdog, forMode: .common)
        }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func watchdogTick() {
        guard isActive, !releasingForHibernate else { return }
        if lowBatteryHibernateStarted {
            if !PowerStateMonitor.batterySnapshot().onBattery {
                NSLog("Hibernate Control: AC power restored, cancelling low-battery hibernate")
                HibernateRunner.cancelPending()
                HibernateProgressController.shared.cancel()
                lowBatteryHibernateStarted = false
                enable(persist: true)
            }
            return
        }
        if caffeinateProcess?.isRunning != true {
            NSLog("Hibernate Control: caffeinate died, restarting")
            startCaffeinate()
        }
        if !PowerStateMonitor.isSleepDisabled() {
            NSLog("Hibernate Control: SleepDisabled cleared unexpectedly, restoring")
            PowerSettingsRunner.setSleepDisabled(true, completion: nil)
        }
        checkLowBatteryHibernate()
    }

    private func checkLowBatteryHibernate() {
        guard isActive, !releasingForHibernate, !lowBatteryHibernateStarted else { return }
        let battery = PowerStateMonitor.batterySnapshot()
        guard battery.onBattery, let percent = battery.percent, percent <= Self.lowBatteryHibernatePercent else {
            return
        }

        lowBatteryHibernateStarted = true
        statusText = "Battery at \(percent)% — hibernating to preserve memory"
        SettingsModel.shared.refreshSessionButtons()
        NSLog("Hibernate Control: battery at \(percent)% on battery power, hibernating to preserve memory")
        SessionActions.hibernate(force: true)
    }
}

enum PowerStateMonitor {
    static func pmsetOutput(_ arguments: [String]) -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            return String(data: data, encoding: .utf8) ?? ""
        } catch {
            return ""
        }
    }

    static func isSleepDisabled() -> Bool {
        let output = pmsetOutput(["-g"])
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("SleepDisabled") {
                return trimmed.split(whereSeparator: { $0.isWhitespace }).last == "1"
            }
        }
        return false
    }

    static func currentHibernateMode() -> Int? {
        let output = pmsetOutput(["-g"])
        for line in output.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("hibernatemode") {
                return Int(trimmed.split(whereSeparator: { $0.isWhitespace }).last ?? "")
            }
        }
        return nil
    }

    static func hasCaffeinateAssertion() -> Bool {
        let output = pmsetOutput(["-g", "assertions"])
        return output.localizedCaseInsensitiveContains("caffeinate")
            || output.contains("Hibernate Control keep-awake")
    }

    static func bootTime() -> Int {
        var boottime = timeval()
        var size = MemoryLayout<timeval>.stride
        let result = sysctlbyname("kern.boottime", &boottime, &size, nil, 0)
        guard result == 0 else { return 0 }
        return Int(boottime.tv_sec)
    }

    struct BatterySnapshot {
        var onBattery: Bool
        var percent: Int?
    }

    static func batterySnapshot() -> BatterySnapshot {
        if let snapshot = iokitBatterySnapshot() {
            return snapshot
        }
        return pmsetBatterySnapshot()
    }

    private static func iokitBatterySnapshot() -> BatterySnapshot? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return nil }

        var onBattery = false
        if let providing = IOPSGetProvidingPowerSourceType(info)?.takeRetainedValue() {
            onBattery = (providing as NSString) as String == (kIOPSBatteryPowerValue as NSString) as String
        }

        var percent: Int?
        if let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in list {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                    continue
                }
                let type = description[kIOPSTypeKey] as? String
                guard type == (kIOPSInternalBatteryType as NSString) as String else { continue }
                if let current = description[kIOPSCurrentCapacityKey] as? Int,
                   let max = description[kIOPSMaxCapacityKey] as? Int,
                   max > 0 {
                    percent = Int((Double(current) / Double(max) * 100.0).rounded())
                }
                if let state = description[kIOPSPowerSourceStateKey] as? String {
                    onBattery = state == (kIOPSBatteryPowerValue as NSString) as String
                }
            }
        }

        if percent == nil {
            return nil
        }
        return BatterySnapshot(onBattery: onBattery, percent: percent)
    }

    private static func pmsetBatterySnapshot() -> BatterySnapshot {
        let output = pmsetOutput(["-g", "batt"])
        let onBattery = output.localizedCaseInsensitiveContains("Battery Power")
        var percent: Int?
        if let match = output.range(of: #"(\d+)%"#, options: .regularExpression) {
            percent = Int(output[match].dropLast())
        }
        return BatterySnapshot(onBattery: onBattery, percent: percent)
    }
}
