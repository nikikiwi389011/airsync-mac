//
//  AppShortcut.swift
//  AirSync
//

import AppKit
import SwiftUI
import KeyboardShortcuts

enum ShortcutScope: String, Hashable {
    case inApp
    case global

    var label: String {
        switch self {
        case .inApp: return "In-App"
        case .global: return "Global"
        }
    }
}

struct AppShortcutDefinition: Identifiable {
    let id: String
    let name: String
    let icon: String
    let key: KeyEquivalent
    let modifiers: EventModifiers
    let globalName: KeyboardShortcuts.Name
    let defaultScope: ShortcutScope
    /// Nothing in the app responds to it by itself, so it's either global or off.
    var globalOnly = false
    /// Runs again while a media key is held.
    var repeats = false

    var displayString: String {
        var symbols = ""
        if modifiers.contains(.control) { symbols += "⌃" }
        if modifiers.contains(.option) { symbols += "⌥" }
        if modifiers.contains(.shift) { symbols += "⇧" }
        if modifiers.contains(.command) { symbols += "⌘" }
        if let code = key.character.unicodeScalars.first.map({ Int($0.value) }), (NSF1FunctionKey...NSF12FunctionKey).contains(code) {
            symbols += "F\(code - NSF1FunctionKey + 1)"
        } else {
            symbols += String(key.character).uppercased()
        }
        return symbols
    }
}

extension KeyboardShortcuts.Name {
    static let summonScreenshot = Self("summonScreenshot", default: .init(.s, modifiers: [.control, .shift]))
    static let shortcutSettings = Self("shortcutSettings", default: .init(.comma, modifiers: [.command]))
    static let shortcutHelp = Self("shortcutHelp", default: .init(.slash, modifiers: [.command]))
    static let shortcutMirrorPrimary = Self("shortcutMirrorPrimary", default: .init(.p, modifiers: [.command]))
    static let shortcutMirrorAlternate = Self("shortcutMirrorAlternate", default: .init(.p, modifiers: [.command, .shift]))
    static let shortcutDesktopPrimary = Self("shortcutDesktopPrimary", default: .init(.d, modifiers: [.command]))
    static let shortcutDesktopAlternate = Self("shortcutDesktopAlternate", default: .init(.d, modifiers: [.command, .shift]))
    static let shortcutMirrorHere = Self("shortcutMirrorHere", default: .init(.s, modifiers: [.command, .shift]))
    static let phonePrevious = Self("phonePrevious", default: .init(.f7, modifiers: [.command]))
    static let phonePlayPause = Self("phonePlayPause", default: .init(.f8, modifiers: [.command]))
    static let phoneNext = Self("phoneNext", default: .init(.f9, modifiers: [.command]))
    static let phoneMute = Self("phoneMute", default: .init(.f10, modifiers: [.command]))
    static let phoneVolumeDown = Self("phoneVolumeDown", default: .init(.f11, modifiers: [.command]))
    static let phoneVolumeUp = Self("phoneVolumeUp", default: .init(.f12, modifiers: [.command]))
}

enum AppShortcuts {
    static let settings = AppShortcutDefinition(
        id: "settings", name: "Settings", icon: "gearshape",
        key: ",", modifiers: [.command],
        globalName: .shortcutSettings, defaultScope: .inApp
    )
    static let help = AppShortcutDefinition(
        id: "help", name: "Help", icon: "questionmark.circle",
        key: "/", modifiers: [.command],
        globalName: .shortcutHelp, defaultScope: .inApp
    )
    static let mirrorPrimary = AppShortcutDefinition(
        id: "mirror_primary", name: "Mirror (Primary)", icon: "apps.iphone",
        key: "p", modifiers: [.command],
        globalName: .shortcutMirrorPrimary, defaultScope: .inApp
    )
    static let mirrorAlternate = AppShortcutDefinition(
        id: "mirror_alternate", name: "Mirror (Alternate)", icon: "apps.iphone",
        key: "p", modifiers: [.command, .shift],
        globalName: .shortcutMirrorAlternate, defaultScope: .inApp
    )
    static let desktopPrimary = AppShortcutDefinition(
        id: "desktop_primary", name: "Desktop Mirror (Primary)", icon: "desktopcomputer",
        key: "d", modifiers: [.command],
        globalName: .shortcutDesktopPrimary, defaultScope: .inApp
    )
    static let desktopAlternate = AppShortcutDefinition(
        id: "desktop_alternate", name: "Desktop Mirror (Alternate)", icon: "desktopcomputer",
        key: "d", modifiers: [.command, .shift],
        globalName: .shortcutDesktopAlternate, defaultScope: .inApp
    )
    static let mirrorHere = AppShortcutDefinition(
        id: "mirror_here", name: "Mirror Here (Sidebar)", icon: "sidebar.right",
        key: "s", modifiers: [.command, .shift],
        globalName: .shortcutMirrorHere, defaultScope: .inApp
    )
    static let summon = AppShortcutDefinition(
        id: "summon", name: "Summon Screenshot", icon: "camera.viewfinder",
        key: "s", modifiers: [.control, .shift],
        globalName: .summonScreenshot, defaultScope: .global
    )

    static let phonePrevious = AppShortcutDefinition(
        id: "phone_previous", name: "Phone: Previous", icon: "backward.fill",
        key: functionKey(7), modifiers: [.command],
        globalName: .phonePrevious, defaultScope: .global, globalOnly: true
    )
    static let phonePlayPause = AppShortcutDefinition(
        id: "phone_play_pause", name: "Phone: Play/Pause", icon: "playpause.fill",
        key: functionKey(8), modifiers: [.command],
        globalName: .phonePlayPause, defaultScope: .global, globalOnly: true
    )
    static let phoneNext = AppShortcutDefinition(
        id: "phone_next", name: "Phone: Next", icon: "forward.fill",
        key: functionKey(9), modifiers: [.command],
        globalName: .phoneNext, defaultScope: .global, globalOnly: true
    )
    static let phoneMute = AppShortcutDefinition(
        id: "phone_mute", name: "Phone: Mute/Unmute", icon: "speaker.slash",
        key: functionKey(10), modifiers: [.command],
        globalName: .phoneMute, defaultScope: .global, globalOnly: true
    )
    static let phoneVolumeDown = AppShortcutDefinition(
        id: "phone_volume_down", name: "Phone: Volume Down", icon: "speaker.wave.1",
        key: functionKey(11), modifiers: [.command],
        globalName: .phoneVolumeDown, defaultScope: .global, globalOnly: true, repeats: true
    )
    static let phoneVolumeUp = AppShortcutDefinition(
        id: "phone_volume_up", name: "Phone: Volume Up", icon: "speaker.wave.3",
        key: functionKey(12), modifiers: [.command],
        globalName: .phoneVolumeUp, defaultScope: .global, globalOnly: true, repeats: true
    )

    static let phone: [AppShortcutDefinition] = [
        phonePrevious, phonePlayPause, phoneNext, phoneMute, phoneVolumeDown, phoneVolumeUp
    ]

    static let all: [AppShortcutDefinition] = [
        settings, help, mirrorPrimary, mirrorAlternate, desktopPrimary, desktopAlternate, mirrorHere, summon
    ] + phone

    private static func functionKey(_ number: Int) -> KeyEquivalent {
        KeyEquivalent(Character(UnicodeScalar(NSF1FunctionKey + number - 1)!))
    }
}

extension View {
    @ViewBuilder
    func appShortcut(_ definition: AppShortcutDefinition, appState: AppState) -> some View {
        if appState.scope(for: definition.id) == .inApp {
            self.keyboardShortcut(definition.key, modifiers: definition.modifiers)
        } else {
            self
        }
    }
}
