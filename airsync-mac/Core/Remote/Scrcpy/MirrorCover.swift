//
//  MirrorCover.swift
//  airsync-mac
//
//  Android doesn't let protected screens be mirrored, such as the passcode's and those of some apps, and a sleeping
//  phone has nothing to show. The mirror is just black then, so this works out why.
//
//  It also looks after the phone's own screen, which can be off meanwhile.
//
//  The picture says whether it's black, AirSync on the phone whether it's asleep, and ADB which app is protected.
//

import AppKit
import Combine
import CoreVideo

/// Someone touched the phone while its screen was off: it asks what to do ("ask"), and then nobody answered ("off") or
/// they chose to see its screen ("show") or to stop mirroring ("end"). The phone locks itself for the last two.
/// Once its screen is on, its Island can turn it off again ("hide") or stop mirroring.
nonisolated struct PhoneMirrorTouch: Decodable {
    let action: String
}

@MainActor
final class MirrorCover: ObservableObject {
    static let shared = MirrorCover()

    enum Reason: Equatable {
        case asleep
        case passcode
        /// An app, by its package name.
        case protected(String)
    }

    @Published private(set) var reason: Reason?
    /// How many characters of the passcode were typed. Only counted: what they are is never kept.
    @Published private(set) var typed = 0
    @Published private(set) var wasWrong = false
    /// The phone's own screen is off, though the phone isn't asleep.
    @Published private(set) var isScreenOff = false

    /// Where typing goes.
    weak var video: NSView?

    private var isMirroring = false
    /// The virtual display keeps going while the phone sleeps.
    private(set) var isDesktop = false
    private var wasConnected = false
    /// The phone was woken from here, so its screen can go off again. Otherwise someone is using it.
    private var wokeHere = false
    /// The screen was turned back on from the phone, rather than from here.
    private var isShownThere = false
    private var sleptWhileOff = false
    private var wakeTask: Task<Void, Never>?
    private var isBlack = false
    private var wasAsleep = false
    /// Mirroring wakes the phone, but it can take a moment to say so.
    private var wasAwake = false
    private var checkTask: Task<Void, Never>?
    private var wrongTask: Task<Void, Never>?
    private var observer: AnyCancellable?

    func start(desktopMode: Bool) {
        stop()
        isMirroring = true
        isDesktop = desktopMode
        wasConnected = IslandStore.shared.phone != nil
        if UserDefaults.standard.turnScreenOff { setScreen(off: true) }
        observer = IslandStore.shared.$phone
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
    }

    func stop() {
        MirrorDropIn.shared.stop()
        isMirroring = false
        isBlack = false
        wasAsleep = false
        wasAwake = false
        wokeHere = false
        wakeTask?.cancel()
        sleptWhileOff = false
        // The server turns it back on.
        if isScreenOff || isShownThere {
            isScreenOff = false
            isShownThere = false
            sendScreen()
        }
        observer = nil
        checkTask?.cancel()
        checkTask = nil
        show(nil)
    }

    func setBlack(_ black: Bool) {
        guard isMirroring, black != isBlack else { return }
        isBlack = black
        update()
    }

    private func update() {
        guard isMirroring else { return }
        checkTask?.cancel()
        checkTask = nil
        let phone = IslandStore.shared.phone
        if phone != nil, !wasConnected, isScreenOff || isShownThere { sendScreen() }
        wasConnected = phone != nil
        if phone?.awake == false {
            wasAsleep = true
            // Waking it also turns on its screen.
            if wasAwake {
                wasAwake = false
                wokeHere = false
                if isScreenOff { sleptWhileOff = true }
                isScreenOff = false
            }
            if !isDesktop { show(.asleep) }
            return
        }
        if phone?.awake == true {
            wasAwake = true
            if sleptWhileOff {
                sleptWhileOff = false
                if !wokeHere { showThere() }
            }
        }
        if wasAsleep, phone?.locked == false {
            wasAsleep = false
            if wokeHere, UserDefaults.standard.turnScreenOff { setScreen(off: true) }
            wokeHere = false
        }
        guard !isDesktop else { return }
        if reason == .asleep { show(nil) }
        guard isBlack else {
            show(nil)
            return
        }
        checkTask = Task { [weak self] in
            // Apps can be black for a moment while they open.
            try? await Task.sleep(for: .milliseconds(250))
            while !Task.isCancelled, let adb = FocusSync.adbTarget() {
                let found = await Self.findReason(serial: adb.serial, adb: adb.adb)
                guard !Task.isCancelled else { return }
                self?.show(found)
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func show(_ next: Reason?) {
        guard reason != next else { return }
        reason = next
        typed = 0
        wasWrong = false
        wrongTask?.cancel()
        if next != nil { focusVideo() }
    }

    /// Nil if it really is something black.
    private nonisolated static func findReason(serial: String, adb: String) async -> Reason? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: adb)
                process.arguments = ["-s", serial, "shell", "dumpsys power | grep mWakefulness=; dumpsys window windows"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice
                process.standardInput = FileHandle.nullDevice
                guard (try? process.run()) != nil else { return continuation.resume(returning: nil) }
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                continuation.resume(returning: parse(output))
            }
        }
    }

    /// Windows are listed from front to back.
    nonisolated static func parse(_ output: String) -> Reason? {
        if output.contains("mWakefulness=Asleep") || output.contains("mWakefulness=Dozing") { return .asleep }
        for window in output.components(separatedBy: "\n  Window #").dropFirst() where window.contains("isVisible=true") {
            let title = window.prefix { $0 != "\n" }
            if title.contains("Bouncer") { return .passcode }
            // Attributes of the window itself come first.
            guard let flags = window.firstMatch(of: /\sfl=([0-9a-f]+)/), let value = Int(flags.1, radix: 16),
                  value & 0x2000 != 0, let package = window.firstMatch(of: /\spackage=(\S+)/) else { continue } // FLAG_SECURE
            // Samsung and others can show the passcode in other windows of the system's.
            if package.1 == "com.android.systemui" { return .passcode }
            return .protected(String(package.1))
        }
        return nil
    }

    // MARK: - Keys

    /// True if the key was only for waking the phone.
    func keyDown(_ event: NSEvent) -> Bool {
        switch reason {
        case .asleep:
            if !event.isARepeat { wake() }
            return true
        case .passcode where !event.isARepeat && event.modifierFlags.isDisjoint(with: [.command, .control]):
            count(event)
        default: break
        }
        return false
    }

    private func count(_ event: NSEvent) {
        switch event.keyCode {
        case 36, 76: // Return, Enter
            guard typed > 0 else { return }
            typed = 0
            wrongTask?.cancel()
            wrongTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let self, self.reason == .passcode else { return }
                self.wasWrong = true
            }
        case 51: typed = max(typed - 1, 0) // Delete
        case 53: typed = 0 // Escape
        default:
            guard let character = event.characters?.unicodeScalars.first, character.value >= 32, character.value < 0xF700 else { return }
            typed += 1
            wasWrong = false
        }
    }

    func focusVideo() {
        guard let video, let window = video.window else { return }
        window.makeFirstResponder(video)
    }

    // MARK: - Buttons

    func wake() {
        wokeHere = true
        press(224)
    }

    func pressedPower() {
        if IslandStore.shared.phone?.awake == false { wokeHere = true }
    }

    /// Samsung's passcode screen ignores Back, so this is the way out.
    func sleep() { press(223) }
    func goBack() { press(4) }
    func goHome() { press(3) }
    func turnOnScreen() { setScreen(off: false) }

    private func setScreen(off: Bool) {
        isScreenOff = off
        isShownThere = false
        ScrcpyControlClient.shared.setScreenPower(!off)
        sendScreen()
    }

    private func showThere() {
        isScreenOff = false
        isShownThere = true
        sendScreen()
    }

    private func sendScreen() { WebSocketServer.shared.sendMirrorScreen(off: isScreenOff, shown: isShownThere) }

    // MARK: - From the phone

    func phoneTouched(_ action: String) {
        guard isMirroring else { return }
        switch action {
        case "ask": ScrcpyControlClient.shared.setScreenPower(true)
        case "off": if isScreenOff { ScrcpyControlClient.shared.setScreenPower(false) }
        case "show":
            wokeHere = false
            wakeTask?.cancel()
            wakeTask = Task { [weak self] in
                // Once it has locked, which takes it a moment.
                for _ in 0..<20 where IslandStore.shared.phone?.awake != false { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .milliseconds(300))
                guard !Task.isCancelled, let self, self.isMirroring else { return }
                self.press(224)
                // Already if it locked.
                if self.isScreenOff { self.showThere() }
            }
        case "hide": setScreen(off: true)
        case "end": AppState.shared.endMirroring()
        default: break
        }
    }

    private func press(_ key: UInt32) {
        ScrcpyControlClient.shared.sendKeyEvent(action: 0, keycode: key)
        ScrcpyControlClient.shared.sendKeyEvent(action: 1, keycode: key)
        focusVideo()
    }

    // MARK: - Picture

    /// Looks at some of the pixels. The status bar can still show above a protected screen.
    nonisolated static func isBlack(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let columns = 24, rows = 48
        var light = 0
        for row in 0..<rows {
            let line = base + (row * 2 + 1) * height / (rows * 2) * stride
            for column in 0..<columns where line[(column * 2 + 1) * width / (columns * 2)] > 24 { // Black is 16.
                light += 1
                if light > columns * rows / 25 { return false }
            }
        }
        return true
    }
}
