//
//  IslandItem.swift
//  airsync-mac
//
//  An item from the Essentials Island on the phone: a timer, live update, navigation step, alarm or event.
//

import Foundation

/// Phone state that AirSync itself doesn't send, or gets wrong.
nonisolated struct PhoneStatus: Decodable, Equatable {
    struct Song: Decodable, Equatable {
        let package: String
        let title: String
        var liked: Bool
    }

    let dnd: Bool
    let ringing: Bool
    var media: [Song]
}

/// The phone's media volume, sent after a shortcut on this Mac changes it.
nonisolated struct PhoneVolume: Decodable, Equatable {
    let level: Int
    let muted: Bool
}

nonisolated struct IslandItem: Decodable, Identifiable, Equatable {
    enum Kind: String, Decodable {
        case timer, live, navigation, alarm, calendar, caffeinate
        // Sent by a newer Essentials than this version knows about.
        case other

        init(from decoder: Decoder) throws {
            self = Kind(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
        }
    }

    struct Clock: Decodable, Equatable {
        let countDown: Bool
        let running: Bool
        // Phone time in milliseconds: the target when counting down, the start when counting up.
        let base: Double?
        // Milliseconds on the clock while it's paused.
        let frozen: Double?
    }

    struct Segment: Decodable, Equatable {
        let start: Double
        let end: Double
        let color: Int?
    }

    let id: String
    let kind: Kind
    let title: String
    let text: String?
    let value: String?
    let app: String?
    let package: String?
    let icon: String?
    let glyph: Bool
    let titleIcon: String?
    let badge: String?
    let progress: Double?
    let indeterminate: Bool
    let segments: [Segment]?
    let timer: Clock?
    let at: Double?
    let until: Double?
    let ringing: Bool
    let actions: [String]

    /// How often the short value changes by itself, in seconds.
    var refreshInterval: Double? {
        if let timer { return timer.running ? 1 : nil }
        return value == nil && at != nil ? 60 : nil
    }

    var symbol: String {
        switch kind {
        case .timer: return "timer"
        case .live: return "dot.radiowaves.left.and.right"
        case .navigation: return "location.north.fill"
        case .alarm: return "alarm"
        case .calendar: return "calendar"
        case .caffeinate: return "cup.and.saucer.fill"
        case .other: return "app.badge"
        }
    }

    /// Whether the item may take the place of the device name or song in the menu bar.
    var showsInMenuBar: Bool {
        switch kind {
        case .timer, .live, .navigation: return true
        case .alarm, .calendar, .caffeinate, .other: return ringing
        }
    }

    /// The short value beside the icon: the running clock, "20 min", "450 m", or the time left until an event.
    /// `now` is phone time, in milliseconds.
    @MainActor func shortText(now: Double) -> String? {
        if let timer { return Self.format(clock: timer, now: now) }
        if let value { return value }
        if let at { return Self.format(until: at, end: until, now: now) }
        return nil
    }

    static func format(clock: Clock, now: Double) -> String {
        let ms: Double
        if !clock.running {
            ms = clock.frozen ?? 0
        } else if clock.countDown {
            ms = (clock.base ?? now) - now
        } else {
            ms = now - (clock.base ?? now)
        }
        let total = Int(max(0, ms) / 1000)
        let (h, m, s) = (total / 3600, total % 3600 / 60, total % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    @MainActor static func format(until at: Double, end: Double?, now: Double) -> String {
        let minutes = Int(((at - now) / 60_000).rounded(.up))
        if minutes <= 0 { return L("island.now") }
        if minutes < 60 { return String(format: L("island.minutes"), minutes) }
        if minutes < 24 * 60 {
            let rest = minutes % 60
            return rest == 0
                ? String(format: L("island.hours"), minutes / 60)
                : String(format: L("island.hoursMinutes"), minutes / 60, rest)
        }
        return String(format: L("island.days"), minutes / (24 * 60))
    }
}
