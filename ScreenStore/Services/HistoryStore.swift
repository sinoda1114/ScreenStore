import Foundation
import SwiftUI
import AppKit
import os.log

private let historyStoreLog = Logger(subsystem: "com.sinoda.ScreenStore", category: "history-store")

@MainActor
final class HistoryStore: ObservableObject {
    @Published private(set) var items: [CaptureItem] = []
    @Published private(set) var initializationError: String?

    /// サイドバーの選択状態。MainView の @State から HistoryStore に持ち上げたのは、
    /// CaptureToolbar 等の「履歴を変更する側」が選択もまとめて更新できるようにするため
    /// (キャプチャ直後の自動選択 / 自動コピーで古いアイテムを誤ペーストする問題対策)。
    @Published var selectedIDs: Set<CaptureItem.ID> = []

    private var directoryWatchSource: DispatchSourceFileSystemObject?
    private var refreshTask: Task<Void, Never>?
    private var periodicRefreshTask: Task<Void, Never>?
    private var isReconcilingWithDisk = false
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    deinit {
        directoryWatchSource?.cancel()
        refreshTask?.cancel()
        periodicRefreshTask?.cancel()
    }

    func bootstrap() async {
        do {
            try StorageService.shared.prepare()
        } catch {
            initializationError = (error as? LocalizedError)?.errorDescription
                ?? error.localizedDescription
            return
        }

        await reloadFromDisk(preserveSelection: false)
        startWatchingStorageDirectory()
        startPeriodicStorageRefresh()

        // 起動直後に何も選択されていないと右ペインが空のままになる。
        // 履歴があれば先頭（最新）を自動選択し、すぐプレビュー（と編集導線）を見せる。
        if selectedIDs.isEmpty, let first = items.first {
            selectedIDs = [first.id]
        }
    }

    func prepend(_ item: CaptureItem) {
        // フォルダー監視が先に同じファイルを見つけていた場合と、別名保存での上書きに備える。
        items.removeAll { $0.fileURL == item.fileURL }
        ThumbnailCache.shared.remove(for: item.fileURL)
        PreviewImageCache.shared.remove(for: item.fileURL)
        items.insert(item, at: 0)
    }

    /// 履歴の先頭に追加して、そのまま単一選択状態にする。
    /// キャプチャ直後にこれを呼ぶことで、ユーザーが「直前に選んでいた古い行」を ⌘C で
    /// 誤って拾ってしまう問題を防ぐ。
    func prependAndSelect(_ item: CaptureItem) {
        prepend(item)
        selectedIDs = [item.id]
    }

    func replaceAll(_ newItems: [CaptureItem]) {
        items = newItems
    }

    func reloadFromDisk(preserveSelection: Bool = true) async {
        let previousSelectedURLs = Set(
            items
                .filter { selectedIDs.contains($0.id) }
                .map(\.fileURL)
        )

        let diskItems = await Task.detached(priority: .userInitiated) {
            StorageService.shared.loadExistingMedia()
        }.value
        items = Self.merged(items, listedURLs: Set(diskItems.map(\.fileURL)), found: diskItems)

        if preserveSelection {
            let preservedIDs = Set(items.filter { previousSelectedURLs.contains($0.fileURL) }.map(\.id))
            if !preservedIDs.isEmpty {
                selectedIDs = preservedIDs
                return
            }
        }

        if selectedIDs.isEmpty || !items.contains(where: { selectedIDs.contains($0.id) }) {
            selectedIDs = items.first.map { [$0.id] } ?? []
        }
    }

    /// フォルダーの一覧と、手元の履歴を突き合わせる。
    /// 一覧に無くてもファイルが残っている項目は外さない。別のフォルダーや JPEG への別名保存と、
    /// 一覧を取得した後に撮影したものが該当する。
    static func merged(
        _ current: [CaptureItem],
        listedURLs: Set<URL>,
        found: [CaptureItem]
    ) -> [CaptureItem] {
        let retained = current.filter {
            listedURLs.contains($0.fileURL) || FileManager.default.fileExists(atPath: $0.fileURL.path)
        }
        let retainedURLs = Set(retained.map(\.fileURL))
        let added = found.filter { !retainedURLs.contains($0.fileURL) }
        return (retained + added).sorted(by: CaptureItem.isNewer)
    }

    func remove(id: CaptureItem.ID) {
        items.removeAll { $0.id == id }
    }

    /// ファイルをゴミ箱へ移し、元の場所から無くなった項目だけを履歴と選択から外す。
    /// 移動に失敗した項目を外すと、次の照合で「外部から追加された画像」として戻ってくる。
    /// - Returns: 移動できた項目。`fileURL` はゴミ箱内の場所を指す。
    @discardableResult
    func moveToTrash(ids: Set<CaptureItem.ID>, using storage: StorageService = .shared) -> [CaptureItem] {
        let targets = items.filter { ids.contains($0.id) }
        let moved = storage.trashFiles(targets.map(\.fileURL))
        let goneIDs = Set(targets.filter {
            moved[$0.fileURL] != nil || !FileManager.default.fileExists(atPath: $0.fileURL.path)
        }.map(\.id))

        items.removeAll { goneIDs.contains($0.id) }
        selectedIDs.subtract(goneIDs)
        if goneIDs.count < targets.count { NSSound.beep() }

        return targets.compactMap { item in
            moved[item.fileURL].map { trashedURL in
                CaptureItem(
                    id: item.id,
                    fileURL: trashedURL,
                    createdAt: item.createdAt,
                    pixelSize: item.pixelSize,
                    captureMode: item.captureMode,
                    mediaKind: item.mediaKind
                )
            }
        }
    }

    private func startWatchingStorageDirectory() {
        directoryWatchSource?.cancel()
        directoryWatchSource = nil

        let path = StorageService.shared.imagesDirectory.path
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .delete, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleReloadFromDisk()
        }
        // キャンセル処理は後から非同期に走る。自分が開いた descriptor だけを閉じ、張り直した監視を巻き込まない。
        source.setCancelHandler {
            close(descriptor)
        }
        source.resume()
        directoryWatchSource = source
    }

    private func scheduleReloadFromDisk() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await reconcileWithDisk()
        }
    }

    /// Vnode 通知は外部アプリの保存方法によって取りこぼすことがあるため、
    /// 定期的な差分照合を併用して一覧が止まったままになるのを防ぐ。
    private func startPeriodicStorageRefresh() {
        periodicRefreshTask?.cancel()
        periodicRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.reconcileWithDisk()
            }
        }
    }

    private func reconcileWithDisk() async {
        guard !isReconcilingWithDisk else { return }
        isReconcilingWithDisk = true
        defer { isReconcilingWithDisk = false }

        let diskURLs = await Task.detached(priority: .utility) {
            StorageService.shared.existingMediaFileURLs()
        }.value
        let knownURLs = Set(items.map(\.fileURL))
        guard diskURLs != knownURLs else { return }

        let addedURLs = Array(diskURLs.subtracting(knownURLs))
        let found = await Task.detached(priority: .utility) {
            StorageService.shared.loadMediaItems(at: addedURLs)
        }.value

        // 待っている間に撮影や削除で履歴が変わることがあるので、最新の items と突き合わせる。
        let previousIDs = items.map(\.id)
        let updated = Self.merged(items, listedURLs: diskURLs, found: found)
        guard updated.map(\.id) != previousIDs else { return }
        items = updated

        let added = updated.filter { !previousIDs.contains($0.id) }
        if !selectAndCopyNewestAddedItem(from: added),
           !items.contains(where: { selectedIDs.contains($0.id) }) {
            selectedIDs = items.first.map { [$0.id] } ?? []
        }
    }

    /// macOS 純正スクリーンショットなど、保存フォルダーへ外部から追加された最新画像を
    /// 選択し、そのまま ⌘V できるようクリップボードにも載せる。
    /// 動画は履歴で選択するだけにして、既存のクリップボードを上書きしない。
    @discardableResult
    func selectAndCopyNewestAddedItem(from addedItems: [CaptureItem]) -> Bool {
        guard let newestAddedItem = addedItems.min(by: CaptureItem.isNewer) else {
            return false
        }

        selectedIDs = [newestAddedItem.id]
        guard !newestAddedItem.isVideo else { return true }

        PasteboardService.writeItems([newestAddedItem], to: pasteboard)
        historyStoreLog.info("external image auto-copied: \(newestAddedItem.fileURL.path, privacy: .public)")
        return true
    }
}
