//
//  AudioShareCardView.swift
//  airsync-mac
//
//  Says where sound is going when either device has headphones, in the style of the Island cards.
//  While AirSync mirrors the phone, the menu says only that.
//

import SwiftUI

struct AudioShareCardView: View {
    @ObservedObject private var share = AudioShare.shared
    @ObservedObject private var appState = AppState.shared
    @ObservedObject private var windows = AppWindows.shared
    /// For the pop-up: what just stopped, in case its headphones are gone.
    var stopped: AudioShare.Target?

    var body: some View {
        Group {
            if appState.isMirroring {
                EmptyView()
            } else if share.isPlayingMirror, windows.isOpen {
                // Like the mirror's own card.
                card(icon: LinkIcon.cast, badge: "iphone", title: L("menu.mirroring"), text: share.problem ?? appState.device?.name ?? "", button: L("menu.mirroring.end")) {
                    windows.closeAll()
                }
            } else if share.isPlayingMirror {
                card(icon: LinkIcon.cast, badge: "iphone", title: L("audioShare.mirror"), text: share.problem ?? L("audioShare.mirror.playing"), button: L("audioShare.stop")) {
                    share.setMirrorSound(false)
                }
            } else if share.isMirroring, !share.isMerged, share.mirrorStopped || share.problem != nil, share.target?.direction != .toMac {
                card(icon: LinkIcon.cast, badge: "iphone", title: L("audioShare.mirror"), text: share.problem ?? L("audioShare.mirror.stopped"), button: L("audioShare.mirror.start")) {
                    share.setMirrorSound(true)
                }
            }

            if share.state == .muted {
                card(icon: "speaker.slash.fill", title: L("audioShare.muted"), text: L("audioShare.muted.text"), button: L("audioShare.unmute")) {
                    share.unmute()
                }
            } else if let target = share.target, share.isEnabled, !appState.isMirroring {
                if share.isMerged, share.state == .sharing {
                    let text = L(target.direction == .toPhone ? "audioShare.sharing.phone" : "audioShare.sharing.mac")
                    card(icon: "headphones", title: target.name, place: place(of: target), text: share.problem ?? text, button: L("audioShare.unmerge")) {
                        share.setMerged(false)
                    }
                } else if share.needsADB {
                    card(icon: "headphones", title: target.name, place: place(of: target), text: L("audioShare.needsADB"))
                } else {
                    card(icon: "headphones", title: target.name, place: place(of: target), text: share.problem ?? L("audioShare.available"), button: L("audioShare.start")) {
                        share.setMerged(true)
                    }
                }
            }

            if let stopped, share.target == nil, share.state == .off, !share.isMirroring {
                card(
                    icon: stopped.isMirror ? LinkIcon.cast : "headphones",
                    badge: stopped.isMirror ? "iphone" : nil,
                    title: stopped.isMirror ? L("audioShare.mirror") : stopped.name,
                    text: L(stopped.isMirror ? "audioShare.mirror.stopped" : "audioShare.available")
                )
            }
        }
        .animation(.interpolatingSpring(stiffness: 200, damping: 30), value: share.state)
    }

    /// Which device the headphones are connected to.
    private func place(of target: AudioShare.Target) -> MenubarCard.Place {
        target.direction == .toPhone
            ? .init(icon: "iphone", name: String(format: L("audioShare.on.phone"), appState.device?.name ?? L("audioShare.on.yourPhone")))
            : .init(icon: "laptopcomputer", name: L("audioShare.on.mac"))
    }

    private func card(
        icon: String, badge: String? = nil, title: String, place: MenubarCard.Place? = nil, text: String, button: String? = nil, action: @escaping () -> Void = {}
    ) -> some View {
        MenubarCard(icon: icon, title: title, place: place, badge: badge, text: text, button: button, action: action)
    }
}

struct MenubarCard: View {
    struct Place {
        let icon: String
        let name: String
    }

    let icon: String
    let title: String
    var place: Place?
    /// Only the icon of a place.
    var badge: String?
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(spacing: 12) {
            LinkIconCircle(icon: icon, badge: place?.icon ?? badge)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                if let place {
                    Text(place.name)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(text)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            // Long names continue on another line.
            .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            if let button { GlassButtonView(label: button, action: action).fixedSize() }
        }
        .padding(12)
        .segmentStyle()
    }
}
