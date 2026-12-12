# MusicApp

音源の分離・再生補助・分析を iPhone 内で行う iOS アプリ（個人用）。

- 対応 OS: iOS 26 以上（iOS 27 端末でも動作）（iPhone 14 以上）
- Bundle ID: jp.pronama.musicapp
- 技術: Swift / SwiftUI / AVFoundation / Accelerate / demucs-mlx-swift / YouTubeKit
- プロジェクト生成: XcodeGen（project.yml）
- ビルド: [ios-builder](https://github.com/MobAI-App/ios-builder)（GitHub Actions の macOS ランナー）+ MobAI

## ビルド

```powershell
builder ios build --unsigned               # IPA を dist/ に出力
builder ios build --profile development    # 署名ビルド
builder ios share                          # MobAI で確認
```

## 画面構成

| タブ | 機能 |
|---|---|
| 分離 | 楽器分離（6パート） / 伴奏分離 / ハモリ分離 |
| 練習 | メトロノーム / 無音カット・カウント |
| 分析 | キー・BPM（推定・変更） / ボーカル音域 |

各タブ: 音源を読み込む → 機能を選ぶ → 実行 → 結果画面（共通プレイヤー）

## マイルストーン

| # | 内容 | 状態 |
|---|---|---|
| M0 | 雛形・3タブ・ビルド/署名/MobAI 確認 | 実装済み（ビルド確認待ち） |
| M1 | 音源読み込み（ファイル/カメラロール）・音声変換・共通プレイヤー | 実装済み（ビルド確認待ち） |
| M2 | 練習タブ：メトロノーム / 無音カット・カウント | 実装済み（ビルド確認待ち） |
| M3 | 分析タブ：キー・BPM 推定・変更 | 実装済み（ビルド確認待ち） |
| M4 | 分離タブ：楽器分離・伴奏分離・ミキサー・書き出し | 実装済み |
| M5 | 分析タブ：ボーカル音域 | 実装済み |
| M6 | 機能間の自動実行（キー・BPM 連携） | 一部のみ（推定は連携済み・変更は未対応）→ スキップ |
| M7 | YouTube URL 読み込み | 実装済み（ビルド確認待ち） |
| M8 | Audio to MIDI（MIDI 出力） | 中止（MuScriptor small を試作したが実機で動かず、機能ごと削除） |
| M9 | 楽譜表示・MusicXML/PDF 書き出し | 中止（M8 とあわせて取りやめ） |

## 使用モデル（アプリに同梱）

| ファイル | 用途 | 出典 / ライセンス |
|---|---|---|
| `Resources/drone-v2.safetensors` | キー推定 | lvndry/drone（MIT） |
| `Resources/swiftf0.safetensors` | ボーカルの音高推定 | lars76/swift-f0（MIT）の ONNX から重みを書き出したもの |
| `Resources/karaoke_roformer.safetensors` | メイン／ハモリ分離 | anvuew/karaoke_bs_roformer（GPL-3.0・個人利用）のチェックポイントから重みを fp16 で書き出したもの |
