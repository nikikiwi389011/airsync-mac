//
//  AppWindowLink.swift
//  airsync-mac
//
//  How AirSync and the windows of Android apps talk. Each window is an app of its own, so that it has its own Dock icon.
//  Also part of those apps.
//

import Foundation

/// What a small app knows about itself, from its Info.plist.
nonisolated enum AppWindowInfo {
    static let owner = "AirSyncOwner"
    static let ownerPath = "AirSyncPath"
    static let package = "AirSyncPackage"
    static let stamp = "AirSyncStamp"
}

@MainActor
final class AppWindowLink: NSObject {
    /// AirSync's own address. A window's is the id of its process.
    static let airSync = "AirSync"

    private let name: Foundation.Notification.Name
    private let heard: (String, [String: Any]) -> Void

    init(owner: String, address: String, heard: @escaping (String, [String: Any]) -> Void) {
        name = .init("\(owner).appWindow")
        self.heard = heard
        super.init()
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(received), name: name, object: address, suspensionBehavior: .deliverImmediately
        )
    }

    func send(_ action: String, to address: String, _ data: [String: Any] = [:]) {
        DistributedNotificationCenter.default().postNotificationName(
            name, object: address, userInfo: data.merging(["action": action]) { $1 }, deliverImmediately: true
        )
    }

    @objc private func received(_ notification: Foundation.Notification) {
        guard let data = notification.userInfo as? [String: Any], let action = data["action"] as? String else { return }
        heard(action, data)
    }
}
