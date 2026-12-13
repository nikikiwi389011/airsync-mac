//
//  MacAudioTap.swift
//  airsync-mac
//
//  Captures this Mac's sound as 48 kHz, 16-bit stereo. A muted tap keeps the captured apps silent here for as
//  long as it exists, even while nothing reads it. macOS asks for permission the first time it's read.
//

import AVFoundation
import CoreAudio

nonisolated final class MacAudioTap: @unchecked Sendable {
    static let sampleRate = 48_000.0

    let isMuted: Bool
    private let description: CATapDescription
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var ioProc: AudioDeviceIOProcID?
    private let queue = DispatchQueue(label: "com.airsync.audioshare.tap", qos: .userInteractive)
    /// Core Audio skips ahead if its callback takes too long, so the rest happens here.
    private let workQueue = DispatchQueue(label: "com.airsync.audioshare.tap.work", qos: .userInteractive)

    init(excluding excluded: [AudioObjectID], muted: Bool) throws {
        isMuted = muted
        description = CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)
        description.name = "AirSync"
        description.isPrivate = true
        description.muteBehavior = muted ? .muted : .unmuted
        let status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw AudioShareError(step: "Creating the tap", status: status) }
    }

    deinit {
        stopReading()
        AudioHardwareDestroyProcessTap(tap)
    }

    var excluded: [AudioObjectID] {
        get { description.processes }
        set {
            description.processes = newValue
            var address = AudioProperties.address(kAudioTapPropertyDescription)
            var value = description
            let status = withUnsafeMutablePointer(to: &value) {
                AudioObjectSetPropertyData(tap, &address, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
            }
            if status != noErr { print("[audio-share] Couldn't change the captured apps (\(status))") }
        }
    }

    var isReading: Bool { ioProc != nil }

    /// Calls `handler` on a background queue with interleaved left and right samples.
    func startReading(_ handler: @escaping @Sendable (UnsafeBufferPointer<Int16>) -> Void) throws {
        guard ioProc == nil else { return }
        guard var format = AudioProperties.value(tap, kAudioTapPropertyFormat, default: AudioStreamBasicDescription()),
              let input = AVAudioFormat(streamDescription: &format),
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.sampleRate, channels: 2, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output) else {
            throw AudioShareError(step: "Reading the tap's format", status: 0)
        }

        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AirSync Sound",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
        ]
        var status = AudioHardwareCreateAggregateDevice(settings as CFDictionary, &aggregate)
        guard status == noErr else { throw AudioShareError(step: "Creating the capture device", status: status) }

        @Sendable func handle(_ source: AVAudioPCMBuffer) {
            let capacity = AVAudioFrameCount(Double(source.frameLength) * Self.sampleRate / input.sampleRate) + 64
            guard let result = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
            var given = false
            converter.convert(to: result, error: nil) { _, status in
                status.pointee = given ? .noDataNow : .haveData
                defer { given = true }
                return given ? nil : source
            }
            guard result.frameLength > 0, let samples = result.int16ChannelData?[0] else { return }
            handler(UnsafeBufferPointer(start: samples, count: Int(result.frameLength) * 2))
        }
        status = AudioDeviceCreateIOProcIDWithBlock(&ioProc, aggregate, queue) { [workQueue] _, data, _, _, _ in
            guard let shared = AVAudioPCMBuffer(pcmFormat: input, bufferListNoCopy: data), shared.frameLength > 0,
                  let source = shared.copy() as? AVAudioPCMBuffer else { return }
            workQueue.async { handle(source) }
        }
        if status == noErr { status = AudioDeviceStart(aggregate, ioProc) }
        guard status == noErr else {
            stopReading()
            throw AudioShareError(step: "Starting the capture", status: status)
        }
    }

    func stopReading() {
        if let ioProc {
            AudioDeviceStop(aggregate, ioProc)
            AudioDeviceDestroyIOProcID(aggregate, ioProc)
        }
        ioProc = nil
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        aggregate = AudioObjectID(kAudioObjectUnknown)
    }
}
