//
//  ADBWatcher.swift
//  airsync-mac
//
//  Follows adb's own list of devices while the phone is connected to AirSync, so AirSync knows when wireless
//  debugging is really gone and connects again by itself. adb sends the list whenever it changes.
//
//  The list has been seen to stop coming in after a change of network, so adb is always asked again before anything is
//  called gone.
//

import Combine
import Foundation
import Network

@MainActor
final class ADBWatcher {
    static let shared = ADBWatcher()

    private let app = AppState.shared
    private var observers: Set<AnyCancellable> = []
    private var connection: NWConnection?
    private var hasAnswered = false
    /// Each device's state by serial, or null before adb has said.
    private var devices: [String: String]?
    private var checkTask: Task<Void, Never>?
    private var listenTask: Task<Void, Never>?
    private var attempts = 0
    /// It was already connected again while adb had another connection to the phone.
    private var hasReplaced = false
    private let network = NWPathMonitor()
    private var networkTask: Task<Void, Never>?
    /// The user disconnected it, so it stays that way until something connects it again.
    private var isPaused = false

    /// The user may start two things at once.
    private var useCheck: Task<Bool, Never>?

    /// Seconds to wait before each attempt. After that, only a change starts over.
    private let delays: [Double] = [2, 5, 15, 30, 60, 120]

    func start() {
        network.pathUpdateHandler = { [weak self] _ in
            Task { @MainActor in self?.networkChanged() }
        }
        network.start(queue: .main)
        app.$device.map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restart() }
            .store(in: &observers)
        // Wi-Fi came back, or the address changed.
        app.$device.map { $0?.isBLE == false ? $0?.ipAddress : nil }
            .merge(with: DiscoveryManager.shared.$availableWifiDeviceForCurrentBLE.map { Self.wifiIP(of: $0) })
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] ip in
                guard let self, ip != nil, !self.app.adbConnected else { return }
                self.attempts = 0
                self.check()
            }
            .store(in: &observers)
        app.$adbConnected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] connected in
                guard let self else { return }
                if connected {
                    self.isPaused = false
                    // Connecting can have started adb's server.
                    if self.connection == nil, self.app.device != nil {
                        self.listenTask?.cancel()
                        self.devices = nil
                        self.listen()
                    }
                }
                self.check()
            }
            .store(in: &observers)
        app.$adbEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restart() }
            .store(in: &observers)
    }

    /// The phone's address right now, or nil while it's only reachable over Bluetooth.
    private var phoneIP: String? {
        guard let device = app.device else { return nil }
        return device.isBLE ? Self.wifiIP(of: DiscoveryManager.shared.availableWifiDeviceForCurrentBLE) : device.ipAddress
    }

    private static func wifiIP(of device: DiscoveredDevice?) -> String? {
        device?.ips.first { $0.split(separator: ".").count == 4 }
    }

    func userDisconnected() {
        isPaused = true
        checkTask?.cancel()
    }

    /// Once, when the user starts something that needs adb, as its own checks are far apart. Connects again if the phone
    /// doesn't answer, and returns false if that doesn't work either.
    func checkBeforeUse() async -> Bool {
        if let useCheck { return await useCheck.value }
        let check = Task { await self.reachPhone() }
        useCheck = check
        defer { useCheck = nil }
        return await check.value
    }

    /// Also tries once if adb isn't connected.
    func connectForUse() async -> Bool {
        if !app.adbConnected {
            guard let ip = phoneIP ?? app.device?.ipAddress else { return false }
            if !app.adbConnecting { ADBConnector.connectToADB(ip: ip, quiet: true) }
            // It only says that it's connecting a moment later.
            let start = Date()
            repeat { try? await Task.sleep(for: .milliseconds(300)) } while app.adbConnecting && !app.adbConnected && Date().timeIntervalSince(start) < 8
            return app.adbConnected
        }
        let isReachable = await checkBeforeUse()
        return isReachable && app.adbConnected
    }

    private func reachPhone() async -> Bool {
        // What isn't connected, or is by cable, fails right away by itself.
        guard app.adbConnected, app.adbConnectionMode != .wired, !app.adbConnectedIP.isEmpty else { return true }
        if app.wiredAdbEnabled {
            let wired = await withCheckedContinuation { continuation in
                ADBConnector.getWiredDevices { continuation.resume(returning: $0) }
            }
            guard wired.isEmpty else { return true }
        }
        if await ADBConnector.checkConnection(serial) { return true }

        print("[adb-watcher] \(serial) didn't answer, connecting again")
        ADBConnector.connectToADB(ip: phoneIP ?? app.adbConnectedIP, quiet: true)
        let start = Date()
        repeat { try? await Task.sleep(for: .milliseconds(100)) } while app.adbConnecting && Date().timeIntervalSince(start) < 5
        if app.adbConnecting { app.adbConnected = false }
        return app.adbConnected
    }

    /// What was listed before may not be true anymore.
    private func networkChanged() {
        networkTask?.cancel()
        networkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self, self.isWatched, self.devices != nil else { return }
            await self.compare()
        }
    }

    private func restart() {
        attempts = 0
        hasReplaced = false
        isPaused = false
        checkTask?.cancel()
        listenTask?.cancel()
        connection?.cancel()
        connection = nil
        devices = nil
        guard app.device != nil else { return }
        listen()
        check()
    }

    // MARK: - State

    private var serial: String { "\(app.adbConnectedIP):\(app.adbPort)" }

    private var isWatched: Bool { app.device != nil && app.adbConnectionMode != .wired && !isPaused }

    private func check() {
        checkTask?.cancel()
        guard isWatched else { return }
        if app.adbConnected {
            guard let devices else { return }
            if devices[serial] == "device" {
                attempts = 0
                hasReplaced = false
                return
            }
            // It can drop out for a moment, or be so new that adb hasn't listed it yet.
            checkTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.isWatched, self.app.adbConnected,
                      self.devices?[self.serial] != "device" else { return }
                await self.confirmLost()
            }
        } else if app.adbEnabled, app.isPlus, attempts < delays.count, phoneIP != nil {
            let delay = delays[attempts]
            checkTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.isWatched, !self.app.adbConnected, let ip = self.phoneIP else { return }
                self.attempts += 1
                if !self.app.adbConnecting { ADBConnector.connectToADB(ip: ip, quiet: true) }
                self.check()
            }
        }
    }

    /// Asks adb itself, as the list it sends may have stopped coming in.
    private func confirmLost() async {
        let serial = serial
        let now = await compare()
        guard !Task.isCancelled, isWatched, app.adbConnected, serial == self.serial, now[serial] != "device" else { return }
        guard !app.adbConnecting else {
            checkLater()
            return
        }
        // adb also connects to phones by their announced name. Connecting finds the phone's current port through that.
        if !hasReplaced, let ip = phoneIP,
           now.contains(where: { $0.key.contains("._adb-tls-connect") && $0.value == "device" }) {
            hasReplaced = true
            print("[adb-watcher] \(serial) is \(now[serial] ?? "gone"), but adb has another connection. Connecting again")
            ADBConnector.connectToADB(ip: ip, quiet: true)
            checkLater()
            return
        }
        print("[adb-watcher] adb lost \(serial): \(now[serial] ?? "gone")")
        app.adbConnected = false
    }

    /// Leaves a connection that's being made the time to finish.
    private func checkLater() {
        checkTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { self?.check() }
        }
    }

    /// Adopts adb's own answer, and listens again if the list that was sent isn't the same.
    @discardableResult
    private func compare() async -> [String: String] {
        let before = devices
        let now = await withCheckedContinuation { continuation in
            ADBConnector.listDevices { continuation.resume(returning: $0) }
        }
        // Without an answer, or if a new list came in meanwhile, there's nothing to correct.
        guard let now, let before, before == devices else { return devices ?? [:] }
        guard now != before else { return now }
        print("[adb-watcher] The list was out of date (\(Self.summary(before))), it's really \(Self.summary(now)). Listening again")
        connection?.cancel()
        connection = nil
        listenTask?.cancel()
        listen()
        adopt(now)
        return now
    }

    private static func summary(_ devices: [String: String]) -> String {
        devices.isEmpty ? "empty" : devices.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", ")
    }

    // MARK: - adb's list

    private func listen() {
        let connection = NWConnection(host: "127.0.0.1", port: 5037, using: .tcp)
        self.connection = connection
        hasAnswered = false
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .waiting, .failed: Task { @MainActor in self?.listenLater(connection) }
            default: break
            }
        }
        connection.start(queue: .main)
        let request = "host:track-devices"
        connection.send(content: Data((String(format: "%04x", request.utf8.count) + request).utf8), completion: .contentProcessed { _ in })
        receive(4, from: connection) { [weak self] answer in
            guard let self, answer == "OKAY" else {
                self?.listenLater(connection)
                return
            }
            self.hasAnswered = true
            self.receiveList(from: connection)
        }
    }

    private func receiveList(from connection: NWConnection) {
        receive(4, from: connection) { [weak self] header in
            guard let self, let length = Int(header, radix: 16) else { return }
            guard length > 0 else {
                self.update("")
                self.receiveList(from: connection)
                return
            }
            self.receive(length, from: connection) { [weak self] list in
                self?.update(list)
                self?.receiveList(from: connection)
            }
        }
    }

    private func receive(_ length: Int, from connection: NWConnection, then: @escaping @MainActor (String) -> Void) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, _ in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let data, data.count == length { then(String(decoding: data, as: UTF8.self)) } else { self.listenLater(connection) }
            }
        }
    }

    private func update(_ list: String) {
        var next: [String: String] = [:]
        for line in list.split(separator: "\n") {
            let parts = line.split(separator: "\t")
            if parts.count == 2 { next[String(parts[0])] = String(parts[1]) }
        }
        adopt(next)
    }

    private func adopt(_ next: [String: String]) {
        // A device that just came up is worth a new try.
        if next.contains(where: { $0.value == "device" && devices?[$0.key] != "device" }) { attempts = 0 }
        devices = next
        check()
    }

    /// adb's server stopped, maybe only to start again. If it didn't answer at all, it isn't running, and connecting
    /// to the phone starts it.
    private func listenLater(_ old: NWConnection) {
        guard connection === old else { return }
        old.cancel()
        connection = nil
        devices = hasAnswered ? nil : [:]
        check()
        listenTask?.cancel()
        let delay: Double = hasAnswered ? 1 : 5
        listenTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.connection == nil, self.app.device != nil else { return }
            self.listen()
        }
    }
}
