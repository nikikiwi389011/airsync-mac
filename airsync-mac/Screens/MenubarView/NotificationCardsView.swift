//
//  NotificationCardsView.swift
//  airsync-mac
//
//  The cards of NotificationCards, in the style of the ones about files and sound. Each app has its own stack.
//

import SwiftUI

struct NotificationCardsView: View {
    @ObservedObject private var manager = NotificationCards.shared
    let onSize: (CGSize) -> Void

    var body: some View {
        VStack(spacing: 8) {
            ForEach(manager.ringing) { item in
                RingingCard(item: item)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            ForEach(manager.ongoing) { item in
                IslandCardView(item: item)
                    .overlay(alignment: .topLeading) {
                        if manager.isHovered {
                            CloseButton { manager.hideOngoing(item.id) }.offset(x: -5, y: -5)
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            ForEach(manager.stacks) { stack in
                StackView(stack: stack, isOpen: manager.opened.contains(stack.package))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(width: 320)
        .fixedSize()
        .padding(16)
        .background(HoverArea { manager.hover($0) })
        .onGeometryChange(for: CGSize.self, of: \.size) { onSize($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The panel seldom has the keyboard, which would draw its buttons as if they were disabled.
        .environment(\.controlActiveState, .key)
    }
}

private struct CloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(.regularMaterial))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L("notifications.actions.dismiss"))
    }
}

private struct StackView: View {
    let stack: NotificationCards.Stack
    let isOpen: Bool

    var body: some View {
        VStack(spacing: 8) {
            ForEach(isOpen ? stack.cards : Array(stack.cards.prefix(1))) { card in
                CardView(card: card, others: isOpen || card.id != stack.cards.first?.id ? [] : Array(stack.cards.dropFirst()))
                    .transition(.opacity)
            }
            if isOpen {
                Button { toggle() } label: { MoreLabel(text: L("notifications.card.less"), icon: "chevron.up") }
                    .buttonStyle(.plain)
            }
        }
    }

    private func toggle() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { _ = NotificationCards.shared.opened.remove(stack.package) }
    }
}

private struct MoreLabel: View {
    let text: String
    let icon: String

    var body: some View {
        HStack(spacing: 4) {
            Text(text)
            Image(systemName: icon).font(.system(size: 8, weight: .bold))
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(.primary.opacity(0.08)))
        .contentShape(Capsule())
    }
}

private struct CardView: View {
    @ObservedObject private var manager = NotificationCards.shared
    let card: NotificationCards.Card
    /// Older ones below it in a closed stack.
    let others: [NotificationCards.Card]

    @State private var text = ""
    @State private var isHovered = false
    @FocusState private var isTyping: Bool

    private var notification: Notification { card.notification }
    private var isReplying: Bool { manager.replying == card.id }
    private var replyAction: NotificationAction? { notification.actions.first { $0.type == .reply } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                NotificationCardIcon(card: card)
                VStack(alignment: .leading, spacing: 2) {
                    Text(notification.app)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        // Where the close button comes up.
                        .padding(.trailing, card.picture == nil ? 20 : 0)
                    if !notification.title.isEmpty {
                        Text(notification.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                    }
                    if !notification.body.isEmpty {
                        Text(notification.body)
                            .font(.system(size: 12))
                            .foregroundStyle(.primary.opacity(0.85))
                            .lineLimit(isHovered ? 8 : 3)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let picture = card.picture {
                    Color.clear
                        .overlay { Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill) }
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { manager.open(card) }

            if isReplying, let replyAction {
                HStack(spacing: 8) {
                    TextField(replyAction.name, text: $text, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .lineLimit(1...4)
                        .focused($isTyping)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(RoundedRectangle(cornerRadius: 14).fill(.primary.opacity(0.08)))
                        .onSubmit { send(replyAction) }
                        .onExitCommand { manager.reply(to: nil) }
                        .onAppear { isTyping = true }
                    GlassButtonView(label: L("notifications.card.send"), primary: true) { send(replyAction) }
                        .fixedSize()
                        .disabled(isEmpty)
                }
            } else if isHovered, !buttons.isEmpty || manager.canView(card) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(buttons) { action in
                            GlassButtonView(label: action.name) {
                                if action.type == .reply { manager.reply(to: card.id) } else { manager.run(action, of: card) }
                            }
                        }
                        if manager.canView(card) {
                            GlassButtonView(label: L("notifications.card.view")) { manager.view(card) }
                        }
                    }
                    .fixedSize()
                }
                .scrollClipDisabled(false)
            }

            if !others.isEmpty {
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { _ = manager.opened.insert(notification.package) }
                } label: {
                    MoreLabel(text: String(format: L("notifications.card.more"), others.count), icon: "chevron.down")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            if isHovered {
                CloseButton { manager.dismiss([card] + others) }
                    .padding(8)
            }
        }
        .background(HoverArea { isHovered = $0 })
        .segmentStyle()
        .background(alignment: .bottom) { if !others.isEmpty { edges } }
        .padding(.bottom, others.isEmpty ? 0 : CGFloat(min(others.count, 2)) * 5)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: isHovered)
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: isReplying)
    }

    /// The cards below it.
    private var edges: some View {
        ZStack(alignment: .bottom) {
            ForEach((1...min(others.count, 2)).reversed(), id: \.self) { index in
                RoundedRectangle(cornerRadius: 20)
                    .fill(.regularMaterial)
                    .frame(height: 44)
                    // The rest would shine through the card.
                    .mask(alignment: .bottom) { Rectangle().frame(height: 5) }
                    .padding(.horizontal, CGFloat(index) * 10)
                    .offset(y: CGFloat(index) * 5)
                    .opacity(index == 1 ? 0.9 : 0.6)
            }
        }
    }

    private var buttons: [NotificationAction] { Array(notification.actions.prefix(4)) }

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func send(_ action: NotificationAction) {
        guard !isEmpty else { return }
        manager.reply(to: nil)
        manager.run(action, of: card, text: text)
    }
}

/// Who it's from with the app in the corner, or only the app.
struct NotificationCardIcon: View {
    let card: NotificationCards.Card

    var body: some View {
        if let photo = card.photo {
            Color.clear
                .overlay { Image(nsImage: photo).resizable().aspectRatio(contentMode: .fill) }
                .frame(width: 40, height: 40)
                .clipShape(RoundedRectangle(cornerRadius: card.notification.photoIsPerson ? 20 : 10))
                .overlay(alignment: .bottomTrailing) {
                    if let icon = card.icon {
                        Image(nsImage: icon).resizable()
                            .frame(width: 18, height: 18)
                            .shadow(color: .black.opacity(0.35), radius: 1.5)
                            .offset(x: 4, y: 3)
                    }
                }
        } else if let icon = card.icon {
            Image(nsImage: icon).resizable().frame(width: 40, height: 40)
        } else {
            Image(systemName: "app.badge")
                .font(.system(size: 17, weight: .medium))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.accentColor.opacity(0.45)))
        }
    }
}

/// SwiftUI only notices the pointer in the active window, which this never is.
private struct HoverArea: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) { view.onChange = onChange }

    final class Area: NSView {
        var onChange: ((Bool) -> Void)?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
        }

        // It can have moved away from under the pointer, or under it.
        override func layout() {
            super.layout()
            guard let window else { return }
            let isInside = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
            DispatchQueue.main.async { [weak self] in self?.onChange?(isInside) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func mouseEntered(with event: NSEvent) { onChange?(true) }
        override func mouseExited(with event: NSEvent) { onChange?(false) }
    }
}
