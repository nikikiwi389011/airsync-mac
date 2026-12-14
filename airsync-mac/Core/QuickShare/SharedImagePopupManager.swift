//
//  SharedImagePopupManager.swift
//  AirSync
//
//  Created by Sameera Sandakelum on 2026-05-21.
//

import SwiftUI
import AppKit
import Foundation
import UniformTypeIdentifiers
import Combine
import ImageIO
import AVFoundation

// MARK: - File Type Classification

nonisolated enum SharedFileType {
    case image
    case video
    case other
}

nonisolated func getSharedFileType(for url: URL) -> SharedFileType {
    let ext = url.pathExtension.lowercased()
    let imageExts = ["jpg", "jpeg", "png", "gif", "bmp", "tiff", "heic", "webp", "avif", "svg"]
    let videoExts = ["mp4", "mov", "m4v", "avi", "mkv", "wmv", "flv", "webm", "ts", "3gp"]
    if imageExts.contains(ext) { return .image }
    if videoExts.contains(ext) { return .video }
    if let uti = UTType(filenameExtension: ext) {
        if uti.conforms(to: .image) { return .image }
        if uti.conforms(to: .movie) || uti.conforms(to: .video) { return .video }
    }
    return .other
}


// MARK: - High Performance Image Helpers

nonisolated func generateLowQualityThumbnail(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
    guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true
    ]
    guard let cgImage = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, options as CFDictionary) else { return nil }
    return NSImage(cgImage: cgImage, size: .zero)
}

// MARK: - Video Thumbnail Helper

nonisolated func generateVideoThumbnail(at url: URL, maxPixelSize: CGFloat) -> NSImage? {
    let asset = AVURLAsset(url: url)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)

    let times: [CMTime] = [CMTime(seconds: 1, preferredTimescale: 600), .zero]
    for t in times {
        if let cg = try? generator.copyCGImage(at: t, actualTime: nil) {
            return NSImage(cgImage: cg, size: .zero)
        }
    }
    return nil
}


// MARK: - File Metadata Helpers

nonisolated func getFileSizeString(of urls: [URL]) -> String {
    let bytes = urls.compactMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize }.reduce(0, +)
    guard bytes > 0 else { return "" }
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: Int64(bytes))
}

func getFileIconAndColor(for url: URL) -> (String, Color) {
    let ext = url.pathExtension.lowercased()
    switch ext {
    case "pdf": return ("doc.richtext", .red)
    case "zip", "rar", "7z", "tar", "gz": return ("archivebox", .orange)
    case "mp3", "aac", "flac", "wav", "ogg", "m4a": return ("waveform", .purple)
    case "txt", "md", "rtf": return ("doc.text", .blue)
    case "csv", "xlsx", "xls", "numbers": return ("tablecells", Color(red: 0.2, green: 0.7, blue: 0.3))
    case "doc", "docx", "pages": return ("doc.fill", .blue)
    case "ppt", "pptx", "key": return ("rectangle.on.rectangle", .orange)
    case "dmg", "pkg", "app": return ("shippingbox", .gray)
    case "swift", "kt", "py", "js", "ts", "html", "css", "json", "xml": return ("chevron.left.forwardslash.chevron.right", .cyan)
    case "apk": return ("iphone.gen1", Color(red: 0.4, green: 0.8, blue: 0.4))
    default:
        if let uti = UTType(filenameExtension: ext) {
            if uti.conforms(to: .audio) { return ("waveform", .purple) }
            if uti.conforms(to: .archive) { return ("archivebox", .orange) }
        }
        return ("doc", .secondary)
    }
}

// MARK: - Data Model

public struct SharedImageInfo: Identifiable, Equatable {
    public let id = UUID()
    /// Sent or taken together. Empty while it's only on the phone.
    public var fileURLs: [URL]
    /// A large one that only comes here once it's needed.
    var remote: PhoneFile?

    public static func == (a: SharedImageInfo, b: SharedImageInfo) -> Bool { a.id == b.id && a.fileURLs == b.fileURLs }
}

// MARK: - Custom AppKit Drag & Drop View Wrapper

struct FileDraggableView: NSViewRepresentable {
    let fileURLs: [URL]
    /// Comes from the phone once it's dropped, if there are no files yet.
    var remote: PhoneFile?
    let thumbnailImage: NSImage?
    let onDragStarted: () -> Void
    let onDragEnded: (Bool) -> Void
    var onDoubleClick: () -> Void = {}

    func makeNSView(context: Context) -> DraggableNSView {
        let view = DraggableNSView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ nsView: DraggableNSView, context: Context) {
        nsView.fileURLs = fileURLs
        nsView.remote = remote
        nsView.thumbnailImage = thumbnailImage
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
        nsView.onDoubleClick = onDoubleClick
    }

    class DraggableNSView: NSView, NSDraggingSource, NSFilePromiseProviderDelegate {
        var fileURLs: [URL] = []
        var remote: PhoneFile?
        /// Asked for on another queue.
        nonisolated(unsafe) private var promised: PhoneFile?
        var thumbnailImage: NSImage?
        var onDragStarted: (() -> Void)?
        var onDragEnded: ((Bool) -> Void)?
        var onDoubleClick: (() -> Void)?
        private var isDragging = false

        // The cards are never in the active window.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 { onDoubleClick?() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard !isDragging, !fileURLs.isEmpty || remote != nil else { return }
            isDragging = true
            onDragStarted?()
            let point = convert(event.locationInWindow, from: nil)
            if fileURLs.isEmpty, let remote {
                promised = remote
                let type = UTType(filenameExtension: (remote.name as NSString).pathExtension) ?? .data
                let item = NSDraggingItem(pasteboardWriter: NSFilePromiseProvider(fileType: type.identifier, delegate: self))
                item.setDraggingFrame(NSRect(x: point.x - 60, y: point.y - 60, width: 120, height: 120), contents: thumbnailImage)
                beginDraggingSession(with: [item], event: event, source: self)
                return
            }
            let items = fileURLs.enumerated().map { index, url in
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                let image = (index == 0 ? thumbnailImage : nil) ?? NSWorkspace.shared.icon(forFile: url.path)
                let scale = min(1, 120 / max(image.size.width, image.size.height, 1))
                let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
                let offset = CGFloat(min(index, 3)) * 8
                item.setDraggingFrame(
                    NSRect(x: point.x - size.width / 2 + offset, y: point.y - size.height / 2 - offset, width: size.width, height: size.height),
                    contents: image
                )
                return item
            }
            beginDraggingSession(with: items, event: event, source: self)
        }

        nonisolated func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
            promised?.name ?? "File"
        }

        nonisolated func filePromiseProvider(
            _ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void
        ) {
            guard let promised else { return completionHandler(CocoaError(.fileNoSuchFile)) }
            nonisolated(unsafe) let done = completionHandler
            Task {
                do {
                    try await PhonePhotos.download(promised, to: url)
                    done(nil)
                } catch {
                    print("[phone-photos] Couldn't get \(promised.name): \(error)")
                    done(error)
                }
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            isDragging = false
            onDragEnded?(!operation.isEmpty)
        }
    }
}

// MARK: - Manager

/// The cards at the edge of the screen: files that arrived, and what was taken on the phone.
@MainActor
public class SharedImagePopupManager: NSObject, ObservableObject {
    public static let shared = SharedImagePopupManager()

    @Published public var activeImages: [SharedImageInfo] = []

    private var window: NSPanel?
    private var dismissTimer: Timer?

    private var windowHeight: CGFloat {
        let count = activeImages.count
        if count <= 1 {
            return 200
        } else {
            return CGFloat(130 + (count - 1) * 80 + 40)
        }
    }

    private var observers: Set<AnyCancellable> = []

    private override init() {
        super.init()
        NotificationCards.shared.height
            .merge(with: AppState.shared.$popupSharedImagesOnLeft.map { _ in 0 })
            .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.updateWindowPosition() }
            .store(in: &observers)
    }

    /// In the middle, or further down if the cards of notifications reach that far.
    private func y(in area: NSRect, height: CGFloat, onLeft: Bool) -> CGFloat {
        let middle = area.midY - height / 2
        let below = onLeft ? 0 : max(NotificationCards.shared.height.value, TransferPrompt.shared.height.value)
        return max(area.minY, min(middle, area.maxY - below - height))
    }

    func replace(_ id: UUID, with urls: [URL]) {
        guard let index = activeImages.firstIndex(where: { $0.id == id }) else { return }
        activeImages[index].fileURLs = urls
    }

    /// Files that came together are a card each, unless there are too many. Photos taken together always share one.
    public func show(fileURLs: [URL], together: Bool = false) {
        guard !fileURLs.isEmpty else { return }
        if together || fileURLs.count > AppState.shared.sharedImagePopupsLimit {
            show(SharedImageInfo(fileURLs: fileURLs))
        } else {
            fileURLs.forEach { show(SharedImageInfo(fileURLs: [$0])) }
        }
    }

    func show(_ newImage: SharedImageInfo) {
        let limit = AppState.shared.sharedImagePopupsLimit

        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
            while self.activeImages.count >= limit {
                self.activeImages.removeFirst()
            }
            self.activeImages.append(newImage)
        }

        self.resetTimer()

        if self.window == nil {
            let windowWidth: CGFloat = 300
            let h = self.windowHeight

            let screen = NSScreen.main ?? NSScreen.screens.first
            let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)

            let onLeft = AppState.shared.popupSharedImagesOnLeft
            let targetX = onLeft ? screenFrame.minX : (screenFrame.maxX - windowWidth)
            let targetY = y(in: screenFrame, height: h, onLeft: onLeft)

            let startFrame = NSRect(x: targetX, y: targetY, width: windowWidth, height: h)

            let panel = NSPanel(
                contentRect: startFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.alphaValue = 1.0

            let hostingView = NSHostingView(rootView: SharedImageOverlayView())
            hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: h)
            panel.contentView = hostingView

            self.window = panel
            panel.orderFrontRegardless()
        } else {
            self.updateWindowPosition()
        }
    }

    public func dismiss(imageID: UUID) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
            self.activeImages.removeAll { $0.id == imageID }
        }

        if self.activeImages.isEmpty {
            self.cancelTimer()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self = self else { return }
                if self.activeImages.isEmpty {
                    self.window?.close()
                    self.window = nil
                }
            }
        }
    }

    public func dismissAll() {
        self.cancelTimer()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
            self.activeImages.removeAll()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self = self else { return }
            if self.activeImages.isEmpty {
                self.window?.close()
                self.window = nil
            }
        }
    }

    public func updateWindowPosition() {
        guard let panel = self.window else { return }
        let windowWidth: CGFloat = 300
        let h = self.windowHeight

        let screen = NSScreen.main ?? NSScreen.screens.first
        let screenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1920, height: 1080)

        let onLeft = AppState.shared.popupSharedImagesOnLeft
        let targetX = onLeft ? screenFrame.minX : (screenFrame.maxX - windowWidth)
        let targetY = y(in: screenFrame, height: h, onLeft: onLeft)

        panel.setFrame(NSRect(x: targetX, y: targetY, width: windowWidth, height: h), display: true, animate: true)

        if let hostingView = panel.contentView as? NSHostingView<SharedImageOverlayView> {
            hostingView.frame = NSRect(x: 0, y: 0, width: windowWidth, height: h)
        }
    }

    private func resetTimer() {
        self.cancelTimer()
        self.dismissTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                self?.dismissAll()
            }
        }
    }

    private func cancelTimer() {
        self.dismissTimer?.invalidate()
        self.dismissTimer = nil
    }
}

// MARK: - SwiftUI Main Overlay View

struct SharedImageOverlayView: View {
    @ObservedObject var manager = SharedImagePopupManager.shared
    @ObservedObject var appState = AppState.shared
    @State private var isDeckHovered = false
    @State private var hoveredCardID: UUID? = nil

    var body: some View {
        let onLeft = appState.popupSharedImagesOnLeft
        let isExpanded = isDeckHovered || hoveredCardID != nil

        ZStack(alignment: .bottom) {
            // Narrow edge strip — only the visible peeking area triggers deck expansion.
            // Placed BEHIND the cards so it does not block clicks, drags, or card-specific hover.
            if !manager.activeImages.isEmpty {
                HStack(spacing: 0) {
                    if !onLeft { Spacer(minLength: 0).allowsHitTesting(false) }
                    Rectangle()
                        .fill(Color.clear)
                        .frame(width: 45) // Placed behind, generous 45px strip makes hover trigger incredibly easy and reliable
                        .contentShape(Rectangle())
                        .onHover { hovering in
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
                                self.isDeckHovered = hovering
                            }
                        }
                    if onLeft { Spacer(minLength: 0).allowsHitTesting(false) }
                }
                .frame(width: 300)
                .frame(maxHeight: .infinity)
                .allowsHitTesting(true)
            }

            if !manager.activeImages.isEmpty {
                let images = manager.activeImages
                let count = images.count

                ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                    SharedImageCardView(
                        image: image,
                        index: index,
                        totalCount: count,
                        isDeckHovered: isExpanded,
                        onLeft: onLeft,
                        onHoverChanged: { isHovering in
                            if isHovering {
                                hoveredCardID = image.id
                            } else if hoveredCardID == image.id {
                                hoveredCardID = nil
                            }
                        },
                        onDismiss: {
                            manager.dismiss(imageID: image.id)
                        }
                    )
                    .transition(.asymmetric(
                        insertion: .move(edge: onLeft ? .leading : .trailing).combined(with: .opacity),
                        removal: .move(edge: onLeft ? .leading : .trailing).combined(with: .opacity)
                    ))
                }
            }
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity)
    }
}

// MARK: - SwiftUI Individual Card View

struct SharedImageCardView: View {
    let image: SharedImageInfo
    let index: Int
    let totalCount: Int
    let isDeckHovered: Bool
    let onLeft: Bool
    let onHoverChanged: (Bool) -> Void
    let onDismiss: () -> Void

    @State private var isHovered = false
    @State private var isPressed = false
    @State private var fileType: SharedFileType = .other
    @State private var thumbnailImage: NSImage? = nil
    @State private var fileSizeString: String = ""
    @State private var isLoading = true
    @State private var isFetching = false

    /// What to look at, or nil while it's only on the phone.
    private var fileURL: URL? { image.fileURLs.first }

    private var fileName: String {
        if image.fileURLs.count > 1 { return String(format: L("quickshare.n_files"), image.fileURLs.count) }
        return fileURL?.lastPathComponent ?? image.remote?.name ?? ""
    }

    private func dismissAfter(_ use: @escaping ([URL]) -> Void) {
        if !image.fileURLs.isEmpty {
            use(image.fileURLs)
            onDismiss()
        } else if let remote = image.remote, !isFetching {
            isFetching = true
            Task {
                if let url = await PhonePhotos.shared.fetch(remote) {
                    use([url])
                    onDismiss()
                } else {
                    isFetching = false
                }
            }
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if onLeft {
                cardContent
                    .contentShape(RoundedRectangle(cornerRadius: 16))
                    .onHover { hovering in
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.65)) {
                            self.isHovered = hovering
                        }
                        onHoverChanged(hovering)
                    }
                    .padding(.leading, -offsetXBase)
                    .padding(.bottom, -offsetY)
                Spacer(minLength: 0).allowsHitTesting(false)
            } else {
                Spacer(minLength: 0).allowsHitTesting(false)
                cardContent
                    .contentShape(RoundedRectangle(cornerRadius: 16))
                    .onHover { hovering in
                        withAnimation(.spring(response: 0.4, dampingFraction: 0.65)) {
                            self.isHovered = hovering
                        }
                        onHoverChanged(hovering)
                    }
                    .padding(.trailing, -offsetXBase)
                    .padding(.bottom, -offsetY)
            }
        }
        .frame(width: 300)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .zIndex(Double(index))
        .animation(.spring(response: 0.4, dampingFraction: 0.65), value: isHovered)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: isPressed)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: isDeckHovered)
        .onAppear {
            guard let url = fileURL else {
                fileType = .video
                thumbnailImage = image.remote?.picture.flatMap(NSImage.init(data:))
                isLoading = false
                return
            }
            let urls = image.fileURLs
            DispatchQueue.global(qos: .userInteractive).async {
                let detectedType = getSharedFileType(for: url)
                let sizeStr = getFileSizeString(of: urls)
                var thumb: NSImage? = nil

                switch detectedType {
                case .image:
                    thumb = generateLowQualityThumbnail(at: url, maxPixelSize: 300)
                case .video:
                    thumb = generateVideoThumbnail(at: url, maxPixelSize: 300)
                case .other:
                    break
                }

                DispatchQueue.main.async {
                    self.fileType = detectedType
                    self.thumbnailImage = thumb
                    self.fileSizeString = sizeStr
                    self.isLoading = false
                }
            }
        }
    }

    private var cardContent: some View {
        ZStack(alignment: .topTrailing) {
            cardBody
                .frame(width: cardWidth, height: cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .overlay(alignment: .topLeading) {
                    if image.fileURLs.count > 1 {
                        Text("\(image.fileURLs.count)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 3)
                            .background(Capsule().fill(.black.opacity(0.6)))
                            .padding(8)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(Color.white.opacity(0.18), lineWidth: 1.5)
                )

            // Overlay drag layer
            FileDraggableView(
                fileURLs: image.fileURLs,
                remote: image.remote,
                thumbnailImage: thumbnailImage,
                onDragStarted: {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.6)) {
                        self.isPressed = true
                    }
                },
                onDragEnded: { success in
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.65)) {
                        self.isPressed = false
                    }
                    if success {
                        onDismiss()
                    }
                },
                onDoubleClick: {
                    dismissAfter { urls in
                        // Several would open all over the place.
                        if urls.count == 1 { NSWorkspace.shared.open(urls[0]) } else { NSWorkspace.shared.activateFileViewerSelecting(urls) }
                    }
                }
            )
            .frame(width: cardWidth, height: cardHeight)

            if isFetching {
                ProgressView().controlSize(.small).tint(.white)
                    .frame(width: cardWidth, height: cardHeight)
                    .background(RoundedRectangle(cornerRadius: 16).fill(.black.opacity(0.45)))
                    .allowsHitTesting(false)
            }

            // Action buttons — above drag layer
            if isHovered {
                HStack(spacing: 6) {
                    Button(action: {
                        dismissAfter { urls in
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.writeObjects(urls as [NSURL])
                        }
                    }) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.black.opacity(0.6))
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help(L("quickshare.copy"))

                    Button(action: { onDismiss() }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: 18, height: 18)
                            .background(Color.black.opacity(0.6))
                            .clipShape(Circle())
                            .overlay(Circle().stroke(Color.white.opacity(0.2), lineWidth: 1))
                    }
                    .buttonStyle(PlainButtonStyle())
                    .help(L("notifications.actions.dismiss"))
                }
                .padding(8)
                .transition(.scale.combined(with: .opacity))
                .zIndex(10)
            }
        }
        .rotationEffect(.degrees(rotation), anchor: onLeft ? .bottomLeading : .bottomTrailing)
    }

    @ViewBuilder
    private var cardBody: some View {
        switch fileType {
        case .image:
            imageCardBody
        case .video:
            videoCardBody
        case .other:
            fileCardBody
        }
    }

    // MARK: Image card
    @ViewBuilder
    private var imageCardBody: some View {
        ZStack(alignment: .bottom) {
            if let thumbnail = thumbnailImage {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if isLoading {
                Color(NSColor.windowBackgroundColor)
                    .overlay(ProgressView().controlSize(.small))
            } else {
                Color(NSColor.windowBackgroundColor)
                    .overlay(
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                    )
            }

            // Filename label at bottom
            fileNameLabel
        }
    }

    // MARK: Video card
    @ViewBuilder
    private var videoCardBody: some View {
        ZStack(alignment: .bottom) {
            if let thumbnail = thumbnailImage {
                Image(nsImage: thumbnail)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else if isLoading {
                Color.black
                    .overlay(ProgressView().controlSize(.small).tint(.white))
            } else {
                Color.black
            }

            // Play overlay
            Image(systemName: "play.circle.fill")
                .font(.system(size: 32))
                .foregroundStyle(.white.opacity(0.85), .black.opacity(0.4))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            fileNameLabel
        }
    }

    // MARK: Generic file card — solid opaque background, no transparency
    @ViewBuilder
    private var fileCardBody: some View {
        let (iconName, iconColor) = getFileIconAndColor(for: fileURL ?? URL(fileURLWithPath: fileName))
        ZStack(alignment: .bottom) {
            // Solid dark background — never transparent
            Color(NSColor.windowBackgroundColor)

            // Subtle color tint gradient
            LinearGradient(
                colors: [iconColor.opacity(0.25), iconColor.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(spacing: 10) {
                Spacer()

                // Icon
                Image(systemName: iconName)
                    .font(.system(size: 40, weight: .regular))
                    .foregroundColor(iconColor)

                // File size
                if !fileSizeString.isEmpty {
                    Text(fileSizeString)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            fileNameLabel
        }
    }

    // MARK: Filename label (always visible, always at bottom)
    private var fileNameLabel: some View {
        VStack(spacing: 0) {
            Spacer()
            Text(truncatedFileName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(
                        colors: [Color.black.opacity(0), Color.black.opacity(0.65)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
    }

    private var truncatedFileName: String {
        // Truncate middle if longer than ~24 chars to fit card width
        let name = fileName
        let limit = 26
        guard name.count > limit else { return name }
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        let halfLen = (limit - ext.count - 4) / 2
        if halfLen > 3 {
            let start = base.prefix(halfLen)
            let end = base.suffix(halfLen)
            return "\(start)...\(end).\(ext)"
        }
        return String(name.prefix(limit)) + "..."
    }

    // All cards are a fixed 1:1 square — consistent hitbox regardless of content type
    private let cardSize: CGFloat = 130
    private var cardWidth: CGFloat { cardSize }
    private var cardHeight: CGFloat { cardSize }

    private var baseY: CGFloat {
        let shiftIndex = totalCount - 1 - index
        let verticalSpacing = isDeckHovered ? 80.0 : 15.0
        return -CGFloat(shiftIndex) * verticalSpacing
    }

    private var baseRotation: Double {
        let shiftIndex = totalCount - 1 - index
        let base = 8.0 + Double(shiftIndex) * 3.0
        return onLeft ? base : -base
    }

    private var rotation: Double {
        if isPressed { return 0.0 }
        if isHovered { return onLeft ? 14.0 : -14.0 }
        return baseRotation
    }

    private var offsetXBase: CGFloat {
        if isPressed {
            return 15
        } else if isHovered {
            return 15
        } else if isDeckHovered {
            let shiftIndex = totalCount - 1 - index
            return max(10, 60 - CGFloat(shiftIndex) * 25)
        } else {
            let shiftIndex = totalCount - 1 - index
            return 75 + CGFloat(shiftIndex) * 8
        }
    }

    private var offsetY: CGFloat {
        let bottomPadding: CGFloat = 18.0
        if isPressed { return baseY - bottomPadding }
        if isHovered { return baseY - 20 - bottomPadding }
        return baseY - bottomPadding
    }
}
