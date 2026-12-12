//
//  NowPlayingAppsView.swift
//  airsync-mac
//
//  Chooses which Mac apps send their playback controls to the phone.
//

import AppKit
import SwiftUI

struct NowPlayingAppsView: View {
    @ObservedObject private var filter = NowPlayingFilter.shared

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Label(L("settings.nowPlaying.apps"), systemImage: "app.badge.checkmark")
                Spacer()
                GlassButtonView(label: L("settings.nowPlaying.addApp"), systemImage: "plus", action: { filter.chooseApp() })
            }
            .help(L("settings.nowPlaying.apps.info"))

            if filter.apps.isEmpty {
                Text(L("settings.nowPlaying.empty"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ForEach(filter.apps, id: \.self) { id in
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                    HStack {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable()
                            .frame(width: 20, height: 20)
                        Text(FileManager.default.displayName(atPath: url.path))
                        Spacer()
                        Toggle("", isOn: Binding(get: { filter.isAllowed(id) }, set: { filter.setAllowed(id, $0) }))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                    .padding(.leading, 24)
                }
            }
        }
    }
}
