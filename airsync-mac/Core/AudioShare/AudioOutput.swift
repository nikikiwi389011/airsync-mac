//
//  AudioOutput.swift
//  airsync-mac
//
//  Audio devices connected to the phone or this Mac, and what the user chose for each one.
//

import Foundation

/// Something connected that plays sound.
nonisolated struct AudioOutput: Decodable, Equatable {
    let name: String
    /// False if there's no telling which device it is, as with anything on a 3.5 mm plug.
    let known: Bool
    /// The Bluetooth address, which is the same on the phone and the Mac. Nil if it has none or it isn't certain.
    var address: String?

    /// A USB adapter has a name, but hides what's plugged into it.
    static func isAdapter(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["3.5", "3,5", "adapter", "adaptor", "jack", "dongle"].contains(where: name.contains)
    }

    /// Finds the address in a Core Audio device id, such as "AA-BB-CC-DD-EE-FF:output".
    static func address(inDeviceID id: String) -> String? {
        let address = id.prefix(17).uppercased().replacingOccurrences(of: "-", with: ":")
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && UInt8($0, radix: 16) != nil }) else { return nil }
        return address
    }
}

nonisolated enum AudioShareChoice: String, Codable, CaseIterable { case always, never, ask }

nonisolated struct RememberedAudioDevice: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var address: String?
    var choice: AudioShareChoice
}

nonisolated extension [RememberedAudioDevice] {
    /// The same address is the same device, whatever its name. Without an address on both sides, the name decides.
    func index(of output: AudioOutput) -> Int? {
        guard output.known else { return nil }
        if let address = output.address, let match = firstIndex(where: { $0.address == address }) { return match }
        return firstIndex { $0.name == output.name && ($0.address == nil || output.address == nil) }
    }

    mutating func remember(_ choice: AudioShareChoice, for output: AudioOutput) {
        guard output.known else { return }
        if let index = index(of: output) {
            self[index].choice = choice
        } else {
            append(RememberedAudioDevice(name: output.name, address: output.address, choice: choice))
        }
        learn(output)
    }

    /// Keeps up with a device that was renamed, or whose address wasn't known before.
    mutating func learn(_ output: AudioOutput) {
        guard let index = index(of: output), let address = output.address else { return }
        if self[index].address != address { self[index].address = address }
        if self[index].name != output.name { self[index].name = output.name }
    }
}
