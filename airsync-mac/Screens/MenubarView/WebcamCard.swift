//
//  WebcamCard.swift
//  airsync-mac
//
//  The phone as a webcam, with its lenses. In the menu for as long as it's on, and in the corner for a moment.
//

import SwiftUI

struct WebcamSegmentView: View {
    @ObservedObject private var webcam = Webcam.shared

    var body: some View {
        if webcam.state != .off || webcam.problem != nil { WebcamCard() }
    }
}

struct WebcamCard: View {
    @ObservedObject private var webcam = Webcam.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LinkIconCircle(icon: LinkIcon.webcam.icon, badge: LinkIcon.webcam.badge)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("webcam.title")).font(.system(size: 14, weight: .semibold))
                    Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if webcam.state == .off {
                    GlassButtonView(label: L("notifications.actions.dismiss")) { webcam.dismissProblem() }.fixedSize()
                } else {
                    GlassButtonView(label: L("webcam.stop")) { webcam.stop() }.fixedSize()
                }
            }

            if webcam.state == .on {
                HStack(spacing: 6) {
                    let lenses = webcam.lenses.indices.filter { webcam.lenses[$0].front == webcam.isFront }
                    if lenses.count > 1 {
                        ForEach(lenses, id: \.self) { index in
                            GlassButtonView(label: webcam.lenses[index].label, primary: index == webcam.lens) { webcam.choose(index) }.fixedSize()
                        }
                    }
                    Spacer(minLength: 0)
                    if webcam.hasOtherSide {
                        GlassButtonView(label: L(webcam.isFront ? "webcam.back" : "webcam.front")) { webcam.flip() }.fixedSize()
                    }
                }
                Toggle(isOn: $webcam.centerStage) {
                    Text(L("webcam.centerStage")).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
        }
        .padding(12)
        .segmentStyle()
    }

    private var text: String {
        switch webcam.state {
        case .off: webcam.problem ?? ""
        case .starting: L("webcam.starting")
        case .on: String(format: L("webcam.on"), VirtualCamera.name)
        }
    }
}
