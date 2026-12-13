//
//  AudioSharePrompt.swift
//  airsync-mac
//
//  Asks whether to merge both devices' sound when headphones connect to either one. It floats below the menu bar
//  without taking the keyboard, and goes away if the headphones do. The menu's card shows up in the same place for
//  a moment when merging starts or stops, but not while AirSync mirrors the phone. Neither shows while the menu is open,
//  as it has the same card.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class AudioSharePrompt {
    static let shared = AudioSharePrompt()

    private var panel: NSPanel?
    /// 0 while it's hidden. The cards of files go below it.
    let height = CurrentValueSubject<CGFloat, Never>(0)
    private var observers: Set<AnyCancellable> = []
    private var connection: AudioShare.Target?
    private var hideTask: Task<Void, Never>?

    func start() {
        // A question that's still open comes back once the menu closes.
        AudioShare.shared.$question
            .combineLatest(AppState.shared.$isMenubarWindowOpen) { $1 ? nil : $0 }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.show($0.map { AudioSharePromptView(target: $0) }) }
            .store(in: &observers)
        AppState.shared.$isMenubarWindowOpen
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.show(nil as AudioSharePopup?) }
            .store(in: &observers)
        // Long enough that a quick restart doesn't count.
        AudioShare.shared.objectWillChange
            .debounce(for: .milliseconds(700), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.connectionChanged() }
            .store(in: &observers)
    }

    private func connectionChanged() {
        // Says afterwards what's different.
        guard !AppState.shared.isMirroring else { return }
        let next = AudioShare.shared.connection
        guard next != connection else { return }
        let last = connection
        connection = next
        guard AudioShare.shared.question == nil, !AppState.shared.isMenubarWindowOpen else { return }
        show(AudioSharePopup(stopped: next == nil ? last : nil))
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { self?.show(nil as AudioSharePopup?) }
        }
    }

    private func show(_ content: (some View)?) {
        hideTask?.cancel()
        panel?.orderOut(nil)
        panel = nil
        guard let content, let screen = NSScreen.main ?? NSScreen.screens.first else {
            height.send(0)
            return
        }

        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: content)
        panel.contentView = view
        let size = view.fittingSize
        let area = screen.visibleFrame
        panel.setFrame(NSRect(x: area.maxX - size.width, y: area.maxY - size.height, width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        self.panel = panel
        height.send(size.height)
    }
}

private struct AudioSharePopup: View {
    let stopped: AudioShare.Target?

    var body: some View {
        VStack(spacing: 6) { AudioShareCardView(stopped: stopped) }
            .frame(width: 320)
            .padding(16)
            .environment(\.controlActiveState, .key)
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
