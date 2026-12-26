import AVFoundation
import CoreMedia

/// 録画のフレームを動画ファイルへ書く。スレッドセーフではないので、1 本の直列キューから使う。
final class RecordingWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private var lastSample: CMSampleBuffer?
    private var appendError: Error?

    init(outputURL: URL, width: Int, height: Int) throws {
        try? FileManager.default.removeItem(at: outputURL)
        do {
            writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        } catch {
            throw ScreenRecordingError.writerSetupFailed(error)
        }

        let bitsPerPixel = 6
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: width * height * bitsPerPixel,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoMaxKeyFrameIntervalKey: 60,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel
            ]
        ])
        input.expectsMediaDataInRealTime = true
        guard writer.canAdd(input) else {
            throw ScreenRecordingError.writerFailed(String(localized: "recording.error.cannot_add_video_track"))
        }
        writer.add(input)
    }

    /// - Returns: このフレームで書き込みに失敗したときのエラー。以後のフレームは無視する。
    func append(_ sample: CMSampleBuffer) -> Error? {
        guard appendError == nil else { return nil }

        if writer.status == .unknown {
            guard writer.startWriting() else {
                return fail("recording.error.cannot_start_writing")
            }
            writer.startSession(atSourceTime: sample.presentationTimeStamp)
        }

        guard writer.status == .writing else {
            return fail("recording.error.cannot_append_frame")
        }
        guard input.isReadyForMoreMediaData else { return nil }
        guard input.append(sample) else {
            return fail("recording.error.cannot_append_frame")
        }
        lastSample = sample
        return nil
    }

    /// ScreenCaptureKit は画面が変わらない間フレームを送らない。
    /// 最後のフレームを `endTime` まで延ばさないと、静止していた末尾が動画から消える。
    func finish(at endTime: CMTime, completion: @escaping (Result<Void, Error>) -> Void) {
        guard let lastSample else {
            cancel()
            completion(.failure(appendError ?? ScreenRecordingError.noFrames))
            return
        }

        guard writer.status == .writing else {
            completion(.failure(appendError ?? writer.error ?? ScreenRecordingError.noFrames))
            return
        }

        if endTime > lastSample.presentationTimeStamp {
            if input.isReadyForMoreMediaData, let held = Self.copy(lastSample, at: endTime) {
                _ = input.append(held)
            }
            writer.endSession(atSourceTime: endTime)
        }
        input.markAsFinished()
        writer.finishWriting { [self] in
            if writer.status == .completed {
                completion(.success(()))
            } else {
                completion(.failure(appendError ?? ScreenRecordingError.writerFailed(
                    writer.error?.localizedDescription ?? String(localized: "error.unknown")
                )))
            }
        }
    }

    func cancel() {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: writer.outputURL)
    }

    private func fail(_ messageKey: String.LocalizationValue) -> Error {
        let error = writer.error ?? ScreenRecordingError.writerFailed(String(localized: messageKey))
        appendError = error
        return error
    }

    private static func copy(_ sample: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        try? CMSampleBuffer(copying: sample, withNewTiming: [
            CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        ])
    }
}
