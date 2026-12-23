# MusicApp

音源の分離・再生補助・分析を iPhone 内で行う iOS アプリ（個人用）。

- 対応 OS: iOS 26 以上
- 技術: Swift / SwiftUI / AVFoundation / Accelerate / demucs-mlx-swift / YouTubeKit
- プロジェクト生成: XcodeGen（project.yml）
- ビルド: [ios-builder](https://github.com/MobAI-App/ios-builder)（GitHub Actions の macOS ランナー）+ MobAI

## 画面構成

| タブ | 機能 |
|---|---|
| 分離 | 楽器分離（6パート） / 伴奏分離 / ハモリ分離 |
| 練習 | メトロノーム / 無音カット・カウント |
| 分析 | キー・BPM（推定・変更） / ボーカル音域 |

各タブ: 音源を読み込む → 機能を選ぶ → 実行 → 結果画面（共通プレイヤー）

## バックグラウンド再生の確認

プロジェクト直下の `Info.plist` を Xcode の自動生成設定と併用する。
署名ビルドを iPhone にインストールし、次の手順で確認する。

1. 2分以上の曲を再生し、ホーム画面に戻って30秒間、再生が続くことを確認する。
2. そのまま画面をロックし、さらに30秒間、音が途切れないことを確認する。
3. アプリに戻り、再生位置が進んでいることを確認する。一時停止後に再度ロックし、勝手に再開しないことを確認する。

アプリスイッチャーで上にスワイプして強制終了すると、再生も終了する。

## ビルド
```
builder ios build --unsigned              # 署名なしでIPAをdist/に出力(動作確認用)
builder ios build --profile development   # developmentプロファイルで署名ビルド
```

## マイルストーン

| # | 内容 | 状態 |
|---|---|---|
| M0 | 雛形・3タブ・ビルド/署名/MobAI 確認 | 実装済み |
| M1 | 音源読み込み（ファイル/カメラロール）・音声変換・共通プレイヤー | 実装済み |
| M2 | 練習タブ：メトロノーム / 無音カット・カウント | 実装済み |
| M3 | 分析タブ：キー・BPM 推定・変更 | 実装済み |
| M4 | 分離タブ：楽器分離・伴奏分離・ミキサー・書き出し | 実装済み |
| M5 | 分析タブ：ボーカル音域 | 実装済み |
| M6 | 機能間の自動実行（キー・BPM 連携） | 一部のみ（推定は連携済み・変更は未対応）→ スキップ |
| M7 | YouTube URL 読み込み | 実装済み |
| M8 | Audio to MIDI（MIDI 出力） | 中止（MuScriptor small を試作したが実機で動かず、機能ごと削除） |
| M9 | 楽譜表示・MusicXML/PDF 書き出し | 中止（M8 とあわせて取りやめ） |

## 使用モデル（アプリに同梱）

| ファイル | 用途 | 出典 / ライセンス |
|---|---|---|
| `Resources/drone-v2.safetensors` | キー推定 | lvndry/drone（MIT） |
| `Resources/swiftf0.safetensors` | ボーカルの音高推定 | lars76/swift-f0（MIT）の ONNX から重みを書き出したもの |
| `Resources/karaoke_roformer.safetensors` | メイン／ハモリ分離 | anvuew/karaoke_bs_roformer（GPL-3.0・個人利用）のチェックポイントから重みを fp16 で書き出したもの |
