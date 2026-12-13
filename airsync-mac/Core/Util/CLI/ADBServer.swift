//
//  ADBServer.swift
//  airsync-mac
//
//  adb's server keeps running after the app that started it quits, but macOS ties its access to the local network to
//  that app. Once the app is gone, every connection fails with "No route to host" until the server is restarted.
//

import AppKit
import Network

enum ADBServer {
    private static let lock = NSLock()
    private static var restartedAt = Date.distantPast

    /// By default, adb checks every second that the phone is still there, which keeps waking it up. The server reads this
    /// when it starts, so it has to be set before the first adb command.
    static func checkPhoneLessOften() {
        setenv("ADB_TCP_KEEPALIVE_INTERVAL", "30", 0)
    }

    /// Stops the server when AirSync quits, if AirSync started it. The next adb command starts one that works.
    static func stopWithApp() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            for pid in servers() where isOurs(pid) { kill(pid, SIGTERM) }
        }
    }

    /// Whether a connection failed only because the server lost its access: this app still reaches the phone.
    static func isCutOff(_ failures: [String], ip: String, port: UInt16, completion: @escaping (Bool) -> Void) {
        guard failures.contains(where: { $0.contains("no route to host") }), mayRestart() else { return completion(false) }
        guard let port = NWEndpoint.Port(rawValue: port) else { return completion(false) }
        let queue = DispatchQueue(label: "com.sameerasw.airsync.adb.reach")
        let connection = NWConnection(host: NWEndpoint.Host(ip), port: port, using: .tcp)
        var isDone = false
        func finish(_ reached: Bool) {
            guard !isDone else { return }
            isDone = true
            connection.cancel()
            if reached { didRestart() }
            completion(reached)
        }
        connection.stateUpdateHandler = { if case .ready = $0 { finish(true) } }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) { finish(false) }
    }

    private static func mayRestart() -> Bool {
        lock.withLock { Date().timeIntervalSince(restartedAt) > 60 }
    }

    private static func didRestart() {
        lock.withLock { restartedAt = Date() }
    }

    private static func servers() -> [pid_t] {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        task.arguments = ["-U", String(getuid()), "-f", "adb .*fork-server server"]
        let pipe = Pipe()
        task.standardOutput = pipe
        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }
    }

    /// The app macOS holds responsible for a process, like in Activity Monitor. There's no public way to ask.
    private static func isOurs(_ pid: pid_t) -> Bool {
        typealias Function = @convention(c) (pid_t) -> pid_t
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return false }
        return unsafeBitCast(symbol, to: Function.self)(pid) == getpid()
    }
}
