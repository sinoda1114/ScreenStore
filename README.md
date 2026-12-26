# ScreenStore

Mac 専用の Screenpresso 風スクリーンショット / 画面録画 / 注釈アプリ。自分用。

## 必要環境

- macOS 14 (Sonoma) 以降 / Apple Silicon Mac 推奨
- Xcode 15 以降
- Swift 5.9 以降

## 機能

- 全画面キャプチャ (`Cmd+Shift+2`)。5 秒後に撮る遅延撮影もある
- ウィンドウ指定キャプチャ (`Cmd+Shift+3` → 画面上のウィンドウをクリック / Esc・右クリックでキャンセル)
- 自由範囲指定キャプチャ (`Cmd+Shift+4` → ドラッグで矩形選択 / Esc でキャンセル)
- 範囲を指定した画面録画 (音声なし) と、倍速動画の書き出し
- 履歴一覧とプレビュー。保存フォルダーに外部から追加された画像も取り込む
- 注釈（矢印 / 四角 / テキスト / ハイライト / ぼかし / フリーハンド）、切り抜き、90 度回転
- PNG 保存、PNG / JPEG の別名保存、クリップボードコピー

ショートカットは ScreenStore が前面にあるときだけ効く。

## ビルド手順

1. Xcode で `ScreenStore.xcodeproj` を開く
2. Run スキームを `ScreenStore` に設定し、`Cmd+R`
3. 初回起動時は、システム設定 > プライバシーとセキュリティ > 画面収録とシステムオーディオ録音で ScreenStore を許可し、アプリを再起動

## 保存先

```
~/Pictures/ScreenStore/
├─ images/    # スクリーンショット (PNG) と画面録画 (MOV)
└─ videos/    # 以前の録画の置き場所。履歴には表示するが、新しい録画は保存しない
```

## テスト

```bash
xcodebuild test -project ScreenStore.xcodeproj -scheme ScreenStore -destination 'platform=macOS' -only-testing:ScreenStoreTests
```

実際の画面、保存フォルダー、ゴミ箱を使うテストは既定で飛ばす。動かすときは先頭に `TEST_RUNNER_SCREENSTORE_SYSTEM_TESTS=1` を付ける。

## デバッグ用 CLI フラグ

`ScreenStore.app/Contents/MacOS/ScreenStore` に直接渡すと GUI なしで動作確認できる。
`--smoke-*` は Debug ビルドだけで使える:

| フラグ | 説明 |
|---|---|
| `--register-tcc` | 現在の app を TCC db に登録するための補助 |
| `--smoke-capture` | 全画面キャプチャを 1 回実行してログ出力 → 終了 |
| `--smoke-window` | 共有可能ウィンドウ一覧の先頭をキャプチャ → 終了 |
| `--smoke-region <x>,<y>,<w>,<h>` | メイン画面の左下原点 / point 座標で範囲キャプチャ → 終了 |

例:

```bash
APP="$(xcodebuild -showBuildSettings -scheme ScreenStore -configuration Debug | awk '/BUILT_PRODUCTS_DIR/{print $3}')/ScreenStore.app/Contents/MacOS/ScreenStore"
"$APP" --smoke-region "100,100,400,300"
log show --predicate 'subsystem == "com.sinoda.ScreenStore"' --last 1m --info --style syslog | tail -20
```

## セットアップ手順 (まっさらな環境から)

[SETUP.md](SETUP.md) を参照。
