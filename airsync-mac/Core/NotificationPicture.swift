//
//  NotificationPicture.swift
//  airsync-mac
//

import AppKit

enum NotificationPicture {
    /// What was sent or who it's from, with the app's icon in the corner, or only that icon. Notification Center always
    /// shows AirSync's icon on the left, so this one says which app it is.
    static func forNotificationCenter(_ notification: Notification, icon: NSImage?) -> NSImage? {
        guard let picture = (notification.picture ?? notification.photo).flatMap(NSImage.init(data:)) else { return icon }
        let side = 320
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        let area = NSRect(x: 0, y: 0, width: side, height: side)
        // A square, as Notification Center would otherwise cut the corner off.
        let crop = min(picture.size.width, picture.size.height)
        picture.draw(
            in: area,
            from: NSRect(x: (picture.size.width - crop) / 2, y: (picture.size.height - crop) / 2, width: crop, height: crop),
            operation: .sourceOver, fraction: 1
        )
        if let icon {
            let badge = CGFloat(side) * 0.42
            icon.draw(in: NSRect(x: CGFloat(side) - badge - 8, y: 8, width: badge, height: badge))
        }
        let result = NSImage(size: area.size)
        result.addRepresentation(bitmap)
        return result
    }
}
