//
//  ADBWatcher.swift
//  airsync-mac
//
//  Follows adb's own list of devices while the phone is connected to AirSync, so AirSync knows when wireless
//  debugging is really gone and connects again by itself. adb sends the list whenever it changes.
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
    /// The user disconnected it, so it stays that way until something connects it again.
    private var isPaused = false

    /// Seconds to wait before each attempt. After that, only a change starts over.
    private let delays: [Double] = [2, 5, 15, 30, 60, 120]

    func start() {
        app.$device.map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.restart() }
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

    func userDisconnected() {
        isPaused = true
        checkTask?.cancel()
    }

    private func restart() {
        attempts = 0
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
                return
            }
            // It can drop out for a moment, or be so new that adb hasn't listed it yet.
            checkTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.isWatched, self.app.adbConnected,
                      let devices = self.devices, devices[self.serial] != "device" else { return }
                print("[adb-watcher] adb lost \(self.serial): \(devices[self.serial] ?? "gone")")
                self.app.adbConnected = false
            }
        } else if app.adbEnabled, app.isPlus, attempts < delays.count {
            let delay = delays[attempts]
            checkTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self, self.isWatched, !self.app.adbConnected, let ip = self.app.device?.ipAddress else { return }
                self.attempts += 1
                if !self.app.adbConnecting { ADBConnector.connectToADB(ip: ip, quiet: true) }
                self.check()
            }
        }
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
