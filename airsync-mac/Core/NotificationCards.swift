//
//  NotificationCards.swift
//  airsync-mac
//
//  Shows the phone's notifications in the corner of the screen. macOS only lets apps with a paid developer account put
//  someone's photo or another icon on the left, so these are AirSync's own. A quiet copy goes to Notification Center.
//  Ongoing ones, such as a timer, only show for a moment when they start or change.
//  macOS doesn't hide these during Do Not Disturb, so this does.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class NotificationCards: ObservableObject {
    static let shared = NotificationCards()

    struct Card: Identifiable {
        var notification: Notification
        var icon: NSImage?
        var photo: NSImage?
        var picture: NSImage?
        var hidesAt: Date
        var id: String { notification.nid }
    }

    struct Stack: Identifiable {
        let package: String
        /// The newest comes first.
        let cards: [Card]
        var id: String { package }
    }

    @Published private(set) var stacks: [Stack] = []
    /// What goes on on the phone, from Essentials' Island. The menu has all of them.
    @Published private(set) var ongoing: [IslandItem] = []
    /// Timers and alarms, for as long as they ring.
    @Published private(set) var ringing: [IslandItem] = []
    @Published var opened: Set<String> = []
    /// The notification that's being replied to.
    @Published private(set) var replying: String?
    @Published private(set) var isHovered = false

    private static let shownFor: TimeInterval = 7
    private static let stackLimit = 3
    private static let cardLimit = 6

    private var cards: [Card] = []
    private var ongoingHidesAt: [String: Date] = [:]
    /// How far down they reach, or 0 while there are none.
    let height = CurrentValueSubject<CGFloat, Never>(0)
    private var isEmpty: Bool { cards.isEmpty && ongoing.isEmpty && ringing.isEmpty }
    private var panel: NSPanel?
    private var size = CGSize.zero
    private var hider: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []

    private init() {}

    func start() {
        // Also ones that were dismissed on the phone, or that go away as it disconnects.
        AppState.shared.$notifications
            .receive(on: DispatchQueue.main)
            .sink { [weak self] all in
                guard let self, !self.cards.isEmpty else { return }
                let left = Set(all.map(\.nid))
                self.remove { !left.contains($0.id) }
            }
            .store(in: &observers)
        // It has the same ones in it, and is in the same place.
        AppState.shared.$isMenubarWindowOpen
            .merge(with: AppState.shared.$silenceAllNotifications)
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.removeAll() }
            .store(in: &observers)
        // The menu has its own buttons for what rings.
        AppState.shared.$isMenubarWindowOpen
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateRinging() }
            .store(in: &observers)
        TransferPrompt.shared.height
            .merge(with: AudioSharePrompt.shared.height)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.place() }
            .store(in: &observers)
    }

    /// `isNew` is false if only its picture changed.
    func show(_ notification: Notification, icon: NSImage?, isNew: Bool) {
        let index = cards.firstIndex { $0.id == notification.nid }
        guard isNew || index != nil, !FocusSync.shared.isOn, Self.isAllowed(notification.package) else { return }
        let card = Card(
            notification: notification, icon: icon,
            photo: notification.photo.flatMap(NSImage.init(data:)), picture: notification.picture.flatMap(NSImage.init(data:)),
            hidesAt: isNew ? Date(timeIntervalSinceNow: Self.shownFor) : cards[index!].hidesAt
        )
        if isNew {
            SystemSounds.playSound(AppState.shared.notificationSound)
            guard !AppState.shared.isMenubarWindowOpen else { return }
            if let index { cards.remove(at: index) }
            cards.insert(card, at: 0)
            // Earlier ones of the same app stay with it.
            for index in cards.indices where cards[index].notification.package == notification.package { cards[index].hidesAt = card.hidesAt }
            while cards.count > Self.cardLimit, let last = cards.lastIndex(where: { $0.id != replying }) { cards.remove(at: last) }
        } else if let index {
            cards[index] = card
        }
        update()
    }

    /// True if the Island's card already shows it.
    func isOngoing(_ notification: Notification) -> Bool {
        notification.ongoing == true && IslandStore.shared.items.contains { $0.package == notification.package }
    }

    /// `last` is nil if it isn't known what's new.
    func ongoingChanged(from last: [IslandItem]?, to all: [IslandItem]) {
        // Those stay until they stop.
        let next = all.filter { !$0.ringing }
        var shown = ongoing.compactMap { item in next.first { $0.id == item.id } }
        let app = AppState.shared
        if let last, app.showNotificationCards, !app.silenceAllNotifications, !app.isMenubarWindowOpen, !FocusSync.shared.isOn {
            for item in next {
                let before = last.first { $0.id == item.id }
                guard Self.isAllowed(item.package), before == nil || Self.isNextStep(item, after: before!) else { continue }
                ongoingHidesAt[item.id] = Date(timeIntervalSinceNow: Self.shownFor)
                if !shown.contains(where: { $0.id == item.id }) { shown.insert(item, at: 0) }
                cards.removeAll { $0.notification.ongoing == true && $0.notification.package == item.package }
            }
        }
        guard shown != ongoing else { return }
        setOngoing(Array(shown.prefix(Self.stackLimit)))
    }

    /// The switches of each app in AirSync's settings.
    static func isAllowed(_ package: String?) -> Bool {
        guard let package else { return true }
        return AppState.shared.androidApps[package]?.listening != false && UserDefaults.standard.appSilentNotifications[package] != true
    }

    /// The app alerts about it on the phone, or it's something like a ride that arrived. Numbers change all the time.
    private static func isNextStep(_ item: IslandItem, after last: IslandItem) -> Bool {
        if (item.alerts ?? 0) > (last.alerts ?? 0) { return true }
        return item.kind == .live && item.title.filter { !$0.isNumber } != last.title.filter { !$0.isNumber }
    }

    func updateRinging() {
        let next = AppState.shared.isMenubarWindowOpen ? [] : Ringing.shared.items
        guard next != ringing else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { ringing = next }
        updatePanel()
    }

    func hideOngoing(_ id: String) {
        setOngoing(ongoing.filter { $0.id != id })
    }

    private func setOngoing(_ next: [IslandItem]) {
        let isSame = next.map(\.id) == ongoing.map(\.id)
        withAnimation(isSame ? nil : .spring(response: 0.35, dampingFraction: 0.8)) { ongoing = next }
        ongoingHidesAt = ongoingHidesAt.filter { id, _ in next.contains { $0.id == id } }
        update()
    }

    private func removeAll() {
        remove { _ in true }
        if !ongoing.isEmpty { setOngoing([]) }
    }

    func hover(_ isInside: Bool) {
        guard isInside != isHovered else { return }
        isHovered = isInside
        // A moment to come back.
        if !isInside { extend(by: 2.5) }
        scheduleHiding()
    }

    func reply(to id: String?) {
        replying = id
        if id != nil { panel?.makeKey() } else { extend(by: 2.5) }
        scheduleHiding()
    }

    func run(_ action: NotificationAction, of card: Card, text: String? = nil) {
        WebSocketServer.shared.sendNotificationAction(id: card.id, name: action.name, text: text)
        hide(card)
    }

    func open(_ card: Card) {
        if AppState.shared.openAppOnNotificationClick, !MacAppLaunchManager.open(package: card.notification.package) {
            AppWindows.shared.openFromNotification(card.notification.package)
        }
        hide(card)
    }

    func canView(_ card: Card) -> Bool {
        let app = AppState.shared
        return app.adbConnected && app.mirroringPlus && card.notification.package != "com.sameerasw.airsync"
    }

    func view(_ card: Card) {
        if let device = AppState.shared.device {
            ADBConnector.startScrcpy(
                ip: device.ipAddress, port: AppState.shared.adbPort, deviceName: device.name, package: card.notification.package
            )
        }
        hide(card)
    }

    /// Like the one in Notification Center, this also dismisses it on the phone if that's turned on.
    func dismiss(_ stack: [Card]) {
        let ids = Set(stack.map(\.id))
        remove { ids.contains($0.id) }
        for id in ids { AppState.shared.removeNotificationById(id) }
    }

    private func hide(_ card: Card) {
        remove { $0.id == card.id }
    }

    private func remove(where matches: (Card) -> Bool) {
        let left = cards.filter { !matches($0) }
        guard left.count != cards.count else { return }
        cards = left
        if let replying, !left.contains(where: { $0.id == replying }) { self.replying = nil }
        update()
    }

    private func extend(by seconds: TimeInterval) {
        let soonest = Date(timeIntervalSinceNow: seconds)
        for index in cards.indices where cards[index].hidesAt < soonest { cards[index].hidesAt = soonest }
        ongoingHidesAt = ongoingHidesAt.mapValues { max($0, soonest) }
    }

    private func scheduleHiding() {
        hider?.cancel()
        let times = ongoing.compactMap { ongoingHidesAt[$0.id] } + cards.map(\.hidesAt)
        guard !isHovered, replying == nil, let next = times.min() else { return }
        hider = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.05, next.timeIntervalSinceNow)))
            guard let self, !Task.isCancelled else { return }
            let now = Date()
            self.remove { $0.hidesAt <= now }
            let left = self.ongoing.filter { self.ongoingHidesAt[$0.id, default: now] > now }
            if left.count != self.ongoing.count { self.setOngoing(left) }
            self.scheduleHiding()
        }
    }

    private func update() {
        var packages: [String] = []
        for card in cards where !packages.contains(card.notification.package) { packages.append(card.notification.package) }
        // Others are still in Notification Center.
        let next = packages.prefix(Self.stackLimit).map { package in
            Stack(package: package, cards: cards.filter { $0.notification.package == package })
        }
        opened.formIntersection(next.filter { $0.cards.count > 1 }.map(\.package))
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { stacks = next }
        scheduleHiding()
        updatePanel()
    }

    private func updatePanel() {
        guard !isEmpty else {
            isHovered = false
            // Once the last one has faded out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.isEmpty else { return }
                self.panel?.orderOut(nil)
                self.panel = nil
                self.height.send(0)
            }
            return
        }
        guard panel == nil else { return }
        let panel = CardPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: NotificationCardsView { [weak self] size in
            // Not in the middle of a layout.
            DispatchQueue.main.async {
                guard let self, self.size != size else { return }
                self.size = size
                self.place()
            }
        })
        view.sizingOptions = []
        size = NSHostingView(rootView: NotificationCardsView { _ in }).fittingSize
        // As the content view, it would also size the window itself, and both together never finish.
        let container = NSView()
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        panel.contentView = container
        self.panel = panel
        place()
        panel.orderFrontRegardless()
    }

    /// At the top, below the other cards.
    private func place() {
        guard let panel, size.height > 0, let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        // All have the same space around them.
        let above = max(max(TransferPrompt.shared.height.value, AudioSharePrompt.shared.height.value) - 24, 0)
        panel.setFrame(
            NSRect(x: area.maxX - size.width, y: area.maxY - above - size.height, width: size.width, height: size.height), display: true
        )
        if height.value != above + size.height { height.send(above + size.height) }
    }
}

/// Takes the keyboard for a reply, without bringing AirSync to the front.
private final class CardPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
