//
//  AudioShareCardView.swift
//  airsync-mac
//
//  Says where sound is going when either device has headphones, in the style of the Island cards.
//

import SwiftUI

struct AudioShareCardView: View {
    @ObservedObject private var share = AudioShare.shared

    var body: some View {
        Group {
            if share.state == .muted {
                card(icon: "speaker.slash.fill", title: L("audioShare.muted"), text: L("audioShare.muted.text"), button: L("audioShare.unmute")) {
                    share.unmute()
                }
            } else if let target = share.target, share.isEnabled {
                if share.state == .sharing {
                    let text = L(target.direction == .toPhone ? "audioShare.sharing.phone" : share.isWaiting ? "audioShare.waiting" : "audioShare.sharing.mac")
                    card(icon: "headphones", title: target.name, text: share.problem ?? text, button: L("audioShare.stop")) {
                        share.setMerged(false)
                    }
                } else if share.needsADB {
                    card(icon: "headphones", title: target.name, text: L("audioShare.needsADB"))
                } else {
                    card(icon: "headphones", title: target.name, text: share.problem ?? L("audioShare.available"), button: L("audioShare.start")) {
                        share.setMerged(true)
                    }
                }
            }
        }
        .animation(.interpolatingSpring(stiffness: 200, damping: 30), value: share.state)
    }

    private func card(icon: String, title: String, text: String, button: String? = nil, action: @escaping () -> Void = {}) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.accentColor.opacity(0.45)))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .lineLimit(1)
                Text(text)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(3)
            }

            Spacer(minLength: 8)

            if let button { GlassButtonView(label: button, action: action) }
        }
        .padding(12)
        .segmentStyle()
    }
}
