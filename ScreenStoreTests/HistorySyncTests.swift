import AppKit
import Foundation
import Testing
@testable import ScreenStore

private func makeImageFile(_ name: String, in directory: URL) throws -> URL {
    let url = directory.appendingPathComponent(name)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    let type: NSBitmapImageRep.FileType = url.pathExtension == "png" ? .png : .jpeg
    try rep.representation(using: type, properties: [:])!.write(to: url)
    return url
}

private func makeItem(_ url: URL, createdAt: Date = Date()) -> CaptureItem {
    CaptureItem(fileURL: url, createdAt: createdAt, pixelSize: CGSize(width: 4, height: 4), captureMode: .full)
}

private func withTempDirectory(_ body: (URL) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("ScreenStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try body(directory)
}

@Suite("履歴とフォルダーの照合")
@MainActor
struct HistorySyncTests {
    @Test("一覧に無くてもファイルが残っている項目は履歴に残り、消えたファイルは外れる")
    func keepsItemsWhoseFilesStillExist() throws {
        try withTempDirectory { directory in
            let savedElsewhere = makeItem(try makeImageFile("edited.jpg", in: directory))
            let deleted = makeItem(directory.appendingPathComponent("deleted.png"))

            let merged = HistoryStore.merged([savedElsewhere, deleted], listedURLs: [], found: [])

            #expect(merged == [savedElsewhere])
        }
    }

    @Test("照合の途中で撮影した画像を二重に載せない")
    func doesNotDuplicateItemsAddedWhileScanning() throws {
        try withTempDirectory { directory in
            let url = try makeImageFile("capture.png", in: directory)
            let captured = makeItem(url)

            let merged = HistoryStore.merged([captured], listedURLs: [url], found: [makeItem(url)])

            #expect(merged == [captured])
        }
    }

    @Test("同じファイルをもう一度追加すると置き換わる")
    func prependReplacesSameFile() {
        let store = HistoryStore()
        let url = URL(fileURLWithPath: "/tmp/overwritten.png")
        store.prepend(makeItem(url))
        let newer = makeItem(url)
        store.prepend(newer)
        #expect(store.items == [newer])
    }

    @Test("作成日時が同じ画像の順番はファイル名で決まる")
    func ordersEqualDatesByName() {
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        let first = makeItem(URL(fileURLWithPath: "/tmp/a.png"), createdAt: date)
        let second = makeItem(URL(fileURLWithPath: "/tmp/a_2.png"), createdAt: date)
        #expect([first, second].sorted(by: CaptureItem.isNewer) == [second, first])
        #expect([second, first].sorted(by: CaptureItem.isNewer) == [second, first])
    }

    @Test("保存先の途中がシンボリックリンクでも、撮影時と同じ URL で列挙する")
    func listsURLsThroughSymlink() throws {
        try withTempDirectory { directory in
            let real = directory.appendingPathComponent("real", isDirectory: true)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            let link = directory.appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

            let storage = StorageService(baseDirectory: link)
            try storage.prepare()
            let captured = storage.nextImageURL()
            _ = try makeImageFile(captured.lastPathComponent, in: storage.imagesDirectory)

            #expect(storage.existingMediaFileURLs() == [captured])
        }
    }

    @Test("ゴミ箱へ移せなかった項目は履歴と選択に残る")
    func keepsItemsThatCouldNotBeTrashed() throws {
        try withTempDirectory { directory in
            let item = makeItem(try makeImageFile("locked.png", in: directory))
            let permissions = FileManager.default
            try permissions.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
            defer { try? permissions.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }

            let store = HistoryStore()
            store.prependAndSelect(item)
            let trashed = store.moveToTrash(ids: [item.id])

            #expect(trashed.isEmpty)
            #expect(store.items == [item])
            #expect(store.selectedIDs == [item.id])
        }
    }

    @Test("ファイルが既に無い項目は履歴から外れる")
    func removesItemsWhoseFilesAreGone() {
        let store = HistoryStore()
        let item = makeItem(URL(fileURLWithPath: "/tmp/missing-\(UUID().uuidString).png"))
        store.prependAndSelect(item)
        store.moveToTrash(ids: [item.id])
        #expect(store.items.isEmpty)
        #expect(store.selectedIDs.isEmpty)
    }

    @Test("ゴミ箱へ移した項目は、貼り付けに使える移動後の場所を返す", .enabled(if: runsSystemTests))
    func returnsTrashedLocation() throws {
        try withTempDirectory { directory in
            let item = makeItem(try makeImageFile("trash-me.png", in: directory))
            let store = HistoryStore()
            store.prependAndSelect(item)

            let trashed = try #require(store.moveToTrash(ids: [item.id]).first)
            defer { try? FileManager.default.removeItem(at: trashed.fileURL) }

            #expect(trashed.fileURL != item.fileURL)
            #expect(trashed.fileURL.path.contains(".Trash"))
            #expect(store.items.isEmpty)
        }
    }
}

@Suite("クリップボードの画像の選び方")
struct PasteboardImageSourceTests {
    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: .init("ScreenStoreTest-\(UUID().uuidString)"))
    }

    @Test("JPEG の項目をコピーすると PNG に変換される")
    func convertsJPEGItems() throws {
        try withTempDirectory { directory in
            let item = makeItem(try makeImageFile("edited.jpg", in: directory))
            let encoded = try PasteboardService.encode(item: item)
            #expect([UInt8](encoded.pngData.prefix(4)) == [0x89, 0x50, 0x4e, 0x47])
        }
    }

    @Test("アイコンの TIFF が付いたファイルは、ファイル本体を読む")
    func prefersFileOverIcon() throws {
        try withTempDirectory { directory in
            let url = try makeImageFile("photo.jpg", in: directory)
            let pasteboard = makePasteboard()
            pasteboard.clearContents()
            pasteboard.declareTypes([.tiff, .fileURL], owner: nil)
            pasteboard.setData(Data([0x4d, 0x4d]), forType: .tiff)
            pasteboard.setString(url.absoluteString, forType: .fileURL)

            guard case .fileURL(let source) = PasteboardService.readSource(from: pasteboard) else {
                Issue.record("ファイル URL が選ばれなかった")
                return
            }
            #expect(source.lastPathComponent == "photo.jpg")
        }
    }

    @Test("Web の画像 URL は読みに行かない")
    func ignoresRemoteURLs() {
        let pasteboard = makePasteboard()
        pasteboard.clearContents()
        pasteboard.writeObjects([NSURL(string: "https://example.com/photo.png")!])
        #expect(PasteboardService.readSource(from: pasteboard) == nil)
    }
}
