import Foundation

enum PowerSettingsRunner {
    private static let logPath = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/HibernateControl/power.log")

    static func setSleepDisabled(_ disabled: Bool, completion: ((Bool) -> Void)?) {
        DispatchQueue.main.async {
            let label = disabled ? "disable system sleep" : "restore system sleep"
            PrivilegedHelperManager.setSleepDisabled(disabled) { success in
                if success {
                    appendLog(label: label, command: "/usr/bin/pmset -a disablesleep \(disabled ? 1 : 0)", success: true)
                    completion?(true)
                    return
                }
                NSLog("Hibernate Control: helper \(label) failed, falling back to admin prompt")
                runAdminCommand(
                    "/usr/bin/pmset -a disablesleep \(disabled ? 1 : 0)",
                    label: label
                ) { success in
                    completion?(success && PowerStateMonitor.isSleepDisabled() == disabled)
                }
            }
        }
    }

    static func restoreNormalSleepAfterWake() {
        PrivilegedHelperManager.restoreNormalSleep { success in
            if success {
                appendLog(label: "restore normal sleep after wake", command: "pmset restore hibernatemode 3", success: true)
                return
            }
            NSLog("Hibernate Control: helper wake restore failed, falling back to admin prompt")
            runAdminCommand(
                "/usr/bin/pmset -a disablesleep 0; /usr/bin/pmset -a hibernatemode 3; /usr/bin/pmset -b hibernatemode 3; /usr/bin/pmset -c hibernatemode 3; /usr/bin/pmset -a standby 1; /usr/bin/pmset -a autopoweroff 1; /usr/bin/pmset -a powernap 1; /usr/bin/pmset -a womp 1",
                label: "restore normal sleep after wake"
            )
        }
    }

    static func setKeepAwakeOnPowerAdapter(_ enabled: Bool) {
        DispatchQueue.main.async {
            let minutes = enabled ? 0 : 10
            let label = enabled ? "enable AC keep-awake" : "restore AC sleep timer"
            PrivilegedHelperManager.setACSleepTimer(minutes: minutes) { success in
                if success {
                    appendLog(label: label, command: "/usr/bin/pmset -c sleep \(minutes)", success: true)
                    return
                }
                NSLog("Hibernate Control: helper \(label) failed, falling back to admin prompt")
                runAdminCommand(
                    enabled ? "/usr/bin/pmset -c sleep 0" : "/usr/bin/pmset -c sleep 10",
                    label: label
                )
            }
        }
    }

    static func openTerminalWithPmsetStatus() {
        do {
            let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("HibernateControl", isDirectory: true)
            try FileManager.default.createDirectory(at: supportDir, withIntermediateDirectories: true)

            let scriptURL = supportDir.appendingPathComponent("pmset-check.command")
            let script = """
            #!/bin/bash
            pmset -g
            echo ""
            echo "--- custom ---"
            pmset -g custom
            echo ""
            echo "--- assertions ---"
            pmset -g assertions
            echo ""
            echo "Done. You can close this window."
            """
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-a", "Terminal", scriptURL.path]
            try process.run()
        } catch {
            NSLog("Hibernate Control: failed to open Terminal for pmset: \(error)")
        }
    }

    private static func appendLog(label: String, command: String, success: Bool) {
        do {
            try FileManager.default.createDirectory(
                at: logPath.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let status = success ? "ok" : "failed"
            let entry = "=== \(Date()) \(label) [\(status)] ===\n\(command)\n"
            if FileManager.default.fileExists(atPath: logPath.path) {
                let handle = try FileHandle(forWritingTo: logPath)
                handle.seekToEndOfFile()
                handle.write(entry.data(using: .utf8) ?? Data())
                try handle.close()
            } else {
                try entry.write(to: logPath, atomically: true, encoding: .utf8)
            }
        } catch {
            NSLog("Hibernate Control: failed to write power log: \(error)")
        }
    }

    private static func runAdminCommand(_ command: String, label: String, completion: ((Bool) -> Void)? = nil) {
        do {
            try FileManager.default.createDirectory(
                at: logPath.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let logged = "echo \"=== $(date) \(label) ===\"; \(command) >> '\(logPath.path)' 2>&1"
            PrivilegedHelperManager.runAdminCommand(logged, label: label) { success in
                if !success {
                    NSLog("Hibernate Control: \(label) admin fallback failed")
                }
                completion?(success)
            }
        } catch {
            NSLog("Hibernate Control: \(label) setup failed: \(error)")
            completion?(false)
        }
    }
}