//
//  AppWindowModel.swift
//  AirSyncAppWindow
//
//  Asks AirSync to open the Android app on a display of its own, and shows that one's picture.
//

import AppKit
import Combine

@MainActor
final class AppWindowModel: ObservableObject {
    enum State: Equatable {
        case connecting
        case open
        case failed(String)
    }

    @Published private(set) var state = State.connecting
    /// Apps can keep their screens from being mirrored, and then everything is black.
    @Published private(set) var isProtected = false
    /// The picture doesn't have the window's shape yet.
    @Published private(set) var isResizing = false

    enum FileStatus { case opening, failed }
    /// Of files from Open With.
    @Published private(set) var fileStatus: FileStatus?
    private var files: [URL] = []

    let package: String
    private let owner: String
    private let ownerPath: String
    private var link: AppWindowLink?
    private var id = ""
    private var wasHeard = false
    private var size = CGSize.zero
    private var sentSize: (width: Int, height: Int) = (0, 0)
    private var scale: CGFloat = 2
    private var openTask: Task<Void, Never>?
    private var resizeTask: Task<Void, Never>?
    private var blackTask: Task<Void, Never>?
    private var lastBack = Date.distantPast
    private var observer: AnyCancellable?

    private let stream = ScrcpyStreamClient.shared
    private let control = ScrcpyControlClient.shared

    init(package: String, owner: String, ownerPath: String) {
        self.package = package
        self.owner = owner
        self.ownerPath = ownerPath
        link = AppWindowLink(owner: owner, address: String(getpid())) { [weak self] in self?.heard($0, $1) }
        WebSocketServer.shared.send = { [weak self] kind, data in
            guard let self, let json = try? JSONSerialization.data(withJSONObject: data) else { return }
            self.link?.send(kind, to: AppWindowLink.airSync, ["id": self.id, "json": json])
        }
        stream.onPacketReceived = { data, isConfig, _, pts in
            ScrcpyVideoDecoder.shared.decodePacket(data: data, isConfig: isConfig, pts: pts)
        }
        MirrorCover.shared.onBlack = { [weak self] in self?.blackChanged($0) }
        observer = stream.$videoWidth.receive(on: DispatchQueue.main).sink { [weak self] in
            if $0 > 0 { self?.pictureCame() }
        }
    }

    // MARK: - Opening

    /// Also again, after it failed.
    func open() {
        close()
        id = UUID().uuidString
        wasHeard = false
        state = .connecting
        isProtected = false
        let id = id
        openTask = Task { [weak self] in
            await self?.startAirSync()
            // It may still be starting, or connecting to the phone.
            for attempt in 0..<60 {
                guard let self, !Task.isCancelled, self.id == id, self.state == .connecting else { return }
                if !self.wasHeard {
                    if attempt == 20 { return self.fail(L("appWindow.noAirSync")) }
                    self.askToOpen()
                }
                try? await Task.sleep(for: .seconds(1))
            }
            if let self, !Task.isCancelled, self.id == id, self.state == .connecting { self.fail(L("appWindow.unreachable")) }
        }
    }

    private func startAirSync() async {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: owner).isEmpty else { return }
        let last = URL(fileURLWithPath: ownerPath)
        let app = FileManager.default.fileExists(atPath: ownerPath) ? last : NSWorkspace.shared.urlForApplication(withBundleIdentifier: owner)
        guard let app else { return fail(L("appWindow.noAirSync")) }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        _ = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    private func askToOpen() {
        let pixels = pixels
        guard pixels.width > 0 else { return }
        sentSize = pixels
        // One of Android's units is a point then, like text on this Mac.
        let dpi = UserDefaults.standard.string(forKey: "scrcpyDesktopDpi").flatMap(Int.init) ?? Int(160 * scale)
        link?.send("open", to: AppWindowLink.airSync, [
            "id": id, "pid": Int(getpid()), "package": package, "width": pixels.width, "height": pixels.height, "dpi": dpi,
        ])
    }

    private func heard(_ action: String, _ data: [String: Any]) {
        if action == "fileDrag" {
            guard let json = data["json"] as? Data, let message = try? JSONDecoder().decode(PhoneFileDrag.self, from: json) else { return }
            if message.action.hasPrefix("offer") { MirrorDropIn.shared.phoneSaid(message) } else { MirrorDrag.shared.phoneSaid(message) }
            return
        }
        guard data["id"] as? String == id else { return }
        switch action {
        case "heard":
            wasHeard = true
        case "started":
            guard state == .connecting, let port = data["port"] as? Int, let port = UInt16(exactly: port) else { return }
            if let serial = data["serial"] as? String, let adb = data["adb"] as? String { FocusSync.target = (serial, adb) }
            stream.onAccepted = { [weak self] in
                guard let self else { return }
                self.control.connect(port: port)
                self.control.addKeyboard()
                self.control.startApp(self.package)
            }
            stream.connect(port: port)
        case "noKeyboard":
            control.keyboardFailed()
        case "failed":
            fail(data["reason"] as? String ?? L("appWindow.unreachable"))
        case "filesOpened":
            fileStatus = nil
        case "filesFailed":
            fileStatus = .failed
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                if self?.fileStatus == .failed { self?.fileStatus = nil }
            }
        case "ended":
            fail(L("appWindow.ended"))
        default:
            break
        }
    }

    private func pictureCame() {
        guard state == .connecting else { return }
        state = .open
        openTask?.cancel()
        // The window may have changed meanwhile.
        resized(to: size, scale: scale)
        if let video = MirrorCover.shared.video { video.window?.makeFirstResponder(video) }
        sendFiles()
    }

    /// From Open With, or dropped on the Dock icon.
    func openFiles(_ urls: [URL]) {
        files += urls.filter(\.isFileURL)
        if state == .open { sendFiles() } else if case .failed = state { open() }
    }

    private func sendFiles() {
        guard !files.isEmpty else { return }
        fileStatus = .opening
        let paths = files.map(\.path)
        files = []
        let id = id
        Task { [weak self] in
            // The app starts first, or it could come up over the file.
            try? await Task.sleep(for: .seconds(1))
            guard let self, self.id == id else { return }
            self.link?.send("files", to: AppWindowLink.airSync, ["id": id, "paths": paths])
        }
    }

    private func fail(_ reason: String) {
        close()
        state = .failed(reason)
    }

    func close() {
        openTask?.cancel()
        blackTask?.cancel()
        fileStatus = nil
        MirrorDropIn.shared.stop()
        stream.disconnect()
        stream.videoWidth = 0
        stream.videoHeight = 0
        control.disconnect()
        if !id.isEmpty { link?.send("close", to: AppWindowLink.airSync, ["id": id]) }
        id = ""
    }

    // MARK: - The app

    func back() {
        backKey(down: true)
        backKey(down: false)
    }

    func backKey(down: Bool) {
        control.sendKeyEvent(action: down ? 0 : 1, keycode: 4)
        if down { lastBack = Date() }
    }

    /// Going back from an app's first screen leaves it, and there's nothing behind it on its display.
    private func blackChanged(_ black: Bool) {
        blackTask?.cancel()
        isProtected = false
        guard black else { return }
        blackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, !Task.isCancelled, self.state == .open else { return }
            if Date().timeIntervalSince(self.lastBack) < 3 {
                self.lastBack = .distantPast
                self.control.startApp(self.package)
            }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled, self.state == .open { self.isProtected = true }
        }
    }

    // MARK: - Size

    /// Video has to have sizes that can be divided by 8.
    private var pixels: (width: Int, height: Int) {
        (min(4096, Int(size.width * scale)) / 8 * 8, min(4096, Int(size.height * scale)) / 8 * 8)
    }

    func resized(to size: CGSize, scale: CGFloat) {
        self.size = size
        self.scale = scale
        guard state == .open, resizeTask == nil, pixels != sentSize, pixels.width > 0, pixels.height > 0 else { return }
        isResizing = true
        // A few times a second while the window is being resized, as each new size starts a new video.
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard let self else { return }
            let pixels = self.pixels
            self.sentSize = pixels
            self.control.sendResizeDisplay(width: UInt16(pixels.width), height: UInt16(pixels.height))
            try? await Task.sleep(for: .milliseconds(120))
            self.resizeTask = nil
            if self.pixels != self.sentSize { return self.resized(to: self.size, scale: self.scale) }
            try? await Task.sleep(for: .milliseconds(500))
            if self.resizeTask == nil { self.isResizing = false }
        }
    }
}
