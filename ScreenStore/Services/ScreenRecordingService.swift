import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import ScreenCaptureKit
import os.log

private let screenRecordingLog = Logger(
    subsystem: "com.sinoda.ScreenStore",
    category: "screen-recording"
)

enum ScreenRecordingError: LocalizedError {
    case alreadyRecording
    case notRecording
    case displayNotFound
    case cannotAddOutput(Error)
    case writerSetupFailed(Error)
    case writerFailed(String)
    case noFrames

    var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            return String(localized: "recording.error.already_recording")
        case .notRecording:
            return String(localized: "recording.error.not_recording")
        case .displayNotFound:
            return String(localized: "recording.error.display_not_found")
        case .cannotAddOutput(let error):
            return String.localizedStringWithFormat(
                String(localized: "recording.error.cannot_add_output"),
                error.localizedDescription
            )
        case .writerSetupFailed(let error):
            return String.localizedStringWithFormat(
                String(localized: "recording.error.writer_setup"),
                error.localizedDescription
            )
        case .writerFailed(let message):
            return String.localizedStringWithFormat(
                String(localized: "recording.error.writer_failed"),
                message
            )
        case .noFrames:
            return String(localized: "recording.error.no_frames")
        }
    }
}

final class ScreenRecordingService: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let shared = ScreenRecordingService()

    private static let ownBundleIdentifier = "com.sinoda.ScreenStore"
    private let outputQueue = DispatchQueue(label: "com.sinoda.ScreenStore.screen-recording")

    private var stream: SCStream?
    private var writer: RecordingWriter?

    /// アプリの操作以外で録画が止まったときに呼ばれる。
    var onStreamStopped: (@Sendable () -> Void)?

    private override init() {
        super.init()
    }

    func start(
        selection: RegionSelection,
        displayID: CGDirectDisplayID,
        outputURL: URL
    ) async throws -> CGSize {
        guard stream == nil else { throw ScreenRecordingError.alreadyRecording }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            throw CaptureError.captureFailed(error)
        }

        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw ScreenRecordingError.displayNotFound
        }

        let excludedApplications = content.applications.filter {
            $0.bundleIdentifier == Self.ownBundleIdentifier
        }
        let filter = SCContentFilter(
            display: display,
            excludingApplications: excludedApplications,
            exceptingWindows: []
        )

        let screenSize = selection.screen.frame.size
        let topLeftRect = RegionMath.screenCaptureKitSourceRect(
            windowLocalRect: selection.rect,
            windowSize: screenSize
        ).intersection(CGRect(origin: .zero, size: screenSize))
        guard !topLeftRect.isNull, topLeftRect.width >= 1, topLeftRect.height >= 1 else {
            throw CaptureError.emptyRegion
        }

        let scale = selection.screen.backingScaleFactor
        let pixelWidth = Self.evenPixelDimension(topLeftRect.width * scale)
        let pixelHeight = Self.evenPixelDimension(topLeftRect.height * scale)
        let pixelSize = CGSize(width: pixelWidth, height: pixelHeight)

        let configuration = SCStreamConfiguration()
        configuration.sourceRect = topLeftRect
        configuration.width = pixelWidth
        configuration.height = pixelHeight
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 6
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        configuration.showsCursor = true
        configuration.capturesAudio = false

        let writer = try RecordingWriter(outputURL: outputURL, width: pixelWidth, height: pixelHeight)
        var didStartCapture = false
        defer {
            if !didStartCapture {
                writer.cancel()
            }
        }

        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        } catch {
            throw ScreenRecordingError.cannotAddOutput(error)
        }

        outputQueue.sync { self.writer = writer }
        self.stream = stream

        do {
            try await stream.startCapture()
        } catch {
            self.stream = nil
            outputQueue.sync { self.writer = nil }
            throw CaptureError.captureFailed(error)
        }

        didStartCapture = true
        return pixelSize
    }

    func stop() async throws {
        guard let stream else { throw ScreenRecordingError.notRecording }
        self.stream = nil
        onStreamStopped = nil
        // フレームの時刻はホストクロック基準なので、停止した時刻も同じ時計で取る。
        let endTime = CMClockGetTime(CMClockGetHostTimeClock())

        do {
            try await stream.stopCapture()
        } catch {
            // すでに止まっていても、書き込み済みの映像は保存できる。
            screenRecordingLog.warning("stopCapture failed: \(String(describing: error), privacy: .private)")
        }

        try await finishWriting(at: endTime)
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of outputType: SCStreamOutputType
    ) {
        guard outputType == .screen,
              sampleBuffer.isValid,
              CMSampleBufferDataIsReady(sampleBuffer),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(
                  sampleBuffer,
                  createIfNecessary: false
              ) as? [[SCStreamFrameInfo: Any]],
              let statusRawValue = attachments.first?[SCStreamFrameInfo.status] as? Int,
              SCFrameStatus(rawValue: statusRawValue) == .complete,
              CMSampleBufferGetImageBuffer(sampleBuffer) != nil,
              let writer else { return }

        if let error = writer.append(sampleBuffer) {
            screenRecordingLog.error("could not write frame: \(String(describing: error), privacy: .public)")
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        screenRecordingLog.warning("stream stopped: \(String(describing: error), privacy: .private)")
        onStreamStopped?()
    }

    private func finishWriting(at endTime: CMTime) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            outputQueue.async {
                guard let writer = self.writer else {
                    continuation.resume(throwing: ScreenRecordingError.notRecording)
                    return
                }
                self.writer = nil
                writer.finish(at: endTime) { continuation.resume(with: $0) }
            }
        }
    }

    private static func evenPixelDimension(_ value: CGFloat) -> Int {
        let rounded = max(2, Int(value.rounded()))
        return rounded.isMultiple(of: 2) ? rounded : rounded - 1
    }
}
