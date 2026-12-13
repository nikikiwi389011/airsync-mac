//
//  MirrorCoverView.swift
//  airsync-mac
//
//  Shown over the mirrored screen instead of plain black, with what's going on and what to do about it.
//

import SwiftUI

struct MirrorCoverView: View {
    @ObservedObject private var cover = MirrorCover.shared
    @ObservedObject private var appState = AppState.shared
    /// Kept while it fades out.
    @State private var last = MirrorCover.Reason.asleep

    var body: some View {
        ZStack {
            if cover.reason != nil {
                ZStack {
                    background
                    ViewThatFits(in: .vertical) {
                        content(cover.reason ?? last, small: false)
                        content(cover.reason ?? last, small: true)
                    }
                    .padding(20)
                }
                .contentShape(Rectangle())
                .onTapGesture { cover.reason == .asleep ? cover.wake() : cover.focusVideo() }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: cover.reason)
        .onChange(of: cover.reason) { _, next in
            if let next { last = next }
        }
    }

    private var background: some View {
        Color.black
            .overlay {
                if let base64 = appState.currentDeviceWallpaperBase64, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .blur(radius: 40)
                        .opacity(0.4)
                }
            }
            .clipped()
    }

    private func content(_ reason: MirrorCover.Reason, small: Bool) -> some View {
        VStack(spacing: small ? 8 : 14) {
            if !small {
                Image(systemName: icon(reason))
                    .font(.system(size: 38, weight: .medium))
                    .padding(.bottom, 4)
            }
            Text(title(reason))
                .font(.system(size: small ? 14 : 18, weight: .semibold, design: .rounded))
            if reason == .passcode { dots }
            Text(text(reason))
                .font(.system(size: small ? 11 : 13))
                .foregroundStyle(.white.opacity(0.75))
                .fixedSize(horizontal: false, vertical: true)
            buttons(reason)
                .padding(.top, small ? 2 : 8)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 300)
        .environment(\.colorScheme, .dark)
    }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<min(cover.typed, 16), id: \.self) { _ in
                Circle().frame(width: 9, height: 9)
            }
        }
        .frame(height: 14)
        .animation(.easeOut(duration: 0.12), value: cover.typed)
        .accessibilityElement()
        .accessibilityLabel(String(format: L("mirrorCover.passcode.typed"), cover.typed))
    }

    @ViewBuilder
    private func buttons(_ reason: MirrorCover.Reason) -> some View {
        VStack(spacing: 8) {
            switch reason {
            case .asleep:
                MirrorCoverButton(label: L("mirrorCover.wake"), systemImage: "sun.max", primary: true) { cover.wake() }
            case .passcode:
                screenButton
                MirrorCoverButton(label: L("mirrorCover.sleep"), systemImage: "moon") { cover.sleep() }
            case .protected:
                MirrorCoverButton(label: L("mirrorCover.back"), systemImage: "chevron.backward", primary: true) { cover.goBack() }
                MirrorCoverButton(label: L("mirrorCover.home"), systemImage: "house") { cover.goHome() }
                screenButton
            }
        }
    }

    /// Only of use if mirroring turned it off.
    @ViewBuilder
    private var screenButton: some View {
        if cover.isScreenOff {
            MirrorCoverButton(label: L("mirrorCover.screen"), systemImage: "iphone") { cover.turnOnScreen() }
        }
    }

    private func icon(_ reason: MirrorCover.Reason) -> String {
        switch reason {
        case .asleep: "moon.zzz.fill"
        case .passcode: "lock.fill"
        case .protected: "eye.slash.fill"
        }
    }

    private func title(_ reason: MirrorCover.Reason) -> String {
        switch reason {
        case .asleep: L("mirrorCover.asleep")
        case .passcode: L("mirrorCover.passcode")
        case .protected(let package):
            if let name = appState.androidApps[package]?.name {
                String(format: L("mirrorCover.protected.app"), name)
            } else {
                L("mirrorCover.protected")
            }
        }
    }

    private func text(_ reason: MirrorCover.Reason) -> String {
        switch reason {
        case .asleep: L("mirrorCover.asleep.text")
        case .passcode:
            L(cover.wasWrong ? "mirrorCover.passcode.wrong"
                : cover.isScreenOff ? "mirrorCover.passcode.text.off" : "mirrorCover.passcode.text")
        case .protected: L(cover.isScreenOff ? "mirrorCover.protected.text.off" : "mirrorCover.protected.text")
        }
    }
}

/// Easy to read on a dark background, even while the window is inactive.
private struct MirrorCoverButton: View {
    let label: String
    var systemImage: String?
    var primary = false
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage { Image(systemName: systemImage) }
                Text(label)
            }
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(primary ? .black : .white)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(.white.opacity(primary ? (isHovering ? 1 : 0.9) : (isHovering ? 0.28 : 0.18)), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
