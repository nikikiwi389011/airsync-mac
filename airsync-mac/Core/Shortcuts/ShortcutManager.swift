//
//  ShortcutManager.swift
//  AirSync
//
//  Registers every app shortcut's global (KeyboardShortcuts/Carbon) handler exactly once, then
//  enables/disables it based on the user's chosen scope — global handlers never fire while
//  scope is "In-App", so the SwiftUI in-app bindings (see AppShortcut.appShortcut) stay the
//  only thing that responds.
//

import AppKit
import KeyboardShortcuts

enum ShortcutManager {
    private static var didRegisterHandlers = false

    static func registerIfNeeded() {
        guard !didRegisterHandlers else { return }
        didRegisterHandlers = true

        for definition in AppShortcuts.all {
            if definition.globalOnly {
                KeyboardShortcuts.onKeyDown(for: definition.globalName) { run(definition) }
            } else {
                KeyboardShortcuts.onKeyUp(for: definition.globalName) { run(definition) }
            }
        }

        applyAllScopes()

        MediaKeyTap.shared.startIfAllowed()
        // The permission is given in System Settings, so look again on the way back.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { MediaKeyTap.shared.startIfAllowed() }
        }
    }

    static func run(_ definition: AppShortcutDefinition) {
        action(for: definition.id)()
    }

    static func applyAllScopes() {
        for definition in AppShortcuts.all {
            applyScope(for: definition)
        }
    }

    static func applyScope(for definition: AppShortcutDefinition) {
        if AppState.shared.scope(for: definition.id) == .global {
            KeyboardShortcuts.enable(definition.globalName)
        } else {
            KeyboardShortcuts.disable(definition.globalName)
        }
    }

    private static func action(for id: String) -> () -> Void {
        switch id {
        case AppShortcuts.settings.id: return AppShortcutActions.openSettings
        case AppShortcuts.help.id: return AppShortcutActions.openHelp
        case AppShortcuts.mirrorPrimary.id: return AppShortcutActions.mirrorPrimary
        case AppShortcuts.mirrorAlternate.id: return AppShortcutActions.mirrorAlternate
        case AppShortcuts.desktopPrimary.id: return AppShortcutActions.desktopPrimary
        case AppShortcuts.desktopAlternate.id: return AppShortcutActions.desktopAlternate
        case AppShortcuts.mirrorHere.id: return AppShortcutActions.toggleMirrorHere
        case AppShortcuts.summon.id: return { SummonManager.shared.summonScreenshot() }
        case AppShortcuts.phonePrevious.id: return { AppShortcutActions.phoneMedia { $0.skipPrevious() } }
        case AppShortcuts.phonePlayPause.id: return { AppShortcutActions.phoneMedia { $0.togglePlayPause() } }
        case AppShortcuts.phoneNext.id: return { AppShortcutActions.phoneMedia { $0.skipNext() } }
        case AppShortcuts.phoneMute.id: return { AppShortcutActions.phoneVolume("mute") { $0.toggleMute() } }
        case AppShortcuts.phoneVolumeDown.id: return { AppShortcutActions.phoneVolume("down") { $0.volumeDown() } }
        case AppShortcuts.phoneVolumeUp.id: return { AppShortcutActions.phoneVolume("up") { $0.volumeUp() } }
        default: return {}
        }
    }
}
