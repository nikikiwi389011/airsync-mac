//
//  FileShareCards.swift
//  airsync-mac
//
//  Files that another device wants to send, or that are on their way, in the style of the sound dialog.
//  Once they arrived, SharedImagePopupManager shows them at the edge of the screen.
//

import AppKit
import Combine
import SwiftUI

/// The card that asks, in the corner of the screen. It never takes the keyboard. The webcam's card shows there too for a moment.
@MainActor
final class TransferPrompt: ObservableObject {
    static let shared = TransferPrompt()

    /// Something is asked for or on its way. Only choosing a device needs a window.
    @Published private(set) var showsTransfer = false

    /// 0 while there's none. The cards of notifications go below it.
    let height = CurrentValueSubject<CGFloat, Never>(0)
    private var panel: NSPanel?
    private var size = CGSize.zero
    private var late: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []

    private var isEmpty: Bool { !showsTransfer && !Webcam.shared.showsPopup }

    func start() {
        let quickShare = QuickShareManager.shared
        // Several of these change at once.
        AppState.shared.$showingQuickShareTransfer.map { _ in () }
            .merge(with: quickShare.$transferState.map { _ in () }, quickShare.$autoTargetDeviceName.map { _ in () })
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &observers)
        Webcam.shared.$showsPopup
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.updatePanel() }
            .store(in: &observers)
        AudioSharePrompt.shared.height
            .merge(with: AppState.shared.$popupSharedImagesOnLeft.map { _ in 0 })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.place() }
            .store(in: &observers)
    }

    private func update(isLate: Bool = false) {
        let quickShare = QuickShareManager.shared
        let isShown = AppState.shared.showingQuickShareTransfer && quickShare.transferState != .idle
        let isPicking = AppState.shared.showingQuickShareTransfer && quickShare.isPicking
        if AppState.shared.showingQuickSharePicker != isPicking { AppState.shared.showingQuickSharePicker = isPicking }
        var next = isShown && !isPicking
        late?.cancel()
        // Files that nothing was asked about only need this if they take a while.
        if next, !showsTransfer, !isLate, case .receiving = quickShare.transferState {
            next = false
            late = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                if !Task.isCancelled { self?.update(isLate: true) }
            }
        }
        if next != showsTransfer {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { showsTransfer = next }
        }
        updatePanel()
    }

    private func updatePanel() {
        guard !isEmpty else {
            // Once the last one has faded out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, self.isEmpty else { return }
                self.panel?.orderOut(nil)
                self.panel = nil
                self.height.send(0)
            }
            return
        }
        guard panel == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let view = NSHostingView(rootView: FileShareCards { [weak self] size in
            // Not in the middle of a layout.
            DispatchQueue.main.async {
                guard let self, self.size != size else { return }
                self.size = size
                self.place()
            }
        })
        view.sizingOptions = []
        size = NSHostingView(rootView: FileShareCards { _ in }).fittingSize
        // As the content view, it would also size the window itself, and both together never finish.
        let container = NSView()
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        panel.contentView = container
        self.panel = panel
        place()
        panel.orderFrontRegardless()
    }

    /// At the top, below the card about sound if there is one.
    private func place() {
        guard let panel, size.height > 0, let screen = panel.screen ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let area = screen.visibleFrame
        let isLeft = AppState.shared.popupSharedImagesOnLeft
        // Both have the same space around them.
        let above = isLeft ? 0 : max(AudioSharePrompt.shared.height.value - 24, 0)
        panel.setFrame(
            NSRect(x: isLeft ? area.minX : area.maxX - size.width, y: area.maxY - above - size.height, width: size.width, height: size.height),
            display: true
        )
        height.send(isLeft ? 0 : above + size.height)
    }
}

struct FileShareCards: View {
    @ObservedObject private var prompt = TransferPrompt.shared
    @ObservedObject private var quickShare = QuickShareManager.shared
    @ObservedObject private var webcam = Webcam.shared
    let onSize: (CGSize) -> Void

    var body: some View {
        VStack(spacing: 8) {
            if prompt.showsTransfer {
                FileTransferCard(manager: quickShare)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            if webcam.showsPopup {
                WebcamCard()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .frame(width: 320)
        .fixedSize()
        .padding(16)
        .onGeometryChange(for: CGSize.self, of: \.size) { onSize($0) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // The panel never takes the keyboard, which would draw its buttons as if they were disabled.
        .environment(\.controlActiveState, .key)
    }
}

/// Asks, and then shows the progress.
struct FileTransferCard: View {
    @ObservedObject var manager: QuickShareManager

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                LinkIconCircle(icon: icon, badge: "iphone")
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14, weight: .semibold))
                    Text(text)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                        .truncationMode(.middle)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let pin {
                    VStack(spacing: 1) {
                        Text(L("quickshare.card.pin"))
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                        Text(pin)
                            .font(.system(size: 15, weight: .semibold, design: .monospaced))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.primary.opacity(0.08)))
                    .fixedSize()
                }
            }

            switch manager.transferState {
            case .incomingAwaitingConsent(let transfer, _):
                HStack(spacing: 8) {
                    Spacer()
                    GlassButtonView(label: L("quickshare.decline")) { manager.handleUserConsent(transferID: transfer.id, accepted: false) }
                    GlassButtonView(label: L("quickshare.accept"), primary: true) { manager.handleUserConsent(transferID: transfer.id, accepted: true) }
                }
            case .sending, .receiving:
                HStack(spacing: 10) {
                    ProgressView(value: min(max(manager.transferProgress, 0), 1))
                        .animation(.linear(duration: 0.2), value: manager.transferProgress)
                    Text("\(Int(manager.transferProgress * 100))%")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 32, alignment: .trailing)
                    cancel
                }
            case .discovering, .connecting, .awaitingPin:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Spacer()
                    if manager.transferState == .discovering {
                        GlassButtonView(label: L("quickshare.more_devices")) { manager.autoTargetDeviceName = nil }
                    }
                    cancel
                }
            case .idle, .finished, .failed:
                EmptyView()
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .segmentStyle()
    }

    private var cancel: some View {
        GlassButtonView(label: L("quickshare.cancel")) { manager.cancel() }
            .fixedSize()
    }

    private var icon: String {
        switch manager.transferState {
        case .finished: "checkmark"
        case .failed: "exclamationmark"
        default: manager.isReceiving ? "arrow.down" : "arrow.up"
        }
    }

    private var title: String {
        let key = switch manager.transferState {
        case .incomingAwaitingConsent: "quickshare.card.asking"
        case .receiving: "quickshare.card.receiving"
        case .sending: "quickshare.card.sending"
        case .finished: manager.isReceiving ? "quickshare.card.received" : "quickshare.card.sent"
        case .failed: manager.isReceiving ? "quickshare.card.notReceived" : "quickshare.card.notSent"
        case .idle, .discovering, .connecting, .awaitingPin: "quickshare.waiting_for"
        }
        return String(format: L(key), manager.peerName)
    }

    private var text: String {
        switch manager.transferState {
        case .discovering: L("quickshare.searching")
        case .connecting: L("quickshare.connecting")
        case .awaitingPin: L("quickshare.card.accept")
        case .failed(let problem): problem
        default: manager.fileLabel
        }
    }

    private var pin: String? {
        switch manager.transferState {
        case .incomingAwaitingConsent(let transfer, _): transfer.pinCode
        case .awaitingPin(let pin, _): pin
        default: nil
        }
    }
}
