//
//  QuickShareManager.swift
//  AirSync
//

import Foundation
import SwiftUI
@preconcurrency import Combine

@MainActor
public class QuickShareManager: NSObject, ObservableObject, MainAppDelegate, ShareExtensionDelegate {
    public static let shared = QuickShareManager()
    @Published public var isEnabled: Bool = UserDefaults.standard.bool(forKey: "quickShareEnabled") {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "quickShareEnabled")
            if isEnabled {
                startService()
            } else {
                stopService()
            }
        }
    }
    
    @Published public var isRunning: Bool = false
    @Published public var discoveredDevices: [RemoteDeviceInfo] = []
    @Published public var transferState: TransferState = .idle
    @Published public var transferProgress: Double = 0
    @Published public var lastPinCode: String?
    @Published public var transferURLs: [URL] = []
    @Published public var autoTargetDeviceName: String?
    
    public enum TransferState: Equatable {
        case idle
        case discovering
        case connecting(String) // deviceID
        case awaitingPin(String, String) // pin, deviceID
        case sending(String) // deviceID
        case receiving(String) // transferID
        case incomingAwaitingConsent(TransferMetadata, RemoteDeviceInfo)
        case finished
        case failed(String)
    }
    
    /// The other device, and what it sends or gets.
    @Published private(set) var peerName = ""
    @Published private(set) var fileLabel = ""
    @Published private(set) var isReceiving = false
    private var isDiscovering = false
    private var reconnection: AnyCancellable?

    /// Choosing a device needs the window.
    var isPicking: Bool { transferState == .discovering && autoTargetDeviceName == nil }

    // Android advertises a fresh endpoint each session and stale mDNS records can linger,
    // so one phone may show up under several endpoint IDs. Newest is last.
    private var endpointsByName: [String: [RemoteDeviceInfo]] = [:]
    private var sendTargetName: String?
    private var triedEndpointIDs: Set<String> = []
    private var autoTargetTask: Task<Void, Never>?
    // Kept across sends: a stale record keeps getting replayed from the mDNS cache until it expires
    private var lastGoodEndpointByName: [String: String] = [:]
    private var unreachableEndpointIDs: Set<String> = []
    
    override private init() {
        super.init()
        NearbyConnectionManager.shared.mainAppDelegate = self
        if isEnabled {
            startService()
        }
    }
    
    public var deviceName: String {
        return UserDefaults.standard.string(forKey: "deviceName") ?? Host.current().localizedName ?? "Mac"
    }
    
    // MARK: - Lifecycle
    
    public func startService() {
        guard !isRunning else { return }
        NearbyConnectionManager.shared.mainAppDelegate = self
        NearbyConnectionManager.shared.becomeVisible()
        isRunning = true
        print("[quickshare] Service started — visible as '\(deviceName)'")
    }
    
    public func stopService() {
        isRunning = false
        // Currently NearbyConnectionManager doesn't have a stopVisibility, 
        // but we can at least stop discovery and incoming handles
        print("[quickshare] Service stopped")
    }
    
    // MARK: - Outbound Discovery
    
    public func startDiscovery(autoTargetName: String? = nil) {
        endDiscovery()
        isDiscovering = true
        isReceiving = false
        peerName = autoTargetName ?? ""
        discoveredDevices.removeAll()
        endpointsByName.removeAll()
        resetSendTarget()
        autoTargetTask?.cancel()
        autoTargetTask = nil
        self.autoTargetDeviceName = autoTargetName
        transferState = .discovering
        NearbyConnectionManager.shared.addShareExtensionDelegate(self)
        NearbyConnectionManager.shared.startDeviceDiscovery()
        
        // Trigger Quick Share mode on any connected AirSync device
        WebSocketServer.shared.sendQuickShareTrigger()
        // Again if the phone only comes back now, as it didn't get that.
        reconnection = IslandStore.shared.$phone
            .map { $0 != nil }
            .removeDuplicates()
            .dropFirst()
            .filter { $0 }
            .sink { _ in WebSocketServer.shared.sendQuickShareTrigger() }
    }
    
    /// Stops whatever is going on.
    func cancel() {
        stopDiscovery()
        transferState = .idle
        AppState.shared.showingQuickShareTransfer = false
    }

    /// Once the connection is done.
    private func reset() {
        endDiscovery()
        transferState = .idle
        AppState.shared.showingQuickShareTransfer = false
    }

    private func endDiscovery() {
        guard isDiscovering else { return }
        isDiscovering = false
        reconnection = nil
        NearbyConnectionManager.shared.stopDeviceDiscovery()
        NearbyConnectionManager.shared.removeShareExtensionDelegate(self)
    }

    /// Unless something else started meanwhile.
    private func close(after seconds: Double) {
        let state = transferState
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, self.transferState == state else { return }
            self.reset()
        }
    }

    private static func describe(_ error: Error) -> String {
        guard case NearbyError.canceled(let reason) = error else { return L("quickshare.card.problem") }
        switch reason {
        case .userRejected: return L("quickshare.card.declined")
        case .notEnoughSpace: return L("quickshare.card.noSpace")
        case .userCanceled, .timedOut: return L("quickshare.card.stopped")
        case .unsupportedType: return L("quickshare.card.problem")
        }
    }

    private static func label(_ names: [String]) -> String {
        names.count == 1 ? names[0] : String(format: L("quickshare.n_files"), names.count)
    }

    public func stopDiscovery() {
        endDiscovery()
        discoveredDevices.removeAll()
        endpointsByName.removeAll()
        resetSendTarget()
        autoTargetTask?.cancel()
        autoTargetTask = nil
        self.autoTargetDeviceName = nil
        
        switch transferState {
        case .discovering, .connecting, .awaitingPin, .sending, .receiving, .incomingAwaitingConsent:
            cancelActiveTransfer()
        default:
            break
        }
    }

    private func removeStagedShareFiles() {
        for url in transferURLs where url.pathComponents.contains("AirSyncShares") {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
    }

    public func cancelActiveTransfer() {
        resetSendTarget()
        removeStagedShareFiles()
        switch transferState {
        case .connecting(let id), .awaitingPin(_, let id), .sending(let id):
            NearbyConnectionManager.shared.cancelOutgoingTransfer(id: id)
            transferState = .idle
            AppState.shared.showingQuickShareTransfer = false
        case .receiving(let id):
            NearbyConnectionManager.shared.cancelIncomingTransfer(id: id)
            transferState = .idle
            AppState.shared.showingQuickShareTransfer = false
        case let .incomingAwaitingConsent(meta, _):
            NearbyConnectionManager.shared.cancelIncomingTransfer(id: meta.id)
            transferState = .idle
            AppState.shared.showingQuickShareTransfer = false
        default:
            transferState = .idle
            AppState.shared.showingQuickShareTransfer = false
        }
    }

    public func sendFiles(urls: [URL], to device: RemoteDeviceInfo) {
        autoTargetTask?.cancel()
        autoTargetTask = nil
        sendTargetName = device.name
        peerName = device.name
        fileLabel = Self.label(urls.map(\.lastPathComponent))
        triedEndpointIDs = []
        transferURLs = urls
        transferProgress = 0
        connect(to: device)
    }

    private func resetSendTarget() {
        sendTargetName = nil
        triedEndpointIDs = []
    }

    /// Endpoints can appear mid-attempt (the phone re-advertises after our trigger), so look them up fresh.
    private func nextUntriedEndpoint() -> RemoteDeviceInfo? {
        guard let name = sendTargetName else { return nil }
        let untried = (endpointsByName[name] ?? []).filter { $0.id.map { !triedEndpointIDs.contains($0) } ?? false }
        return preferredEndpoint(in: untried, named: name) ?? untried.last
    }

    /// The endpoint that last worked, else the newest one not known to be dead.
    private func preferredEndpoint(in endpoints: [RemoteDeviceInfo], named name: String) -> RemoteDeviceInfo? {
        if let good = lastGoodEndpointByName[name], let match = endpoints.first(where: { $0.id == good }) {
            return match
        }
        return endpoints.last { $0.id.map { !unreachableEndpointIDs.contains($0) } ?? false }
    }

    private func bestEndpoint(named name: String) -> RemoteDeviceInfo? {
        let endpoints = endpointsByName[name] ?? []
        return preferredEndpoint(in: endpoints, named: name) ?? endpoints.last
    }

    private func connect(to device: RemoteDeviceInfo) {
        guard let deviceID = device.id else { return }
        triedEndpointIDs.insert(deviceID)
        print("[quickshare] Connecting to '\(device.name)' via endpoint \(deviceID)")
        transferState = .connecting(deviceID)
        NearbyConnectionManager.shared.startOutgoingTransfer(deviceID: deviceID, delegate: self, urls: transferURLs)
    }
    
    public func generateQrCodeKey() -> String {
        return NearbyConnectionManager.shared.generateQrCodeKey()
    }
    
    public func clearQrCodeKey() {
        NearbyConnectionManager.shared.clearQrCodeKey()
    }
    
    // MARK: - MainAppDelegate (Incoming)
    
    public func obtainUserConsent(for transfer: TransferMetadata, from device: RemoteDeviceInfo) {
        isReceiving = true
        peerName = device.name
        fileLabel = transfer.textDescription ?? Self.label(transfer.files.map(\.name))
        transferState = .incomingAwaitingConsent(transfer, device)

        // Auto-accept if enabled and sender matches connected device
        if AppState.shared.autoAcceptQuickShare,
           let connectedDeviceName = AppState.shared.device?.name,
           device.name == connectedDeviceName {
            print("[quickshare] Auto-accepting transfer \(transfer.id) from \(device.name)")
            // Links just open.
            AppState.shared.showingQuickShareTransfer = !transfer.files.isEmpty
            handleUserConsent(transferID: transfer.id, accepted: true)
            return
        }

        AppState.shared.showingQuickShareTransfer = true
        NSSound(named: "Submarine")?.play()
    }
    
    public func incomingTransfer(id: String, didFinishWith error: Error?) {
        switch transferState {
        case .receiving(id) where error != nil || AppState.shared.showingQuickShareTransfer:
            transferState = .failed(error.map(Self.describe) ?? L("quickshare.card.stopped"))
            AppState.shared.showingQuickShareTransfer = true
            close(after: 3)
        case .incomingAwaitingConsent(let transfer, _) where transfer.id == id: reset()
        case .receiving(id): reset()
        default: break
        }
    }
 
    public func transferDidComplete(id: String, urls: [URL]) {
        print("[quickshare] Transfer \(id) completed on disk with urls: \(urls)")
        let sender = peerName
        let isCurrent = transferState == .receiving(id)
        if isCurrent {
            transferProgress = 1
            transferState = .finished
        }
        if AppState.shared.popupSharedImages, !urls.isEmpty {
            // Takes the place of the progress.
            if isCurrent { reset() }
            SharedImagePopupManager.shared.show(fileURLs: urls, from: isCurrent ? sender : nil)
        } else if isCurrent {
            close(after: 2)
        }
    }
    
    public func handleUserConsent(transferID: String, accepted: Bool) {
        NearbyConnectionManager.shared.submitUserConsent(transferID: transferID, accept: accepted)
        guard case .incomingAwaitingConsent(let transfer, _) = transferState, transfer.id == transferID else { return }
        if accepted {
            transferProgress = 0
            transferState = .receiving(transferID)
        } else {
            reset()
        }
    }
    
    public func incomingTransferProgress(id: String, progress: Double) {
        // Not once it was cancelled.
        if transferState == .receiving(id) { transferProgress = progress }
    }
    
    // MARK: - ShareExtensionDelegate (Outgoing)
    
    public func addDevice(device: RemoteDeviceInfo) {
        var endpoints = endpointsByName[device.name] ?? []
        endpoints.removeAll { $0.id == device.id }
        endpoints.append(device)
        endpointsByName[device.name] = endpoints
        showBestEndpoint(named: device.name)

        // Wait briefly so a stale cached record doesn't win over the live one
        if let targetName = autoTargetDeviceName, device.name == targetName, autoTargetTask == nil {
            print("[quickshare] Auto-targeting found device '\(device.name)', starting transfer")
            autoTargetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                // If only known-dead records are visible so far, give the live one a few seconds to show up
                var waited = 0
                while let self, !Task.isCancelled, waited < 16,
                      self.preferredEndpoint(in: self.endpointsByName[targetName] ?? [], named: targetName) == nil {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    waited += 1
                }
                guard let self, !Task.isCancelled, self.transferState == .discovering,
                      let target = self.bestEndpoint(named: targetName) else { return }
                self.autoTargetDeviceName = nil
                self.autoTargetTask = nil
                self.sendFiles(urls: self.transferURLs, to: target)
            }
        }
    }

    public func removeDevice(id: String) {
        guard let name = endpointsByName.first(where: { $0.value.contains { $0.id == id } })?.key else { return }
        endpointsByName[name]?.removeAll { $0.id == id }
        if endpointsByName[name]?.isEmpty == true {
            endpointsByName[name] = nil
        }
        showBestEndpoint(named: name)
    }

    private func showBestEndpoint(named name: String) {
        let index = discoveredDevices.firstIndex { $0.name == name }
        switch (index, bestEndpoint(named: name)) {
        case let (index?, newest?):
            discoveredDevices[index] = newest
        case let (nil, newest?):
            discoveredDevices.append(newest)
        case let (index?, nil):
            discoveredDevices.remove(at: index)
        case (nil, nil):
            break
        }
    }
    
    public func startTransferWithQrCode(device: RemoteDeviceInfo) {
        addDevice(device: device)
    }
    
    public func connectionWasEstablished(pinCode: String) {
        let deviceID = caseDiscoveryID() ?? "unknown"
        if let name = sendTargetName {
            lastGoodEndpointByName[name] = deviceID
            unreachableEndpointIDs.remove(deviceID)
        }
        lastPinCode = pinCode
        transferState = .awaitingPin(pinCode, deviceID)
    }

    private func caseDiscoveryID() -> String? {
        switch transferState {
        case .connecting(let id), .awaitingPin(_, let id), .sending(let id):
            return id
        default:
            return nil
        }
    }
    
    public func connectionFailed(with error: Error) {
        if case .connecting(let failedID) = transferState {
            unreachableEndpointIDs.insert(failedID)
            if let name = sendTargetName, lastGoodEndpointByName[name] == failedID {
                lastGoodEndpointByName[name] = nil
            }
            showBestEndpoint(named: sendTargetName ?? "")
        }
        if case .connecting(let failedID) = transferState, let next = nextUntriedEndpoint() {
            print("[quickshare] Endpoint \(failedID) unreachable, trying \(next.id ?? "?")")
            connect(to: next)
            return
        }
        resetSendTarget()
        // It also fails when it's cancelled here.
        guard transferState != .idle else { return }
        transferState = .failed(Self.describe(error))
        removeStagedShareFiles()
        close(after: 3)
    }
    
    public func transferAccepted() {
        if let id = caseDiscoveryID() {
            transferState = .sending(id)
        }
    }
    
    public func transferProgress(progress: Double) {
        self.transferProgress = progress
    }
    
    public func transferFinished() {
        guard transferState != .idle else { return }
        transferState = .finished
        removeStagedShareFiles()
        close(after: 2)
    }
}
