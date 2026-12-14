//
//  AppWindowApps.swift
//  airsync-mac
//
//  Keeps a folder in the Applications folder with an app for each Android app, as macOS gives every app one Dock
//  icon. They only hold a copy of AirSyncAppWindow (which shares its disk space with the original), a name and an icon.
//  They follow the phone's apps, and a launch agent removes them once AirSync is gone.
//

import AppKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

nonisolated enum AppWindowApps {
    /// In the Applications folder that Finder shows. Only administrators can use that one, so others have it in their own.
    static let folder: URL = {
        let name = "AirSync Apps", files = FileManager.default
        let own = files.homeDirectoryForCurrentUser.appendingPathComponent("Applications/\(name)", isDirectory: true)
        let shared = URL(fileURLWithPath: "/Applications/\(name)", isDirectory: true)
        guard files.isWritableFile(atPath: files.fileExists(atPath: shared.path) ? shared.path : "/Applications") else { return own }
        // It was there before. Moved as a whole, so that aliases and the Dock still find the apps.
        if files.fileExists(atPath: own.path), !files.fileExists(atPath: shared.path) { try? files.moveItem(at: own, to: shared) }
        return shared
    }()
    static let owner = Bundle.main.bundleIdentifier ?? "sameerasw.airsync-mac"
    /// Goes up when apps have to be made again.
    private static let version = 1
    private static let queue = DispatchQueue(label: "com.sameerasw.airsync.app-windows", qos: .utility)

    private struct Wanted: Sendable {
        let package: String
        let name: String
        let icon: String?
        /// Of files, as this Mac calls them.
        let types: [String]
    }

    /// It ends up in a path and in a shell.
    static func isPackage(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count < 256 && text.first != "."
            && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_") }
    }

    @MainActor
    static func sync() {
        let isOn = AppWindows.isOn
        let apps = wanted()
        // Nothing is known about the phone yet.
        guard !isOn || !apps.isEmpty else { return }
        queue.async { update(isOn ? apps : []) }
    }

    /// Makes it first if it's missing.
    @MainActor
    static func app(for package: String) async -> URL? {
        let apps = wanted()
        return await withCheckedContinuation { continuation in
            queue.async(qos: .userInitiated) {
                var url = existing()[package]?.url
                if url == nil, let app = names(apps).first(where: { $0.app.package == package }) {
                    url = make(app.app, name: app.name, stamp: stamp(app.app, name: app.name, program: programStamp()))
                }
                continuation.resume(returning: url)
            }
        }
    }

    /// Where its app is, if there's one.
    static func location(of package: String) -> URL? { existing()[package]?.url }

    @MainActor
    private static func wanted() -> [Wanted] {
        AppState.shared.androidApps.values.filter { isPackage($0.packageName) }
            .map { Wanted(package: $0.packageName, name: $0.name, icon: $0.iconUrl, types: fileTypes($0.types ?? [])) }
    }

    /// For Open With. Not "any file", or such apps would be offered for everything.
    private static func fileTypes(_ types: [String]) -> [String] {
        let groups = ["image/*": UTType.image, "video/*": .movie, "audio/*": .audio, "text/*": .text]
        let found = types.compactMap { type -> String? in
            guard let match = groups[type] ?? (type.contains("*") ? nil : UTType(mimeType: type)), !match.isDynamic,
                  ![.data, .item, .content].contains(match) else { return nil }
            return match.identifier
        }
        return Set(found).sorted()
    }

    // MARK: - The folder

    private static func update(_ apps: [Wanted]) {
        let program = programStamp()
        var old = existing()
        var made = 0
        for (app, name) in names(apps) {
            let stamp = stamp(app, name: name, program: program)
            let last = old.removeValue(forKey: app.package)
            if last?.stamp == stamp, last?.url.deletingPathExtension().lastPathComponent == name { continue }
            guard let url = make(app, name: name, stamp: stamp) else { continue }
            made += 1
            if let last, last.url.path.lowercased() != url.path.lowercased() { try? FileManager.default.removeItem(at: last.url) }
        }
        for app in old.values { try? FileManager.default.removeItem(at: app.url) }
        if apps.isEmpty { rmdir(folder.path) }
        if made + old.count > 0 { print("[app-windows] Apps made: \(made), removed: \(old.count)") }
        AppWindowCleanup.set(on: !apps.isEmpty)
    }

    /// Only this AirSync's, by their packages. Nothing else in the folder is touched.
    private static func existing() -> [String: (url: URL, stamp: String)] {
        var result: [String: (url: URL, stamp: String)] = [:]
        for url in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where url.pathExtension == "app" {
            guard let info = NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")),
                  info[AppWindowInfo.owner] as? String == owner, let package = info[AppWindowInfo.package] as? String else { continue }
            result[package] = (url, info[AppWindowInfo.stamp] as? String ?? "")
        }
        return result
    }

    /// Two apps can have the same name, and then the second one's says which it is.
    private static func names(_ apps: [Wanted]) -> [(app: Wanted, name: String)] {
        var taken = Set<String>()
        return apps.sorted { $0.package < $1.package }.map { app in
            var name = app.name.components(separatedBy: .controlCharacters).joined()
                .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
            while name.hasPrefix(".") { name.removeFirst() }
            if name.isEmpty { name = app.package }
            name = String(name.prefix(60))
            if !taken.insert(name.lowercased()).inserted {
                name = "\(name) (\(app.package))"
                taken.insert(name.lowercased())
            }
            return (app, name)
        }
    }

    private static var program: URL { Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AirSyncAppWindow") }

    private static func programStamp() -> String {
        hash((try? Data(contentsOf: program)) ?? Data())
    }

    private static func stamp(_ app: Wanted, name: String, program: String) -> String {
        let icon = app.icon.flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) } ?? Data()
        return hash(Data("\(version)|\(program)|\(Bundle.main.bundlePath)|\(name)|\(hash(icon))|\(app.types)".utf8))
    }

    private static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - An app

    private static func make(_ app: Wanted, name: String, stamp: String) -> URL? {
        let files = FileManager.default
        let target = folder.appendingPathComponent("\(name).app", isDirectory: true)
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            if files.fileExists(atPath: target.path) {
                // Someone else's.
                guard let info = NSDictionary(contentsOf: target.appendingPathComponent("Contents/Info.plist")),
                      info[AppWindowInfo.owner] as? String == owner else { return nil }
            }
            // On the same disk, so that the program is shared and the app comes complete.
            let work = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: folder, create: true)
            defer { try? files.removeItem(at: work) }
            let bundle = work.appendingPathComponent("\(name).app", isDirectory: true)
            let contents = bundle.appendingPathComponent("Contents", isDirectory: true)
            for part in ["MacOS", "Resources"] {
                try files.createDirectory(at: contents.appendingPathComponent(part), withIntermediateDirectories: true)
            }
            try files.copyItem(at: program, to: contents.appendingPathComponent("MacOS/AirSyncAppWindow"))
            try writeIcon(app.icon, to: contents.appendingPathComponent("Resources/AppIcon.icns"))
            var info: [String: Any] = [
                "CFBundleIdentifier": "\(owner).app.\(app.package.replacingOccurrences(of: "_", with: "-"))",
                "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleExecutable": "AirSyncAppWindow", "CFBundleIconFile": "AppIcon",
                "CFBundlePackageType": "APPL", "CFBundleInfoDictionaryVersion": "6.0", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
                "LSMinimumSystemVersion": "14.5", "NSPrincipalClass": "NSApplication", "NSHighResolutionCapable": true,
                "NSSupportsAutomaticTermination": false,
                AppWindowInfo.owner: owner, AppWindowInfo.ownerPath: Bundle.main.bundlePath,
                AppWindowInfo.package: app.package, AppWindowInfo.stamp: stamp,
            ]
            if !app.types.isEmpty {
                // Alternate, so that it's only offered, and doesn't take over from this Mac's apps.
                info["CFBundleDocumentTypes"] = [[
                    "CFBundleTypeName": name, "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate", "LSItemContentTypes": app.types,
                ] as [String: Any]]
            }
            try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
                .write(to: contents.appendingPathComponent("Info.plist"))
            if files.fileExists(atPath: target.path) { try files.removeItem(at: target) }
            try files.moveItem(at: bundle, to: target)
            LSRegisterURL(target as CFURL, true)
            return target
        } catch {
            print("[app-windows] Couldn't make \(name): \(error)")
            return nil
        }
    }

    /// Gives it the shape of this Mac's icons. Its own edge goes on outward, as Android's are rounder.
    private static func writeIcon(_ path: String?, to url: URL) throws {
        let image = path.flatMap { CGImageSourceCreateWithURL(URL(fileURLWithPath: $0) as CFURL, nil) }
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let background = image.flatMap(edgeColor) ?? CGColor(gray: 0.5, alpha: 1)
        let sizes = [16, 32, 64, 128, 256, 512]
        guard let file = CGImageDestinationCreateWithURL(url as CFURL, "com.apple.icns" as CFString, sizes.count, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        for size in sizes {
            guard let context = CGContext(
                data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { throw CocoaError(.fileWriteUnknown) }
            context.interpolationQuality = .high
            let side = CGFloat(size) * 824 / 1024
            let frame = CGRect(x: (CGFloat(size) - side) / 2, y: (CGFloat(size) - side) / 2, width: side, height: side)
            context.addPath(CGPath(roundedRect: frame, cornerWidth: side * 0.225, cornerHeight: side * 0.225, transform: nil))
            context.clip()
            context.setFillColor(background)
            context.fill(frame)
            if let image { context.draw(image, in: frame) }
            guard let result = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(file, result, nil)
        }
        guard CGImageDestinationFinalize(file) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// The average just inside the middles of its four sides. White if there's nothing, like for icons with a free shape.
    private static func edgeColor(of image: CGImage) -> CGColor? {
        let size = 32
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        guard let context = CGContext(
            data: &pixels, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        let points = (13...18).flatMap { [($0, 2), ($0, size - 3), (2, $0), (size - 3, $0)] }
        var sum = [0, 0, 0], count = 0
        for (x, y) in points {
            let index = (y * size + x) * 4
            guard pixels[index + 3] > 240 else { continue }
            count += 1
            for part in 0..<3 { sum[part] += Int(pixels[index + part]) }
        }
        guard count >= points.count / 2 else { return CGColor(gray: 1, alpha: 1) }
        let parts = sum.map { CGFloat($0) / CGFloat(count * 255) }
        return CGColor(srgbRed: parts[0], green: parts[1], blue: parts[2], alpha: 1)
    }
}

/// Removes the apps once AirSync is deleted. AirSync can't do that itself by then, so macOS watches its place and runs a
/// short script when something changes there.
private nonisolated enum AppWindowCleanup {
    private static var label: String { "\(AppWindowApps.owner).app-cleanup" }
    private static var file: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// An update also takes AirSync away for a moment. It can also have been moved to the other Applications folder.
    private static let script = """
        sleep 60
        [ -d "$1" ] && exit 0
        for place in /Applications "$HOME/Applications"; do
            [ -n "$(mdfind -onlyin "$place" "kMDItemCFBundleIdentifier == '$2'" | head -n 1)" ] && exit 0
        done
        for app in "$3"/*.app; do
            [ "$(plutil -extract AirSyncOwner raw "$app/Contents/Info.plist" 2>/dev/null)" = "$2" ] && rm -rf "$app"
        done
        rmdir "$3" 2>/dev/null
        rm -f "$4"
        launchctl bootout "gui/$(id -u)/$5"
        """

    static func set(on: Bool) {
        let domain = "gui/\(getuid())"
        guard on else {
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            launchctl(["bootout", "\(domain)/\(label)"])
            try? FileManager.default.removeItem(at: file)
            return
        }
        let path = Bundle.main.bundlePath
        let agent: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/sh", "-c", script, "airsync", path, AppWindowApps.owner, AppWindowApps.folder.path, file.path, label],
            "WatchPaths": [path],
            "AssociatedBundleIdentifiers": [AppWindowApps.owner],
            "ProcessType": "Background",
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: agent, format: .xml, options: 0),
              data != (try? Data(contentsOf: file)) else { return }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            launchctl(["bootout", "\(domain)/\(label)"])
            try data.write(to: file, options: .atomic)
            launchctl(["bootstrap", domain, file.path])
        } catch {
            print("[app-windows] Couldn't set up the cleanup: \(error)")
        }
    }

    private static func launchctl(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        if (try? process.run()) != nil { process.waitUntilExit() }
    }
}
