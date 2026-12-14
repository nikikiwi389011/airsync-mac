//
//  AppWindowView.swift
//  AirSyncAppWindow
//
//  An Android app in the frame that AirSync's mirror shows on hover, but always there, and narrower.
//

import SwiftUI

struct AppWindowView: View {
    static let headerHeight: CGFloat = 32
    static let margin: CGFloat = 5

    @ObservedObject var model: AppWindowModel
    @ObservedObject private var stream = ScrcpyStreamClient.shared
    @Environment(\.displayScale) private var displayScale
    @State private var isOverBack = false
    let name: String

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { area in
                ZStack {
                    video(in: area.size)
                    if model.state != .open { status.transition(.opacity) }
                }
                .frame(width: area.size.width, height: area.size.height)
                .onAppear { model.resized(to: area.size, scale: displayScale) }
                .onChange(of: area.size) { _, size in model.resized(to: size, scale: displayScale) }
                .onChange(of: displayScale) { _, scale in model.resized(to: area.size, scale: scale) }
            }
            .padding([.horizontal, .bottom], Self.margin)
        }
        .animation(.easeInOut(duration: 0.3), value: model.state)
        .background(.ultraThinMaterial)
        .ignoresSafeArea()
    }

    private var header: some View {
        ZStack {
            Text(name)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .foregroundStyle(.primary.opacity(0.7))
                .lineLimit(1)
                // Next to the window's buttons.
                .padding(.horizontal, 80)
                .allowsHitTesting(false)
            HStack {
                Spacer()
                Button(action: model.back) {
                    Image(systemName: "arrowtriangle.left.fill")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary.opacity(0.8))
                        .frame(width: 24, height: 24)
                        .background(.primary.opacity(isOverBack ? 0.15 : 0), in: .circle)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .onHover { isOverBack = $0 }
                .disabled(model.state != .open)
                .help(L("appWindow.back"))
                .accessibilityLabel(L("appWindow.back"))
                .padding(.trailing, 8)
            }
        }
        .frame(height: Self.headerHeight)
    }

    private func video(in area: CGSize) -> some View {
        let size = CGSize(width: Int(stream.videoWidth), height: Int(stream.videoHeight))
        return MetalVideoView(streamClient: stream)
            .overlay { MirrorDropInView() }
            .overlay(alignment: .bottom) {
                if let status = model.fileStatus {
                    switch status {
                    case .opening: notice { HStack { ProgressView().controlSize(.small); Text(L("appWindow.openingFile")) } }
                    case .failed: notice { Label(L("appWindow.fileFailed"), systemImage: "exclamationmark.circle.fill") }
                    }
                } else if model.isProtected {
                    notice { Label(L("appWindow.protected"), systemImage: "eye.slash") }
                }
            }
            .frame(width: fitted(size, in: area).width, height: fitted(size, in: area).height)
            .clipShape(.rect(cornerRadius: 13, style: .continuous))
            .opacity(model.state == .open ? 1 : 0)
    }

    /// An app can turn its display, and is smaller then. Otherwise it only differs by a few pixels, or for a moment.
    private func fitted(_ video: CGSize, in area: CGSize) -> CGSize {
        guard video.width > 0, video.height > 0, area.width > 0, area.height > 0, !model.isResizing else { return area }
        let ratio = video.width / video.height, wanted = area.width / area.height
        guard abs(ratio / wanted - 1) > 0.04 else { return area }
        return ratio > wanted
            ? CGSize(width: area.width, height: area.width / ratio) : CGSize(width: area.height * ratio, height: area.height)
    }

    private func notice(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.callout.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(white: 0.2), in: .rect(cornerRadius: 18))
            .padding(24)
            .allowsHitTesting(false)
    }

    private var status: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 88, height: 88)
            if case .failed(let reason) = model.state {
                Text(reason)
                    .font(.system(size: 14, weight: .medium, design: .rounded))
                    .foregroundStyle(.primary.opacity(0.8))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 300)
                Button(L("appWindow.retry"), action: model.open)
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .padding()
    }
}
