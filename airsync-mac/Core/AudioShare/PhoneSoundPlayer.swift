//
//  PhoneSoundPlayer.swift
//  airsync-mac
//
//  Plays the phone's sound on this Mac with scrcpy, which also silences the phone. Needs ADB.
//

import Foundation

@MainActor
final class PhoneSoundPlayer {
    private static let pidKey = "audioSharePlayerPID"
    private static var scrcpyPath: String?

    private var process: Process?
    private var isQuitting = false

    var isRunning: Bool { process != nil }

    /// Calls `ended` with scrcpy's last words if it stops by itself.
    /// `delay` is how many milliseconds of sound to keep ready for when Wi-Fi is slow.
    func start(serial: String, adb: String, delay: Int, ended: @escaping @MainActor (String) -> Void) throws {
        guard !isQuitting else { throw CancellationError() }
        stop()
        Self.stopLeftover()
        if Self.scrcpyPath == nil {
            Self.scrcpyPath = ADBConnector.findExecutable(named: "scrcpy", fallbackPaths: ADBConnector.possibleScrcpyPaths)
        }
        guard let path = Self.scrcpyPath else { throw CocoaError(.fileNoSuchFile) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--serial=\(serial)", "--no-video", "--no-control", "--no-window", "--require-audio",
                             "--audio-buffer=\(delay)"]
        var environment = ProcessInfo.processInfo.environment
        environment["ADB"] = adb
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.terminationHandler = { [weak self] finished in
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            DispatchQueue.main.async {
                guard let self, self.process === finished else { return }
                self.process = nil
                ended(output.split(separator: "\n").suffix(3).joined(separator: " "))
            }
        }
        try process.run()
        self.process = process
        UserDefaults.standard.set(Int(process.processIdentifier), forKey: Self.pidKey)
    }

    /// Silences it at once, while the phone stays silent too. Follow with `stop()`.
    func freeze() {
        if let process { kill(process.processIdentifier, SIGSTOP) }
    }

    func stop() {
        guard let process else { return }
        self.process = nil
        // Also ends a frozen one. scrcpy's other half on the phone stops when the connection closes.
        kill(process.processIdentifier, SIGKILL)
        UserDefaults.standard.removeObject(forKey: Self.pidKey)
    }

    /// Mirroring ends as well, and the sound would start again after that.
    func quit() {
        isQuitting = true
        stop()
    }

    /// After a crash, the last one would keep playing.
    static func stopLeftover() {
        let pid = pid_t(UserDefaults.standard.integer(forKey: pidKey))
        if pid > 0, processName(pid) == "scrcpy" { kill(pid, SIGKILL) }
    }

    nonisolated static func processName(_ pid: pid_t) -> String {
        var name = [CChar](repeating: 0, count: 256)
        guard proc_name(pid, &name, UInt32(name.count)) > 0 else { return "" }
        return String(cString: name)
    }
}
