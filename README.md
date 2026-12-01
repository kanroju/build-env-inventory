# build-env-inventory — MSVC/MFC ビルド環境の棚卸しと VM 化

Windows の MSVC/MFC ビルドマシンについて、インストールされているもの（VS、MSVC、Windows SDK、その他のソフト）と、実際のビルドが使っているもの（binlog、環境変数、リポジトリ外への参照）を1つのフォルダに集めて zip にする PowerShell スクリプトです。

> **注意:** ステップ0〜4は、VS 2026 の MFC プロジェクト（`targets\MFCApplication1`）で実機での動作を確認済みです。ステップ5（Packer による VM 化）は未検証です。

棚卸しのあとの手順（依存の仕分け、バージョン固定、オフラインレイアウト、ホストでの検証、Packer による VM 化）は [docs/GUIDE.md](docs/GUIDE.md) にまとめています。別のプロジェクトで実際に実行するときのコマンドと注意点は [docs/RUNBOOK.md](docs/RUNBOOK.md) を参照してください。

```
scripts/   Collect-BuildEnv.ps1 (棚卸し), Step1〜3, Install-FromLayout.ps1, Invoke-Build.ps1,
           Get-ArtifactReport.ps1, Compare-ArtifactReport.ps1, Invoke-VmBuild.ps1
packer/    build-vm.pkr.hcl, autounattend.xml.pkrtpl, example.pkrvars.hcl, deps/install.ps1
docs/      GUIDE.md (各ステップの考え方), RUNBOOK.md (実行手順と実行記録)
targets/   対象プロジェクトのソース置き場 (git 管理外, targets/README.md 参照)
```

以下は棚卸しスクリプト `scripts/Collect-BuildEnv.ps1` の説明です。

## 実行方法

```powershell
# 管理者 PowerShell 推奨 (.vsconfig エクスポートが完全無人になる)。一般ユーザーでも動く。
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Collect-BuildEnv.ps1 `
    -Solution C:\src\MyApp\MyApp.sln -Configuration Release -Platform Win32,x64

# 環境情報だけ (ビルドしない)
.\scripts\Collect-BuildEnv.ps1
# プロジェクトの静的解析までやって、ビルドはしない
.\scripts\Collect-BuildEnv.ps1 -Solution C:\src\MyApp\MyApp.sln -SkipBuild
```

主なパラメーター: `-Solution` / `-Configuration` / `-Platform`（どちらも複数指定可）/ `-Target`（既定 `Rebuild`）/ `-OutputRoot` / `-RepoRoot`（既定は .sln のフォルダ）/ `-SkipBuild` / `-SkipVsConfigExport` / `-NoZip` / `-ExtraMSBuildArgs`

Windows PowerShell 5.1 で動くように書いています（追加モジュールは不要）。

## 設計方針

- **止まらない**: 各ステップは独立していて、失敗やツールの不在（winget がない、VS2015 以前で vswhere がない など）は `errors.log` に記録して次へ進みます。結果は `summary.json` と画面の最後にまとめて出ます。
- **1フォルダ + zip**: `inventory\<PC名>_<日時>\` に集め、同名の `.zip` も作ります。
- **「入っているもの」と「使われたもの」を分ける**: 段階1は `1-installed\`、段階2は `2-build\` に出力します。最終的に Packer に書くべきなのは、両者を突き合わせて「実際に使われたもの」です。
- **要確認リストを別ファイルに**: リポジトリ・VS・Windows SDK・Windows 以外を参照しているものだけを `*-to-check.csv` に抜き出します。最初に見るのはこのファイルです。

## 出力

| ファイル | 内容 |
|---|---|
| `1-installed\system\system.json`, `hotfixes.csv` | OS のビルド番号、ロケール、コードページ、CPU、適用済み KB |
| `1-installed\visualstudio\vswhere.json`, `vs-instances.csv` | VS のバージョンとチャネル |
| `1-installed\visualstudio\*.vsconfig` | インストール済みコンポーネント（そのまま Packer でのインストールに使える） |
| `1-installed\visualstudio\vs-legacy-registry.csv` | VS2015 以前（vswhere に出ないもの） |
| `1-installed\toolsets-sdks\msvc-toolsets.csv` | MSVC のバージョン、ATL/MFC の有無、既定のツールセット、v140 などの旧ツールセット |
| `1-installed\toolsets-sdks\windows-sdks.csv` | Windows 10/11 SDK（Include/Lib/bin のバージョン）、v7.1A などの旧 SDK |
| `1-installed\software\uninstall-registry.csv`, `winget-export.json`, `get-package.csv` | その他のソフト（サードパーティ SDK、再頒布パッケージ、署名ツールなど） |
| `2-build\environment\env-*.csv`, `path-entries.csv` | 環境変数（Process / Machine / User）、PATH の各エントリと存在チェック、ビルドに関係しそうな変数の抜粋 |
| `2-build\projects\project-settings.csv` | vcxproj/props の主要設定（PlatformToolset、SDK バージョン、UseOfMfc、CharacterSet、include/lib、ビルドイベントのコマンドなど）と、その Condition |
| `2-build\projects\external-references(-to-check).csv` | プロジェクトファイル内の絶対パス、UNC パス、`$(Registry:...)`、環境変数の参照（行番号付き） |
| `2-build\projects\ancestor-directory-build-files.txt` | リポジトリより上のフォルダにある Directory.Build.props/targets（気づかないうちに効いているもの） |
| `2-build\build-logs\<構成>.binlog` | **本当の仕様**。MSBuild Structured Log Viewer で開く |
| `2-build\build-logs\<構成>.detailed.log`, `build-results.csv` | テキストのログと終了コード |
| `2-build\build-logs\tools-used.csv` | 実際に呼ばれた cl.exe や link.exe などのパスとファイルバージョン |
| `2-build\build-logs\tool-commandlines.csv` | 実際に使われたコマンドライン |
| `2-build\build-logs\paths-used(-to-check).csv` | ログに出てきたディレクトリの分類（Repo / VisualStudio / WindowsSDK / UNC / OTHER(要確認) など） |

## 注意点

- **既定のターゲットは `Rebuild` です。** 全コマンドラインをログに残すためですが、今ある成果物は上書きされます。段階3の基準となる成果物を別に残したい場合は、先にコピーしておくか、このビルドの成果物をそのまま基準にしてください（そうするのが一番正確です）。
- テキストログからのパス抽出は正規表現による**目安**です。正確な情報は binlog で確認してください。
- 実行時にしか分からない依存（ビルドイベントのバッチが読むレジストリ、`#import` が参照する COM の登録、ネットワークドライブのマッピングなど）は静的解析では拾い切れません。`tool-commandlines.csv` とビルドイベント（`project-settings.csv` の `Command` 行）を目で確認してください。
- 出力には環境変数がそのまま入ります。トークンなどの機密情報が含まれる場合は、zip を共有する前に確認してください。
- VS Installer が自身の更新を求めた場合、.vsconfig のエクスポートが失敗することがあります。その場合は `errors.log` に記録されます。
