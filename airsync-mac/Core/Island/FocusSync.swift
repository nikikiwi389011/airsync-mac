//
//  FocusSync.swift
//  airsync-mac
//
//  Keeps Do Not Disturb the same on the Mac and the phone.
//
//  macOS doesn't let apps read or change Focus, but Shortcuts can do both:
//  - Two automations tell AirSync when it changes, by opening airsync-island://focus/on and /off.
//  - Two shortcuts, chosen in settings, turn it on and off.
//  The phone's state comes from AirSync there. ADB changes it, because Android only lets an app turn off Do Not
//  Disturb if that app turned it on.
//

import Combine
import Foundation

@MainActor
final class FocusSync: ObservableObject {
    static let shared = FocusSync()
    nonisolated static let urlScheme = "airsync-island"

    @Published var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: "focusSyncEnabled")
            // Start from how things are now, instead of changing a device because of an old state.
            lastSynced = nil
            mac = nil
            if isEnabled { loadShortcuts() }
            reconcile()
        }
    }
    @Published var onShortcut: String { didSet { defaults.set(onShortcut, forKey: "focusSyncOnShortcut") } }
    @Published var offShortcut: String { didSet { defaults.set(offShortcut, forKey: "focusSyncOffShortcut") } }
    @Published private(set) var shortcuts: [String] = []
    /// Why the last shortcut failed, such as a Focus that no longer exists.
    @Published private(set) var problem: String?

    private let defaults = UserDefaults.standard
    /// The Mac's state, which macOS only tells through the automations that syncing needs. Without syncing it's the phone's.
    var isOn: Bool { (isEnabled ? mac ?? phone ?? lastSynced : phone) ?? false }

    private var phone: Bool?
    private var mac: Bool?
    // What both had last. The one that differs from it is the one that changed, even while disconnected.
    private var lastSynced: Bool? { didSet { defaults.set(lastSynced, forKey: "focusSyncLast") } }
    // Set while the phone is being changed, so a status sent just before isn't taken as a new change.
    private var waitingForPhone: Bool?
    private var waitTask: Task<Void, Never>?

    private init() {
        isEnabled = defaults.bool(forKey: "focusSyncEnabled")
        onShortcut = defaults.string(forKey: "focusSyncOnShortcut") ?? ""
        offShortcut = defaults.string(forKey: "focusSyncOffShortcut") ?? ""
        lastSynced = defaults.object(forKey: "focusSyncLast") as? Bool
        mac = lastSynced
    }

    /// Takes the URLs opened by the Shortcuts automations. Returns false for any other URL.
    func handle(_ url: URL) -> Bool {
        guard url.scheme == Self.urlScheme else { return false }
        if url.host == "focus", ["on", "off"].contains(url.lastPathComponent) {
            mac = url.lastPathComponent == "on"
            print("[focus-sync] The Mac says Do Not Disturb is \(url.lastPathComponent)")
            reconcile()
        }
        return true
    }

    /// nil when the phone disconnects.
    func phoneChanged(_ on: Bool?) {
        if let waiting = waitingForPhone, on != nil {
            guard on == waiting else { return }
            stopWaiting()
        }
        phone = on
        reconcile()
    }

    private func reconcile() {
        guard isEnabled, let phone, waitingForPhone == nil else { return }
        guard let last = lastSynced else {
            lastSynced = phone
            return
        }
        if phone != last {
            lastSynced = phone
            if mac != phone { setMac(phone) }
        } else if let mac, mac != last {
            lastSynced = mac
            setPhone(mac)
        }
    }

    private func setPhone(_ on: Bool) {
        waitingForPhone = on
        if let phone = Self.adbTarget() {
            Task.detached {
                _ = Self.run(["-s", phone.serial, "shell", "cmd", "notification", "set_dnd", on ? "priority" : "off"], with: phone.adb)
            }
        }
        waitTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard let self, !Task.isCancelled else { return }
            // The phone didn't change, so leave both as they are.
            print("[focus-sync] The phone didn't change Do Not Disturb")
            self.stopWaiting()
            self.lastSynced = self.phone
            self.mac = self.phone
        }
    }

    /// Looked up once, as finding it runs a program.
    private static var adbPath: String?

    /// nil while ADB isn't connected.
    static func adbTarget() -> (serial: String, adb: String)? {
        let app = AppState.shared
        guard app.adbConnected else { return nil }
        if adbPath == nil { adbPath = ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) }
        guard let adb = adbPath else { return nil }
        if app.adbConnectionMode == .wired { return app.selectedWiredSerial.map { ($0, adb) } }
        let ip = app.adbConnectedIP.isEmpty ? (app.device?.ipAddress ?? "") : app.adbConnectedIP
        return ip.isEmpty ? nil : ("\(ip):\(app.adbPort)", adb)
    }

    private func stopWaiting() {
        waitTask?.cancel()
        waitTask = nil
        waitingForPhone = nil
    }

    private func setMac(_ on: Bool) {
        let name = on ? onShortcut : offShortcut
        guard !name.isEmpty else { return }
        mac = on
        Task.detached {
            let result = Self.run(["run", name])
            await MainActor.run {
                self.problem = result.ok ? nil : "\(name): \(result.output)"
                // It's still as it was, whatever that is.
                if !result.ok { self.mac = nil }
            }
        }
    }

    func loadShortcuts() {
        Task.detached {
            let names = Self.run(["list"]).output.split(separator: "\n").map(String.init).sorted()
            await MainActor.run { self.use(names) }
        }
    }

    private func use(_ names: [String]) {
        shortcuts = names
        func guess(_ state: String) -> String {
            names.first { name in
                let name = name.lowercased()
                return name.hasSuffix(" \(state)") && ["focus", "dnd", "do not disturb"].contains(where: name.contains)
            } ?? ""
        }
        if onShortcut.isEmpty { onShortcut = guess("on") }
        if offShortcut.isEmpty { offShortcut = guess("off") }
    }

    nonisolated private static func run(_ arguments: [String], with executable: String = "/usr/bin/shortcuts") -> (ok: Bool, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (false, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return (process.terminationStatus == 0, output)
    }
}
