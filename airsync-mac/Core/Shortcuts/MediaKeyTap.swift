//
//  MediaKeyTap.swift
//  AirSync
//
//  On Mac keyboards, F7 to F12 are media keys unless Fn is held, and normal global shortcuts can't see those.
//  This catches ⌘ plus a media key and runs the same action as ⌘ plus the F key. It needs the Accessibility
//  permission.
//
//  While this Mac's sound plays through the phone, the volume keys alone also change the phone's volume. Every
//  other key press is left alone.
//

import AppKit

final class MediaKeyTap {
    static let shared = MediaKeyTap()

    private var tap: CFMachPort?

    /// The shortcut for each media key, by its NX_KEYTYPE number.
    private static let shortcuts: [Int: AppShortcutDefinition] = [
        0: AppShortcuts.phoneVolumeUp,
        1: AppShortcuts.phoneVolumeDown,
        7: AppShortcuts.phoneMute,
        16: AppShortcuts.phonePlayPause,
        17: AppShortcuts.phoneNext,
        18: AppShortcuts.phonePrevious,
        // Some keyboards send fast forward and rewind for the same keys.
        19: AppShortcuts.phoneNext,
        20: AppShortcuts.phonePrevious,
    ]

    /// Does nothing without the permission, so it's called again whenever that may have changed.
    func startIfAllowed() {
        guard tap == nil, MacRemoteManager.shared.isAccessibilityTrusted() else { return }
        let systemDefined = CGEventMask(1 << 14)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: systemDefined,
            callback: { _, type, event, _ in
                // The tap is on the main run loop.
                let handled = MainActor.assumeIsolated { MediaKeyTap.shared.handle(type, event) }
                return handled ? nil : Unmanaged.passUnretained(event)
            },
            userInfo: nil
        ) else { return }
        self.tap = tap
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
        print("[shortcuts] Listening for media keys")
    }

    /// Returns true to keep the key press from changing this Mac's volume or playback.
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard let key = NSEvent(cgEvent: event), key.type == .systemDefined, key.subtype.rawValue == 8,
              let shortcut = Self.shortcuts[(key.data1 & 0xFFFF_0000) >> 16],
              AppState.shared.device != nil
        else { return false }

        switch key.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case .command:
            guard AppState.shared.scope(for: shortcut.id) == .global else { return false }
        case []:
            let isVolume = [AppShortcuts.phoneVolumeUp.id, AppShortcuts.phoneVolumeDown.id, AppShortcuts.phoneMute.id].contains(shortcut.id)
            guard isVolume, AudioShare.shared.state == .sharing else { return false }
        default:
            return false
        }

        let isDown = (key.data1 >> 8) & 0xFF == 0xA
        let isRepeat = key.data1 & 1 == 1
        if isDown, !isRepeat || shortcut.repeats { ShortcutManager.run(shortcut) }
        return true
    }
}
