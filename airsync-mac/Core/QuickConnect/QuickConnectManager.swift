//
//  QuickConnectManager.swift
//  airsync-mac
//
//  Created by Sameera Sandakelum on 2025-09-30.
//

import Foundation
import Combine

/// Manages quick reconnection functionality for previously connected devices
class QuickConnectManager: ObservableObject {
    static let shared = QuickConnectManager()
    
    // Android wake-up ports
    private static let ANDROID_HTTP_WAKEUP_PORT = 8888
    private static let ANDROID_UDP_WAKEUP_PORT = 8889
    
    // Storage key for device history
    private static let DEVICE_HISTORY_KEY = "deviceHistory"
    
    /// Where the phone that connected last is kept, for networks it hasn't been used on.
    private static let LAST_DEVICE_KEY = "last"

    // Store last connected devices per network (key: subnet such as "192.168.1", value: Device)
    @Published var lastConnectedDevices: [String: Device] = [:]
    
    // Track which device is currently being connected to 
    @Published var connectingDeviceID: String? = nil
    
    private init() {
        loadDeviceHistoryFromDisk()
    }
    
    // MARK: - Public Interface
    
    /// Gets the last connected device for the current network, or the last one on any network.
    /// Its address may be from that other network.
    func getLastConnectedDevice() -> Device? {
        return deviceForCurrentNetwork() ?? lastConnectedDevices[Self.LAST_DEVICE_KEY]
    }

    private func deviceForCurrentNetwork() -> Device? {
        return currentNetworks().lazy.compactMap { self.lastConnectedDevices[$0] }.first
    }
    
    /// Saves a device as the last connected for the current network
    func saveLastConnectedDevice(_ device: Device) {
        let networks = currentNetworks()
        
        DispatchQueue.main.async {
            for key in networks + [Self.LAST_DEVICE_KEY] {
                if device.isBLE, let existing = self.lastConnectedDevices[key], !existing.isBLE {
                    print("[quick-connect] Not overwriting existing Wi-Fi device (\(existing.name): \(existing.ipAddress)) with BLE device")
                    continue
                }
                self.lastConnectedDevices[key] = device
            }
            self.saveDeviceHistoryToDisk()
            print("[quick-connect] Saved last connected device for network \(networks.joined(separator: ", ")): \(device.name) (\(device.ipAddress))")
        }
    }
    
    /// Clears the last connected device for the current network
    func clearLastConnectedDevice() {
        let networks = currentNetworks()
        
        DispatchQueue.main.async {
            for key in networks + [Self.LAST_DEVICE_KEY] {
                self.lastConnectedDevices.removeValue(forKey: key)
            }
            self.saveDeviceHistoryToDisk()
        }
        print("[quick-connect] Cleared last connected device for network \(networks.joined(separator: ", "))")
    }
    
    /// Attempts to wake up and reconnect to a specific discovered device
    func connect(to discoveredDevice: DiscoveredDevice) {
        let hasWifiIPs = discoveredDevice.ips.contains { $0 != "Bluetooth LE" && !$0.isEmpty }
        if (discoveredDevice.type == "ble" || discoveredDevice.ips.contains("Bluetooth LE")) && !hasWifiIPs {
            print("[quick-connect] Discovered device is Bluetooth LE, connecting directly via BLE...")
            // Show progress in UI
            DispatchQueue.main.async {
                self.connectingDeviceID = discoveredDevice.id
            }
            
            // Save as last connected device (so we can auto-reconnect later)
            let device = Device(
                name: discoveredDevice.name,
                ipAddress: "Bluetooth LE",
                port: discoveredDevice.port,
                version: "Unknown",
                adbPorts: [],
                deviceId: discoveredDevice.deviceId
            )
            saveLastConnectedDevice(device)
            
            BLECentralManager.shared.connectManually(toUuid: discoveredDevice.deviceId)
            
            // Clear progress after short delay
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                self.connectingDeviceID = nil
            }
            return
        }
        
        // Pick best IP: prefer local (non-100.x) over VPN
        let bestIP = discoveredDevice.ips.first(where: { !$0.hasPrefix("100.") && $0 != "Bluetooth LE" }) ?? discoveredDevice.ips.first(where: { $0 != "Bluetooth LE" }) ?? ""
        
        // Convert DiscoveredDevice to Device model
        let device = Device(
            name: discoveredDevice.name,
            ipAddress: bestIP,
            port: discoveredDevice.port,
            version: "Unknown",
            adbPorts: [],
            deviceId: discoveredDevice.deviceId
        )
        
        saveLastConnectedDevice(device)
        
        print("[quick-connect] Initiating connection to discovered device: \(device.name) at \(device.ipAddress)")
        
        // Show progress in UI
        DispatchQueue.main.async {
            self.connectingDeviceID = discoveredDevice.id
        }
        
        Task {
            await sendWakeUpRequest(to: device)
        }
    }

    /// Attempts to wake up and reconnect to the last connected device
    func wakeUpLastConnectedDevice() {
        guard let lastDevice = getLastConnectedDevice() else {
            print("[quick-connect] No last connected device to wake up")
            return
        }
        
        if lastDevice.ipAddress == "Bluetooth LE" {
            print("[quick-connect] Last connected device is BLE. Initiating BLE reconnection...")
            BLECentralManager.shared.connectManually(toUuid: lastDevice.deviceId)
            return
        }
        
        // Another network can have someone else's device at that address.
        guard deviceForCurrentNetwork() != nil || DiscoveryManager.shared.isIPOnLocalNetwork(lastDevice.ipAddress) else {
            print("[quick-connect] \(lastDevice.name) was last used on another network, waiting for it to be discovered")
            return
        }
        
        print("[quick-connect] Attempting to wake up device: \(lastDevice.name) at \(lastDevice.ipAddress)")
        print("[quick-connect] Will try HTTP port \(Self.ANDROID_HTTP_WAKEUP_PORT), then UDP port \(Self.ANDROID_UDP_WAKEUP_PORT) if needed")
        
        Task {
            await sendWakeUpRequest(to: lastDevice)
        }
    }
    
    /// Refreshes device info for current network (triggers UI updates)
    func refreshDeviceForCurrentNetwork() {
        objectWillChange.send()
        print("[quick-connect] Refreshed device info for current network")
    }
    
    // MARK: - Private Implementation
    
    /// The networks this Mac is on. A VPN only counts when there is nothing else, so turning it on or off doesn't
    /// look like another network.
    private func currentNetworks() -> [String] {
        var adapters = WebSocketServer.shared.getAvailableNetworkAdapters()
        if let selected = AppState.shared.selectedNetworkAdapterName,
           let match = adapters.first(where: { $0.name == selected }) {
            adapters = [match]
        }
        let local = adapters.filter { adapter in !["utun", "ipsec", "ppp"].contains { adapter.name.hasPrefix($0) } }
        let networks = (local.isEmpty ? adapters : local).map { Self.subnet(of: $0.address) }
        return Array(Set(networks)).sorted()
    }

    private static func subnet(of address: String) -> String {
        return address.split(separator: ".").prefix(3).joined(separator: ".")
    }
    
    private func getCurrentMacPort() -> UInt16? {
        return WebSocketServer.shared.localPort
    }
    
    private func saveDeviceHistoryToDisk() {
        if let encoded = try? JSONEncoder().encode(lastConnectedDevices) {
            UserDefaults.standard.set(encoded, forKey: Self.DEVICE_HISTORY_KEY)
        }
    }
    
    private func loadDeviceHistoryFromDisk() {
        guard let data = UserDefaults.standard.data(forKey: Self.DEVICE_HISTORY_KEY),
              let history = try? JSONDecoder().decode([String: Device].self, from: data) else {
            return
        }
        
        self.lastConnectedDevices = Self.migrated(history)
        print("[quick-connect] Loaded device history for \(history.count) networks")
    }
    
    /// Earlier versions used all of the Mac's addresses as the key, in whatever order they came.
    private static func migrated(_ history: [String: Device]) -> [String: Device] {
        var result: [String: Device] = [:]
        for (key, device) in history {
            let addresses = key.split(separator: ",").map(String.init).filter { $0.split(separator: ".").count == 4 }
            guard !addresses.isEmpty else {
                result[key] = device
                continue
            }
            let local = addresses.filter { !$0.hasPrefix("100.") }
            for network in (local.isEmpty ? addresses : local).map(subnet(of:)) {
                // Prefer the entry with the phone's address on the same network.
                if result[network] == nil || subnet(of: device.ipAddress) == network {
                    result[network] = device
                }
            }
        }
        return result
    }

    // MARK: - Wake-up Implementation
    
    private func sendWakeUpRequest(to device: Device) async {
        // Get current connection info to send in wake-up request
        var currentIP = getBestLocalIP(for: device.ipAddress)
        var currentPort = getCurrentMacPort()
        
        if currentIP == nil || currentPort == nil {
            print("[quick-connect] Network info not ready, waiting for WebSocket server...")
            for i in 1...10 {
                try? await Task.sleep(nanoseconds: 200_000_000) // 200ms
                currentIP = getBestLocalIP(for: device.ipAddress)
                currentPort = getCurrentMacPort()
                
                if currentIP != nil && currentPort != nil {
                    print("[quick-connect] Network info obtained after \(i * 200)ms")
                    break
                }
            }
        }
        
        guard let finalIP = currentIP, let finalPort = currentPort else {
            print("[quick-connect] Cannot wake up device - no current connection info available after waiting")
            DispatchQueue.main.async {
                self.connectingDeviceID = nil
            }
            return
        }
        
        let macName = AppState.shared.myDevice?.name ?? "My Mac"
        
        // Create wake-up message with current connection details (no auth key needed)
        let wakeUpMessage = """
        {
            "type": "wakeUpRequest",
            "data": {
                "macIP": "\(finalIP)",
                "macPort": \(finalPort),
                "macName": "\(macName)",
                "isPlus": \(AppState.shared.isPlus)
            }
        }
        """
        
        // Try to send HTTP POST request to the Android device
        await sendHTTPWakeUpRequest(to: device, message: wakeUpMessage)
        
        // Clear progress after short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            self.connectingDeviceID = nil
        }
    }
    
    /// Selects the best local IP to present to the target device
    /// Prioritizes IPs that match the target's subnet/prefix (e.g. Tailscale 100.x)
    private func getBestLocalIP(for targetIP: String) -> String? {
        let adapters = WebSocketServer.shared.getAvailableNetworkAdapters()
        let allIPs = adapters.map { $0.address }
        
        // 1. If user manually selected an adapter, MUST use that
        if let selected = AppState.shared.selectedNetworkAdapterName {
            if let match = adapters.first(where: { $0.name == selected }) {
                return match.address
            }
        }
        
        // 2. If valid target IP, try to match prefix
        if !targetIP.isEmpty {
            // Check for Tailscale (100.x)
            if targetIP.hasPrefix("100.") {
                if let tailscaleIP = allIPs.first(where: { $0.hasPrefix("100.") }) {
                    return tailscaleIP
                }
            }
            
            // Check for other common prefixes (subnet match)
            let parts = targetIP.split(separator: ".")
            if let firstOctet = parts.first {
                let prefix = "\(firstOctet)."
                if let match = allIPs.first(where: { $0.hasPrefix(prefix) }) {
                    return match
                }
            }
        }
        
        // 3. Fallback: Use the first available IP 
        return allIPs.first
    }
    
    private func sendHTTPWakeUpRequest(to device: Device, message: String) async {
        print("[quick-connect] Trying HTTP wake-up to \(device.ipAddress):\(Self.ANDROID_HTTP_WAKEUP_PORT)")
        
        // Construct URL for Android device's HTTP endpoint
        guard let url = URL(string: "http://\(device.ipAddress):\(Self.ANDROID_HTTP_WAKEUP_PORT)/wakeup") else {
            print("[quick-connect] Invalid wake-up URL for device")
            return
        }
        
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = message.data(using: .utf8)
        request.timeoutInterval = 5.0
        
        var success = false
        
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            
            if let httpResponse = response as? HTTPURLResponse {
                if httpResponse.statusCode == 200 {
                    print("[quick-connect] Wake-up request successful - device should reconnect soon")
                    success = true
                } else if httpResponse.statusCode == 502 {
                    print("[quick-connect] Wake-up request failed with 502 (Bad Gateway). Retrying once...")
                    
                    // Small delay before retry
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    
                    if let (_, secondResponse) = try? await URLSession.shared.data(for: request),
                       let secondHttpResponse = secondResponse as? HTTPURLResponse,
                       secondHttpResponse.statusCode == 200 {
                        print("[quick-connect] Wake-up retry successful")
                        success = true
                    } else {
                        print("[quick-connect] Wake-up retry failed")
                    }
                } else {
                    print("[quick-connect] Wake-up request failed with status: \(httpResponse.statusCode)")
                }
            }
        } catch {
            print("[quick-connect] Failed to send wake-up request: \(error)")
        }
        
        if !success {
            // Fallback: Try UDP broadcast
            await sendUDPWakeUpRequest(to: device, message: message)
        }
    }
    
    private func sendUDPWakeUpRequest(to device: Device, message: String) async {
        print("[quick-connect] Trying UDP wake-up to \(device.ipAddress):\(Self.ANDROID_UDP_WAKEUP_PORT) as fallback")
        
        // Simple UDP wake-up attempt (fire and forget)
        let udpMessage = "AIRSYNC_WAKEUP:\(message)"
        
        DispatchQueue.global(qos: .background).async {
            // Create UDP socket and send wake-up message
            let socket = socket(AF_INET, SOCK_DGRAM, 0)
            defer { close(socket) }
            
            guard socket >= 0 else {
                print("[quick-connect] Failed to create UDP socket")
                return
            }
            
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(UInt16(Self.ANDROID_UDP_WAKEUP_PORT).bigEndian)
            inet_aton(device.ipAddress, &addr.sin_addr)
            
            let messageData = udpMessage.data(using: .utf8) ?? Data()
            _ = messageData.withUnsafeBytes { bytes in
                withUnsafePointer(to: addr) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                        return sendto(socket, bytes.bindMemory(to: Int8.self).baseAddress, messageData.count, 0, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }
}
