//
//  AudioShare.swift
//  airsync-mac
//
//  Plays both devices' sound through headphones connected to either one.
//
//  Headphones on the phone: the phone reports them and its calls in `audioOutput`. This sends `audioStart`, the
//  phone answers `audioReady` with a port, and this Mac's sound goes there.
//  Headphones on this Mac: scrcpy brings the phone's sound here. `audioToMac` tells the phone, so it can pause
//  its media if the connection goes away.
//
//  Without headphones, or with some on both devices, there's no telling where sound should go. Then the user can choose a
//  device, which lasts until they unmerge, the phone disconnects or headphones change that.
//
//  While this Mac mirrors the phone's screen, the phone's sound always plays here: merged sound that was
//  stopped is merged again, and otherwise it goes to whatever this Mac's sound plays on.
//
//  Each new audio device is asked about first. However merged sound ends, the other device's media is paused, so
//  nothing suddenly plays from its speakers. Only the sound of mirroring goes back to the phone.
//

import AppKit
import Combine
import CoreAudio
import Foundation

/// The phone's sound, as AirSync there reports it.
nonisolated struct PhoneAudio: Decodable, Equatable {
    let output: AudioOutput?
    let inCall: Bool
    let playing: Bool?
}

nonisolated struct PhoneAudioReady: Decodable {
    let session: String
    let port: Int
}

/// The user answered the question, or pressed Merge or Stop, on the phone.
nonisolated struct PhoneAudioAnswer: Decodable {
    let merge: Bool
    let remember: Bool
    /// What was shown: empty for headphones that can't be told apart.
    let name: String
    let toPhone: Bool
    /// The sound of screen mirroring was stopped, rather than merged sound.
    let mirror: Bool?
    /// Merge into this device, whatever is connected.
    let choose: Bool?
}

/// The phone's volume keys, while its sound plays here.
nonisolated struct PhoneVolumeChange: Decodable {
    let steps: Int
}

/// What the phone shows about merged sound.
nonisolated struct AudioShareStatus: Equatable {
    /// "ask", "playing", "ready", "separate", "choose" or "none"
    var state = "none"
    var name = ""
    var toPhone = false
    var problem = ""
    /// Only the phone's sound plays here, for screen mirroring.
    var mirror = false
    /// AirSync mirrors the phone, so nothing but that and questions should show.
    var hidden = false
    /// Merged without headphones.
    var speakers = false
    /// Headphones on the phone and this Mac, when either can be chosen.
    var phoneOutput = ""
    var macOutput = ""
    var isConnecting = false
    /// Why nothing can be merged.
    var isEnabled = true
    var needsADB = false
}

@MainActor
final class AudioShare: ObservableObject {
    static let shared = AudioShare()

    enum State: Equatable {
        case off
        case starting
        case sharing
        /// Sound no longer goes to the phone, so this Mac is kept quiet until its media stops or the user decides.
        case muted
    }

    enum Direction { case toPhone, toMac }

    /// The headphones that sound can be merged into: only when one device has some, or the user chose a device.
    struct Target: Equatable {
        let output: AudioOutput
        let direction: Direction
        /// Only the phone's sound, on whatever this Mac plays on, while its screen is mirrored.
        var isMirror = false
        var isChosen = false
        var onSpeakers = false

        static let mirror = Target(output: AudioOutput(name: "", known: false), direction: .toMac, isMirror: true)

        var name: String {
            if onSpeakers { return L(direction == .toPhone ? "audioShare.speakers.phone" : "audioShare.speakers.mac") }
            return AudioShare.name(of: output)
        }
        var canRemember: Bool { output.known }
    }

    @Published private(set) var state = State.off
    @Published private(set) var target: Target?
    /// Headphones to ask the user about.
    @Published private(set) var question: Target?
    @Published private(set) var problem: String?

    @Published var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: "audioShareEnabled")
            decision = nil
            problem = nil
            if !isEnabled, state == .muted { stop() }
            isEnabled || isMirroring ? mac.start() : mac.stop()
            update()
        }
    }

    /// Choices count for both directions.
    @Published private(set) var devices: [RememberedAudioDevice] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(devices), forKey: "audioShareDevices") }
    }

    /// The answer for the headphones connected now. Forgotten when they disconnect.
    private var decision: (target: Target, merge: Bool)?
    /// Merged sound was stopped, rather than never merged.
    private var isPaused = false

    /// The device the user chose, and what was connected then.
    private struct Chosen {
        let direction: Direction
        var output: AudioOutput?
        var other: AudioOutput?
        let since = Date()
    }

    private var chosen: Chosen?
    /// This Mac's menu asks which device to use.
    @Published var isChoosing = false
    @Published private(set) var chooseProblem: String?
    /// Connecting ADB first.
    @Published private(set) var isConnecting = false

    /// This Mac shows the phone's screen.
    private(set) var isMirroring = false
    private var isMirroringInApp = false
    private var mirrorWindows = 0
    /// The user stopped the sound while mirroring.
    @Published private(set) var mirrorStopped = false
    /// What's playing here comes out of headphones.
    private var intoHeadphones = false

    @Published private var phone: PhoneAudio?
    private var sentStatus: AudioShareStatus?
    private let mac = MacAudioState()
    private var observers: Set<AnyCancellable> = []
    private var questionTask: Task<Void, Never>?

    /// What's being shared to, while starting or sharing.
    @Published private var active: Target?
    private var task: Task<Void, Never>?

    // To the phone
    private var tap: MacAudioTap?
    private var sender: AudioSender?
    private var session: Data?
    private var readingTask: Task<Void, Never>?
    private var startCheck: Task<Void, Never>?
    private var retries = 0

    // To this Mac
    private let player = PhoneSoundPlayer()
    private var playerStart = Date()
    private var idleTask: Task<Void, Never>?
    /// Checks that the phone answers before merging.
    private var reachTask: Task<Void, Never>?
    /// Ready to play the phone's sound, but it isn't playing anything.
    @Published private(set) var isWaiting = false

    /// Until sound has been captured once, macOS may still be asking for permission, and a muted tap would only
    /// silence the Mac.
    private var captureWorks: Bool {
        get { UserDefaults.standard.bool(forKey: "audioShareCaptureWorks") }
        set { UserDefaults.standard.set(newValue, forKey: "audioShareCaptureWorks") }
    }

    private init() {
        isEnabled = UserDefaults.standard.bool(forKey: "audioShareEnabled")
        let saved = UserDefaults.standard.data(forKey: "audioShareDevices")
        devices = saved.flatMap { try? JSONDecoder().decode([RememberedAudioDevice].self, from: $0) } ?? []
        mac.onChange = { [weak self] in self?.update() }
        mac.onDeviceChange = { [weak self] in self?.restartReading() }
    }

    func start() {
        AppState.shared.$device
            .map { $0 == nil }
            .removeDuplicates()
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.phone = nil
                self?.problem = nil
                self?.update()
            }
            .store(in: &observers)
        AppState.shared.$adbConnected
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                if self?.target?.direction == .toMac { self?.problem = nil }
                self?.chooseProblem = nil
                self?.update()
            }
            .store(in: &observers)
        let app = AppState.shared
        app.$isNativeMirroring.combineLatest(app.$isSidebarMirroring, app.$isNativeDesktopMirroring)
            .map { $0 || $1 || $2 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                self?.isMirroringInApp = on
                self?.mirroringChanged()
                self?.sendStatus()
            }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.player.quit()
                if self.isSharingToPhone, self.mac.isPlaying {
                    // Its sound comes back here once AirSync is gone, so give apps a moment to pause.
                    MacInfoSyncManager.shared.pause()
                    Thread.sleep(forTimeInterval: 0.5)
                }
            }
            .store(in: &observers)
        app.$isMenubarWindowOpen
            .filter { !$0 }
            .sink { [weak self] _ in if self?.isChoosing == true { self?.isChoosing = false } }
            .store(in: &observers)
        PhoneSoundPlayer.stopLeftover()
        objectWillChange
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.sendStatus() }
            .store(in: &observers)
        AudioSharePrompt.shared.start()
        TransferPrompt.shared.start()
        PhonePhotos.shared.start()
        NotificationCards.shared.start()
        if isEnabled { mac.start() }
    }

    /// Sound is merged, or about to be.
    var isMerged: Bool { state != .off && active != nil && active == target }
    /// The phone's sound plays here only because its screen does.
    var isPlayingMirror: Bool { state == .sharing && active?.isMirror == true }

    /// What's playing on the other device, if anything.
    var connection: Target? { isMerged && state == .sharing ? target : isPlayingMirror ? .mirror : nil }

    /// Whether this plays the sound of a scrcpy window, so that it can also be merged meanwhile.
    var playsMirrorSound: Bool { phone != nil && FocusSync.adbTarget() != nil }

    var isSharingToPhone: Bool { state == .sharing && active?.direction == .toPhone }

    /// scrcpy is the only way to get the phone's sound.
    var needsADB: Bool { target?.direction == .toMac && FocusSync.adbTarget() == nil }

    private var isAvailable: Bool { isEnabled && phone != nil && phone?.inCall == false }

    /// Nothing says which device to merge into, so the user has to.
    var canChoose: Bool { isAvailable && (target == nil || target?.isChosen == true && !isMerged) }
    /// Whether a button can merge or unmerge, or at least ask.
    var canToggle: Bool { isAvailable && (canChoose || isMerged || !needsADB) }

    var phoneOutput: String? { phone?.output.map(Self.name) }
    var macOutput: String? { mac.output.map(Self.name) }

    nonisolated static func name(of output: AudioOutput) -> String { output.known ? output.name : L("audioShare.wired") }

    // MARK: - From the user

    func toggle() {
        if canChoose {
            chooseProblem = nil
            isChoosing.toggle()
        } else {
            setMerged(!isMerged)
        }
    }

    /// Merges into this device's headphones, or its speakers if it has none.
    func choose(_ direction: Direction) {
        guard canChoose else { return }
        reachTask?.cancel()
        chooseProblem = nil
        isConnecting = direction == .toMac
        reachTask = Task { [weak self] in
            let isReachable = direction == .toPhone ? true : await ADBWatcher.shared.connectForUse()
            guard !Task.isCancelled, let self else { return }
            self.isConnecting = false
            guard self.canChoose else { return }
            guard isReachable else {
                self.chooseProblem = L("audioShare.choose.needsADB")
                return
            }
            let outputs = (self.phone?.output, self.mac.output)
            self.chosen = direction == .toPhone
                ? Chosen(direction: direction, output: outputs.0, other: outputs.1)
                : Chosen(direction: direction, output: outputs.1, other: outputs.0)
            self.isChoosing = false
            self.mirrorStopped = false
            self.problem = nil
            self.update()
        }
    }

    func answer(merge: Bool, remember: Bool) {
        guard let target = question else { return }
        devices.remember(remember ? (merge ? .always : .never) : .ask, for: target.output)
        question = nil
        setMerged(merge)
    }

    /// For the headphones connected now, whatever is saved for them.
    func setMerged(_ merge: Bool) {
        reachTask?.cancel()
        isConnecting = false
        guard merge, let target, target.direction == .toMac, !isMerged else { return apply(merge) }
        reachTask = Task { [weak self] in
            // If the phone can't be reached, ADB shows as disconnected, which the card explains.
            let isReachable = await ADBWatcher.shared.checkBeforeUse()
            guard !Task.isCancelled, isReachable, let self, self.target == target else { return }
            self.apply(true)
        }
    }

    private func apply(_ merge: Bool) {
        guard let target else { return }
        if target.isChosen, !merge {
            mirrorStopped = isMirroring && isMerged && target.direction == .toMac
            chosen = nil
            // Headphones can have connected since. They were just said no to.
            decision = findTarget().map { ($0, false) }
            isPaused = false
            problem = nil
            update()
            return
        }
        isPaused = !merge && isMerged
        decision = (target, merge)
        // Stopped means it plays on the phone again.
        mirrorStopped = isMirroring && isPaused && target.direction == .toMac
        problem = nil
        update()
    }

    func setChoice(_ choice: AudioShareChoice, for device: RememberedAudioDevice) {
        guard let index = devices.firstIndex(where: { $0.id == device.id }) else { return }
        devices[index].choice = choice
        if let target, devices.index(of: target.output) == index { decision = nil }
        update()
    }

    func forget(_ device: RememberedAudioDevice) {
        devices.removeAll { $0.id == device.id }
        update()
    }

    /// Only for this time the phone's screen is mirrored.
    func setMirrorSound(_ on: Bool) {
        mirrorStopped = !on
        problem = nil
        update()
    }

    /// Stops keeping the Mac quiet.
    func unmute() {
        guard state == .muted else { return }
        stop()
        update()
    }

    // MARK: - Screen mirroring

    /// A scrcpy window opened or closed.
    func mirrorWindow(opened: Bool) {
        mirrorWindows += opened ? 1 : -1
        mirroringChanged()
    }

    private func mirroringChanged() {
        let on = mirrorWindows > 0 || (isMirroringInApp && !UserDefaults.standard.noAudio)
        guard on != isMirroring else { return }
        isMirroring = on
        mirrorStopped = false
        problem = nil
        if on {
            mac.start()
            if isPaused, let target, decision?.target == target {
                decision = (target, true)
                isPaused = false
            }
        } else if !isEnabled {
            mac.stop()
        }
        update()
    }

    // MARK: - From the phone

    func setPhone(_ next: PhoneAudio) {
        phone = next
        update()
        // AirSync may have just started there.
        sentStatus = nil
        sendStatus()
    }

    func phoneAnswered(_ answer: PhoneAudioAnswer) {
        if answer.mirror == true {
            if isPlayingMirror { setMirrorSound(false) }
            return
        }
        if answer.choose == true {
            choose(answer.toPhone ? .toPhone : .toMac)
            return
        }
        guard let target, answer.name == (target.canRemember ? target.name : ""),
              answer.toPhone == (target.direction == .toPhone) else { return }
        if question == target {
            self.answer(merge: answer.merge, remember: answer.remember)
        } else {
            setMerged(answer.merge)
        }
    }

    /// Changes this Mac's volume in the same 16 steps as its own keys.
    func phoneChangedVolume(_ change: PhoneVolumeChange) {
        guard state == .sharing, active?.direction == .toMac else { return }
        let manager = MacRemoteManager.shared
        let step = (Double(manager.getVolume()) / 6.25).rounded() + Double(change.steps)
        manager.setVolume(Int((min(max(step, 0), 16) * 6.25).rounded()))
    }

    private func sendStatus() {
        guard phone != nil else { return }
        var status = AudioShareStatus(isEnabled: isEnabled, needsADB: needsADB)
        if canChoose {
            status.state = "choose"
            status.phoneOutput = phoneOutput ?? ""
            status.macOutput = macOutput ?? ""
            status.problem = chooseProblem ?? problem ?? ""
            status.isConnecting = isConnecting
        } else if let target, isEnabled, phone?.inCall == false, !needsADB, state != .muted {
            status.name = target.canRemember ? target.name : ""
            status.speakers = target.onSpeakers
            status.toPhone = target.direction == .toPhone
            status.problem = problem ?? ""
            status.state = question != nil ? "ask" : !isMerged ? "separate" : isWaiting ? "ready" : "playing"
        }
        if isPlayingMirror, status.state != "ask" {
            status = AudioShareStatus(state: "playing", mirror: true)
        }
        status.hidden = isMirroringInApp
        guard status != sentStatus else { return }
        sentStatus = status
        WebSocketServer.shared.sendAudioStatus(status)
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

    // MARK: - Deciding

    private func update() {
        updateChosen()
        let next = findTarget()
        if next != target {
            target = next
            problem = nil
            if let next {
                var learned = devices
                learned.learn(next.output)
                if learned != devices { devices = learned }
            }
        }
        // While the phone reconnects, there's no telling whether its headphones are still there.
        if phone != nil, let decision, decision.target != target {
            self.decision = nil
            isPaused = false
        }

        let choice = target.flatMap { devices.index(of: $0.output) }.map { devices[$0].choice } ?? .ask
        let merge = decision?.target == target ? decision?.merge : nil
        let canShare = isEnabled && target != nil && phone?.inCall == false && !needsADB
        let wanted = canShare && (target?.isChosen == true || (merge ?? (choice == .always)))

        let canMirror = isMirroring && !mirrorStopped && phone?.inCall == false && FocusSync.adbTarget() != nil
        let goal: Target? = wanted ? target : canMirror ? .mirror : nil

        if state == .starting || state == .sharing, let active {
            if active.direction == .toMac, intoHeadphones, mac.output == nil, goal?.isMirror == true {
                // It would carry on from this Mac's speakers.
                pausePhoneAndStop()
            } else if active.direction == .toMac, goal?.direction == .toMac, mac.output != nil || !intoHeadphones {
                // The same sound, whether it's for mirroring or merged.
                if active != goal { self.active = goal }
                intoHeadphones = mac.output != nil
            } else if active.direction == .toPhone, active.isChosen, let goal, goal.direction == .toPhone, goal.isChosen {
                // Headphones connected to the phone, which plays through them by itself.
                if active != goal { self.active = goal }
            } else if active != goal {
                end()
            }
        }
        if state == .muted, !wanted, mac.output != nil { stop() }
        // While the Mac is kept quiet, its sound only comes back for headphones.
        if let goal, problem == nil, state == .off || (state == .muted && !goal.isMirror) {
            switch goal.direction {
            case .toPhone: startToPhone(goal)
            case .toMac: startToMac(goal)
            }
        }

        // Mirroring already plays the phone's sound here.
        let isAnswered = canMirror && target?.direction == .toMac || target?.isChosen == true
        ask(canShare && merge == nil && choice == .ask && problem == nil && !isAnswered ? target : nil)
        if let tap, tap.excluded != mac.excluded { tap.excluded = mac.excluded }
        updateReading()
        updatePlayer()
        // Not published, but the phone shows its name.
        if canChoose, let sentStatus, sentStatus.macOutput != macOutput ?? "" { objectWillChange.send() }
    }

    /// Ends once headphones disconnect from the chosen device, so nothing carries on from its speakers, or connect to
    /// the other one, which then counts as usual.
    private func updateChosen() {
        guard let last = chosen else { return }
        guard let phone else {
            chosen = nil
            return
        }
        var next = last
        next.output = last.direction == .toPhone ? phone.output : mac.output
        next.other = last.direction == .toPhone ? mac.output : phone.output
        // While this Mac plays the phone's sound, the phone also reports headphones that it wasn't playing through.
        let isSettled = Date().timeIntervalSince(last.since) > 3
        let isGone = last.output != nil && next.output == nil
        let isNew = last.other == nil && next.other != nil
        chosen = isGone || (isNew && isSettled) ? nil : next
    }

    private func findTarget() -> Target? {
        guard let phone else { return nil }
        if let chosen {
            return Target(
                output: chosen.output ?? AudioOutput(name: "", known: false), direction: chosen.direction, isChosen: true,
                onSpeakers: chosen.output == nil
            )
        }
        switch (phone.output, mac.output) {
        case let (output?, nil): return Target(output: output, direction: .toPhone)
        case let (nil, output?): return Target(output: output, direction: .toMac)
        default: return nil
        }
    }

    /// Waits a moment, as headphones can come and go while they connect.
    private func ask(_ next: Target?) {
        guard let next else {
            questionTask?.cancel()
            questionTask = nil
            question = nil
            return
        }
        if question == next || questionTask != nil { return }
        question = nil
        questionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, let self else { return }
            self.questionTask = nil
            self.question = self.target
        }
    }

    private func end() {
        guard let active else { return }
        switch active.direction {
        case .toPhone:
            mac.output != nil || tap == nil ? stop() : mute()
        case .toMac:
            if phone?.output != nil || (active.isMirror && phone?.inCall == false) {
                stop()
            } else if phone?.inCall == true {
                // At once, so the phone can ring. Paused, so its media doesn't carry on from its speaker afterwards.
                stop(pausingPhone: true)
            } else {
                pausePhoneAndStop()
            }
        }
    }

    private func stop(pausingPhone: Bool = false) {
        endSession()
        task?.cancel()
        readingTask?.cancel()
        readingTask = nil
        tap = nil
        idleTask?.cancel()
        idleTask = nil
        isWaiting = false
        player.stop()
        if active?.direction == .toMac { WebSocketServer.shared.setPhoneSoundHere(false, pause: pausingPhone) }
        if state != .off { print("[audio-share] Stopped") }
        active = nil
        state = .off
    }

    private func fail(_ message: String, _ error: Error?) {
        print("[audio-share] \(message) \(error.map { "\($0)" } ?? "")")
        // Set first, so the next update doesn't try again straight away.
        problem = message
        stop()
    }

    // MARK: - Phone to Mac

    private func startToMac(_ target: Target) {
        stop()
        active = target
        state = .sharing
        intoHeadphones = mac.output != nil
        if phone?.playing == false, !isMirroring { wait() }
    }

    /// Only streams while the phone plays something, as scrcpy keeps both devices awake. Mirroring does that anyway.
    private func updatePlayer() {
        guard state == .sharing, active?.direction == .toMac else { return }
        if phone?.playing != false || isMirroring {
            idleTask?.cancel()
            idleTask = nil
            guard !player.isRunning, let adb = FocusSync.adbTarget() else { return }
            do {
                // Mirrored video isn't delayed, so its sound can't be much.
                try player.start(serial: adb.serial, adb: adb.adb, delay: isMirroring ? 100 : 200) { [weak self] output in self?.playerEnded(output) }
            } catch {
                fail(L("audioShare.problem.scrcpy"), error)
                return
            }
            playerStart = Date()
            isWaiting = false
            WebSocketServer.shared.setPhoneSoundHere(true)
            print("[audio-share] Playing the phone's sound here")
        } else if player.isRunning, idleTask == nil {
            // Long enough that a short pause doesn't need a new start.
            idleTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.idleTask = nil
                self.wait()
            }
        }
    }

    private func wait() {
        player.stop()
        isWaiting = true
        WebSocketServer.shared.setPhoneSoundHere(true, waiting: true)
        print("[audio-share] Waiting for the phone to play something")
    }

    /// The phone's sound would carry on from its speaker, so keep both quiet until it has paused.
    private func pausePhoneAndStop() {
        print("[audio-share] No longer merged, pausing the phone")
        player.freeze()
        idleTask?.cancel()
        idleTask = nil
        isWaiting = false
        WebSocketServer.shared.setPhoneSoundHere(false, pause: true)
        active = nil
        state = .starting
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.player.stop()
            self.state = .off
            self.update()
        }
    }

    private func playerEnded(_ output: String) {
        guard active?.direction == .toMac else { return }
        print("[audio-share] scrcpy ended: \(output)")
        let worked = Date().timeIntervalSince(playerStart) > 30
        WebSocketServer.shared.setPhoneSoundHere(false, pause: true)
        fail(L("audioShare.problem.phoneSound"), nil)
        guard worked else { return }
        // It can lose the connection for a moment.
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.state == .off else { return }
            self.problem = nil
            self.update()
        }
    }

    // MARK: - Mac to phone

    private func startToPhone(_ target: Target) {
        checkStart()
        let id = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        session = id
        active = target
        state = .starting
        WebSocketServer.shared.startAudio(session: id.base64EncodedString(), onSpeakers: target.onSpeakers)
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self, self.state == .starting else { return }
            self.fail(L("audioShare.problem.phone"), nil)
        }
    }

    /// Now and then, sharing starts but no sound is captured or sent. Starting again helps.
    private func checkStart() {
        startCheck?.cancel()
        startCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.isSharingToPhone, let sender = self.sender else { return }
            guard self.captureWorks, self.mac.isPlaying, self.tap?.isReading == true, !sender.isWorking else {
                self.retries = 0
                return
            }
            guard self.retries < 3 else { return }
            self.retries += 1
            print("[audio-share] No sound is getting through, starting again")
            self.stop()
            self.update()
        }
    }

    private func endSession() {
        if let session { WebSocketServer.shared.stopAudio(session: session.base64EncodedString()) }
        session = nil
        sender = nil
        tap?.stopReading()
    }

    /// This Mac's sound would carry on from its speakers.
    private func mute() {
        endSession()
        active = nil
        // Nothing was playing, so there's nothing to keep quiet.
        guard mac.isPlaying, tap?.isMuted == true else {
            stop()
            return
        }
        print("[audio-share] No longer merged, keeping the Mac quiet")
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
            } while Date().timeIntervalSince(meter.lastSound) < 2
            self?.stop()
            self?.update()
        }
    }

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
        guard state == .sharing, let tap, tap.isReading else { return }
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
