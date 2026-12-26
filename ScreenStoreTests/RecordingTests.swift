import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import ScreenStore

@Suite("録画の書き出し", .serialized)
struct RecordingTests {
    private func makeSample(width: Int, height: Int, seconds: Double) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(
            nil, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer
        )
        let pixels = try #require(buffer)
        return try CMSampleBuffer(
            imageBuffer: pixels,
            formatDescription: CMVideoFormatDescription(imageBuffer: pixels),
            sampleTiming: CMSampleTimingInfo(
                duration: .invalid,
                presentationTimeStamp: CMTime(seconds: seconds, preferredTimescale: 600),
                decodeTimeStamp: .invalid
            )
        )
    }

    private func tempMovieURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("ScreenStoreTests-\(UUID().uuidString).mov")
    }

    private func finish(_ writer: RecordingWriter, at seconds: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            writer.finish(at: CMTime(seconds: seconds, preferredTimescale: 600)) { continuation.resume(with: $0) }
        }
    }

    /// 1 フレームだけ届いたあと、`length` 秒で止めた録画を作る。
    private func recordStillScreen(width: Int, height: Int, length: Double, to url: URL) async throws {
        let writer = try RecordingWriter(outputURL: url, width: width, height: height)
        #expect(writer.append(try makeSample(width: width, height: height, seconds: 100)) == nil)
        try await finish(writer, at: 100 + length)
    }

    @Test("画面が静止していても、停止するまでの長さになる", arguments: [(320, 240), (5120, 2880)])
    func keepsStillTail(width: Int, height: Int) async throws {
        let url = tempMovieURL()
        defer { try? FileManager.default.removeItem(at: url) }
        try await recordStillScreen(width: width, height: height, length: 3, to: url)

        let duration = try await AVURLAsset(url: url).load(.duration).seconds
        #expect(abs(duration - 3) < 0.1)
        #expect(StorageService.readVideoPixelSize(from: url) == CGSize(width: width, height: height))
    }

    @Test("フレームが届かなかった録画は noFrames になり、ファイルを残さない")
    func failsWithoutFrames() async throws {
        let url = tempMovieURL()
        let writer = try RecordingWriter(outputURL: url, width: 320, height: 240)
        await #expect(throws: ScreenRecordingError.self) { try await finish(writer, at: 1) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("2 倍速で書き出すと長さが半分になる")
    func exportsDoubleSpeed() async throws {
        let input = tempMovieURL(), output = tempMovieURL()
        defer {
            try? FileManager.default.removeItem(at: input)
            try? FileManager.default.removeItem(at: output)
        }
        try await recordStillScreen(width: 320, height: 240, length: 4, to: input)

        _ = try await VideoSpeedExportService.export(inputURL: input, outputURL: output, speed: 2)

        let duration = try await AVURLAsset(url: output).load(.duration).seconds
        #expect(abs(duration - 2) < 0.35)
    }
}
