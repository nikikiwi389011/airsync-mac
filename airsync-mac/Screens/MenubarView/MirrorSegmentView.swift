//
//  MirrorSegmentView.swift
//  airsync-mac
//
//  Shown for as long as AirSync mirrors the phone, wherever the mirror is.
//

import SwiftUI

struct MirrorSegmentView: View {
    @ObservedObject private var appState = AppState.shared

    var body: some View {
        if appState.isMirroring {
            MenubarCard(
                icon: LinkIcon.mirroring.icon,
                title: L("menu.mirroring"),
                badge: LinkIcon.mirroring.badge,
                text: appState.device?.name ?? "",
                button: L("menu.mirroring.end"),
                action: appState.endMirroring
            )
        }
    }
}
