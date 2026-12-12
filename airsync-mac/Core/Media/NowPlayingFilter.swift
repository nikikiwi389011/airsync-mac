//
//  NowPlayingFilter.swift
//  airsync-mac
//
//  Which Mac apps send their playback controls to the phone. With Spotify Connect, the phone already has
//  its own controls for the same song, so sending the Mac's as well shows two players.
//

import AppKit
import Combine
import UniformTypeIdentifiers

@MainActor
final class NowPlayingFilter: ObservableObject {
    static let shared = NowPlayingFilter()

    /// Every app that has played something, or was added by hand, so there's a list to choose from.
    @Published private(set) var apps: [String] {
        didSet { UserDefaults.standard.set(apps, forKey: "nowPlayingApps") }
    }
    @Published private(set) var blocked: Set<String> {
        didSet { UserDefaults.standard.set(blocked.sorted(), forKey: "nowPlayingBlockedApps") }
    }

    private init() {
        apps = UserDefaults.standard.stringArray(forKey: "nowPlayingApps") ?? []
        blocked = Set(UserDefaults.standard.stringArray(forKey: "nowPlayingBlockedApps") ?? [])
    }

    func isAllowed(_ bundleID: String?) -> Bool {
        guard let bundleID else { return true }
        return !blocked.contains(bundleID)
    }

    func remember(_ bundleID: String?) {
        guard let bundleID, !apps.contains(bundleID), NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) != nil else { return }
        apps.append(bundleID)
    }

    func setAllowed(_ bundleID: String, _ allowed: Bool) {
        remember(bundleID)
        if allowed { blocked.remove(bundleID) } else { blocked.insert(bundleID) }
    }

    /// Adds an app that hasn't played anything yet. It's added to be blocked, as every other app is allowed.
    func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier else { return }
        setAllowed(id, false)
    }
}
