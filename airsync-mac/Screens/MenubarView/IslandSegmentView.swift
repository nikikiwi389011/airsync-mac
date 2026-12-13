//
//  IslandSegmentView.swift
//  airsync-mac
//
//  Cards for the phone's Island items, in the style of the call and music cards.
//

import SwiftUI

struct IslandSegmentView: View {
    @ObservedObject private var store = IslandStore.shared

    var body: some View {
        if !store.items.isEmpty {
            VStack(spacing: 6) {
                ForEach(store.items) { item in
                    IslandCardView(item: item)
                        .transition(.scale(scale: 0.95).combined(with: .opacity))
                }
            }
            .animation(.interpolatingSpring(stiffness: 200, damping: 30), value: store.items.map(\.id))
        }
    }
}

struct IslandCardView: View {
    let item: IslandItem
    @ObservedObject private var store = IslandStore.shared

    var body: some View {
        if item.hasOwnLook { ownLook } else { standard }
    }

    /// Laid out like the app's notification on the phone, for the ones Essentials shows as they are, such as Transit.
    private var ownLook: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let image = store.image(item.appIcon) {
                    Image(nsImage: image).resizable().scaledToFit()
                } else {
                    IslandIconView(item: item, size: 40)
                }
            }
            .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 9) {
                    if let image = store.image(item.titleIcon) {
                        glyph(image, height: 22)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        if let overline = item.overline {
                            Text(overline).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Text(item.title).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        HStack(spacing: 5) {
                            if let badge = store.image(item.badge) {
                                Image(nsImage: badge).resizable().scaledToFit().frame(height: 17)
                            }
                            if let text = item.text {
                                Text(text).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                    }
                }
                .frame(minHeight: 40)

                if let bar = store.image(item.bar) {
                    Image(nsImage: bar).resizable().scaledToFit().frame(maxWidth: .infinity)
                }

                if item.footStart != nil || item.footEnd != nil {
                    HStack {
                        Text(item.footStart ?? "")
                        Spacer(minLength: 8)
                        Text(item.footEnd ?? "")
                    }
                    .font(.system(size: 13, weight: .bold))
                    .lineLimit(1)
                }

                if !item.actions.isEmpty {
                    HStack(spacing: 8) {
                        ForEach(item.actions.indices, id: \.self) { actionButton($0) }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .padding(14)
        .segmentStyle()
    }

    private var standard: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                IslandIconView(item: item, size: 36)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if let image = store.image(item.titleIcon) {
                            glyph(image, height: 14)
                        }
                        Text(item.title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(item.text == nil ? 2 : 1)
                    }
                    if item.text != nil || item.badge != nil || item.app != nil {
                        HStack(spacing: 5) {
                            if let badge = store.image(item.badge) {
                                Image(nsImage: badge)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 14)
                            }
                            if let text = item.text ?? item.app {
                                Text(text)
                                    .font(.system(size: 11))
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }

                Spacer(minLength: 8)

                IslandValueText(item: item)
                    .font(.system(size: item.timer != nil ? 22 : 15, weight: .semibold, design: .rounded))
                    .layoutPriority(1)

                // One button fits beside the value, which keeps the card to a single line.
                if item.actions.count == 1 { actionButton(0) }
            }

            if item.progress != nil || item.indeterminate {
                IslandProgressBar(item: item)
            }

            if item.actions.count > 1 {
                HStack(spacing: 8) {
                    ForEach(item.actions.indices, id: \.self) { actionButton($0) }
                }
            }
        }
        .padding(12)
        .segmentStyle()
        .overlay {
            if item.ringing {
                RoundedRectangle(cornerRadius: 20).strokeBorder(Color.accentColor, lineWidth: 2)
            }
        }
    }

    private func actionButton(_ index: Int) -> some View {
        GlassButtonView(label: item.actions[index]) {
            WebSocketServer.shared.pressIslandButton(index, on: item)
        }
    }

    private func glyph(_ image: NSImage, height: CGFloat) -> some View {
        Image(nsImage: image)
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(height: height)
    }
}

/// The item's own icon, or a symbol for its kind.
struct IslandIconView: View {
    let item: IslandItem
    let size: CGFloat
    @ObservedObject private var store = IslandStore.shared

    var body: some View {
        if let image = store.image(item.icon), !item.glyph {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        } else {
            ZStack {
                Circle().fill(Color.accentColor.opacity(0.45))
                if let image = store.image(item.icon) {
                    Image(nsImage: image)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .padding(size * 0.22)
                } else {
                    Image(systemName: item.symbol)
                        .font(.system(size: size * 0.46, weight: .medium))
                }
            }
            .foregroundStyle(.primary)
            .frame(width: size, height: size)
        }
    }
}

/// The item's short value. Clocks tick here, so the phone doesn't have to send every second.
struct IslandValueText: View {
    let item: IslandItem
    var onLengthChange: (() -> Void)?
    @ObservedObject private var store = IslandStore.shared

    var body: some View {
        if let interval = item.refreshInterval {
            TimelineView(.periodic(from: store.tickStart(for: item, interval: interval), by: interval)) { context in
                label(store.phoneNow(context.date))
            }
        } else {
            label(store.phoneNow())
        }
    }

    @ViewBuilder
    private func label(_ now: Double) -> some View {
        if let text = item.shortText(now: now) {
            Text(text)
                .monospacedDigit()
                .lineLimit(1)
                .onChange(of: text.count, initial: true) { onLengthChange?() }
        }
    }
}

private struct IslandProgressBar: View {
    let item: IslandItem

    var body: some View {
        if item.indeterminate {
            ProgressView()
                .progressViewStyle(.linear)
        } else {
            let progress = item.progress ?? 0
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    if let segments = item.segments, segments.count > 1 {
                        ForEach(Array(segments.enumerated()), id: \.offset) { _, part in
                            let color = part.color.map(Color.init(islandRGB:)) ?? .accentColor
                            let width = max(0, (part.end - part.start) * proxy.size.width - 3)
                            let filled = min(width, max(0, (progress - part.start) * proxy.size.width))
                            ZStack(alignment: .leading) {
                                Capsule().fill(color.opacity(0.28))
                                Capsule().fill(color).frame(width: filled)
                            }
                            .frame(width: width)
                            .offset(x: part.start * proxy.size.width)
                        }
                    } else {
                        Capsule().fill(Color.primary.opacity(0.15))
                        Capsule().fill(Color.accentColor).frame(width: proxy.size.width * progress)
                    }
                }
            }
            .frame(height: 6)
            .animation(.easeInOut(duration: 0.3), value: progress)
            .accessibilityElement()
            .accessibilityValue("\(Int(progress * 100))%")
        }
    }
}

private extension Color {
    init(islandRGB rgb: Int) {
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}
