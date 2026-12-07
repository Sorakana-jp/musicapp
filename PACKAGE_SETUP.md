# プロジェクトセットアップ手順（ios-builder / XcodeGen 版）

Xcode GUIを使わず、`ios-builder`（GitHub Actions経由でのクラウドビルド）で
ビルドする前提の構成です。`.xcodeproj` はXcode GUIで作らず、
**XcodeGen** でYAML定義(`project.yml`)から生成します。

## 構成ファイル

```
musicapp/
├── project.yml      <- XcodeGenの定義ファイル（ターゲット・パッケージ依存を記述）
├── builder.json      <- ios-builderの設定ファイル
├── MusicApp/
│   ├── Info.plist
│   └── (App/ Models/ Services/ Player/ Views/ Utils/ ...)
└── MusicApp.xcodeproj/   <- xcodegen generate で生成される（gitには含めてもよい/.gitignoreでもよい）
```

## 1. XcodeGenのインストール

Windows上では直接実行できないため、以下のいずれかで導入します。

### 方法A: ios-builderのビルド時にCI上(macOS)で生成する（推奨）

`xcodegen` はmacOS専用ツールです。Windows側では `.xcodeproj` を生成せず、
GitHub ActionsのmacOSランナー上で生成するワークフローにすることで、
Windowsには一切macOS依存のツールを入れずに済みます。

`builder init` 実行時に生成される `.github/workflows/ios-build.yml` に、
`xcodebuild` の前に以下のステップを追加してください（`builder init` 後、
このリポジトリをgitにコミットする前に一度編集が必要です）。

```yaml
      - name: Install XcodeGen
        run: brew install xcodegen
      - name: Generate Xcode project
        run: xcodegen generate
```

このステップを `Check out the snapshot` の後、`Build with Xcode` の前に挿入します。
これにより `project.yml` をコミットしておくだけで、ビルド時に毎回 `.xcodeproj` が
再生成されます（`.xcodeproj` 自体はgit管理しなくてよく、`.gitignore` に追加できます）。

### 方法B: WSL上でXcodeGenの定義だけ事前検証する（任意）

XcodeGen自体はmacOS専用ですが、`project.yml` のYAML構文チェックだけであれば
WindowsやWSL上でも `yamllint project.yml` 等で検証できます。
実際の `.xcodeproj` 生成・ビルド結果はios-builderのCI実行時にのみ確認可能です。

## 2. Swift Package依存の追加・変更方法

Xcodeの「Add Package Dependencies...」の代わりに、**`project.yml` を直接編集**します。

```yaml
packages:
  DemucsSwift:
    url: https://github.com/SplitFireAI/demucs-swift
    branch: main    # または tag: "1.0.0" のようにタグ指定も可能
  YoutubeDL:
    url: https://github.com/kewlbear/YoutubeDL-iOS
    branch: main

targets:
  MusicApp:
    dependencies:
      - package: DemucsSwift
      - package: YoutubeDL
```

新しいパッケージを追加する場合は、`packages:` に追記し、該当ターゲットの
`dependencies:` にも追記してください。これだけでXcodeGenがSwiftPMの
パッケージ参照をXcodeプロジェクトに書き込みます（`Package.resolved` は
CI上で `xcodegen generate` 後、最初の `xcodebuild` 実行時に解決されます）。

追加後、`MusicApp/Services/SeparationService.swift`（demucs-swift）と
`MusicApp/Services/AudioImportService.swift`（YoutubeDL-iOS）内の
コメントアウトされた実装を有効化してください（実装イメージはコメント内に記載済み）。

## 3. ios-builderのセットアップ

```powershell
# 1. インストール（Windows: Releasesから builder-windows-amd64.exe を取得しPATHへ配置）

# 2. GitHub認証
builder auth github

# 3. 初期化（musicappリポジトリのルートで実行）
cd musicapp
builder init
```

`builder init` が以下を自動検出・生成します。

- `ios.path` = `.`（Native iOS/Swiftとして自動検出。`project.yml` から生成される
  `.xcodeproj` がルートに存在する前提）
- `ios.scheme` = `MusicApp`
- `.github/workflows/ios-build.yml`
- `builder.json` の `github.owner` / `github.repo`

既に本リポジトリの `builder.json` に主要項目を先置きしていますが、
`github.owner` / `github.repo` は空にしているので、`builder init` 実行時に
補完されるか、ご自身のGitHubユーザー名・リポジトリ名を入力してください。

**重要**: `builder init` が生成する `.github/workflows/ios-build.yml` に、
上記「方法A」の `Install XcodeGen` / `Generate Xcode project` ステップを
手動で追加してからコミット・pushしてください。

## 4. ビルド実行

```powershell
builder ios build
```

- `./dist/` にIPAがダウンロードされます
- 署名なしでまず動作確認したい場合: `builder ios build --unsigned`
- 実機への配布（開発用）には `builder signing setup --devices-from-mobai` 等で
  署名セットを用意してから `builder ios build --profile development --distribute`

ビルドコマンド自体の詳細（署名・TestFlight等）は把握されている前提のため、
ここでは本プロジェクト特有の設定（`project.yml` でのパッケージ管理と
XcodeGen生成ステップの追加）のみ記載しています。

## 現在未実装・要対応のTODO

- `SeparationService.swift`: demucs-swift導入後の実装有効化（コメント内に実装イメージ記載済み）
- `SeparationService.swift` の `mixDown`: 複数ステムのオフラインミックスダウン処理（TODOコメント参照）
- `AudioImportService.swift`: YoutubeDL-iOS導入後の実装有効化
- タブ間（読み込み→分離→解析）でのAudioSource共有: `@EnvironmentObject`等の共有ストアへの置き換えが必要
- `.github/workflows/ios-build.yml` へのXcodeGen生成ステップ追加（`builder init` 実行後に手動で1回必要）
