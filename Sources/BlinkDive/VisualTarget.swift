import CoreGraphics
import CoreMedia
import CoreVideo
import DiveCore
import Foundation
import ScreenCaptureKit

/// Distinct streamed frames propose and confirm positions. A fresh screenshot
/// remains the fallback when the stream goes idle.
final class VisualTarget {
    private let detector: SquareDetector
    private let size: CGSize
    private let filter: SCContentFilter
    private let configuration = SCStreamConfiguration()
    private var stream: SCStream?
    private var frames: FrameOutput?
    private var lastChange = ContinuousClock.now

    init(_ detector: SquareDetector, in window: DiveCore.Window) async throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw CaptureError.permission
        }
        let content = try await SCShareableContent.current
        guard let source = content.windows.first(where: { $0.windowID == window.id &&
            $0.owningApplication?.processID == window.pid }) else { throw WorkflowError.expired }
        self.detector = detector
        size = window.bounds.size
        filter = SCContentFilter(desktopIndependentWindow: source)
        let scale = min(1, 1280 / max(size.width, size.height))
        configuration.width = Int((size.width * scale).rounded())
        configuration.height = Int((size.height * scale).rounded())
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.showsCursor = false
        configuration.scalesToFit = true
        configuration.ignoreShadowsSingleWindow = true
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        configuration.queueDepth = 3
    }

    func start() async throws {
        try Task.checkCancellation()
        let output = FrameOutput(detector: detector, size: size)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: output.queue)
        try await stream.startCapture()
        self.stream = stream
        frames = output
    }

    func stop() {
        stream?.stopCapture(completionHandler: nil)
        stream = nil
        frames = nil
    }

    func next() async throws -> [DiveCore.Label]? {
        try Task.checkCancellation()
        guard let frames else { throw CaptureError.frame }
        if let labels = try frames.take() {
            lastChange = .now
            return labels
        }
        // Recover from dropped frames on a window that has since gone idle.
        guard lastChange.duration(to: .now) >= .milliseconds(250) else { return nil }
        lastChange = .now
        return try await read()
    }

    func read() async throws -> [DiveCore.Label] {
        try Task.checkCancellation()
        let capture = Timings()
        let sample = try await SCScreenshotManager.captureSampleBuffer(contentFilter: filter,
                                                                       configuration: configuration)
        capture.record("window_capture")
        try Task.checkCancellation()
        return try Self.detect(detector, size: size, sample: sample)
    }

    private static func detect(_ detector: SquareDetector, size: CGSize,
                               sample: CMSampleBuffer) throws -> [DiveCore.Label] {
        guard let buffer = CMSampleBufferGetImageBuffer(sample),
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess
        else { throw CaptureError.frame }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw CaptureError.frame }
        let bytes = UnsafeRawBufferPointer(start: base, count: CVPixelBufferGetDataSize(buffer))
        let detection = Timings()
        defer { detection.record("square_detection") }
        return detector.detect(bytes, width: CVPixelBufferGetWidth(buffer),
                               height: CVPixelBufferGetHeight(buffer),
                               stride: CVPixelBufferGetBytesPerRow(buffer), windowSize: size)
    }

    private final class FrameOutput: NSObject, SCStreamOutput, SCStreamDelegate {
        let queue = DispatchQueue(label: "org.blinkdive.frames", qos: .userInitiated)
        private let detector: SquareDetector
        private let size: CGSize
        private let lock = NSLock()
        private var latest: [DiveCore.Label]?
        private var stopped = false
        private var received = ContinuousClock.now

        init(detector: SquareDetector, size: CGSize) {
            self.detector = detector
            self.size = size
        }

        func take() throws -> [DiveCore.Label]? {
            try lock.withLock {
                guard !stopped else { throw CaptureError.frame }
                defer { latest = nil }
                guard received.duration(to: .now) < .milliseconds(70) else { return nil }
                return latest
            }
        }

        func stream(_ stream: SCStream, didStopWithError error: Error) {
            lock.withLock { stopped = true }
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer,
                    of type: SCStreamOutputType) {
            guard type == .screen, sample.isValid,
                  let info = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                    as? [[SCStreamFrameInfo: Any]],
                  let status = info.first?[.status] as? Int,
                  SCFrameStatus(rawValue: status) == .complete else { return }
            let start = ContinuousClock.now
            do {
                let labels = try VisualTarget.detect(detector, size: size, sample: sample)
                lock.withLock {
                    latest = labels
                    received = start
                }
            } catch {
                lock.withLock { stopped = true }
            }
        }
    }

    private enum CaptureError: LocalizedError {
        case permission, frame
        var errorDescription: String? {
            switch self {
            case .permission: return "Screen Recording permission is unavailable for this BlinkDive process. Enable it in System Settings → Privacy & Security → Screen Recording, then quit and reopen BlinkDive."
            case .frame: return "Could not read the window."
            }
        }
    }
}
