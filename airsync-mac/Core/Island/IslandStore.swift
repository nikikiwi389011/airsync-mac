//
//  IslandStore.swift
//  airsync-mac
//
//  The Island items shown now, with their icons.
//

import AppKit
import Combine
import Foundation

@MainActor
final class IslandStore: ObservableObject {
    static let shared = IslandStore()

    @Published private(set) var items: [IslandItem] = []
    @Published private(set) var icons: [String: NSImage] = [:]

    @Published var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: "islandEnabled") }
    }
    @Published var showInMenuBar: Bool {
        didSet { UserDefaults.standard.set(showInMenuBar, forKey: "islandShowInMenuBar") }
    }

    /// Phone clock minus Mac clock, in milliseconds.
    private var clockOffset: Double = 0
    // Clears the cards if the phone doesn't come back.
    private var clearTask: Task<Void, Never>?

    private init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: "islandEnabled") as? Bool ?? true
        showInMenuBar = defaults.object(forKey: "islandShowInMenuBar") as? Bool ?? true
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
        clearTask?.cancel()
        clearTask = nil
        clockOffset = phoneTime - Date().timeIntervalSince1970 * 1000
        if items != next { items = next }
    }

    /// ADB sometimes drops for a moment, so the cards stay for a few seconds unless the phone itself has gone.
    func disconnected() {
        clearTask?.cancel()
        clearTask = nil
        guard isEnabled, AppState.shared.device != nil, !items.isEmpty else { return clear() }
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.clear() }
        }
    }

    private func clear() {
        items = []
        // The phone sends every icon again on the next connection.
        icons = [:]
    }
}
