//
//  LinkIcon.swift
//  airsync-mac
//
//  What both devices do together, with the device it's about in the corner. Cards show it in a circle, and the menu bar
//  instead of the phone, like AirSync's chip in the phone's Island.
//

import SwiftUI

struct LinkIcon: Equatable {
    /// SF Symbols don't have this one.
    static let cast = "cast"

    let icon: String
    let badge: String

    static let mirroring = LinkIcon(icon: cast, badge: "iphone")
    static let webcam = LinkIcon(icon: "video.fill", badge: "iphone")

    /// Merged sound, with the device that has the headphones.
    static func merged(_ target: AudioShare.Target) -> LinkIcon {
        LinkIcon(icon: target.onSpeakers ? "speaker.wave.2.fill" : "headphones", badge: target.direction == .toPhone ? "iphone" : "laptopcomputer")
    }

    static func image(_ name: String, size: CGFloat) -> some View {
        Group {
            if name == cast {
                Image(name).resizable().aspectRatio(contentMode: .fit).frame(width: size * 1.15)
            } else {
                Image(systemName: name).font(.system(size: size, weight: .medium))
            }
        }
    }
}

struct LinkIconCircle: View {
    let icon: String
    var badge: String?

    var body: some View {
        LinkIcon.image(icon, size: 16)
            .frame(width: 36, height: 36)
            .background(Circle().fill(Color.accentColor.opacity(0.45)))
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Image(systemName: badge)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(Color.accentColor))
                        .offset(x: 3, y: 2)
                }
            }
    }
}

/// In a single color, for the menu bar.
struct LinkIconGlyph: View {
    let icon: LinkIcon
    let size: CGFloat

    var body: some View {
        LinkIcon.image(icon.icon, size: size)
            .padding(.trailing, size * (icon.badge == "iphone" ? 0.35 : 0.6))
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: icon.badge)
                    .font(.system(size: size * 0.55, weight: .bold))
                    .padding(1)
                    .background(RoundedRectangle(cornerRadius: 2).blendMode(.destinationOut))
                    .offset(y: size * 0.25)
            }
            .compositingGroup()
    }
}
