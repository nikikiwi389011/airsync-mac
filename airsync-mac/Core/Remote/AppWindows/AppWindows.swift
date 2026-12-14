//
//  AppWindows.swift
//  airsync-mac
//
//  Opens Android apps in windows of their own when Native Mirror is on. Each window is a small app (see AppWindowApps)
//  that asks for its Android app here. That one gets a display of its own on the phone, so the phone can stay locked,
//  and its own server, so windows don't get in each other's way, or in the mirror's.
//

import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class AppWindows: ObservableObject {
    static let shared = AppWindows()

    static var isOn: Bool { AppState.shared.useNativeMirroringByDefault && AppState.shared.mirroringPlus }

    private var link: AppWindowLink?
    /// By the window's process.
    @Published private var sessions: [pid_t: AppWindowSession] = [:]
    private var observers: Set<AnyCancellable> = []

    func start() {
        guard link == nil else { return }
        link = AppWindowLink(owner: AppWindowApps.owner, address: AppWindowLink.airSync) { [weak self] in self?.heard($0, $1) }
        let app = AppState.shared
        app.$androidApps.map { _ in () }
            .merge(with: app.$useNativeMirroringByDefault.map { _ in () }, app.$mirroringPlus.map { _ in () })
            .debounce(for: .seconds(2), scheduler: DispatchQueue.main)
            .sink { AppWindowApps.sync() }
            .store(in: &observers)
        // The phone forgets the windows when the connection ends, and stays awake for them otherwise.
        IslandStore.shared.$phone.map { $0 != nil }.removeDuplicates().filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.sessions.values.forEach { $0.sendDisplay() } }
            .store(in: &observers)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sessions.values.forEach { $0.stop(tell: "ended") } }
        }
    }

    /// Brings its window forward if it's open already. False if it can't be opened this way.
    func open(_ package: String) async -> Bool {
        guard Self.isOn, let url = await AppWindowApps.app(for: package) else { return false }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return true
        } catch {
            print("[app-windows] Couldn't open \(url.lastPathComponent): \(error)")
            return false
        }
    }

    var isOpen: Bool { !sessions.isEmpty }

    func closeAll() {
        for pid in sessions.keys { NSRunningApplication(processIdentifier: pid)?.terminate() }
    }

    /// From a notification, when no Mac app was chosen for it.
    func openFromNotification(_ package: String) {
        let app = AppState.shared
        guard Self.isOn, app.device != nil, app.adbConnected, app.androidApps[package] != nil else { return }
        Task { _ = await open(package) }
    }

    /// Any window can be the one that files are dragged in or out of.
    func phoneSaid(_ drag: Any) {
        guard !sessions.isEmpty, let json = try? JSONSerialization.data(withJSONObject: drag) else { return }
        if let drag = drag as? [String: Any], let action = drag["action"] as? String, action.hasPrefix("open") {
            for session in sessions.values { session.phoneSaid(action, drag) }
            return
        }
        for pid in sessions.keys { link?.send("fileDrag", to: String(pid), ["json": json]) }
    }

    private func heard(_ action: String, _ data: [String: Any]) {
        guard let id = data["id"] as? String else { return }
        switch action {
        case "open":
            guard let number = data["pid"] as? Int, let pid = pid_t(exactly: number), kill(pid, 0) == 0,
                  let package = data["package"] as? String, AppWindowApps.isPackage(package),
                  let width = data["width"] as? Int, let height = data["height"] as? Int, let dpi = data["dpi"] as? Int,
                  (64...4096).contains(width), (64...4096).contains(height), (72...1000).contains(dpi) else { return }
            link?.send("heard", to: String(pid), ["id": id])
            guard sessions[pid]?.id != id else { return }
            sessions[pid]?.stop()
            let session = AppWindowSession(id: id, pid: pid, package: package, display: "\(width)x\(height)/\(dpi)")
            session.tell = { [weak self] action, data in
                self?.link?.send(action, to: String(pid), data.merging(["id": id]) { $1 })
            }
            session.ended = { [weak self, weak session] in
                if let session, self?.sessions[pid] === session { self?.sessions[pid] = nil }
            }
            sessions[pid] = session
            session.start()
        case "close":
            sessions.values.first { $0.id == id }?.stop()
        case "files":
            if let paths = data["paths"] as? [String] { sessions.values.first { $0.id == id }?.open(paths.map { URL(fileURLWithPath: $0) }) }
        case "offer", "drag":
            guard let session = sessions.values.first(where: { $0.id == id }), let json = data["json"] as? Data,
                  var message = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  let action = message["action"] as? String, let drag = message["id"] as? String else { return }
            if action == "enter" { message["display"] = session.displayId ?? -1 }
            if data["action"] as? String == "offer" {
                WebSocketServer.shared.sendMirrorOffer(action: action, id: drag, data: message)
            } else {
                WebSocketServer.shared.sendMirrorDrag(action: action, id: drag)
            }
        default:
            break
        }
    }
}

/// One window's server on the phone.
@MainActor
private final class AppWindowSession {
    let id: String
    private let pid: pid_t
    private let package: String
    private let display: String
    var tell: (String, [String: Any]) -> Void = { _, _ in }
    var ended: () -> Void = {}
    /// The phone's number for the app's display.
    private(set) var displayId: Int?

    private var isStopped = false
    private var hasSound = false
    private var server: Process?
    private var forward: (target: (serial: String, adb: String), port: Int)?
    private var exit: DispatchSourceProcess?

    init(id: String, pid: pid_t, package: String, display: String) {
        self.id = id
        self.pid = pid
        self.package = package
        self.display = display
    }

    func start() {
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        exit.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.stop() } }
        exit.resume()
        self.exit = exit
        Task {
            guard AppWindows.isOn else { return stop(tell: "failed", L("appWindow.off")) }
            // AirSync may have just been opened by the window.
            for _ in 0..<50 where FocusSync.adbTarget() == nil {
                try? await Task.sleep(for: .milliseconds(500))
                if isStopped { return }
            }
            guard FocusSync.adbTarget() != nil, await ADBWatcher.shared.checkBeforeUse(), let target = FocusSync.adbTarget() else {
                return stop(tell: "failed", L("appWindow.unreachable"))
            }
            if !isStopped { await launch(target) }
        }
    }

    private func launch(_ target: (serial: String, adb: String)) async {
        guard let local = Bundle.main.path(forResource: "scrcpy-server", ofType: nil) else { return stop(tell: "failed", L("appWindow.unreachable")) }
        // The server deletes its file once it runs, so each has its own.
        let number = String(format: "%08x", UInt32.random(in: 1...0x7FFF_FFFF))
        let remote = "/data/local/tmp/airsync-app-\(number).jar"
        let port: Int? = await Task.detached(priority: .userInitiated) {
            guard Self.adb(target, ["push", local, remote]) != nil else { return nil }
            return Self.adb(target, ["forward", "tcp:0", "localabstract:scrcpy_\(number)"]).flatMap(Int.init)
        }.value
        guard let port else { return stop(tell: "failed", L("appWindow.unreachable")) }
        forward = (target, port)
        guard !isStopped else { return removeForward() }

        let settings = UserDefaults.standard
        // The mirror ends other servers that start like its own, so this starts with another argument.
        var arguments = [
            "scid=\(number)", "tunnel_forward=true", "audio=false", "video=true", "control=true", "video_codec=h265",
            "video_bit_rate=\(AppState.shared.scrcpyBitrate)000000", "max_fps=60", "power_on=false",
            "new_display=\(display)", "flex_display=true", "vd_system_decorations=false", "vd_destroy_content=\(!settings.continueApp)",
        ]
        if settings.stayAwake { arguments.append("stay_awake=true") }
        let command = "CLASSPATH=\(remote) app_process / com.genymobile.scrcpy.Server 4.1 \(arguments.joined(separator: " ")); rm -f \(remote)"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: target.adb)
        process.arguments = ["-s", target.serial, "shell", ScrcpyServerManager.withoutOnScreenKeyboard(command)]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
            DispatchQueue.main.async { MainActor.assumeIsolated { lines.forEach { self?.serverSaid($0, port: port, target: target) } } }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.stop(tell: "ended") } }
        }
        do {
            try process.run()
            server = process
        } catch {
            stop(tell: "failed", L("appWindow.unreachable"))
        }
    }

    private func serverSaid(_ line: String, port: Int, target: (serial: String, adb: String)) {
        guard !isStopped else { return }
        print("[app-windows] \(package): \(line)")
        if line.contains("INFO: Device:") {
            tell("started", ["port": port, "serial": target.serial, "adb": target.adb])
            if !UserDefaults.standard.noAudio, AudioShare.shared.playsMirrorSound, !hasSound {
                hasSound = true
                AudioShare.shared.mirrorWindow(opened: true)
            }
        } else if let match = line.firstMatch(of: /New display: .*\(id=(\d+)\)/), let number = Int(match.1) {
            displayId = number
            sendDisplay()
        } else if line.localizedCaseInsensitiveContains("uhid"), line.contains("ERROR") || line.contains("Exception") {
            tell("noKeyboard", [:])
        }
    }

    /// The phone needs to know for dragging files, and so that it doesn't fall asleep, as Android pauses the app then.
    func sendDisplay() {
        if let displayId { WebSocketServer.shared.sendMirrorDrag(action: "display", id: String(displayId)) }
    }

    func stop(tell action: String? = nil, _ reason: String? = nil) {
        guard !isStopped else { return }
        isStopped = true
        exit?.cancel()
        if let action { tell(action, reason.map { ["reason": $0] } ?? [:]) }
        if let displayId { WebSocketServer.shared.sendMirrorDrag(action: "displayGone", id: String(displayId)) }
        if hasSound { AudioShare.shared.mirrorWindow(opened: false) }
        if let server, server.isRunning { server.terminate() }
        removeForward()
        ended()
    }

    // MARK: - Files

    private struct Files {
        let id: String
        let urls: [URL]
        let sizes: [Int]
        let types: [String]
    }

    private var files: Files?
    private var waiting: [[URL]] = []

    /// They're copied to the phone first, and then the app is asked to open them on its display here.
    func open(_ urls: [URL]) {
        guard files == nil else { return waiting.append(urls) }
        let sizes = urls.compactMap { url -> Int? in
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return nil }
            return values.fileSize
        }
        guard !urls.isEmpty, sizes.count == urls.count, displayId != nil else { return tell("filesFailed", [:]) }
        let types = urls.map { UTType(filenameExtension: $0.pathExtension)?.preferredMIMEType ?? "application/octet-stream" }
        let next = Files(id: String(Int(Date().timeIntervalSince1970 * 1000)), urls: urls, sizes: sizes, types: types)
        files = next
        WebSocketServer.shared.sendMirrorOffer(action: "open", id: next.id, data: [
            "files": zip(urls, types).map { ["name": $0.lastPathComponent, "type": $1] },
        ])
        // The phone may be an older version, or gone.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if let self, self.files?.id == next.id, !self.isSending { self.filesDone(worked: false) }
        }
    }

    private var isSending = false

    func phoneSaid(_ action: String, _ data: [String: Any]) {
        guard let files, data["id"] as? String == files.id, let target = forward?.target else { return }
        switch action {
        case "openFolder":
            guard !isSending, let folder = data["path"] as? String, MirrorDropIn.isSafe(folder) else { return filesDone(worked: false) }
            isSending = true
            Task {
                let pusher = FilePusher()
                let worked = await Task.detached(priority: .userInitiated) {
                    files.urls.enumerated().allSatisfy { index, url in
                        pusher.push(url, to: "\(folder)/part\(index)", serial: target.serial, adb: target.adb)
                    }
                }.value
                guard worked, !isStopped else { return filesDone(worked: false) }
                WebSocketServer.shared.sendMirrorOffer(action: "openSent", id: files.id, data: ["sizes": files.sizes, "package": package])
            }
        case "openReady":
            guard let uris = data["uris"] as? [String], uris.count == files.urls.count, let displayId,
                  uris.allSatisfy({ $0.hasPrefix("content://") && !$0.contains("'") }) else { return filesDone(worked: false) }
            let package = package
            Task {
                let worked = await Task.detached(priority: .userInitiated) {
                    zip(uris, files.types).allSatisfy { uri, type in
                        let command = "am start --display \(displayId) -a android.intent.action.VIEW -d '\(uri)' -t '\(type)' -p \(package) 2>&1"
                        let answer = Self.adb(target, ["shell", command])
                        print("[app-windows] \(package): \(answer ?? "couldn't open a file")")
                        return answer?.contains("Error") == false
                    }
                }.value
                filesDone(worked: worked)
            }
        default:
            filesDone(worked: false)
        }
    }

    private func filesDone(worked: Bool) {
        files = nil
        isSending = false
        guard !isStopped else { return }
        tell(worked ? "filesOpened" : "filesFailed", [:])
        if !waiting.isEmpty { open(waiting.removeFirst()) }
    }

    private func removeForward() {
        guard let forward else { return }
        self.forward = nil
        Task.detached { _ = Self.adb(forward.target, ["forward", "--remove", "tcp:\(forward.port)"]) }
    }

    /// What it printed, or nil if it failed.
    nonisolated private static func adb(_ target: (serial: String, adb: String), _ arguments: [String]) -> String? {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: target.adb)
        process.arguments = ["-s", target.serial] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }
}
