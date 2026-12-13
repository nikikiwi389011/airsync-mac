import SwiftUI
import AppKit
import Foundation

/// Chooses a device to send files to. FileShareCards shows the rest.
@MainActor
struct QuickShareTransferSheet: View {
    @ObservedObject var manager = QuickShareManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(Localizer.shared.text("quickshare.select_device"))
                    .font(.subheadline)
                Spacer()
                ProgressView()
                    .controlSize(.small)
            }

            RadarView(devices: manager.discoveredDevices) { device in
                manager.sendFiles(urls: manager.transferURLs, to: device)
            }
            .frame(height: 250)

            GlassButtonView(label: Localizer.shared.text("quickshare.cancel"), size: .large) { manager.cancel() }
        }
        .padding(20)
        .frame(minWidth: 350)
        .background {
            VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow).ignoresSafeArea()
        }
    }
}
