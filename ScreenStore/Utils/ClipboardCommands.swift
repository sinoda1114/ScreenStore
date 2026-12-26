import SwiftUI
import AppKit

/// メインメニュー (`.commands`) と HistorySidebar とを橋渡しするための focused-value 群。
/// HistorySidebar 側でハンドラ closure を `.focusedSceneValue` で公開し、
/// CommandGroup 側がそれを拾って Cmd+C / Cmd+V のアクションを駆動する。

struct CopyImageHandlerKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct CutImageHandlerKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct PasteImageHandlerKey: FocusedValueKey {
    typealias Value = () -> Void
}

struct DeleteImageHandlerKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var copyImageHandler: (() -> Void)? {
        get { self[CopyImageHandlerKey.self] }
        set { self[CopyImageHandlerKey.self] = newValue }
    }

    var cutImageHandler: (() -> Void)? {
        get { self[CutImageHandlerKey.self] }
        set { self[CutImageHandlerKey.self] = newValue }
    }

    var pasteImageHandler: (() -> Void)? {
        get { self[PasteImageHandlerKey.self] }
        set { self[PasteImageHandlerKey.self] = newValue }
    }

    var deleteImageHandler: (() -> Void)? {
        get { self[DeleteImageHandlerKey.self] }
        set { self[DeleteImageHandlerKey.self] = newValue }
    }
}

/// 編集メニューに「画像のコピー / 切り取り / ペースト / 削除」を差し込むコマンド。
/// 標準の編集コマンドを置き換えるため、文字の入力中は同じキーを入力欄へ渡す。
/// 渡さないと、入力欄での ⌘X や ⌘Delete が選択中の画像をゴミ箱へ入れてしまう。
struct ClipboardCommands: Commands {
    @FocusedValue(\.copyImageHandler)   private var copyHandler
    @FocusedValue(\.cutImageHandler)    private var cutHandler
    @FocusedValue(\.pasteImageHandler)  private var pasteHandler
    @FocusedValue(\.deleteImageHandler) private var deleteHandler

    var body: some Commands {
        CommandGroup(replacing: .pasteboard) {
            Button("画像をコピー") { perform(copyHandler, orSend: #selector(NSText.copy(_:))) }
                .keyboardShortcut("c", modifiers: .command)

            Button("画像を切り取り") { perform(cutHandler, orSend: #selector(NSText.cut(_:))) }
                .keyboardShortcut("x", modifiers: .command)

            Button("画像をペースト") { perform(pasteHandler, orSend: #selector(NSText.paste(_:))) }
                .keyboardShortcut("v", modifiers: .command)

            Button("すべてを選択") { perform(nil, orSend: #selector(NSText.selectAll(_:))) }
                .keyboardShortcut("a", modifiers: .command)

            Divider()

            Button("ゴミ箱に入れる") {
                perform(
                    deleteHandler,
                    orSend: #selector(NSStandardKeyBindingResponding.deleteToBeginningOfLine(_:))
                )
            }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(deleteHandler == nil)
        }
    }

    private func perform(_ handler: (() -> Void)?, orSend textAction: Selector) {
        if let handler, !(NSApp.keyWindow?.firstResponder is NSText) {
            handler()
        } else {
            NSApp.sendAction(textAction, to: nil, from: nil)
        }
    }
}
