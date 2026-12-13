//
//  MirrorDrag.swift
//  airsync-mac
//
//  Drags files out of the mirror. The phone says when files are dragged there. Once the pointer leaves the mirror,
//  AirSync on the phone takes the drop, and the files come over ADB while the drag goes on here.
//
//  Small files are dragged once they've arrived, as all apps take those. Larger ones are promised instead: they can
//  be dropped right away, and arrive later.
//
//  Going back to the mirror changes nothing if it's soon, and then the drag goes on there. After that, the phone's drag
//  is over, so letting go over the mirror cancels it.
//

import AppKit
import UniformTypeIdentifiers

/// What the phone says about files dragged on it: "start", "end" (dropped there or cancelled), "ready" to take them,
/// "files" (what was dropped), "copied" (they can be fetched) or "failed". Those about files that are dragged to it
/// from this Mac start with "offer", and go to MirrorDropIn.
nonisolated struct PhoneFileDrag: Decodable {
    struct File: Decodable {
        let name: String
        let size: Int64
        let path: String
    }

    let action: String
    var id: String?
    var files: [File]?
    var path: String?
}

@MainActor
final class MirrorDrag: NSObject {
    static let shared = MirrorDrag()

    /// About two seconds over Wi-Fi.
    private static let smallBytes: Int64 = 15_000_000
    /// The pointer has left the mirror once it's this far away, or outside for this long.
    private static let leaveDistance: CGFloat = 40
    private static let leaveDelay = Duration.milliseconds(250)

    private enum Stage {
        case idle
        /// Files are dragged on the phone.
        case onPhone
        /// The pointer left the mirror, and the phone gets ready to take them.
        case leaving
        /// Let go of on the phone, so its files are on the way.
        case taken
        /// A drag of this Mac.
        case onMac
    }

    private var stage = Stage.idle
    private weak var view: NSView?
    private var lastEvent: NSEvent?
    /// The mouse button was pressed on the mirror, and not let go of since.
    private var isPressed = false
    private var letGo = false
    /// Let go of over the mirror.
    private var isCancelled = false
    private var leaveTask: Task<Void, Never>?
    private var transfer: MirrorTransfer?
    /// Also the ones that were dropped already but are still on their way.
    private var transfers: [String: MirrorTransfer] = [:]
    private var sendUp: (() -> Void)?
    private var timeout: Task<Void, Never>?
    private lazy var badge = MirrorDragBadge()

    // MARK: - The phone

    func phoneSaid(_ message: PhoneFileDrag) {
        switch message.action {
        case "start":
            // Otherwise someone drags them with a finger, and they have to stay there.
            guard stage == .idle, isPressed else { return }
            stage = .onPhone
            // The phone's Island doesn't have to take them then.
            WebSocketServer.shared.sendMirrorDrag(action: "mirror")
        case "end":
            if stage == .onPhone || stage == .leaving { reset() }
        case "ready":
            guard stage == .leaving else { return }
            stage = .taken
            // AirSync's window covers the screen there, but the Island and other bars are above it at the edges.
            if let mirror = view as? MetalVideoView.ScrcpyMTKView {
                mirror.sendTouch(action: 1, at: NSPoint(x: mirror.bounds.midX, y: mirror.bounds.midY))
            }
            sendUp = nil
            waitAtMost(seconds: 6)
        case "files":
            guard stage == .taken, let id = message.id, let files = message.files, !files.isEmpty,
                  let transfer = MirrorTransfer(id: id, files: files) else { return fail() }
            self.transfer = transfer
            transfers[id] = transfer
            timeout?.cancel()
            if isCancelled {
                drop(transfer)
                return reset()
            }
            if !letGo { badge.show(icon(for: transfer.files[0].name), count: files.count, at: NSEvent.mouseLocation) }
            if transfer.totalBytes < 0 || transfer.totalBytes > Self.smallBytes { beginDrag() }
        case "copied":
            guard let id = message.id, let transfer = transfers[id] else { return }
            transfer.fetch { [weak self] in self?.arrived(transfer) }
        case "failed":
            if let id = message.id { transfers.removeValue(forKey: id)?.fail() }
            fail()
        default:
            break
        }
    }

    // MARK: - The pointer

    /// True if the phone doesn't need to hear about it. `up` lets go at the edge of the mirror.
    func dragged(_ event: NSEvent, in view: NSView, up: @escaping () -> Void) -> Bool {
        let distance = distance(of: event, from: view)
        let isOutside = distance > 0
        lastEvent = event
        self.view = view
        switch stage {
        case .idle:
            return false
        case .onPhone:
            guard isOutside else {
                leaveTask?.cancel()
                leaveTask = nil
                return false
            }
            sendUp = up
            if distance >= Self.leaveDistance {
                leave()
            } else if leaveTask == nil {
                // The pointer may stay still there.
                leaveTask = Task { [weak self] in
                    try? await Task.sleep(for: Self.leaveDelay)
                    if !Task.isCancelled { self?.leave() }
                }
            }
            return false
        case .leaving:
            if !isOutside {
                stage = .onPhone
                sendUp = nil
                timeout?.cancel()
                WebSocketServer.shared.sendMirrorDrag(action: "leave")
            }
            return false
        case .taken:
            badge.move(to: NSEvent.mouseLocation)
            if let transfer, transfer.hasArrived { beginDrag() }
            return true
        case .onMac:
            return true
        }
    }

    /// True if the phone doesn't need to hear about it, or not yet.
    func released(_ event: NSEvent, in view: NSView) -> Bool {
        isPressed = false
        switch stage {
        case .idle:
            return false
        case .onPhone:
            leaveTask?.cancel()
            leaveTask = nil
            return false
        case .leaving, .taken:
            letGo = true
            isCancelled = distance(of: event, from: view) == 0
            badge.hide()
            if isCancelled, let transfer {
                drop(transfer)
                reset()
            } else if let transfer, transfer.hasArrived { arrived(transfer) }
            return true
        case .onMac:
            return true
        }
    }

    func pressed() {
        if stage == .onMac { reset() }
        isPressed = true
    }

    private func leave() {
        guard stage == .onPhone else { return }
        leaveTask?.cancel()
        leaveTask = nil
        stage = .leaving
        letGo = false
        isCancelled = false
        WebSocketServer.shared.sendMirrorDrag(action: "take")
        waitAtMost(seconds: 2)
    }

    /// 0 inside.
    private func distance(of event: NSEvent, from view: NSView) -> CGFloat {
        let point = view.convert(event.locationInWindow, from: nil)
        let bounds = view.bounds
        return hypot(
            max(bounds.minX - point.x, 0, point.x - bounds.maxX), max(bounds.minY - point.y, 0, point.y - bounds.maxY)
        )
    }

    // MARK: - The drag

    private func drop(_ transfer: MirrorTransfer) {
        transfers[transfer.id] = nil
        transfer.cancel()
    }

    private func arrived(_ transfer: MirrorTransfer) {
        // An app can still ask for a promised file a little later.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            self?.transfers[transfer.id] = nil
        }
        guard self.transfer === transfer, stage == .taken else { return }
        guard !transfer.hasFailed else { return fail() }
        if letGo {
            // There's no telling where it would have gone.
            transfer.saveToDownloads()
            reset()
        } else {
            beginDrag()
        }
    }

    private func beginDrag() {
        guard stage == .taken, !letGo, let transfer, let view, let event = lastEvent,
              NSEvent.pressedMouseButtons & 1 != 0 else { return }
        stage = .onMac
        badge.hide()
        let point = view.convert(event.locationInWindow, from: nil)
        // The phone couldn't read the rest.
        let files = transfer.files.enumerated().filter { !transfer.hasArrived || $0.element.exists }
        let items = files.map { index, file in
            let writer: NSPasteboardWriting
            if transfer.hasArrived {
                writer = file.local as NSURL
            } else {
                let type = UTType(filenameExtension: file.local.pathExtension) ?? .data
                let promise = NSFilePromiseProvider(fileType: type.identifier, delegate: transfer)
                promise.userInfo = index
                writer = promise
            }
            let item = NSDraggingItem(pasteboardWriter: writer)
            let offset = CGFloat(min(index, 4) * 5)
            item.setDraggingFrame(
                NSRect(x: point.x - 32 + offset, y: point.y - 32 - offset, width: 64, height: 64), contents: icon(for: file.name)
            )
            return item
        }
        let session = view.beginDraggingSession(with: items, event: event, source: self)
        if items.count > 1 { session.draggingFormation = .pile }
    }

    private func icon(for name: String) -> NSImage {
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: (name as NSString).pathExtension) ?? .data)
        icon.size = NSSize(width: 64, height: 64)
        return icon
    }

    private func waitAtMost(seconds: Double) {
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.fail() }
        }
    }

    private func fail() {
        guard stage == .leaving || stage == .taken else { return }
        print("[mirror-drag] The phone didn't hand over the files")
        // Still held there.
        if stage == .leaving {
            WebSocketServer.shared.sendMirrorDrag(action: "leave")
            if letGo { sendUp?() }
        }
        reset()
    }

    private func reset() {
        timeout?.cancel()
        leaveTask?.cancel()
        leaveTask = nil
        badge.hide()
        stage = .idle
        sendUp = nil
        lastEvent = nil
        transfer = nil
        letGo = false
        isCancelled = false
    }
}

extension MirrorDrag: NSDraggingSource {
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? .copy : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isPressed = false
        if operation.isEmpty, let transfer { drop(transfer) }
        reset()
    }
}

/// Files on their way from the phone. Apps can read them after the drop, so their folder stays for at least an hour.
@MainActor
final class MirrorTransfer: NSObject {
    struct File {
        let name: String
        /// What it's called on the phone until it's here.
        let key: String
        let local: URL

        var exists: Bool { FileManager.default.fileExists(atPath: local.path) }
    }

    let id: String
    let files: [File]
    /// The phone's folder with nothing but these.
    private let remote: String
    /// Negative if the phone doesn't know.
    let totalBytes: Int64
    private(set) var hasArrived = false
    private(set) var hasFailed = false
    private var waiting: [() -> Void] = []
    private let puller = Puller()

    private static let root = FileManager.default.temporaryDirectory.appendingPathComponent("MirrorDrag", isDirectory: true)
    nonisolated private static let promises = OperationQueue()

    init?(id: String, files: [PhoneFileDrag.File]) {
        // These end up in paths.
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let folder = Self.root.appendingPathComponent(id, isDirectory: true)
        var names = Set<String>()
        var list: [File] = []
        guard let first = files.first else { return nil }
        remote = (first.path as NSString).deletingLastPathComponent
        for file in files {
            let key = (file.path as NSString).lastPathComponent
            guard file.path.hasPrefix("/storage/emulated/"), file.path.contains("/com.sameerasw.airsync"),
                  !file.path.contains(".."), file.path == "\(remote)/\(key)" else { return nil }
            var name = file.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            while name.hasPrefix(".") { name.removeFirst() }
            if name.isEmpty { name = "File" }
            let base = name as NSString
            var number = 2
            while !names.insert(name.lowercased()).inserted {
                let ending = base.pathExtension.isEmpty ? "" : ".\(base.pathExtension)"
                name = "\(base.deletingPathExtension) \(number)\(ending)"
                number += 1
            }
            list.append(File(name: name, key: key, local: folder.appendingPathComponent(name)))
        }
        self.id = id
        self.files = list
        totalBytes = files.contains { $0.size < 0 } ? -1 : files.reduce(0) { $0 + $1.size }
        super.init()
        Self.clearOld()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return nil
        }
    }

    func fetch(then done: @escaping () -> Void) {
        whenDone(done)
        guard let target = FocusSync.adbTarget() else { return fail() }
        let files = files
        let puller = puller
        let remote = remote
        // Doesn't exist yet, so it becomes the phone's folder.
        let arrivals = Self.root.appendingPathComponent("\(id)-new", isDirectory: true)
        Task {
            let worked = await Task.detached(priority: .userInitiated) {
                defer { try? FileManager.default.removeItem(at: arrivals) }
                guard puller.pull(from: remote, to: arrivals.path, serial: target.serial, adb: target.adb) else { return false }
                var count = 0
                for file in files {
                    let arrived = arrivals.appendingPathComponent(file.key)
                    if (try? FileManager.default.moveItem(at: arrived, to: file.local)) != nil { count += 1 }
                }
                return count > 0
            }.value
            WebSocketServer.shared.sendMirrorDrag(action: "done", id: id)
            finish(worked: worked)
        }
    }

    func fail() { finish(worked: false) }

    /// Dropped nowhere.
    func cancel() {
        puller.cancel()
        finish(worked: false)
        if let folder = files.first?.local.deletingLastPathComponent() { try? FileManager.default.removeItem(at: folder) }
        WebSocketServer.shared.sendMirrorDrag(action: "done", id: id)
    }

    /// Named after when they were dropped, in milliseconds.
    private static func clearOld() {
        let limit = (Date().timeIntervalSince1970 - 3600) * 1000
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            if (Double(folder.lastPathComponent.prefix { $0 != "-" }) ?? 0) < limit { try? FileManager.default.removeItem(at: folder) }
        }
    }

    private func finish(worked: Bool) {
        guard !hasArrived, !hasFailed else { return }
        hasArrived = worked
        hasFailed = !worked
        let callbacks = waiting
        waiting = []
        callbacks.forEach { $0() }
    }

    func whenDone(_ action: @escaping () -> Void) {
        if hasArrived || hasFailed { action() } else { waiting.append(action) }
    }

    func saveToDownloads() {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        var saved: [URL] = []
        for file in files {
            var target = downloads.appendingPathComponent(file.name)
            let base = target.deletingPathExtension().lastPathComponent
            let ending = target.pathExtension.isEmpty ? "" : ".\(target.pathExtension)"
            var number = 2
            while FileManager.default.fileExists(atPath: target.path) {
                target = downloads.appendingPathComponent("\(base) \(number)\(ending)")
                number += 1
            }
            if (try? FileManager.default.moveItem(at: file.local, to: target)) != nil { saved.append(target) }
        }
        if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
    }
}

/// Copies a folder over ADB.
private nonisolated final class Puller: @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var isCancelled = false

    func pull(from remote: String, to local: String, serial: String, adb: String) -> Bool {
        let next = Process()
        next.executableURL = URL(fileURLWithPath: adb)
        next.arguments = ["-s", serial, "pull", remote, local]
        next.standardOutput = FileHandle.nullDevice
        next.standardError = FileHandle.nullDevice
        next.standardInput = FileHandle.nullDevice
        let isRunning = lock.withLock {
            guard !isCancelled, (try? next.run()) != nil else { return false }
            process = next
            return true
        }
        guard isRunning else { return false }
        next.waitUntilExit()
        return next.terminationStatus == 0
    }

    func cancel() {
        lock.withLock {
            isCancelled = true
            if process?.isRunning == true { process?.terminate() }
        }
    }
}

extension MirrorTransfer: NSFilePromiseProviderDelegate {
    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        files[provider.userInfo as? Int ?? 0].name
    }

    nonisolated func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { Self.promises }

    nonisolated func filePromiseProvider(
        _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void
    ) {
        let index = provider.userInfo as? Int ?? 0
        DispatchQueue.main.async {
            self.whenDone {
                let source = self.files[index].local
                let failed = self.hasFailed
                Self.promises.addOperation {
                    do {
                        if failed { throw CocoaError(.fileReadUnknown) }
                        try FileManager.default.copyItem(at: source, to: url)
                        completionHandler(nil)
                    } catch {
                        completionHandler(error)
                    }
                }
            }
        }
    }
}

/// Follows the pointer until the drag can go on.
@MainActor
private final class MirrorDragBadge {
    private let image = NSImageView(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
    private lazy var panel: NSPanel = {
        let panel = NSPanel(contentRect: image.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.alphaValue = 0.6
        panel.contentView = image
        return panel
    }()
    private var isShown = false

    func show(_ icon: NSImage, count: Int, at point: NSPoint) {
        image.image = count < 2 ? icon : NSImage(size: NSSize(width: 64, height: 64), flipped: false) { frame in
            icon.draw(in: frame)
            let text = NSAttributedString(string: count.formatted(), attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            let width = max(20, text.size().width + 12)
            let pill = NSRect(x: frame.maxX - width, y: frame.maxY - 20, width: width, height: 20)
            NSColor.systemRed.setFill()
            NSBezierPath(roundedRect: pill, xRadius: 10, yRadius: 10).fill()
            text.draw(at: NSPoint(x: pill.midX - text.size().width / 2, y: pill.midY - text.size().height / 2))
            return true
        }
        isShown = true
        move(to: point)
        panel.orderFrontRegardless()
    }

    func move(to point: NSPoint) {
        if isShown { panel.setFrameOrigin(NSPoint(x: point.x - 32, y: point.y - 32)) }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        panel.orderOut(nil)
    }
}
