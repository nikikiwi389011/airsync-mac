//
//  AudioShare.swift
//  airsync-mac
//
//  Plays this Mac's sound through headphones connected to the phone.
//
//  The phone reports its headphones and calls in `audioOutput`. To share, this sends `audioStart`, the phone
//  answers `audioReady` with a port, and the sound goes there. If the headphones or connection go away, the Mac's
//  media is paused and its sound stays muted, so nothing suddenly plays from the speakers.
//

import Combine
import CoreAudio
import Foundation

/// The phone's sound output, as AirSync there reports it.
nonisolated struct PhoneAudio: Decodable, Equatable {
    struct Output: Decodable, Equatable {
        let name: String
        /// The phone's guess, from the kind of device. False for speakers and cars.
        let headphones: Bool
    }

    let output: Output?
    let inCall: Bool
}

nonisolated struct PhoneAudioReady: Decodable {
    let session: String
    let port: Int
}

@MainActor
final class AudioShare: ObservableObject {
    static let shared = AudioShare()

    enum State: Equatable {
        case off
        case starting
        case sharing
        /// The headphones went away, so the Mac is kept quiet until its media stops or the user decides.
        case muted
    }

    @Published private(set) var state = State.off
    @Published private(set) var phone: PhoneAudio?
    @Published private(set) var problem: String?
    /// Stopped in the menu. Forgotten when the phone's output changes.
    @Published private(set) var isPaused = false

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "audioShareEnabled")
            isPaused = false
            problem = nil
            isEnabled ? mac.start() : mac.stop()
            update()
        }
    }

    /// Phone outputs seen so far, with whether to share to them.
    @Published private(set) var outputs: [String: Bool] {
        didSet { UserDefaults.standard.set(outputs, forKey: "audioShareOutputs") }
    }

    private let mac = MacAudioState()
    private var deviceObserver: AnyCancellable?
    private var tap: MacAudioTap?
    private var sender: AudioSender?
    private var session: Data?
    private var task: Task<Void, Never>?
    private var readingTask: Task<Void, Never>?

    /// Until sound has been captured once, macOS may still be asking for permission, and a muted tap would only
    /// silence the Mac.
    private var captureWorks: Bool {
        get { UserDefaults.standard.bool(forKey: "audioShareCaptureWorks") }
        set { UserDefaults.standard.set(newValue, forKey: "audioShareCaptureWorks") }
    }

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: "audioShareEnabled")
        outputs = UserDefaults.standard.dictionary(forKey: "audioShareOutputs") as? [String: Bool] ?? [:]
        mac.onChange = { [weak self] in self?.update() }
        mac.onDeviceChange = { [weak self] in self?.restartReading() }
    }

    func start() {
        deviceObserver = AppState.shared.$device
            .map { $0 == nil }
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.phoneDisconnected() }
        if isEnabled { mac.start() }
    }

    /// The phone has headphones that this Mac could use.
    var isAvailable: Bool {
        guard isEnabled, let output = phone?.output else { return false }
        return outputs[output.name] ?? output.headphones
    }

    func setOutput(_ name: String, allowed: Bool) {
        outputs[name] = allowed
        update()
    }

    func forgetOutput(_ name: String) {
        outputs[name] = nil
        update()
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        problem = nil
        update()
    }

    /// Stops keeping the Mac quiet.
    func unmute() {
        guard state == .muted else { return }
        stop()
    }

    // MARK: - From the phone

    func setPhone(_ next: PhoneAudio) {
        if next.output != phone?.output {
            isPaused = false
            problem = nil
        }
        phone = next
        if let output = next.output, outputs[output.name] == nil { outputs[output.name] = output.headphones }
        update()
    }

    func phoneReady(_ ready: PhoneAudioReady) {
        guard state == .starting, let session, ready.session == session.base64EncodedString(),
              let device = AppState.shared.device, let key = WebSocketServer.shared.symmetricKey,
              let sender = AudioSender(host: device.ipAddress, port: ready.port, session: session, pairingKey: key) else { return }
        task?.cancel()
        // While muted, the tap was only being checked for silence.
        tap?.stopReading()
        do {
            if tap == nil { tap = try MacAudioTap(excluding: mac.excluded, muted: captureWorks) }
        } catch {
            fail(L("audioShare.problem.capture"), error)
            return
        }
        self.sender = sender
        state = .sharing
        print("[audio-share] Sharing to the phone")
        update()
    }

    private func phoneDisconnected() {
        phone = nil
        problem = nil
        isPaused = false
        update()
    }

    // MARK: - Deciding

    private func update() {
        let wanted = isAvailable && !isPaused && !mac.hasHeadphones && phone?.inCall == false
        switch state {
        case .off, .muted:
            if wanted, problem == nil { requestStart() } else if state == .muted, !isEnabled || mac.hasHeadphones { stop() }
        case .starting, .sharing:
            if !wanted {
                let onPurpose = !isEnabled || isPaused || mac.hasHeadphones
                if onPurpose || state == .starting && tap == nil { stop() } else { mute() }
            }
        }
        if let tap, tap.excluded != mac.excluded { tap.excluded = mac.excluded }
        updateReading()
    }

    private func requestStart() {
        let id = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        session = id
        state = .starting
        WebSocketServer.shared.startAudio(session: id.base64EncodedString())
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.state == .starting else { return }
            self.fail(L("audioShare.problem.phone"), nil)
        }
    }

    /// The headphones, phone or connection went away.
    private func mute() {
        endSession()
        // Nothing was playing, so there's nothing to keep quiet.
        guard mac.isPlaying, tap?.isMuted == true else {
            stop()
            return
        }
        print("[audio-share] Headphones are gone, keeping the Mac quiet")
        state = .muted
        MacInfoSyncManager.shared.pause()
        let meter = SoundMeter()
        try? tap?.startReading { meter.add($0) }
        task?.cancel()
        task = Task { [weak self] in
            // Once nothing has played for a moment, the Mac can have its sound back. Some apps keep sound open
            // without playing anything, so this goes by the sound itself.
            repeat {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, self?.state == .muted else { return }
            } while Date().timeIntervalSince(meter.lastSound) < 3
            self?.stop()
        }
    }

    private func stop() {
        endSession()
        task?.cancel()
        readingTask?.cancel()
        readingTask = nil
        tap = nil
        if state != .off { print("[audio-share] Stopped") }
        state = .off
    }

    private func endSession() {
        if let session { WebSocketServer.shared.stopAudio(session: session.base64EncodedString()) }
        session = nil
        sender = nil
        tap?.stopReading()
    }

    private func fail(_ message: String, _ error: Error?) {
        print("[audio-share] \(message) \(error.map { "\($0)" } ?? "")")
        // Set first, so the next update doesn't try again straight away.
        problem = message
        stop()
    }

    // MARK: - Capturing

    /// Only captures while an app has sound open, as capturing keeps the Mac awake.
    private func updateReading() {
        guard state == .sharing, let tap, let sender else { return }
        if mac.isPlaying {
            readingTask?.cancel()
            readingTask = nil
            guard !tap.isReading else { return }
            do {
                try tap.startReading { sender.add($0) }
                if !tap.isMuted { waitForFirstSound() }
            } catch {
                fail(L("audioShare.problem.capture"), error)
            }
        } else if tap.isReading, readingTask == nil {
            readingTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self else { return }
                self.readingTask = nil
                if !self.mac.isPlaying { self.tap?.stopReading() }
            }
        }
    }

    private func restartReading() {
        guard let tap, tap.isReading else { return }
        tap.stopReading()
        updateReading()
    }

    private func waitForFirstSound() {
        task?.cancel()
        task = Task { [weak self] in
            for second in 0... {
                try? await Task.sleep(for: .seconds(0.25))
                guard !Task.isCancelled, let self, self.state == .sharing, self.tap?.isMuted == false else { return }
                if self.sender?.lastSound != nil {
                    self.captureWorks = true
                    self.problem = nil
                    print("[audio-share] Capturing works")
                    self.tap = nil
                    do { self.tap = try MacAudioTap(excluding: self.mac.excluded, muted: true) } catch {
                        self.fail(L("audioShare.problem.capture"), error)
                        return
                    }
                    self.updateReading()
                    return
                }
                if second == 40 { self.problem = L("audioShare.problem.permission") }
            }
        }
    }
}
