//
//  MirrorPicture.swift
//  airsync-mac
//
//  Also part of the app windows.
//

import CoreVideo

extension MirrorCover {
    /// Looks at some of the pixels. The status bar can still show above a protected screen.
    nonisolated static func isBlack(_ buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return false }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let columns = 24, rows = 48
        var light = 0
        for row in 0..<rows {
            let line = base + (row * 2 + 1) * height / (rows * 2) * stride
            for column in 0..<columns where line[(column * 2 + 1) * width / (columns * 2)] > 24 { // Black is 16.
                light += 1
                if light > columns * rows / 25 { return false }
            }
        }
        return true
    }
}
