import Foundation
import AVFoundation

enum VideoSpeedExportError: LocalizedError {
    case invalidSpeed(Double)
    case noTracks
    case cannotCreateExporter
    case exportFailed(String)
    case speedVerificationFailed(expected: Double, actual: Double)

    var errorDescription: String? {
        switch self {
        case .invalidSpeed(let speed):
            return String.localizedStringWithFormat(
                String(localized: "video.error.invalid_speed"),
                speed
            )
        case .noTracks:
            return String(localized: "video.error.no_tracks")
        case .cannotCreateExporter:
            return String(localized: "video.error.cannot_create_exporter")
        case .exportFailed(let message):
            return String.localizedStringWithFormat(
                String(localized: "video.error.export_failed"),
                message
            )
        case .speedVerificationFailed(let expected, let actual):
            return String.localizedStringWithFormat(
                String(localized: "video.error.verification_failed"),
                expected,
                actual
            )
        }
    }
}

enum VideoSpeedExportService {
    static func export(inputURL: URL, outputURL: URL, speed: Double) async throws -> URL {
        guard speed > 0.1, speed <= 10 else {
            throw VideoSpeedExportError.invalidSpeed(speed)
        }

        let asset = AVURLAsset(url: inputURL)
        let duration = try await asset.load(.duration)
        let tracks = try await asset.load(.tracks)
        guard !tracks.isEmpty, duration.seconds.isFinite, duration.seconds > 0 else {
            throw VideoSpeedExportError.noTracks
        }

        let composition = AVMutableComposition()
        let fullRange = CMTimeRange(start: .zero, duration: duration)
        let scaledDuration = CMTimeMultiplyByFloat64(duration, multiplier: 1 / speed)

        for sourceTrack in tracks {
            guard let targetTrack = composition.addMutableTrack(
                withMediaType: sourceTrack.mediaType,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }

            try targetTrack.insertTimeRange(fullRange, of: sourceTrack, at: .zero)
            targetTrack.scaleTimeRange(fullRange, toDuration: scaledDuration)
            targetTrack.preferredTransform = try await sourceTrack.load(.preferredTransform)
        }

        guard let exporter = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetHighestQuality
        ) else {
            throw VideoSpeedExportError.cannotCreateExporter
        }

        exporter.outputURL = outputURL
        exporter.outputFileType = .mov
        exporter.shouldOptimizeForNetworkUse = true

        await exporter.export()
        guard exporter.status == .completed else {
            throw VideoSpeedExportError.exportFailed(
                exporter.error?.localizedDescription ?? String(localized: "video.error.export_incomplete")
            )
        }

        do {
            try await verifySpeed(inputDuration: duration.seconds, outputURL: outputURL, speed: speed)
        } catch {
            // 残すと、フォルダー監視が失敗した動画を履歴に加えてしまう。
            try? FileManager.default.removeItem(at: outputURL)
            throw error
        }
        return outputURL
    }

    private static func verifySpeed(inputDuration: Double, outputURL: URL, speed: Double) async throws {
        let outputDuration = try await AVURLAsset(url: outputURL).load(.duration).seconds
        let expected = inputDuration / speed
        let tolerance = max(0.35, expected * 0.08)
        guard abs(outputDuration - expected) <= tolerance else {
            throw VideoSpeedExportError.speedVerificationFailed(expected: expected, actual: outputDuration)
        }
    }
}
