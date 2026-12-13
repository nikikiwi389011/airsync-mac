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
    public let id: UUID
    /// Sent together.
    public let fileURLs: [URL]
    public let sender: String?

    public init(id: UUID = UUID(), fileURLs: [URL], sender: String? = nil) {
        self.id = id
        self.fileURLs = fileURLs
        self.sender = sender
    }
}

// MARK: - Custom AppKit Drag & Drop View Wrapper

struct FileDraggableView: NSViewRepresentable {
    let fileURLs: [URL]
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
        nsView.thumbnailImage = thumbnailImage
        nsView.onDragStarted = onDragStarted
        nsView.onDragEnded = onDragEnded
        nsView.onDoubleClick = onDoubleClick
    }

    class DraggableNSView: NSView, NSDraggingSource {
        var fileURLs: [URL] = []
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
            guard !isDragging, !fileURLs.isEmpty else { return }
            isDragging = true
            onDragStarted?()
            let point = convert(event.locationInWindow, from: nil)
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

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            isDragging = false
            onDragEnded?(!operation.isEmpty)
        }
    }
}

// MARK: - Manager

/// Shows the cards of files in the corner of the screen, without taking the keyboard.
@MainActor
public class SharedImagePopupManager: NSObject, ObservableObject {
    public static let shared = SharedImagePopupManager()

    @Published public var activeImages: [SharedImageInfo] = []
    /// Something is asked for or on its way. Only choosing a device needs a window.
    @Published private(set) var showsTransfer = false

    /// 0 while there are none. The cards of notifications go below them.
    let height = CurrentValueSubject<CGFloat, Never>(0)
    private var panel: NSPanel?
    private var size = CGSize.zero
    private var dismissTimer: Timer?
    private var observers: Set<AnyCancellable> = []

    private override init() {
        super.init()
    }

    func start() {
        let quickShare = QuickShareManager.shared
        // Several of these change at once.
        AppState.shared.$showingQuickShareTransfer.map { _ in () }
            .merge(with: quickShare.$transferState.map { _ in () }, quickShare.$autoTargetDeviceName.map { _ in () })
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] in self?.update() }
            .store(in: &observers)
        AudioSharePrompt.shared.height
            .merge(with: AppState.shared.$popupSharedImagesOnLeft.map { _ in 0 })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.place() }
            .store(in: &observers)
    }

    private func update() {
        let quickShare = QuickShareManager.shared
        let isShown = AppState.shared.showingQuickShareTransfer && quickShare.transferState != .idle
        let isPicking = AppState.shared.showingQuickShareTransfer && quickShare.isPicking
        if AppState.shared.showingQuickSharePicker != isPicking { AppState.shared.showingQuickSharePicker = isPicking }
        let next = isShown && !isPicking
        if next != showsTransfer {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { showsTransfer = next }
        }
        updatePanel()
    }

    public func show(fileURLs: [URL], from sender: String? = nil) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            while !activeImages.isEmpty, activeImages.count >= AppState.shared.sharedImagePopupsLimit { activeImages.removeFirst() }
            activeImages.append(SharedImageInfo(fileURLs: fileURLs, sender: sender))
        }
        dismissTimer?.invalidate()
        dismissTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.dismissAll() }
        }
        updatePanel()
    }

    public func dismiss(imageID: UUID) {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { activeImages.removeAll { $0.id == imageID } }
        updatePanel()
    }

    public func dismissAll() {
        dismissTimer?.invalidate()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { activeImages.removeAll() }
        updatePanel()
    }

    private func updatePanel() {
        guard showsTransfer || !activeImages.isEmpty else {
            // Once the last one has faded out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                guard let self, !self.showsTransfer, self.activeImages.isEmpty else { return }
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
