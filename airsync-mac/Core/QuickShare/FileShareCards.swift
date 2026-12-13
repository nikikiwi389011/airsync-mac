//
//  FileShareCards.swift
//  airsync-mac
//
//  Files that another device wants to send, that are on their way, or that arrived, in the style of the sound dialog.
//  Several files sent together share a card. SharedImagePopupManager shows these in the corner of the screen.
//

import SwiftUI

struct FileShareCards: View {
    @ObservedObject private var manager = SharedImagePopupManager.shared
    @ObservedObject private var quickShare = QuickShareManager.shared
    let onSize: (CGSize) -> Void

    var body: some View {
        VStack(spacing: 8) {
            if manager.showsTransfer {
                FileTransferCard(manager: quickShare)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
            // The newest comes first.
            ForEach(manager.activeImages.reversed()) { item in
                ReceivedFilesCard(item: item) { manager.dismiss(imageID: item.id) }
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

/// What arrived, which can be dragged to where it belongs.
struct ReceivedFilesCard: View {
    let item: SharedImageInfo
    let onDismiss: () -> Void

    @State private var thumbnail: NSImage?
    @State private var size = ""
    @State private var isDragged = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                HStack(spacing: 12) {
                    picture
                        .frame(width: 52, height: 52)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(2)
                            .truncationMode(.middle)
                        Text(text)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .opacity(isDragged ? 0.5 : 1)
                .overlay {
                    FileDraggableView(
                        fileURLs: item.fileURLs, thumbnailImage: thumbnail,
                        onDragStarted: { isDragged = true },
                        onDragEnded: { dropped in
                            isDragged = false
                            if dropped { onDismiss() }
                        },
                        onDoubleClick: open
                    )
                }

                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("notifications.actions.dismiss"))
            }

            HStack(spacing: 8) {
                Spacer()
                GlassButtonView(label: L("quickshare.card.copy")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.writeObjects(item.fileURLs as [NSURL])
                    onDismiss()
                }
                GlassButtonView(label: L(item.fileURLs.count == 1 ? "quickshare.card.open" : "quickshare.card.show"), primary: true, action: open)
            }
        }
        .padding(14)
        .frame(width: 320, alignment: .leading)
        .segmentStyle()
        .task(id: item.id) {
            guard let url = item.fileURLs.first else { return }
            let urls = item.fileURLs
            (thumbnail, size) = await Task.detached(priority: .userInitiated) {
                let picture = switch getSharedFileType(for: url) {
                case .image: generateLowQualityThumbnail(at: url, maxPixelSize: 300)
                case .video: generateVideoThumbnail(at: url, maxPixelSize: 300)
                case .other: nil as NSImage?
                }
                return (picture, getFileSizeString(of: urls))
            }.value
        }
    }

    private func open() {
        // Several would open all over the place.
        if item.fileURLs.count == 1, let url = item.fileURLs.first { NSWorkspace.shared.open(url) }
        else { NSWorkspace.shared.activateFileViewerSelecting(item.fileURLs) }
        onDismiss()
    }

    private var title: String {
        item.fileURLs.count == 1 ? item.fileURLs[0].lastPathComponent : String(format: L("quickshare.n_files"), item.fileURLs.count)
    }

    private var text: String {
        [item.sender.map { String(format: L("quickshare.card.from"), $0) }, size.isEmpty ? nil : size].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private var picture: some View {
        if let thumbnail {
            // Doesn't make the card any wider.
            Color.clear.overlay { Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fill) }
        } else if let url = item.fileURLs.first {
            let (icon, color) = getFileIconAndColor(for: url)
            color.opacity(0.2).overlay {
                Image(systemName: icon).font(.system(size: 22)).foregroundStyle(color)
            }
        }
    }
}
