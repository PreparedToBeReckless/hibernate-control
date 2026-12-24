import Foundation

private let serviceName = "com.hibernatecontrol.helper"
private let allowedScriptName = "hibernate.sh"
private let allowedACSleepMinutes: Set<Int> = [0, 10]

final class HelperImplementation: NSObject, HibernateHelperProtocol {
    func executeHibernateScript(at path: String, with reply: @escaping (Bool, String?) -> Void) {
        guard isAllowedHibernateScript(path) else {
            reply(false, "Rejected script path")
            return
        }
        guard FileManager.default.isExecutableFile(atPath: path) else {
            reply(false, "Script is missing or not executable")
            return
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
            reply(true, nil)
        } catch {
            reply(false, error.localizedDescription)
        }
    }

    func setACSleepTimer(minutes: Int, with reply: @escaping (Bool, String?) -> Void) {
        guard allowedACSleepMinutes.contains(minutes) else {
            reply(false, "Unsupported AC sleep value")
            return
        }
        let result = runPmset(["-c", "sleep", String(minutes)])
        reply(result.0, result.1)
    }

    func setSleepDisabled(_ disabled: Bool, with reply: @escaping (Bool, String?) -> Void) {
        let result = runPmset(["-a", "disablesleep", disabled ? "1" : "0"])
        reply(result.0, result.1)
    }

    func restoreNormalSleep(with reply: @escaping (Bool, String?) -> Void) {
        let commands = [
            ["-a", "disablesleep", "0"],
            ["-a", "hibernatemode", "3"],
            ["-b", "hibernatemode", "3"],
            ["-c", "hibernatemode", "3"],
            ["-a", "standby", "1"],
            ["-a", "autopoweroff", "1"],
            ["-a", "powernap", "1"],
            ["-a", "womp", "1"],
        ]
        for command in commands {
            let result = runPmset(command)
            if !result.0 {
                reply(result.0, result.1)
                return
            }
        }
        reply(true, nil)
    }

    private func runPmset(_ arguments: [String]) -> (Bool, String?) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus == 0 {
                return (true, nil)
            }
            return (false, "pmset \(arguments.joined(separator: " ")) failed")
        } catch {
            return (false, error.localizedDescription)
        }
    }

    private func isAllowedHibernateScript(_ path: String) -> Bool {
        let standardized = URL(fileURLWithPath: path).standardized.path
        return standardized.hasSuffix("/HibernateControl/\(allowedScriptName)")
    }
}

final class HelperDelegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        newConnection.exportedInterface = NSXPCInterface(with: HibernateHelperProtocol.self)
        newConnection.exportedObject = HelperImplementation()
        newConnection.resume()
        return true
    }
}

let listener = NSXPCListener(machServiceName: serviceName)
let delegate = HelperDelegate()
listener.delegate = delegate
listener.resume()
RunLoop.main.run()
