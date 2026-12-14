//
//  AirSyncParts.swift
//  AirSyncAppWindow
//
//  Stand-ins for the parts of AirSync that the shared mirroring code uses. Here they ask AirSync, which is another app.
//

import AppKit
import MetalKit

@MainActor
final class MirrorCover {
    static let shared = MirrorCover()

    enum Reason { case locked }

    /// The phone can stay locked, as the app has a display of its own.
    let reason: Reason? = nil
    let isDesktop = false
    var onBlack: ((Bool) -> Void)?

    weak var video: NSView? {
        didSet {
            guard let view = video as? MetalVideoView.ScrcpyMTKView else { return }
            // Only draws new pictures, as many windows can be open.
            view.isPaused = true
            view.enableSetNeedsDisplay = true
            // The view sets this up right after.
            DispatchQueue.main.async { [weak view] in
                let show = ScrcpyVideoDecoder.shared.onDecodedFrame
                ScrcpyVideoDecoder.shared.onDecodedFrame = { buffer in
                    show?(buffer)
                    DispatchQueue.main.async { view?.needsDisplay = true }
                }
            }
        }
    }

    func keyDown(_ event: NSEvent) -> Bool { false }
    func setBlack(_ black: Bool) { onBlack?(black) }
}

@MainActor
final class WebSocketServer {
    static let shared = WebSocketServer()
    var send: ((_ kind: String, _ data: [String: Any]) -> Void)?

    func sendMirrorDrag(action: String, id: String = "") {
        send?("drag", ["action": action, "id": id])
    }

    func sendMirrorOffer(action: String, id: String, data: [String: Any] = [:]) {
        send?("offer", data.merging(["action": action, "id": id]) { $1 })
    }
}

@MainActor
enum FocusSync {
    static var target: (serial: String, adb: String)?
    static func adbTarget() -> (serial: String, adb: String)? { target }
}

@MainActor
final class IslandStore {
    static let shared = IslandStore()
    struct Phone {
        let locked: Bool? = false
        let awake: Bool? = true
    }
    let phone: Phone? = Phone()
}

extension UserDefaults {
    /// AirSync's setting, as its settings were added to this app's.
    var swapCmdAndCtrl: Bool { object(forKey: "swapCmdAndCtrl") == nil ? true : bool(forKey: "swapCmdAndCtrl") }
}

/// AirSync's texts.
@MainActor
private let texts: [String: String] = {
    guard let path = Bundle.main.object(forInfoDictionaryKey: AppWindowInfo.ownerPath) as? String else { return [:] }
    let folder = URL(fileURLWithPath: path).appendingPathComponent("Contents/Resources")
    var result: [String: String] = [:]
    for language in ["en", Locale.current.language.languageCode?.identifier ?? "en"] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(language).json")),
              let more = try? JSONDecoder().decode([String: String].self, from: data) else { continue }
        result.merge(more) { $1 }
    }
    return result
}()

@MainActor
func L(_ key: String) -> String { texts[key] ?? key }
