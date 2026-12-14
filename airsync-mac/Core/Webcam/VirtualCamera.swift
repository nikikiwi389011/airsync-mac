//
//  VirtualCamera.swift
//  airsync-mac
//
//  The camera that other apps see. macOS only lets apps with a paid developer account add one, so this uses the one that comes
//  with OBS, which takes pictures from any app. OBS itself doesn't have to be open.
//

import CoreMedia
import CoreMediaIO
import CoreVideo
import Foundation

nonisolated final class VirtualCamera: @unchecked Sendable {
    static let name = "OBS Virtual Camera"
    static let width = 1920
    static let height = 1080

    private let device: CMIOObjectID
    private let stream: CMIOObjectID
    private let queue: CMSimpleQueue
    private var format: CMFormatDescription?

    /// The app needs permission for the camera first.
    init?() {
        guard let device = Self.find(),
              let stream = Self.objects(device, kCMIODevicePropertyStreams).first(where: { Self.number($0, kCMIOStreamPropertyDirection) == 0 })
        else { return nil }
        var queue: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(stream, { _, _, _ in }, nil, &queue) == noErr, let queue else { return nil }
        self.device = device
        self.stream = stream
        self.queue = queue.takeRetainedValue()
        let status = CMIODeviceStartStream(device, stream)
        guard status == noErr else {
            print("[webcam] The virtual camera didn't start: \(status)")
            return nil
        }
    }

    static var isInstalled: Bool { find() != nil }

    func stop() { CMIODeviceStopStream(device, stream) }

    func send(_ picture: CVPixelBuffer) {
        // Nobody takes them while no app uses the camera.
        guard CMSimpleQueueGetCount(queue) < CMSimpleQueueGetCapacity(queue) else { return }
        if format == nil {
            CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: picture, formatDescriptionOut: &format)
        }
        guard let format else { return }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: CMClockGetTime(CMClockGetHostTimeClock()), decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: picture, formatDescription: format, sampleTiming: &timing, sampleBufferOut: &sample
        )
        guard let sample else { return }
        let element = Unmanaged.passRetained(sample)
        if CMSimpleQueueEnqueue(queue, element: element.toOpaque()) != noErr { element.release() }
    }

    // MARK: Finding it

    private static func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(selector), mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
    }

    private static func find() -> CMIOObjectID? {
        objects(CMIOObjectID(kCMIOObjectSystemObject), kCMIOHardwarePropertyDevices).first { device in
            var address = address(kCMIOObjectPropertyName)
            var name: Unmanaged<CFString>?
            var used: UInt32 = 0
            let size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard CMIOObjectGetPropertyData(device, &address, 0, nil, size, &used, &name) == noErr else { return false }
            return name?.takeRetainedValue() as String? == Self.name
        }
    }

    private static func objects(_ object: CMIOObjectID, _ selector: Int) -> [CMIOObjectID] {
        var address = address(selector)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var result = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(object, &address, 0, nil, size, &used, &result) == noErr else { return [] }
        return result
    }

    private static func number(_ object: CMIOObjectID, _ selector: Int) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(object, &address, 0, nil, 4, &used, &value) == noErr ? value : nil
    }
}
