//
//  AudioSender.swift
//  airsync-mac
//
//  Sends captured sound to the phone over UDP, in encrypted packets of 5 ms. Nothing is sent during silence.
//
//  A packet is its number (8 bytes, big endian), then AES-GCM of a flag byte and the samples. The number is also
//  the nonce, so the key must be new for every stream. Flag 1 marks the last packet before silence.
//
//  Every packet is sent again 30 ms later, as Wi-Fi loses some when it's busy. The phone ignores the ones it has.
//

import CryptoKit
import Foundation
import Network

nonisolated final class AudioSender: @unchecked Sendable {
    private static let samplesPerPacket = 480
    /// How much silence to send before pausing: long enough not to cut off a fading echo.
    private static let silentPacketsBeforePause = 200

    private let connection: NWConnection
    private let key: SymmetricKey
    private var number: UInt64 = 0
    private var pending: [Int16] = []
    private var silentPackets = 200
    /// Sent once so far, oldest first.
    private var repeats: [Data] = []
    private static let packetsBeforeRepeat = 6

    private let lock = NSLock()
    private var soundHeard: Date?
    private var captured = false

    /// When sound was last captured, as silence is also delivered.
    var lastSound: Date? { lock.withLock { soundHeard } }

    /// True once the tap has delivered anything, even silence, and the phone can be reached.
    var isWorking: Bool { lock.withLock { captured } && connection.state == .ready }

    /// A key that only this stream uses, from the pairing key and the stream's random id.
    init?(host: String, port: Int, session: Data, pairingKey: SymmetricKey) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port.rawValue > 0 else { return nil }
        let code = HMAC<SHA256>.authenticationCode(for: Data("airsync-audio".utf8) + session, using: pairingKey)
        key = SymmetricKey(data: Data(code))
        let parameters = NWParameters.udp
        // Ahead of downloads on Wi-Fi.
        parameters.serviceClass = .interactiveVoice
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        connection.start(queue: DispatchQueue(label: "com.airsync.audioshare.send", qos: .userInteractive))
        pending.reserveCapacity(4096)
    }

    deinit { connection.cancel() }

    /// Always called on the tap's queue.
    func add(_ samples: UnsafeBufferPointer<Int16>) {
        lock.withLock { captured = true }
        pending.append(contentsOf: samples)
        var start = 0
        while pending.count - start >= Self.samplesPerPacket {
            send(pending[start..<start + Self.samplesPerPacket])
            start += Self.samplesPerPacket
        }
        pending.removeFirst(start)
    }

    private func send(_ samples: ArraySlice<Int16>) {
        if samples.contains(where: { $0 != 0 }) {
            silentPackets = 0
            lock.withLock { soundHeard = Date() }
        } else {
            guard silentPackets < Self.silentPacketsBeforePause else { return }
            silentPackets += 1
        }
        var plain = Data([silentPackets == Self.silentPacketsBeforePause ? 1 : 0])
        samples.withUnsafeBytes { plain.append(contentsOf: $0) } // Macs and phones are both little endian.
        let header = withUnsafeBytes(of: number.bigEndian) { Data($0) }
        number += 1
        guard let nonce = try? AES.GCM.Nonce(data: Data(count: 4) + header),
              let sealed = try? AES.GCM.seal(plain, using: key, nonce: nonce) else { return }
        let packet = header + sealed.ciphertext + sealed.tag
        connection.send(content: packet, completion: .idempotent)
        repeats.append(packet)
        let isLast = silentPackets == Self.silentPacketsBeforePause
        while repeats.count > (isLast ? 0 : Self.packetsBeforeRepeat) {
            connection.send(content: repeats.removeFirst(), completion: .idempotent)
        }
    }
}

/// Notes when sound was last captured.
nonisolated final class SoundMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var heard = Date()

    var lastSound: Date { lock.withLock { heard } }

    func add(_ samples: UnsafeBufferPointer<Int16>) {
        guard samples.contains(where: { $0 != 0 }) else { return }
        lock.withLock { heard = Date() }
    }
}
