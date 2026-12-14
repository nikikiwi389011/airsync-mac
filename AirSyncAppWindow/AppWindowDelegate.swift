//
//  AppWindowDelegate.swift
//  AirSyncAppWindow
//
//  One Android app in a window. AirSync puts a copy of this in an app for each Android app (see AppWindowApps), as
//  macOS gives every app one Dock icon.
//

import AppKit
import SwiftUI

@main
@MainActor
final class AppWindowDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var model: AppWindowModel?
    private var window: NSWindow?
    /// They can come before everything else is there.
    private var files: [URL] = []
    private var monitor: Any?

    static func main() {
        let delegate = AppWindowDelegate()
        NSApplication.shared.delegate = delegate
        NSApplication.shared.setActivationPolicy(.regular)
        withExtendedLifetime(delegate) { NSApplication.shared.run() }
    }

    func applicationDidFinishLaunching(_ notification: Foundation.Notification) {
        guard let owner = info(AppWindowInfo.owner), let path = info(AppWindowInfo.ownerPath),
              let package = info(AppWindowInfo.package) else { return NSApp.terminate(nil) }
        UserDefaults.standard.addSuite(named: owner)
        let name = info("CFBundleName") ?? package
        let model = AppWindowModel(package: package, owner: owner, ownerPath: path)
        self.model = model
        NSApp.mainMenu = menu(name)

        let height = min(860, (NSScreen.main?.visibleFrame.height ?? 900) - 60)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 412, height: height),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.title = name
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 260, height: 260)
        window.collectionBehavior = [.fullScreenPrimary]
        if UserDefaults.standard.bool(forKey: "scrcpyOnTop") { window.level = .floating }
        let view = NSHostingView(rootView: AppWindowView(model: model, name: name))
        // The window has its own size, rather than its content's.
        view.sizingOptions = []
        window.contentView = view
        window.setContentSize(NSSize(width: 412, height: height))
        window.center()
        // Not a name that AirSync uses, as its settings are here too.
        window.setFrameAutosaveName("androidApp")
        window.delegate = self
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()

        // Like in AirSync's mirror, a right click goes back. There's no Home here, so a long one and a middle click don't
        // do more.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]) { [weak self] event in
            guard let video = MirrorCover.shared.video, event.window === video.window,
                  video.bounds.contains(video.convert(event.locationInWindow, from: nil)) else { return event }
            if event.type == .rightMouseDown { self?.model?.backKey(down: true) }
            if event.type == .rightMouseUp { self?.model?.backKey(down: false) }
            return nil
        }
        // The window has its size by then.
        DispatchQueue.main.async { model.open() }
        model.openFiles(files)
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let model { model.openFiles(urls) } else { files += urls }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Foundation.Notification) { model?.close() }

    @objc private func goBack() { model?.back() }

    private func info(_ key: String) -> String? { Bundle.main.object(forInfoDictionaryKey: key) as? String }

    private func menu(_ name: String) -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) -> NSMenu {
            let menu = NSMenu(title: title)
            menu.items = items
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        let others = NSMenuItem(title: L("appWindow.menu.hideOthers"), action: #selector(NSApplication.hideOtherApplications), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        let fullScreen = NSMenuItem(title: L("appWindow.menu.fullScreen"), action: #selector(NSWindow.toggleFullScreen), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.command, .control]
        let back = NSMenuItem(title: L("appWindow.back"), action: #selector(goBack), keyEquivalent: "[")
        back.target = self
        _ = add(name, [
            NSMenuItem(title: String(format: L("appWindow.menu.hide"), name), action: #selector(NSApplication.hide), keyEquivalent: "h"),
            others,
            .separator(),
            NSMenuItem(title: String(format: L("appWindow.menu.quit"), name), action: #selector(NSApplication.terminate), keyEquivalent: "q"),
        ])
        NSApp.windowsMenu = add(L("appWindow.menu.window"), [
            back,
            .separator(),
            NSMenuItem(title: L("appWindow.menu.close"), action: #selector(NSWindow.performClose), keyEquivalent: "w"),
            NSMenuItem(title: L("appWindow.menu.minimize"), action: #selector(NSWindow.performMiniaturize), keyEquivalent: "m"),
            NSMenuItem(title: L("appWindow.menu.zoom"), action: #selector(NSWindow.performZoom), keyEquivalent: ""),
            fullScreen,
        ])
        return main
    }
}
