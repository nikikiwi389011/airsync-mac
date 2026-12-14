//
//  Webcam.swift
//  airsync-mac
//
//  The phone's camera as a webcam for this Mac. This sends `webcamStart`, the phone opens its screen for it and answers with
//  `webcamReady`, and then WebcamReceiver, WebcamFramer and VirtualCamera pass on its video. The phone says what it has in
//  `webcamState`, and that it stopped.
//

import AVFoundation
import Combine
import Foundation

struct PhoneWebcamReady: Decodable {
    let session: String
    let port: Int
}

struct PhoneWebcamState: Decodable {
    struct Lens: Decodable, Equatable {
        let label: String
        let front: Bool
    }

    let on: Bool
    let lenses: [Lens]?
    let lens: Int?
    let problem: String?
}

@MainActor
final class Webcam: ObservableObject {
    static let shared = Webcam()

    enum State { case off, starting, on }

    @Published private(set) var state = State.off
    @Published private(set) var lenses: [PhoneWebcamState.Lens] = []
    @Published private(set) var lens = 0
    @Published private(set) var problem: String?
    /// Its card shows in the corner for a moment when something changed.
    @Published private(set) var showsPopup = false
    @Published var centerStage: Bool {
        didSet {
            UserDefaults.standard.set(centerStage, forKey: "webcamCenterStage")
            framer?.setFollows(centerStage)
            if state == .on { WebSocketServer.shared.setWebcam(wide: centerStage) }
        }
    }

    private var session: Data?
    private var receiver: WebcamReceiver?
    private var framer: WebcamFramer?
    private var camera: VirtualCamera?
    private var waiting: Task<Void, Never>?
    private var popup: Task<Void, Never>?
    private var observer: AnyCancellable?

    private init() {
        centerStage = UserDefaults.standard.bool(forKey: "webcamCenterStage")
        observer = AppState.shared.$isMenubarWindowOpen.filter { $0 }.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showsPopup = false }
    }

    var isFront: Bool { lenses.indices.contains(lens) && lenses[lens].front }
    var hasOtherSide: Bool { lenses.contains { $0.front != isFront } }

    func toggle() { if state == .off { start() } else { stop() } }

    func start() {
        guard state == .off, AppState.shared.device != nil else { return }
        problem = nil
        state = .starting
        Task {
            // Also needed to use the virtual one.
            guard await AVCaptureDevice.requestAccess(for: .video) else { return end(L("webcam.problem.permission")) }
            guard VirtualCamera.isInstalled else { return end(L("webcam.problem.obs")) }
            guard state == .starting else { return }
            let id = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
            session = id
            WebSocketServer.shared.startWebcam(session: id.base64EncodedString(), wide: centerStage)
            showPopup(for: 60)
            waiting = Task { [weak self] in
                // The phone can ask for permission first.
                try? await Task.sleep(for: .seconds(60))
                if !Task.isCancelled { self?.stop(L("webcam.problem.noAnswer")) }
            }
        }
    }

    func stop() { stop(nil) }

    private func stop(_ problem: String?) {
        guard state != .off else { return }
        WebSocketServer.shared.stopWebcam()
        end(problem)
    }

    func choose(_ index: Int) { WebSocketServer.shared.setWebcam(lens: index) }

    func flip() {
        let others = lenses.indices.filter { lenses[$0].front != isFront }
        let normal = centerStage ? nil : others.first { lenses[$0].label == "1×" }
        if let next = normal ?? others.first { choose(next) }
    }

    func phoneReady(_ ready: PhoneWebcamReady) {
        guard state == .starting, let session, ready.session == session.base64EncodedString(),
              let device = AppState.shared.device, let key = WebSocketServer.shared.symmetricKey else { return }
        waiting?.cancel()
        guard let camera = VirtualCamera() else { return stop(L("webcam.problem.obs")) }
        let framer = WebcamFramer(follows: centerStage)
        self.camera = camera
        self.framer = framer
        receiver = WebcamReceiver(
            host: device.ipAddress, port: ready.port, session: session, pairingKey: key,
            onPicture: { picture, turns in
                if let framed = framer.frame(picture, turns: turns) { camera.send(framed) }
            },
            onEnd: { [weak self] in
                Task { @MainActor in
                    // The phone says why, if it can.
                    try? await Task.sleep(for: .seconds(1))
                    if self?.session == session { self?.stop(L("webcam.problem.lost")) }
                }
            }
        )
        guard receiver != nil else { return stop(L("webcam.problem.lost")) }
        state = .on
        print("[webcam] On")
        showPopup(for: 7)
    }

    func phoneSaid(_ next: PhoneWebcamState) {
        guard state != .off else { return }
        if next.on {
            lenses = next.lenses ?? []
            lens = next.lens ?? 0
            return
        }
        switch next.problem ?? "" {
        case "": end(nil)
        case "permission": end(L("webcam.problem.phonePermission"))
        case "busy": end(L("webcam.problem.busy"))
        default: end(L("webcam.problem.camera"))
        }
    }

    private func end(_ problem: String?) {
        waiting?.cancel()
        receiver?.stop()
        receiver = nil
        framer = nil
        camera?.stop()
        camera = nil
        session = nil
        lenses = []
        state = .off
        self.problem = problem
        print("[webcam] Off\(problem.map { ": \($0)" } ?? "")")
        if problem == nil { showsPopup = false } else { showPopup(for: 10) }
    }

    func dismissProblem() {
        problem = nil
        showsPopup = false
    }

    private func showPopup(for seconds: Double) {
        popup?.cancel()
        guard !AppState.shared.isMenubarWindowOpen else { return }
        showsPopup = true
        popup = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.showsPopup = false
        }
    }
}
