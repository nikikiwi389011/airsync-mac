//
//  ScrcpyKeyboard.swift
//  airsync-mac
//
//  Plugs a virtual USB keyboard into the phone while its screen is mirrored, like scrcpy's --keyboard=uhid. The phone
//  then treats typing as a physical keyboard's, so its on-screen one isn't needed.
//

import AppKit

final class ScrcpyKeyboard {
    /// Keys held down, as HID usages.
    private var keys: [UInt8] = []
    private var sent = Report()

    private struct Report: Equatable {
        var modifiers: UInt8 = 0
        var keys: [UInt8] = []

        var data: Data {
            let shown = keys.prefix(6)
            return Data([modifiers, 0] + shown + [UInt8](repeating: 0, count: 6 - shown.count))
        }
    }

    /// False if the phone has no such key.
    func keyDown(_ event: NSEvent, androidKeycode: UInt32?) -> Bool {
        guard let key = Self.usage(event.keyCode, androidKeycode) else { return false }
        // The phone repeats held keys itself.
        if event.isARepeat { return true }
        if !keys.contains(key) { keys.append(key) }
        var modifiers = Self.modifiers(event.modifierFlags)
        // Letters are 4 to 29.
        if event.modifierFlags.contains(.capsLock), (4...29).contains(key) { modifiers ^= Self.shift }
        send(modifiers)
        // macOS doesn't say when a key is let go while Command is down.
        if event.modifierFlags.contains(.command) {
            keys.removeAll { $0 == key }
            send(modifiers)
        }
        return true
    }

    func keyUp(_ event: NSEvent, androidKeycode: UInt32?) -> Bool {
        guard let key = Self.usage(event.keyCode, androidKeycode) else { return false }
        keys.removeAll { $0 == key }
        send(Self.modifiers(event.modifierFlags))
        return true
    }

    /// Only passes on modifiers let go or added to a key, as Android opens its launcher for the Meta key alone.
    func flagsChanged(_ event: NSEvent) {
        let modifiers = Self.modifiers(event.modifierFlags)
        send(keys.isEmpty ? sent.modifiers & modifiers : modifiers)
    }

    func releaseAll() {
        keys = []
        send(0)
    }

    private func send(_ modifiers: UInt8) {
        let report = Report(modifiers: modifiers, keys: keys)
        guard report != sent else { return }
        sent = report
        ScrcpyControlClient.shared.sendKeyboardInput(report.data)
    }

    private static let shift: UInt8 = 0x02

    private static func modifiers(_ flags: NSEvent.ModifierFlags) -> UInt8 {
        let control: UInt8 = 0x01, meta: UInt8 = 0x08
        let swap = UserDefaults.standard.swapCmdAndCtrl
        var modifiers: UInt8 = 0
        if flags.contains(.shift) { modifiers |= shift }
        if flags.contains(.option) { modifiers |= 0x04 }
        if flags.contains(.control) { modifiers |= swap ? meta : control }
        if flags.contains(.command) { modifiers |= swap ? control : meta }
        return modifiers
    }

    private static func usage(_ macKeycode: UInt16, _ androidKeycode: UInt32?) -> UInt8? {
        switch macKeycode {
        case 117: return 76 // Forward Delete
        case 115: return 74 // Home
        case 119: return 77 // End
        case 116: return 75 // Page Up
        case 121: return 78 // Page Down
        default: break
        }
        guard let androidKeycode else { return nil }
        switch androidKeycode {
        case 29...54: return UInt8(androidKeycode - 25) // A to Z
        case 8...16: return UInt8(androidKeycode + 22) // 1 to 9
        default: return others[androidKeycode]
        }
    }

    private static let others: [UInt32: UInt8] = [
        7: 39, // 0
        66: 40, 111: 41, 67: 42, 61: 43, 62: 44, // Enter, Escape, Backspace, Tab, Space
        69: 45, 81: 46, 71: 47, 72: 48, 73: 49, 74: 51, 75: 52, 68: 53, 55: 54, 56: 55, 76: 56, // - = [ ] \ ; ' ` , . /
        22: 79, 21: 80, 20: 81, 19: 82 // Right, Left, Down, Up
    ]

    /// A standard keyboard: modifiers, an unused byte, five lights and six keys.
    static let descriptor = Data([
        0x05, 0x01, 0x09, 0x06, 0xA1, 0x01,
        0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02,
        0x75, 0x08, 0x95, 0x01, 0x81, 0x01,
        0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x75, 0x01, 0x95, 0x05, 0x91, 0x02, 0x75, 0x03, 0x95, 0x01, 0x91, 0x01,
        0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x15, 0x00, 0x25, 0x65, 0x75, 0x08, 0x95, 0x06, 0x81, 0x00,
        0xC0
    ])
}
