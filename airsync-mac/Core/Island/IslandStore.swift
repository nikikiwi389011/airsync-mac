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

    /// nil while Essentials isn't connected.
    @Published private(set) var phone: PhoneStatus?

    /// Set for a moment after a shortcut changes the phone's volume, to show it in the menu bar.
    @Published private(set) var volume: PhoneVolume?
    private var volumeTask: Task<Void, Never>?
    private var nextStatus: AnyCancellable?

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

    func setPhone(_ next: PhoneStatus) {
        clearTask?.cancel()
        clearTask = nil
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

    /// Without Essentials, AirSync's next status has the new volume.
    func showVolumeFromNextStatus() {
        nextStatus = AppState.shared.$status
            .dropFirst()
            .compactMap { $0?.music }
            .first()
            .timeout(.seconds(2), scheduler: DispatchQueue.main)
            .sink { [weak self] music in
                self?.showVolume(PhoneVolume(level: music.volume, muted: music.isMuted))
            }
    }

    /// The song by this name on the phone, if its app says whether it's liked.
    func song(titled title: String) -> PhoneStatus.Song? {
        phone?.media.first { $0.title == title }
    }

    func toggleLike(_ song: PhoneStatus.Song) {
        IslandClient.shared.setLiked(!song.liked, song: song)
        // Shown right away. The phone then sends the real state.
        if let index = phone?.media.firstIndex(of: song) { phone?.media[index].liked.toggle() }
    }

    /// ADB sometimes drops for a moment, so the cards stay for a few seconds unless the phone itself has gone.
    func disconnected() {
        clearTask?.cancel()
        clearTask = nil
        guard isEnabled, AppState.shared.device != nil, phone != nil || !items.isEmpty else { return clear() }
        clearTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.clear() }
        }
    }

    private func clear() {
        items = []
        phone = nil
        FocusSync.shared.phoneChanged(nil)
        // The phone sends every icon again on the next connection.
        icons = [:]
    }
}
