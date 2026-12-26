import Foundation
import ImageIO
import UniformTypeIdentifiers
import CoreGraphics
import AVFoundation

enum StorageError: LocalizedError {
    case directoryCreationFailed(URL, underlying: Error)
    case fileWriteFailed(URL, underlying: Error)
    case pngEncodingFailed(URL)

    var errorDescription: String? {
        switch self {
        case .directoryCreationFailed(let url, let err):
            return String.localizedStringWithFormat(
                String(localized: "storage.error.directory_creation"),
                url.path,
                err.localizedDescription
            )
        case .fileWriteFailed(let url, let err):
            return String.localizedStringWithFormat(
                String(localized: "storage.error.file_write"),
                url.path,
                err.localizedDescription
            )
        case .pngEncodingFailed(let url):
            return String.localizedStringWithFormat(
                String(localized: "storage.error.png_encoding"),
                url.path
            )
        }
    }
}

final class StorageService {
    static let shared = StorageService()

    let baseDirectory: URL
    let imagesDirectory: URL
    let videosDirectory: URL

    convenience init() {
        self.init(baseDirectory: Self.defaultBaseDirectory())
    }

    init(baseDirectory: URL) {
        self.baseDirectory = baseDirectory
        self.imagesDirectory = baseDirectory.appendingPathComponent("images", isDirectory: true)
        self.videosDirectory = baseDirectory.appendingPathComponent("videos", isDirectory: true)
    }

    static func defaultBaseDirectory() -> URL {
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Pictures")
        return pictures.appendingPathComponent("ScreenStore", isDirectory: true)
    }

    func prepare() throws {
        for url in [baseDirectory, imagesDirectory, videosDirectory] {
            do {
                try FileManager.default.createDirectory(
                    at: url,
                    withIntermediateDirectories: true
                )
            } catch {
                throw StorageError.directoryCreationFailed(url, underlying: error)
            }
        }
    }

    func nextImageURL(for date: Date = Date()) -> URL {
        nextURL(in: imagesDirectory, fileExtension: "png", for: date)
    }

    func nextVideoURL(for date: Date = Date()) -> URL {
        nextURL(in: imagesDirectory, fileExtension: "mov", for: date)
    }

    private func nextURL(in directory: URL, fileExtension: String, for date: Date) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HHmmss"
        let baseName = formatter.string(from: date)

        var candidate = directory.appendingPathComponent("\(baseName).\(fileExtension)")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName)_\(suffix).\(fileExtension)")
            suffix += 1
        }
        return candidate
    }

    /// 元画像の URL を基に、ベース名へ `_edited` を付けた imagesDirectory 配下の
    /// 衝突しない URL を返す。注釈エディタの「保存」で元画像と紐づく名前を残すため。
    func editedImageURL(basedOn source: URL) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        var candidate = imagesDirectory.appendingPathComponent("\(base)_edited.png")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = imagesDirectory.appendingPathComponent("\(base)_edited_\(suffix).png")
            suffix += 1
        }
        return candidate
    }

    func speedAdjustedVideoURL(basedOn source: URL, speed: Double) -> URL {
        let base = source.deletingPathExtension().lastPathComponent
        let speedLabel = Self.speedLabel(speed)
        var candidate = imagesDirectory.appendingPathComponent("\(base)_\(speedLabel)x.mov")
        var suffix = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = imagesDirectory.appendingPathComponent("\(base)_\(speedLabel)x_\(suffix).mov")
            suffix += 1
        }
        return candidate
    }

    private static func speedLabel(_ speed: Double) -> String {
        let formatted = String(format: "%.2f", speed)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        return formatted.replacingOccurrences(of: ".", with: "_")
    }

    func writePNG(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw StorageError.pngEncodingFailed(url)
        }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) {
            throw StorageError.pngEncodingFailed(url)
        }
    }

    /// CGImage を PNG バイト列にエンコードするだけ (ディスクには書かない)。
    /// 「クリップボードへ即座に貼り、続けてファイルにも書く」というキャプチャの hot path 用。
    func encodePNGData(_ image: CGImage) throws -> Data {
        let mutable = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            mutable as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw StorageError.pngEncodingFailed(URL(fileURLWithPath: "<memory>"))
        }
        CGImageDestinationAddImage(destination, image, nil)
        if !CGImageDestinationFinalize(destination) {
            throw StorageError.pngEncodingFailed(URL(fileURLWithPath: "<memory>"))
        }
        return mutable as Data
    }

    /// 既にメモリ上にある PNG バイト列をディスクに書き出す。
    /// `encodePNGData` で生成した Data をそのまま渡す想定。
    func writePNGData(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw StorageError.fileWriteFailed(url, underlying: error)
        }
    }

    func loadExistingImages() -> [CaptureItem] {
        loadExistingMedia().filter { $0.mediaKind == .image }
    }

    /// 保存フォルダーにある画像と動画を新しい順で返す。サイズを読めないファイルも一覧に残す。
    func loadExistingMedia() -> [CaptureItem] {
        existingMediaFileURLs()
            .compactMap { Self.makeItem(at: $0, allowsUnreadable: true) }
            .sorted(by: CaptureItem.isNewer)
    }

    /// 外部アプリから追加・削除されたファイルとの差分確認用。
    /// 画像のデコードは行わず、対象拡張子の URL だけを軽量に列挙する。
    func existingMediaFileURLs() -> Set<URL> {
        let videoExtensions: Set<String> = ["mov", "mp4", "m4v"]
        return Set(
            fileURLs(in: imagesDirectory, extensions: videoExtensions.union(["png"]))
                + fileURLs(in: videosDirectory, extensions: videoExtensions)
        )
    }

    /// `contentsOfDirectory(at:)` は途中のシンボリックリンクを解決した URL を返すことがあり、
    /// 撮影時に組み立てた URL と一致しなくなる。名前だけを列挙して同じ形の URL を作る。
    private func fileURLs(in directory: URL, extensions: Set<String>) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names
            .filter { !$0.hasPrefix(".") && extensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { directory.appendingPathComponent($0, isDirectory: false) }
    }

    /// 差分監視で新しく見つかった URL だけを CaptureItem に変換する。
    /// 書き込み途中でサイズを読めないファイルは次回の照合まで保留する。
    func loadMediaItems(at urls: [URL]) -> [CaptureItem] {
        urls.compactMap { Self.makeItem(at: $0, allowsUnreadable: false) }
    }

    private static func makeItem(at url: URL, allowsUnreadable: Bool) -> CaptureItem? {
        let isImage = url.pathExtension.lowercased() == "png"
        let measuredSize = isImage ? readPixelSize(from: url) : readVideoPixelSize(from: url)
        guard let pixelSize = measuredSize ?? (allowsUnreadable ? CGSize.zero : nil) else { return nil }

        let attrs = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
        return CaptureItem(
            fileURL: url,
            createdAt: attrs?.creationDate
                ?? attrs?.contentModificationDate
                ?? Date(timeIntervalSince1970: 0),
            pixelSize: pixelSize,
            captureMode: isImage ? .full : .regionRecording,
            mediaKind: isImage ? .image : .video
        )
    }

    /// 指定 URL 群をユーザーのゴミ箱に移動する。移動できなかったものは結果に含めない。
    /// - Returns: 元の URL から、ゴミ箱内の URL への対応
    func trashFiles(_ urls: [URL]) -> [URL: URL] {
        var moved: [URL: URL] = [:]
        for url in urls {
            var trashedURL: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)
                moved[url] = (trashedURL as URL?) ?? url
            } catch {
                continue
            }
        }
        return moved
    }

    static func readPixelSize(from url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return CGSize(width: width, height: height)
    }

    static func readVideoPixelSize(from url: URL) -> CGSize? {
        let asset = AVURLAsset(url: url)
        guard let track = asset.tracks(withMediaType: .video).first else { return nil }
        let transformed = track.naturalSize.applying(track.preferredTransform)
        return CGSize(width: abs(transformed.width), height: abs(transformed.height))
    }
}
