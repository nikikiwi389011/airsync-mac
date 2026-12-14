//
//  PhonePhotos.swift
//  airsync-mac
//
//  Photos, videos and screenshots from the phone. New ones show up as cards right after they're taken.
//
//  Apple Photos can also show the phone's photo library, from the folder where AirSync shows the phone's files. Photos has no
//  other way to add pictures from outside than importing them, so whether they're copied depends on its own setting, "Copy items
//  to the Photos library". With that off, it only links to them.
//

import AppKit
import Combine
import Foundation

nonisolated struct PhoneFile: Decodable, Equatable, Sendable {
    /// Within the phone's storage.
    let path: String
    let size: Int
    let type: String
    /// A small JPEG.
    let picture: Data?

    var name: String { (path as NSString).lastPathComponent }
    var isVideo: Bool { type.hasPrefix("video/") }

    private enum CodingKeys: String, CodingKey { case path, size, type, picture }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        path = try values.decode(String.self, forKey: .path)
        size = try values.decode(Int.self, forKey: .size)
        type = try values.decode(String.self, forKey: .type)
        picture = (try? values.decode(String.self, forKey: .picture)).flatMap { Data(base64Encoded: $0) }
    }
}

struct NewPhonePhotos: Decodable { let items: [PhoneFile] }

@MainActor
final class PhonePhotos: ObservableObject {
    static let shared = PhonePhotos()

    enum LinkState: Equatable { case off, waitingForPhotos, waitingForPhone, linking, done(Int), failed(String) }

    @Published var showsNew: Bool {
        didSet { UserDefaults.standard.set(showsNew, forKey: "phonePhotosShowNew") }
    }
    @Published var linksToPhotos: Bool {
        didSet {
            UserDefaults.standard.set(linksToPhotos, forKey: "phonePhotosLink")
            if linksToPhotos { openAndLink() } else { state = .off }
        }
    }
    @Published private(set) var state = LinkState.off

    /// Larger ones only come here once they're used.
    private static let downloadLimit = 60_000_000
    private static let photosID = "com.apple.Photos"
    private static let linkedKey = "phonePhotosLinked"
    /// What the album was called last time, as the phone can be renamed.
    private static let albumKey = "phonePhotosAlbum"
    private var observers: Set<AnyCancellable> = []
    private var isLinking = false
    private var linksAgain = false

    private init() {
        showsNew = UserDefaults.standard.object(forKey: "phonePhotosShowNew") as? Bool ?? true
        linksToPhotos = UserDefaults.standard.bool(forKey: "phonePhotosLink")
    }

    func start() {
        try? FileManager.default.removeItem(at: Self.cache)
        WebDAVManager.shared.onMount = { [weak self] in self?.link() }
        // Never opens Photos by itself.
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)
            .filter { ($0.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == Self.photosID }
            .delay(for: .seconds(3), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.link() }
            .store(in: &observers)
    }

    // MARK: New ones

    func arrived(_ items: [PhoneFile]) {
        link()
        guard showsNew else { return }
        Task {
            var files: [URL] = []
            for item in items {
                if item.isVideo, item.size > Self.downloadLimit {
                    SharedImagePopupManager.shared.show(SharedImageInfo(fileURLs: [], remote: item))
                } else if let url = await fetch(item) {
                    files.append(url)
                }
            }
            SharedImagePopupManager.shared.show(fileURLs: files, together: true)
        }
    }

    private nonisolated static let cache = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/com.airsync.mac/PhonePhotos")

    /// Only for the card. Dropping or copying it makes a real copy.
    func fetch(_ file: PhoneFile) async -> URL? {
        let url = Self.cache.appendingPathComponent(UUID().uuidString).appendingPathComponent(file.name)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await Self.download(file, to: url)
            return url
        } catch {
            print("[phone-photos] Couldn't get \(file.name): \(error)")
            return nil
        }
    }

    nonisolated static func download(_ file: PhoneFile, to url: URL) async throws {
        guard let host = await AppState.shared.device?.ipAddress else { throw URLError(.notConnectedToInternet) }
        var address = URLComponents()
        address.scheme = "http"
        address.host = host
        address.port = 9081
        address.path = "/" + file.path
        guard let source = address.url else { throw URLError(.badURL) }
        let (temporary, response) = try await URLSession.shared.download(from: source)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temporary)
            throw URLError(.badServerResponse)
        }
        try FileManager.default.moveItem(at: temporary, to: url)
    }

    // MARK: Apple Photos

    private var isPhotosOpen: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.photosID).isEmpty }

    func openAndLink() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.photosID), !isPhotosOpen else { return link() }
        state = .waitingForPhotos
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Adds what Photos doesn't have yet.
    private func link() {
        guard linksToPhotos else { return }
        guard isPhotosOpen else { return state = .waitingForPhotos }
        guard let folder = WebDAVManager.shared.folder, let album = AppState.shared.device?.name, !album.isEmpty else { return state = .waitingForPhone }
        guard !isLinking else { return linksAgain = true }
        isLinking = true
        state = .linking
        let lastAlbum = UserDefaults.standard.string(forKey: Self.albumKey) ?? album
        let known = Set(UserDefaults.standard.stringArray(forKey: Self.linkedKey) ?? [])
        Task {
            let (linked, problem) = await Task.detached(priority: .utility) { Self.link(from: folder, except: known, album: album, lastAlbum: lastAlbum) }.value
            if !linked.isEmpty { UserDefaults.standard.set(album, forKey: Self.albumKey) }
            if !linked.isEmpty { UserDefaults.standard.set(Array(known.union(linked)), forKey: Self.linkedKey) }
            state = problem.map { .failed($0) } ?? .done(known.count + linked.count)
            isLinking = false
            if linksAgain {
                linksAgain = false
                link()
            }
        }
    }

    private nonisolated static func link(from folder: URL, except known: Set<String>, album: String, lastAlbum: String) -> ([String], String?) {
        var new: [(key: String, path: String)] = []
        for name in ["DCIM", "Pictures"] {
            let root = folder.appendingPathComponent(name)
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey], options: .skipsHiddenFiles)
            while let file = files?.nextObject() as? URL {
                guard getSharedFileType(for: file) != .other,
                      let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
                      values.isRegularFile == true, let size = values.fileSize, size > 0 else { continue }
                let key = "\(file.path.dropFirst(folder.path.count))|\(size)"
                if !known.contains(key) { new.append((key, file.path)) }
            }
        }
        var linked: [String] = []
        // In parts, so what's done stays done if the phone goes away.
        while !new.isEmpty {
            let part = Array(new.prefix(20))
            new.removeFirst(part.count)
            if let problem = add(part.map(\.path), album: album, lastAlbum: lastAlbum) { return (linked, problem) }
            linked += part.map(\.key)
        }
        return (linked, nil)
    }

    private nonisolated static func add(_ paths: [String], album: String, lastAlbum: String) -> String? {
        let script = """
        on run argv
            set {theAlbum, lastAlbum} to {item 1 of argv, item 2 of argv}
            set theFiles to {}
            repeat with p in (items 3 thru -1 of argv)
                set end of theFiles to (POSIX file p) as alias
            end repeat
            with timeout of 900 seconds
                tell application id "com.apple.Photos"
                    if not (exists album theAlbum) then
                        if exists album lastAlbum then
                            set name of album lastAlbum to theAlbum
                        else
                            make new album named theAlbum
                        end if
                    end if
                    import theFiles into album theAlbum without skip check duplicates
                end tell
            end timeout
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, album, lastAlbum] + paths
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return error.localizedDescription }
        let text = String(data: errors.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        guard process.terminationStatus != 0 else { return nil }
        print("[phone-photos] Photos said: \(text)")
        return text.contains("-1743") ? L("phonePhotos.problem.permission") : L("phonePhotos.problem.photos")
    }
}
