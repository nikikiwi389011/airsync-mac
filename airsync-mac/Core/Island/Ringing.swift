//
//  Ringing.swift
//  airsync-mac
//
//  A timer or alarm that rings on the phone, with a sound until it's stopped on either side.
//  NotificationCards shows it at the top.
//

import AVFoundation
import SwiftUI

@MainActor
final class Ringing {
    static let shared = Ringing()

    private(set) var items: [IslandItem] = []
    /// Only hidden here, so they still ring on the phone.
    private var hidden: Set<String> = []
    private var player: AVAudioPlayer?

    private init() {}

    /// Like on the phone, Do Not Disturb doesn't stop these.
    func show(_ ringing: [IslandItem]) {
        hidden.formIntersection(ringing.map(\.id))
        let next = ringing.filter {
            !hidden.contains($0.id) && !AppState.shared.silenceAllNotifications && NotificationCards.isAllowed($0.package)
        }
        guard next != items else { return }
        items = next
        NotificationCards.shared.updateRinging()
        updateSound()
    }

    func hide(_ item: IslandItem) {
        hidden.insert(item.id)
        show(items)
    }

    private func updateSound() {
        guard !items.isEmpty, AppState.shared.ringForTimers else {
            player?.stop()
            player = nil
            return
        }
        guard player == nil else { return }
        let tone = URL(fileURLWithPath: "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/Ringtones/Radar.m4r")
        // The one for calls, in case macOS moves it.
        let urls = [tone, Bundle.main.url(forResource: "ringtone", withExtension: "wav")].compactMap { $0 }
        player = urls.lazy.compactMap { try? AVAudioPlayer(contentsOf: $0) }.first
        player?.numberOfLoops = -1
        player?.play()
    }
}

struct RingingCard: View {
    let item: IslandItem

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: item.symbol)
                    .font(.system(size: 22, weight: .medium))
                    .symbolEffect(.bounce, options: .repeating.speed(0.6))
                    .frame(width: 50, height: 50)
                    .background(Circle().fill(Color.accentColor.opacity(0.45)))

                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Group {
                        if item.kind == .timer {
                            Text(L("island.timesUp"))
                        } else {
                            TimelineView(.everyMinute) { Text($0.date, format: .dateTime.hour().minute()) }
                        }
                    }
                    .font(.system(size: 26, weight: .semibold, design: .rounded))
                    if let text = item.text {
                        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }

            if !item.actions.isEmpty {
                HStack(spacing: 10) {
                    ForEach(item.actions.indices, id: \.self) { index in
                        let isMain = index == item.actions.indices.last
                        Button { WebSocketServer.shared.pressIslandButton(index, on: item) } label: {
                            Text(item.actions[index])
                                .font(.system(size: 13, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(Capsule().fill(isMain ? Color.accentColor : Color.primary.opacity(0.12)))
                                .foregroundStyle(isMain ? Color.white : Color.primary)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .segmentStyle()
        .overlay(alignment: .topTrailing) {
            Button { Ringing.shared.hide(item) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("island.ringing.hide"))
            .padding(10)
        }
    }
}
