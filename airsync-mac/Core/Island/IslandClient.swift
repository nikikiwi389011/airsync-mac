//
//  IslandClient.swift
//  airsync-mac
//
//  Reads Island items from Essentials on the phone, over the ADB connection AirSync already has.
//  Essentials listens on a local socket that only ADB can open. `adb forward` links it to a free port here.
//  Messages are JSON, one per line.
//

import Combine
import Foundation
import Network

nonisolated final class IslandClient: @unchecked Sendable {
    static let shared = IslandClient()

    private static let socketName = "essentials_island"
    private static let retryDelays: [Double] = [2, 5, 15, 30, 60]

    private let queue = DispatchQueue(label: "airsync.island")
    private var cancellables = Set<AnyCancellable>()

    // Everything below is only used on `queue`.
    private var wanted = false
    private var serial: String?
    private var adbPath: String?
    private var port: UInt16?
    private var connection: NWConnection?
    private var buffer = Data()
    private var attempt = 0
    // Raised whenever the connection is replaced, so callbacks from an old one are ignored.
    private var generation = 0

    private struct Envelope: Decodable {
        let type: String
        let id: String?
        let png: String?
        let now: Double?
        let items: [IslandItem]?
    }

    private struct TypeOnly: Decodable { let type: String }

    @MainActor
    func start() {
        guard cancellables.isEmpty else { return }
        let app = AppState.shared
        // Wait for both: ADB can stay connected after the phone leaves AirSync.
        Publishers.CombineLatest3(app.$adbConnected, app.$device.map { $0 != nil }, IslandStore.shared.$isEnabled)
            .map { $0 && $1 && $2 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                let serial = on ? Self.currentSerial() : nil
                let adb = on ? ADBConnector.findExecutable(named: "adb", fallbackPaths: ADBConnector.possibleADBPaths) : nil
                self?.queue.async { self?.setWanted(on, serial: serial, adbPath: adb) }
            }
            .store(in: &cancellables)
    }

    func press(_ index: Int, on item: IslandItem) {
        guard item.actions.indices.contains(index) else { return }
        send(["type": "action", "id": item.id, "action": index, "title": item.actions[index]])
    }

    func setLiked(_ liked: Bool, song: PhoneStatus.Song) {
        send(["type": "like", "package": song.package, "title": song.title, "liked": liked])
    }

    func ring(_ on: Bool) {
        send(["type": "ring", "on": on])
    }

    /// "up", "down" or "mute", which also unmutes.
    func changeVolume(_ change: String) {
        send(["type": "volume", "change": change])
    }

    /// Through ADB, because Android only lets an app turn off Do Not Disturb if that app turned it on.
    func setDoNotDisturb(_ on: Bool) {
        queue.async {
            guard let serial = self.serial else { return }
            _ = self.runADB(["-s", serial, "shell", "cmd", "notification", "set_dnd", on ? "priority" : "off"])
        }
    }

    private func send(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(0x0A)
        queue.async { self.connection?.send(content: data, completion: .idempotent) }
    }

    @MainActor
    private static func currentSerial() -> String? {
        let app = AppState.shared
        if app.adbConnectionMode == .wired { return app.selectedWiredSerial }
        let ip = app.adbConnectedIP.isEmpty ? (app.device?.ipAddress ?? "") : app.adbConnectedIP
        return ip.isEmpty ? nil : "\(ip):\(app.adbPort)"
    }

    private func setWanted(_ on: Bool, serial: String?, adbPath: String?) {
        wanted = on
        attempt = 0
        close()
        self.serial = serial
        if let adbPath { self.adbPath = adbPath }
        if on { connect() }
    }

    private func connect() {
        guard wanted, let serial, let port = forward(serial: serial), let nwPort = NWEndpoint.Port(rawValue: port) else {
            retry()
            return
        }
        self.port = port
        let connection = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        self.connection = connection
        let current = generation
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, self.generation == current else { return }
            switch state {
            case .ready: self.receive(connection, generation: current)
            case .failed, .waiting: self.lost()
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(_ connection: NWConnection, generation current: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, done, error in
            guard let self, self.generation == current else { return }
            if let data, !data.isEmpty {
                self.attempt = 0
                self.buffer.append(data)
                self.readLines()
            }
            // ADB accepts the connection even when Essentials isn't listening, then closes it.
            if done || error != nil { self.lost() } else { self.receive(connection, generation: current) }
        }
    }

    private func readLines() {
        while let end = buffer.firstIndex(of: 0x0A) {
            let line = Data(buffer[buffer.startIndex..<end])
            buffer = Data(buffer[buffer.index(after: end)...])
            do {
                switch try JSONDecoder().decode(TypeOnly.self, from: line).type {
                case "status":
                    let status = try JSONDecoder().decode(PhoneStatus.self, from: line)
                    DispatchQueue.main.async { IslandStore.shared.setPhone(status) }
                case "volume":
                    let volume = try JSONDecoder().decode(PhoneVolume.self, from: line)
                    DispatchQueue.main.async { IslandStore.shared.showVolume(volume) }
                default:
                    handle(try JSONDecoder().decode(Envelope.self, from: line))
                }
            } catch {
                print("[island] Unreadable message: \(error)")
            }
        }
    }

    private func handle(_ message: Envelope) {
        switch message.type {
        case "icon":
            guard let id = message.id, let png = message.png.flatMap({ Data(base64Encoded: $0) }) else { return }
            DispatchQueue.main.async { IslandStore.shared.setIcon(id, png: png) }
        case "items":
            let items = message.items ?? []
            let now = message.now ?? Date().timeIntervalSince1970 * 1000
            DispatchQueue.main.async { IslandStore.shared.setItems(items, phoneTime: now) }
        default:
            break
        }
    }

    private func lost() {
        close()
        retry()
    }

    private func close() {
        generation += 1
        connection?.cancel()
        connection = nil
        buffer = Data()
        if let port, let serial = forwardedSerial { _ = runADB(["-s", serial, "forward", "--remove", "tcp:\(port)"]) }
        port = nil
        forwardedSerial = nil
        DispatchQueue.main.async { IslandStore.shared.disconnected() }
    }

    private func retry() {
        guard wanted else { return }
        let delay = Self.retryDelays[min(attempt, Self.retryDelays.count - 1)]
        attempt += 1
        let current = generation
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.wanted, self.generation == current, self.connection == nil else { return }
            self.connect()
        }
    }

    // MARK: - ADB

    private var forwardedSerial: String?

    private func forward(serial: String) -> UInt16? {
        let socket = "localabstract:\(Self.socketName)"
        // Forwards outlive the app, so after a crash the last one is still there. Use it again.
        for line in (runADB(["forward", "--list"]) ?? "").split(separator: "\n") {
            let parts = line.split(separator: " ")
            if parts.count == 3, parts[0] == serial, parts[2] == socket, let port = UInt16(parts[1].dropFirst("tcp:".count)) {
                forwardedSerial = serial
                return port
            }
        }
        let output = runADB(["-s", serial, "forward", "tcp:0", socket])
        guard let port = output.flatMap({ UInt16($0.trimmingCharacters(in: .whitespacesAndNewlines)) }) else { return nil }
        forwardedSerial = serial
        return port
    }

    private func runADB(_ arguments: [String]) -> String? {
        guard let adbPath else { return nil }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: adbPath)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil
    }
}
