//
//  WebcamFramer.swift
//  airsync-mac
//
//  Turns the phone's picture upright and cuts it to what the virtual camera needs. With Center Stage, it follows faces: a part of
//  the picture moves and zooms with them, slowly enough to look like a camera.
//

import CoreImage
import CoreVideo
import Foundation
import Vision

nonisolated final class WebcamFramer: @unchecked Sendable {
    private static let shape = CGFloat(VirtualCamera.width) / CGFloat(VirtualCamera.height)
    /// Every how many pictures to look for faces.
    private static let lookEvery = 5
    private static let lostAfter: TimeInterval = 2.5

    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colors = CGColorSpace(name: CGColorSpace.itur_709)!
    private let lookQueue = DispatchQueue(label: "com.airsync.webcam.faces", qos: .userInitiated)
    private var pool: CVPixelBufferPool?
    private var count = 0
    private var extent = CGRect.zero
    private var crop = CGRect.zero
    private var target = CGRect.zero

    private let lock = NSLock()
    private var isFollowing: Bool
    private var isLooking = false
    /// All faces together, as parts of the upright picture from its bottom left.
    private var faces: CGRect?
    private var tallest: CGFloat = 0
    private var seen = Date.distantPast

    init(follows: Bool) {
        isFollowing = follows
        CVPixelBufferPoolCreate(nil, nil, [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey: VirtualCamera.width, kCVPixelBufferHeightKey: VirtualCamera.height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true,
        ] as CFDictionary, &pool)
    }

    func setFollows(_ on: Bool) {
        lock.withLock {
            isFollowing = on
            faces = nil
        }
    }

    /// Always called on the same queue.
    func frame(_ picture: CVPixelBuffer, turns: Int) -> CVPixelBuffer? {
        let orientation: CGImagePropertyOrientation = [.up, .right, .down, .left][turns]
        let upright = CIImage(cvPixelBuffer: picture).oriented(orientation)
        if upright.extent != extent {
            // Another lens, or the phone was turned.
            extent = upright.extent
            crop = widest
            target = widest
            lock.withLock { faces = nil }
        }
        count += 1
        if count % Self.lookEvery == 0 { look(picture, orientation) }
        move()

        var result: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &result) == kCVReturnSuccess, let result else { return nil }
        let scale = CGFloat(VirtualCamera.width) / crop.width
        let cut = upright
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY).concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        context.render(cut, to: result, bounds: CGRect(x: 0, y: 0, width: VirtualCamera.width, height: VirtualCamera.height), colorSpace: colors)
        CVBufferSetAttachment(result, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(result, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        return result
    }

    private var widest: CGRect {
        let width = min(extent.width, extent.height * Self.shape)
        let height = width / Self.shape
        return CGRect(x: extent.midX - width / 2, y: extent.midY - height / 2, width: width, height: height)
    }

    private func look(_ picture: CVPixelBuffer, _ orientation: CGImagePropertyOrientation) {
        let starts = lock.withLock {
            guard isFollowing, !isLooking else { return false }
            isLooking = true
            return true
        }
        guard starts else { return }
        nonisolated(unsafe) let picture = picture
        lookQueue.async { [self] in
            let request = VNDetectFaceRectanglesRequest()
            try? VNImageRequestHandler(cvPixelBuffer: picture, orientation: orientation).perform([request])
            let found = (request.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox)
            // Not people far behind.
            let height = found.map(\.height).max() ?? 0
            let near = found.filter { $0.height > height * 0.45 }
            lock.withLock {
                isLooking = false
                guard isFollowing, let first = near.first else { return }
                faces = near.dropFirst().reduce(first) { $0.union($1) }
                tallest = height
                seen = Date()
            }
        }
    }

    private func move() {
        let (faces, tallest, isFollowing) = lock.withLock {
            (Date().timeIntervalSince(seen) < Self.lostAfter ? self.faces : nil, self.tallest, self.isFollowing)
        }
        guard isFollowing else {
            crop = widest
            target = widest
            return
        }
        var next = widest
        if let faces {
            let full = widest
            let around = faces.width * extent.width * 1.7
            let height = min(full.height, max(full.height * 0.42, tallest * extent.height * 3.6, around / Self.shape))
            let width = height * Self.shape
            // Faces are a bit above the middle.
            let x = faces.midX * extent.width - width / 2
            let y = faces.midY * extent.height - height * 0.58
            next = CGRect(
                x: min(max(x, extent.minX), extent.maxX - width), y: min(max(y, extent.minY), extent.maxY - height), width: width, height: height
            )
        }
        // Stays still for small movements.
        let distance = hypot(next.midX - target.midX, next.midY - target.midY)
        if distance > target.width * 0.05 || abs(next.width - target.width) > target.width * 0.12 { target = next }
        let part: CGFloat = 0.07
        let width = crop.width + (target.width - crop.width) * part
        let height = width / Self.shape
        let middle = CGPoint(x: crop.midX + (target.midX - crop.midX) * part, y: crop.midY + (target.midY - crop.midY) * part)
        crop = CGRect(
            x: min(max(middle.x - width / 2, extent.minX), extent.maxX - width),
            y: min(max(middle.y - height / 2, extent.minY), extent.maxY - height), width: width, height: height
        )
    }
}
