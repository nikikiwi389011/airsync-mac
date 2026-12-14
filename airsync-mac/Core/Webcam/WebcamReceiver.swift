//
//  WebcamReceiver.swift
//  airsync-mac
//
//  Gets the phone's video and decodes it. WebcamStream on the phone says how it's sent.
//

import CoreMedia
import CryptoKit
import Foundation
import Network
import VideoToolbox

nonisolated final class WebcamReceiver: @unchecked Sendable {
    private enum Kind { static let config: UInt8 = 1 }
    private static let maxPacket = 8_000_000

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.airsync.webcam", qos: .userInteractive)
    private let key: SymmetricKey
    private let onPicture: (CVPixelBuffer, Int) -> Void
    private let onEnd: () -> Void
    private var number: UInt64 = 0
    private var hasEnded = false
    private var format: CMVideoFormatDescription?
    private var config = Data()
    private var decoder: VTDecompressionSession?

    /// `onPicture` also gets by how many quarter turns to turn it clockwise. `onEnd` isn't called after `stop`.
    init?(host: String, port: Int, session: Data, pairingKey: SymmetricKey, onPicture: @escaping (CVPixelBuffer, Int) -> Void, onEnd: @escaping () -> Void) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port.rawValue > 0 else { return nil }
        let code = HMAC<SHA256>.authenticationCode(for: Data("airsync-webcam".utf8) + session, using: pairingKey)
        key = SymmetricKey(data: Data(code))
        self.onPicture = onPicture
        self.onEnd = onEnd
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        options.connectionTimeout = 10
        options.enableKeepalive = true
        options.keepaliveIdle = 5
        options.keepaliveInterval = 2
        options.keepaliveCount = 3
        let parameters = NWParameters(tls: nil, tcp: options)
        parameters.serviceClass = .interactiveVideo
        connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .waiting: self?.end()
            default: break
            }
        }
        connection.start(queue: queue)
        readLength()
    }

    func stop() {
        queue.async { [self] in
            hasEnded = true
            connection.cancel()
            endDecoder()
        }
    }

    private func end() {
        guard !hasEnded else { return }
        hasEnded = true
        connection.cancel()
        endDecoder()
        onEnd()
    }

    private func endDecoder() {
        if let decoder { VTDecompressionSessionInvalidate(decoder) }
        decoder = nil
    }

    private func readLength() {
        connection.receive(minimumIncompleteLength: 4, maximumLength: 4) { [weak self] data, _, _, _ in
            guard let self, !self.hasEnded else { return }
            guard let data, data.count == 4 else { return self.end() }
            let length = data.reduce(0) { $0 << 8 | Int($1) }
            guard (18...Self.maxPacket).contains(length) else { return self.end() }
            self.readPacket(length)
        }
    }

    private func readPacket(_ length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, _ in
            guard let self, !self.hasEnded else { return }
            let nonce = Data(count: 4) + withUnsafeBytes(of: self.number.bigEndian) { Data($0) }
            self.number += 1
            guard let data, data.count == length, let sealed = try? AES.GCM.SealedBox(combined: nonce + data),
                  let plain = try? AES.GCM.open(sealed, using: self.key), plain.count > 2 else { return self.end() }
            self.take(kind: plain[plain.startIndex], turns: Int(plain[plain.startIndex + 1]) % 4, data: Data(plain.dropFirst(2)))
            self.readLength()
        }
    }

    // MARK: Video

    /// The parts between start codes.
    private static func units(_ data: Data) -> [Data] {
        let bytes = [UInt8](data)
        var starts: [(code: Int, unit: Int)] = []
        var index = 0
        while index + 2 < bytes.count {
            if bytes[index + 2] > 1 { index += 3; continue }
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                starts.append((index > 0 && bytes[index - 1] == 0 ? index - 1 : index, index + 3))
                index += 3
            } else {
                index += 1
            }
        }
        return starts.indices.map { i in
            Data(bytes[starts[i].unit..<(i + 1 < starts.count ? starts[i + 1].code : bytes.count)])
        }.filter { !$0.isEmpty }
    }

    private func take(kind: UInt8, turns: Int, data: Data) {
        if kind == Kind.config {
            if data != config || decoder == nil { startDecoder(data) }
            return
        }
        guard let decoder, let format else { return }
        var sized = Data(capacity: data.count + 8)
        for unit in Self.units(data) {
            withUnsafeBytes(of: UInt32(unit.count).bigEndian) { sized.append(contentsOf: $0) }
            sized.append(unit)
        }
        var block: CMBlockBuffer?
        guard !sized.isEmpty, CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: sized.count, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: sized.count, flags: 0, blockBufferOut: &block
        ) == noErr, let block else { return }
        let copied = sized.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: sized.count) }
        var sample: CMSampleBuffer?
        var size = sized.count
        guard copied == noErr, CMSampleBufferCreateReady(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sample
        ) == noErr, let sample else { return }
        // Done before this returns, so pictures stay in order.
        let status = VTDecompressionSessionDecodeFrame(decoder, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { [onPicture] status, _, image, _, _ in
            if status == noErr, let image { onPicture(image, turns) }
        }
        if status == kVTInvalidSessionErr { startDecoder(config) }
    }

    private func startDecoder(_ data: Data) {
        endDecoder()
        config = data
        // Their type is in the first byte: 32 to 34.
        let sets = Self.units(data).filter { (32...34).contains(($0[0] >> 1) & 0x3F) }.map { $0 as NSData }
        var next: CMVideoFormatDescription?
        let status = CMVideoFormatDescriptionCreateFromHEVCParameterSets(
            allocator: nil, parameterSetCount: sets.count, parameterSetPointers: sets.map { $0.bytes.assumingMemoryBound(to: UInt8.self) },
            parameterSetSizes: sets.map(\.length), nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &next
        )
        withExtendedLifetime(sets) {}
        guard status == noErr, let next else { return print("[webcam] Unreadable video: \(status)") }
        format = next
        let size = CMVideoFormatDescriptionGetDimensions(next)
        print("[webcam] Video is \(size.width)x\(size.height)")
        let wanted = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        ] as CFDictionary
        VTDecompressionSessionCreate(
            allocator: nil, formatDescription: next, decoderSpecification: nil, imageBufferAttributes: wanted, outputCallback: nil,
            decompressionSessionOut: &decoder
        )
    }
}
