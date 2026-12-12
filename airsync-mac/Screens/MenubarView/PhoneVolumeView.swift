//
//  PhoneVolumeView.swift
//  airsync-mac
//
//  The phone's volume in the menu bar, shown for a moment while shortcuts change it.
//

import SwiftUI

struct PhoneVolumeView: View {
    let volume: PhoneVolume
    let fontSize: CGFloat

    var body: some View {
        let level = volume.muted ? 0 : volume.level
        HStack(spacing: 6) {
            Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.wave.3.fill", variableValue: Double(level) / 100)
                .font(.system(size: fontSize))
                .frame(width: fontSize * 1.7, alignment: .leading)
            Capsule()
                .fill(Color.primary.opacity(0.25))
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary)
                        .frame(width: 60 * CGFloat(level) / 100)
                }
                .clipShape(Capsule())
                .frame(width: 60, height: 4)
            // Wide enough for 100%, so the pill keeps its size.
            Text("\(level)%")
                .font(.system(size: fontSize - 1, design: .monospaced))
                .frame(width: fontSize * 2.7, alignment: .trailing)
        }
        .fixedSize()
    }
}
