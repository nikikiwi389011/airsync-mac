//
//  AudioShareSettingsView.swift
//  airsync-mac
//
//  Turns on playing this Mac's sound through the phone's headphones, and chooses which of its outputs count.
//

import SwiftUI

struct AudioShareSettingsView: View {
    @ObservedObject private var share = AudioShare.shared

    var body: some View {
        VStack(spacing: 8) {
            SettingsToggleView(name: L("settings.audioShare"), icon: "headphones", isOn: $share.isEnabled)

            Text(L("settings.audioShare.info"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)

            if share.isEnabled {
                if let problem = share.problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                ForEach(share.outputs.keys.sorted(), id: \.self) { name in
                    Toggle(isOn: Binding(get: { share.outputs[name] ?? false }, set: { share.setOutput(name, allowed: $0) })) {
                        Text(name).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .padding(.leading, 24)
                    .contextMenu {
                        Button(L("settings.audioShare.forget")) { share.forgetOutput(name) }
                    }
                }
            }
        }
    }
}
