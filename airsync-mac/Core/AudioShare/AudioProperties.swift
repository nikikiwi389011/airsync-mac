//
//  AudioProperties.swift
//  airsync-mac
//
//  Small helpers for reading and watching Core Audio properties.
//

import CoreAudio
import Foundation

nonisolated struct AudioShareError: Error, CustomStringConvertible {
    let step: String
    let status: OSStatus
    var description: String { "\(step) failed (\(status))" }
}

nonisolated enum AudioProperties {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, default start: T) -> T? {
        var address = address(selector, scope)
        var value = start
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) }
        return status == noErr ? value : nil
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}

/// Calls back on the main queue while it's kept.
nonisolated final class AudioPropertyWatcher {
    private let object: AudioObjectID
    private var address: AudioObjectPropertyAddress
    private let block: AudioObjectPropertyListenerBlock

    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal, changed: @escaping @MainActor () -> Void) {
        self.object = object
        address = AudioProperties.address(selector, scope)
        block = { _, _ in MainActor.assumeIsolated { changed() } }
        AudioObjectAddPropertyListenerBlock(object, &address, .main, block)
    }

    deinit { AudioObjectRemovePropertyListenerBlock(object, &address, .main, block) }
}

/// Where this Mac's sound goes, and which apps are making or recording sound.
@MainActor
final class MacAudioState {
    /// True when sound already goes to headphones connected to this Mac.
    private(set) var hasHeadphones = false
    /// True while another app has sound open, even if it's silent.
    private(set) var isPlaying = false
    /// Never captured: AirSync itself, and apps using the microphone, as sound in a call can't be late.
    private(set) var excluded: [AudioObjectID] = []

    var onChange: (() -> Void)?
    /// The output device changed, which can change the captured format.
    var onDeviceChange: (() -> Void)?

    private var device = AudioObjectID(kAudioObjectUnknown)
    private var systemWatchers: [AudioPropertyWatcher] = []
    private var deviceWatcher: AudioPropertyWatcher?
    private var processWatchers: [AudioObjectID: [AudioPropertyWatcher]] = [:]

    func start() {
        guard systemWatchers.isEmpty else { return }
        systemWatchers = [
            AudioPropertyWatcher(AudioProperties.system, kAudioHardwarePropertyDefaultOutputDevice) { [weak self] in
                self?.updateDevice()
                self?.onDeviceChange?()
            },
            AudioPropertyWatcher(AudioProperties.system, kAudioHardwarePropertyProcessObjectList) { [weak self] in
                self?.updateProcesses()
            },
        ]
        updateDevice()
        updateProcesses()
    }

    func stop() {
        systemWatchers = []
        deviceWatcher = nil
        processWatchers = [:]
        device = AudioObjectID(kAudioObjectUnknown)
    }

    private func updateDevice() {
        let next = AudioProperties.value(AudioProperties.system, kAudioHardwarePropertyDefaultOutputDevice, default: AudioObjectID(0)) ?? 0
        if next != device {
            device = next
            // A headphone jack can be the same device as the speakers, with a different source.
            deviceWatcher = AudioPropertyWatcher(next, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput) { [weak self] in
                self?.updateDevice()
            }
        }
        let transport = AudioProperties.value(next, kAudioDevicePropertyTransportType, default: UInt32(0)) ?? 0
        let source = AudioProperties.value(next, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput, default: UInt32(0)) ?? 0
        hasHeadphones = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE].contains(transport)
            || source == 0x6864_706E // 'hdpn'
        onChange?()
    }

    private func updateProcesses() {
        let processes = AudioProperties.objects(AudioProperties.system, kAudioHardwarePropertyProcessObjectList)
        processWatchers = processWatchers.filter { processes.contains($0.key) }
        for process in processes where processWatchers[process] == nil {
            processWatchers[process] = [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunningInput].map {
                AudioPropertyWatcher(process, $0) { [weak self] in self?.updateRunning() }
            }
        }
        updateRunning()
    }

    private func updateRunning() {
        let me = getpid()
        var skipped: [AudioObjectID] = []
        var playing = false
        for process in processWatchers.keys.sorted() {
            let isMe = AudioProperties.value(process, kAudioProcessPropertyPID, default: pid_t(0)) == me
            let records = AudioProperties.value(process, kAudioProcessPropertyIsRunningInput, default: UInt32(0)) == 1
            if isMe || records {
                skipped.append(process)
            } else if AudioProperties.value(process, kAudioProcessPropertyIsRunningOutput, default: UInt32(0)) == 1 {
                playing = true
            }
        }
        guard skipped != excluded || playing != isPlaying else { return }
        excluded = skipped
        isPlaying = playing
        onChange?()
    }
}
