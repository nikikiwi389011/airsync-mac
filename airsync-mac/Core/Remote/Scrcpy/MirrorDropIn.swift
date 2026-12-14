//
//  MirrorDropIn.swift
//  airsync-mac
//
//  Drops files from this Mac into the mirror. While they're dragged over it, AirSync on the phone drags them there too,
//  following the pointer, so its apps can take them. That drag starts with a touch on an invisible window of AirSync's.
//
//  The files are only sent once they're let go of. The phone's drag is held there until they've arrived, so apps get
//  finished files. If no app takes them, if they're large, or if there can't be a drag, the phone saves them instead.
//

import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class MirrorDropIn: ObservableObject {
    static let shared = MirrorDropIn()

    enum Status: Equatable {
        /// Over the mirror, but they can't go to an app.
        case saveOnly
        case sending(count: Int, progress: Double)
        case saved(count: Int)
        case failed
    }

    @Published private(set) var status: Status?

    /// Holding the phone's drag for longer than about half a minute isn't worth it.
    private static let largestDrag: Int64 = 200_000_000

    private enum Stage {
        case idle
        /// The phone puts up its window.
        case asking
        /// Its window was touched.
        case touching
        /// The files are dragged there.
        case dragging
        /// There's no drag, so they can only be saved.
        case saving
        /// Cancelled, and the phone's drag is about to end.
        case ending
    }

    private struct File: Sendable {
        let url: URL
        let size: Int64
    }

    private var stage = Stage.idle
    private weak var view: MetalVideoView.ScrcpyMTKView?
    private var id = ""
    private var files: [File] = []
    private var folder: String?
    private var point = NSPoint.zero
    private var isDropped = false
    private var isSending = false
    private var pusher: FilePusher?
    private var timeout: Task<Void, Never>?
    private var holdTask: Task<Void, Never>?
    private var statusTask: Task<Void, Never>?

    /// The phone's pointer is down for the drag, so nothing else may move it.
    private(set) var holdsPointer = false

    // MARK: - The pointer

    func entered(_ info: NSDraggingInfo, view: MetalVideoView.ScrcpyMTKView) -> NSDragOperation {
        guard stage == .idle, !holdsPointer, canDrop, let files = Self.files(in: info) else {
            return stage == .idle || stage == .ending || isDropped ? [] : .copy
        }
        self.view = view
        self.files = files
        point = view.convert(info.draggingLocation, from: nil)
        id = String(Int(Date().timeIntervalSince1970 * 1000))
        folder = nil
        isDropped = false
        isSending = false
        show(nil)
        stage = .asking
        let canDrag = !MirrorCover.shared.isDesktop && files.reduce(0) { $0 + $1.size } <= Self.largestDrag
        WebSocketServer.shared.sendMirrorOffer(action: "enter", id: id, data: [
            "drag": canDrag,
            "files": files.map { file in
                [
                    "name": file.url.lastPathComponent,
                    "type": UTType(filenameExtension: file.url.pathExtension)?.preferredMIMEType ?? "application/octet-stream",
                ]
            },
        ])
        wait(seconds: 3) { $0.fail() }
        return .copy
    }

    func moved(_ info: NSDraggingInfo, view: MetalVideoView.ScrcpyMTKView) -> NSDragOperation {
        // It can come back before the last one has ended.
        if stage == .idle { return entered(info, view: view) }
        guard stage != .ending, !isDropped else { return [] }
        point = view.convert(info.draggingLocation, from: nil)
        if stage == .dragging { view.sendTouch(action: 2, at: point) }
        return .copy
    }

    func exited() {
        guard !isDropped, stage != .idle, stage != .ending else { return }
        show(nil)
        end()
    }

    func dropped(_ info: NSDraggingInfo, view: MetalVideoView.ScrcpyMTKView) -> Bool {
        guard stage != .idle, stage != .ending, !isDropped else { return false }
        point = view.convert(info.draggingLocation, from: nil)
        isDropped = true
        if stage == .dragging { view.sendTouch(action: 2, at: point) }
        view.window?.makeFirstResponder(view)
        show(.sending(count: files.count, progress: 0))
        sendIfReady()
        return true
    }

    private var canDrop: Bool {
        MirrorCover.shared.reason == nil && IslandStore.shared.phone.map { $0.locked != true && $0.awake != false } == true
            && FocusSync.adbTarget() != nil
    }

    /// Nil if there's anything that can't be sent, such as a folder.
    private static func files(in info: NSDraggingInfo) -> [File]? {
        // Not ones that just came from the phone.
        guard !(info.draggingSource is MirrorDrag) else { return nil }
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard let urls, !urls.isEmpty else { return nil }
        var files: [File] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            files.append(File(url: url, size: Int64(size)))
        }
        return files
    }

    // MARK: - The phone

    /// Only in AirSync's own folder there. It's used in a shell.
    static func isSafe(_ path: String) -> Bool {
        path.hasPrefix("/storage/emulated/") && path.contains("/com.sameerasw.airsync") && !path.contains("..")
            && path.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }
    }

    func phoneSaid(_ message: PhoneFileDrag) {
        guard message.id == id else { return }
        if let path = message.path {
            guard Self.isSafe(path) else { return fail() }
            folder = path
        }
        switch message.action {
        case "offerReady":
            guard stage == .asking, let view else { return }
            stage = .touching
            holdsPointer = true
            // In the middle, and then it goes to the pointer. From an edge it would be a gesture, such as Back.
            view.sendTouch(action: 0, at: NSPoint(x: view.bounds.midX, y: view.bounds.midY))
            // The phone gives up sooner, and says so.
            wait(seconds: 3) { $0.fail() }
        case "offerStarted":
            guard stage == .touching, let view else { return }
            timeout?.cancel()
            stage = .dragging
            view.sendTouch(action: 2, at: point)
            sendIfReady()
        case "offerSave":
            // Also if Android ended the drag early.
            guard stage == .asking || stage == .touching || stage == .dragging else { return }
            if !isSending { timeout?.cancel() }
            letGo()
            stage = .saving
            if !isDropped { show(.saveOnly) }
            sendIfReady()
        case "offerArrived":
            guard isSending, stage == .dragging else { return }
            letGo()
            wait(seconds: 10) { $0.fail() }
        case "offerTaken":
            guard isSending else { return }
            show(nil)
            reset()
        case "offerSaved":
            guard isSending else { return }
            show(.saved(count: files.count), for: 3)
            reset()
        case "offerFailed":
            if stage != .ending { fail() }
        case "offerEnded":
            letGo()
            reset()
        default:
            break
        }
    }

    // MARK: - Sending

    private func sendIfReady() {
        guard isDropped, !isSending, stage == .dragging || stage == .saving, let folder else { return }
        guard let target = FocusSync.adbTarget() else { return fail() }
        isSending = true
        timeout?.cancel()
        let files = files
        let id = id
        let pusher = FilePusher()
        self.pusher = pusher
        let total = max(1, files.reduce(0) { $0 + $1.size })
        // Also keeps the phone awake.
        holdTask = Task { [weak self] in
            var count = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let self else { return }
                if case .sending(let number, _) = self.status {
                    self.status = .sending(count: number, progress: min(1, Double(pusher.sent) / Double(total)))
                }
                count += 1
                if count % 10 == 0, self.stage == .dragging, self.holdsPointer { self.view?.sendTouch(action: 2, at: self.point) }
            }
        }
        Task { [weak self] in
            let worked = await Task.detached(priority: .userInitiated) {
                files.enumerated().allSatisfy { index, file in
                    pusher.push(file.url, to: "\(folder)/part\(index)", serial: target.serial, adb: target.adb)
                }
            }.value
            guard let self, self.id == id, self.isSending, self.stage != .ending else { return }
            guard worked else { return self.fail() }
            WebSocketServer.shared.sendMirrorOffer(action: "sent", id: id, data: ["sizes": files.map(\.size)])
            self.wait(seconds: 30) { $0.fail() }
        }
    }

    /// From the mirror.
    func cancel() {
        guard isDropped, stage != .idle, stage != .ending else { return }
        show(nil)
        end()
    }

    /// True if the key was for this.
    func keyDown(_ event: NSEvent) -> Bool {
        guard isDropped, stage != .idle else { return false }
        if event.keyCode == 53 { cancel() } // Escape
        return true
    }

    private func fail() {
        guard stage != .idle, stage != .ending else { return }
        print("[mirror-drop] Couldn't drop the files, stage: \(stage)")
        if isDropped { show(.failed, for: 4) } else { show(nil) }
        end()
    }

    /// The phone ends its drag first, or letting go would drop the files.
    private func end() {
        pusher?.cancel()
        stage = .ending
        WebSocketServer.shared.sendMirrorOffer(action: "cancel", id: id)
        wait(seconds: 1.5) {
            $0.letGo()
            $0.reset()
        }
    }

    private func letGo() {
        guard holdsPointer else { return }
        holdsPointer = false
        view?.sendTouch(action: 1, at: point)
    }

    private func reset() {
        timeout?.cancel()
        holdTask?.cancel()
        holdTask = nil
        pusher = nil
        stage = .idle
        isDropped = false
        isSending = false
        files = []
        folder = nil
        id = ""
        if status == .saveOnly { show(nil) }
    }

    /// Mirroring ended.
    func stop() {
        guard stage != .idle else { return }
        show(nil)
        end()
        holdsPointer = false
        reset()
    }

    private func wait(seconds: Double, then action: @escaping (MirrorDropIn) -> Void) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled, let self { action(self) }
        }
    }

    private func show(_ next: Status?, for seconds: Double? = nil) {
        statusTask?.cancel()
        status = next
        guard let seconds else { return }
        statusTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.status = nil }
        }
    }
}

/// Sends files over ADB, one after another.
nonisolated final class FilePusher: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var current: FileHandle?
    private var done: Int64 = 0
    private var isCancelled = false

    /// ADB reads from the same handle, so its position is how much was sent.
    var sent: Int64 {
        lock.withLock { done + (current.flatMap { try? Int64($0.offset()) } ?? 0) }
    }

    func push(_ file: URL, to path: String, serial: String, adb: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        let next = Process()
        next.executableURL = URL(fileURLWithPath: adb)
        next.arguments = ["-s", serial, "exec-in", "cat > '\(path)'"]
        next.standardInput = handle
        next.standardOutput = FileHandle.nullDevice
        next.standardError = FileHandle.nullDevice
        let isRunning = lock.withLock {
            guard !isCancelled, (try? next.run()) != nil else { return false }
            process = next
            current = handle
            return true
        }
        guard isRunning else { return false }
        next.waitUntilExit()
        return lock.withLock {
            done += (try? Int64(handle.offset())) ?? 0
            current = nil
            try? handle.close()
            return next.terminationStatus == 0 && !isCancelled
        }
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if process?.isRunning == true { process?.terminate() }
        }
    }
}
