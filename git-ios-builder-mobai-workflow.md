# Git / ios-builder / MobAI 運用手順(iOS Swiftアプリ開発)

このチャットで実際に使った、Gitリポジトリ・ios-builder(GitHub Actions経由のiOSビルド)・MobAI(実機/シミュレータ確認)の具体的な使い方のまとめ。他のiOS開発チャットでも同じ型をそのまま流用できる。

## 0. 前提構成

- リポジトリ: GitHub上の非公開リポジトリ(例 `https://github.com/<owner>/<repo>`)。ログインは対象ownerのGitHubアカウントで実施済み。
- ビルドツール: [ios-builder](https://github.com/MobAI-App/ios-builder) をCLI(`builder`コマンド)として使用。実体はこのリポジトリの `.github/workflows/` にワークフローを追加し、GitHub Actionsのmacosランナー上でXcodeビルドを行う仕組み。
- 実機/シミュレータ確認: MobAIアプリ(`mobai-ci share`)経由でビルド済み.appを配信し、ユーザーの実機またはシミュレータにインストールして確認する。

## 1. Gitの使い方

### 1.1 リポジトリ初期化〜運用

- 新規リポジトリは `builder` 側のセットアップで `.github/workflows/ios-build.yml` と `ios-share.yml` が追加され、`builder.json` がリポジトリルートに生成される。
- `builder.json` には以下を記録:
  - `project`, `platform`(ios), `github.owner`/`github.repo`
  - `ios.scheme`, `ios.bundleId`
  - `profiles.<name>`(例: `development`)に署名プロファイル情報
- 開発は**マイルストーン単位でコミット**する運用:
  - 1コミット = 1マイルストーン相当の機能まとめ(例: `M1: import images/PDF, continuous scroll, zoom, manual masks`)
  - 機能追加時は細かい修正も意味のある単位でコミット(例: `Add document export sheet (PDF/image/camera roll save)`、`revert imageadjuster.swift`)
- 署名用の秘密ファイル(`.p12`, 証明書, プロビジョニングプロファイル, パスワード)は**絶対にコミットしない**。`work/signing/` のような作業ディレクトリに置く(実際に `7f20aca Add development signing profile and ignore signing secrets` というコミットでgitignore対応を実施)。
- 確認コマンド(作業再開時に必ず実行して現状把握):
  ```powershell
  cd '<repo-path>'
  git remote -v
  git log --oneline -20
  git status
  ```

### 1.2 README管理

- README.mdに以下を常に記載・更新する:
  - 対応OS/技術スタック
  - ビルド方法(`builder ios build --unsigned` / `builder ios share` のようなコマンド例)
  - マイルストーン表(段階ごとに実装内容を記録)

## 2. ios-builder (`builder` CLI)の使い方

### 2.1 署名セットアップ(初回のみ)

Apple Developer Programのアカウントはあるが、App Store Connect API keyを作る権限が無い場合の代替手段:

```powershell
builder signing setup --profile development `
  --cert "<path>\development.cer" `
  --key "<path>\ios-signing.key" `
  --provisioning-profile "<path>\xxx.mobileprovision"
```

- これにより証明書・秘密鍵・プロビジョニングプロファイルから `.p12` を組み立て、GitHub Secretsとしてリポジトリにアップロードする(`IOS_CERTIFICATE_<PROFILE>`, `IOS_CERTIFICATE_PASSWORD_<PROFILE>`, `IOS_PROVISIONING_PROFILE_<PROFILE>`, `IOS_EXTENSION_PROFILES_<PROFILE>`)。
- `builder.json` の `profiles.<name>.distribution` も同時に更新される。
- **API keyが作れない場合、この手動署名(.cer/.key/.mobileprovision方式)が唯一の現実的な代替手段**(API Access権限がないApple Developerアカウントでも実行可能)。

### 2.2 ビルド

```powershell
builder ios build --unsigned              # 署名なしでIPAをdist/に出力(動作確認用)
builder ios build --profile development   # developmentプロファイルで署名ビルド
```

- 内部的には対象リポジトリに `ios-build/<build-id>` タグをpushし、GitHub Actionsの `ios-build.yml` を起動。
- ワークフローはXcodeプロジェクトを自動検出し、スキームも自動判定(`builder.json`の`ios.scheme`があれば優先)。
- ビルド完了後、トリガー用タグは自動削除される。

### 2.3 シミュレータ確認(MobAI経由)

```powershell
builder ios share
```

- `.github/workflows/ios-share.yml` を起動し、シミュレータ上にビルドをインストールして `mobai-ci share` でMobAIアプリに配信する(詳細は3章)。

## 3. MobAIの使い方

- GitHub Actions内で `mobai-ci share` コマンドを実行し、ビルド済み `.app` をMobAIのシミュレータ/デバイス共有機能経由でユーザー側に配信する。
- ワークフロー内の該当ステップ:
  ```yaml
  - name: Share the simulator
    env:
      MOBAI_API_KEY: ${{ secrets.MOBAI_API_KEY }}
    run: |
      mobai-ci share \
        --device "$MOBAI_SIM_UDID" \
        --app "${{ steps.build.outputs.app_path }}" \
        --duration "${{ steps.params.outputs.duration }}" \
        --label "${{ github.repository }} · ${{ steps.params.outputs.build_id }}" \
        --wait-device 4m --startup-timeout 5m
  ```
- `MOBAI_API_KEY` はGitHub Secretsとして事前登録が必要。
- ジョブはシミュレータが解放される(ユーザーが確認を終える)までブロックして待つ設計。
- 実機接続時も同様の経路でインストール確認が可能(ユーザーが「実機接続しました」と伝えた後、この仕組みでインストールして動作確認する運用)。

## 4. 一連の開発ループ(実際の進め方)

1. 要件を機能単位(マイルストーンM1, M2...)に分割し、計画書をベースに実装方針を確認。
2. 各機能を実装 → `apply_patch` でコード変更 → 意味のある単位で `git commit`。
3. 初回のみ `builder signing setup` で署名設定(.cer/.key/.mobileprovisionを使用)。
4. `builder ios build --unsigned`(または `--profile development`)でビルド確認。
5. `builder ios share` でMobAI経由でシミュレータ/実機にインストールし、ユーザーに動作確認してもらう。
6. ユーザーからのフィードバック(修正・追加要望)を次のマイルストーンとして反映し、2〜5を繰り返す。
7. README.mdのマイルストーン表を都度更新し、進行状況を明示する。

## 5. 他チャットへの応用ポイント

- リポジトリ・署名ファイルパス・ビルドプロファイル名が変わっても、上記コマンド体系(`builder signing setup` → `builder ios build` → `builder ios share`)はそのまま使える。
- 作業再開時は必ず `git log --oneline` と `git status` で現状確認してから作業を続ける。
- 署名関連の秘密ファイルは常に専用の作業ディレクトリに隔離し、コミット対象に入れない。
- README.mdのビルドコマンド欄とマイルストーン表を「現在の正”として都度更新しておくと、チャットが変わっても引き継ぎやすい。
