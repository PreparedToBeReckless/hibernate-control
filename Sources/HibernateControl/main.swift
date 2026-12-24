import AppKit
import Darwin

enum InstanceLock {
    private static var fileDescriptor: Int32 = -1

    static func acquire() -> Bool {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HibernateControl", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("instance.lock").path
        fileDescriptor = open(path, O_CREAT | O_RDWR, 0o644)
        guard fileDescriptor >= 0 else { return true }
        if flock(fileDescriptor, LOCK_EX | LOCK_NB) != 0 {
            close(fileDescriptor)
            fileDescriptor = -1
            return false
        }
        return true
    }
}

let isLoginLaunch = CommandLine.arguments.contains("--login")
if !InstanceLock.acquire() {
    BackgroundAgentManager.requestShowSettings()
    exit(0)
}

let app = NSApplication.shared
let appDelegate = AppDelegate(loginLaunch: isLoginLaunch)
app.delegate = appDelegate
_ = appDelegate
app.run()