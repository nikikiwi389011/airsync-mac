//
//  AudioShareSettingsView.swift
//  airsync-mac
//
//  Turns on merging both devices' sound, and changes what was chosen for each audio device.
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

                ForEach(share.devices.sorted { $0.name < $1.name }) { device in
                    HStack {
                        Text(label(for: device))
                        Spacer()
                        Picker("", selection: Binding(get: { device.choice }, set: { share.setChoice($0, for: device) })) {
                            Text(L("settings.audioShare.always")).tag(AudioShareChoice.always)
                            Text(L("settings.audioShare.never")).tag(AudioShareChoice.never)
                            Text(L("settings.audioShare.ask")).tag(AudioShareChoice.ask)
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                    .padding(.leading, 24)
                    .contextMenu {
                        Button(L("settings.audioShare.forget")) { share.forget(device) }
                    }
                }
            }
        }
    }

    /// Adds the end of the address if two devices share a name.
    private func label(for device: RememberedAudioDevice) -> String {
        guard let address = device.address, share.devices.filter({ $0.name == device.name }).count > 1 else { return device.name }
        return "\(device.name) (\(address.suffix(5)))"
    }
}
