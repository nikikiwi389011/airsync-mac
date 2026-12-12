//
//  AudioSharePrompt.swift
//  airsync-mac
//
//  Asks whether to merge both devices' sound when headphones connect to either one. It floats below the menu bar
//  without taking the keyboard, and goes away if the headphones do.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class AudioSharePrompt {
    static let shared = AudioSharePrompt()

    private var panel: NSPanel?
    private var observer: AnyCancellable?

    func start() {
        observer = AudioShare.shared.$question
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.show($0) }
    }

    private func show(_ target: AudioShare.Target?) {
        panel?.orderOut(nil)
        panel = nil
        guard let target, let screen = NSScreen.main ?? NSScreen.screens.first else { return }

        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: AudioSharePromptView(target: target))
        panel.contentView = view
        let size = view.fittingSize
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
    }
}

private struct AudioSharePromptView: View {
    let target: AudioShare.Target
    @State private var remember = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "headphones")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.accentColor.opacity(0.45)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("audioShare.ask"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(String(format: L(target.direction == .toPhone ? "audioShare.ask.phone" : "audioShare.ask.mac"), target.name))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if target.canRemember {
                Toggle(L("audioShare.remember"), isOn: $remember)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 12))
            } else {
                Text(L("audioShare.cantRemember"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer()
                GlassButtonView(label: L("audioShare.ask.no")) { AudioShare.shared.answer(merge: false, remember: remember) }
                GlassButtonView(label: L("audioShare.ask.yes"), primary: true) { AudioShare.shared.answer(merge: true, remember: remember) }
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .segmentStyle()
        .padding(16)
        // The panel never takes the keyboard, which would draw its buttons as if they were disabled.
        .environment(\.controlActiveState, .key)
    }
}
