//
//  IslandStore.swift
//  airsync-mac
//
//  What AirSync on the phone adds to the menu: Essentials' Island items with their icons, Do Not Disturb,
//  ringing, and the volume while it changes.
//

import AppKit
import Combine
import Foundation

@MainActor
final class IslandStore: ObservableObject {
    static let shared = IslandStore()

    @Published private(set) var items: [IslandItem] = []
    @Published private(set) var icons: [String: NSImage] = [:]

    /// nil while disconnected, or if AirSync on the phone doesn't send it.
    @Published private(set) var phone: PhoneState?

    /// Set for a moment after a shortcut changes the phone's volume, to show it in the menu bar.
    @Published private(set) var volume: PhoneVolume?
    private var volumeTask: Task<Void, Never>?

    @Published var showInMenuBar: Bool {
        didSet { UserDefaults.standard.set(showInMenuBar, forKey: "islandShowInMenuBar") }
    }

    /// Phone clock minus Mac clock, in milliseconds.
    private var clockOffset: Double = 0
    private var deviceObserver: AnyCancellable?
    private var isFirst = true

    private init() {
        let defaults = UserDefaults.standard
        showInMenuBar = defaults.object(forKey: "islandShowInMenuBar") as? Bool ?? true
        // The phone sends everything again when it reconnects.
        deviceObserver = AppState.shared.$device
            .map { $0 == nil }
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.clear() }
    }

    func phoneNow(_ date: Date = Date()) -> Double {
        date.timeIntervalSince1970 * 1000 + clockOffset
    }

    /// When to start ticking, so the value changes on the clock's own second or the event's own minute.
    func tickStart(for item: IslandItem, interval: Double) -> Date {
        let anchor = item.timer?.base ?? item.at ?? 0
        let phase = (anchor - clockOffset) / 1000
        let now = Date().timeIntervalSince1970
        // Just after the change, so rounding never shows the old value for another tick.
        return Date(timeIntervalSince1970: now - (now - phase).truncatingRemainder(dividingBy: interval) - interval + 0.02)
    }

    /// The item for the menu bar: one that's ringing, else the first in the list.
    var menuBarItem: IslandItem? {
        guard showInMenuBar else { return nil }
        let shown = items.filter(\.showsInMenuBar)
        return shown.first(where: \.ringing) ?? shown.first
    }

    func image(_ id: String?) -> NSImage? { id.flatMap { icons[$0] } }

    func setIcon(_ id: String, png: Data) {
        guard icons[id] == nil, let image = NSImage(data: png) else { return }
        icons[id] = image
    }

    func setItems(_ next: [IslandItem], phoneTime: Double) {
        clockOffset = phoneTime - Date().timeIntervalSince1970 * 1000
        // What was already there when the phone connected isn't new.
        NotificationCards.shared.ongoingChanged(from: isFirst ? nil : items, to: next)
        isFirst = false
        Ringing.shared.show(next.filter(\.ringing))
        if items != next { items = next }
        AppState.shared.hideShownByIsland()
        // The phone sends them again if they come back.
        let used = Set(next.flatMap(\.images))
        if !icons.keys.allSatisfy(used.contains) { icons = icons.filter { used.contains($0.key) } }
    }

    func setPhone(_ next: PhoneState) {
        if phone != next { phone = next }
        FocusSync.shared.phoneChanged(next.dnd)
    }

    func showVolume(_ next: PhoneVolume) {
        volume = next
        volumeTask?.cancel()
        volumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.volume = nil }
        }
    }

    private func clear() {
        NotificationCards.shared.ongoingChanged(from: nil, to: [])
        Ringing.shared.show([])
        isFirst = true
        items = []
        phone = nil
        FocusSync.shared.phoneChanged(nil)
        icons = [:]
    }
}
