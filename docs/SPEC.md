# 要求仕様（EARS 形式）

build-env-inventory が満たすべき振る舞いを、EARS（Easy Approach to Requirements Syntax）の形式で書いたものです。
現在の実装（`run.ps1`、`scripts\*.ps1`、`packer\*`）から起こしています。実装と食い違っているところは、末尾の「[実装との差異](#付録-a-実装との差異)」にまとめています。

使い方は [RUNBOOK.md](RUNBOOK.md)、考え方は [GUIDE.md](GUIDE.md) を参照してください。

## 0. この文書の読み方

### EARS の型

| 型 | 英語のひな形 | この文書での書き方 |
|---|---|---|
| 常時 | The \<system\> shall \<response\> | \<システム\>は、\<応答\>こと。 |
| イベント | **When** \<trigger\>, the \<system\> shall … | \<トリガー\>**とき**、\<システム\>は、…こと。 |
| 状態 | **While** \<state\>, the \<system\> shall … | \<状態\>**の間**、\<システム\>は、…こと。 |
| 異常 | **If** \<condition\>, **then** the \<system\> shall … | **もし** \<条件\> **ならば**、\<システム\>は、…こと。 |
| オプション | **Where** \<feature\>, the \<system\> shall … | \<機能・指定\>**がある場合**、\<システム\>は、…こと。 |
| 複合 | 上の組み合わせ | 上の組み合わせ |

要求 ID は `<領域>-<番号>` です。表の「型」列は上の型の名前です。

### 用語

| 用語 | 意味 |
|---|---|
| 入口 | `run.cmd` と、それが起動する `run.ps1` |
| 名前 | `run.cmd` の第1引数。`targets\<名前>\` が入力、`work\<名前>\` が出力 |
| 構成タグ | `<構成>-<プラットフォーム>`（例: `Release-x64`）。構成とプラットフォームの全組み合わせ |
| 仕様ファイル | Step2 が生成する `Directory.Build.props` と `Directory.Build.targets` |
| マーカー | 仕様ファイルに含まれる文字列 `BuildEnvPin` または `BuildEnvGuard` |
| 基準 | 仕様ファイルを置く前の環境で作った成果物レポート（`work\<名前>\baseline\<構成タグ>.json`） |
| 合格 | 比較結果の判定がすべて `Identical` か `Match` であること |
| 版の表 | `scripts\VsVersions.psd1`。VS の年ごとに、メジャーバージョン・標準ツールセット・`.slnx` の可否・レイアウトでの渡し方・ブートストラッパーの入手先・版の一致の範囲などを持つ |
| 対応する VS | 版の表に載っている版。現在は 2017（15.x）/ 2019（16.x）/ 2022（17.x）/ 2026（18.x） |
| 版の範囲 | 版の表のメジャーバージョン M に対する `[M.0,M+1.0)` |

---

## 1. 共通（入口）

| ID | 型 | 要求 |
|---|---|---|
| RUN-001 | 常時 | `run.cmd` は、`run.ps1` を Windows PowerShell 5.1 で `-NoProfile -ExecutionPolicy Bypass` を付けて起動し、その終了コードを返すこと。 |
| RUN-002 | 常時 | 入口は、フェーズとして `All` / `Inventory` / `Baseline` / `Triage` / `Spec` / `HostVerify` / `Layout` / `VmImage` / `VmBuild` / `Status` / `Report` だけを受け付けること。フェーズを省略したときは `All` とすること。 |
| RUN-003 | 異常 | **もし** `targets\<名前>\` が無い **ならば**、入口は、ソースの置き方を示すメッセージで失敗すること。 |
| RUN-004 | 常時 | 入口は、出力をすべて `work\<名前>\` の下に書くこと。 |
| RUN-005 | イベント | `-Configuration` / `-Platform` にカンマ区切りの1つの文字列が渡されたとき、入口と各スクリプトは、それを空白を除いた複数の値に分けること。 |
| RUN-006 | 状態 | PowerShell 7 から起動された環境の間、入口は、`PSModulePath` を Windows PowerShell 5.1 の既定（ユーザー・Program Files・Machine の値）に戻してから子プロセスを起動すること。 |
| RUN-007 | 常時 | 入口は、各スクリプトを別の `powershell.exe` プロセスで実行し、その出力を画面に出し、終了コードだけを戻り値にすること（`VmBuild` を除く。VMB-001 参照）。 |
| RUN-008 | 常時 | 入口は、選んだフェーズの成否にかかわらず、最後に判定（§13）とビルド環境レポート（§14）をこの順で実行すること。 |
| RUN-009 | 常時 | 入口は、フェーズが例外で失敗したか、判定に `FAIL` が1件以上あれば終了コード 1 で、それ以外は 0 で終わること。 |
| RUN-010 | 異常 | **もし** フェーズが例外で失敗した **ならば**、入口は、エラーメッセージを赤で表示し、判定とレポートの作成を続けること。 |

## 2. 対象の設定（`target.json`）

| ID | 型 | 要求 |
|---|---|---|
| CFG-001 | 常時 | 入口は、ソリューション・構成・プラットフォーム・VS の版・レイアウトの場所・親 VHDX・置いた仕様ファイルのハッシュ・棚卸しと基準を作ったときの VS の版を `work\<名前>\target.json` に保存すること。 |
| CFG-002 | イベント | 起動したとき、入口は、`target.json` があればその値を読み込み、引数で指定された値でだけ上書きすること。 |
| CFG-003 | 状態 | ソリューションが未決定の間、入口は、`targets\<名前>\` から深さ 3 までの `.sln`（版の表で `.slnx` を開けない VS の指定時。現在は 2017 / 2019）または `.sln` / `.slnx`（それ以外）を探し、直下に 1 つだけあればそれを、なければ見つかった 1 つを採用すること。 |
| CFG-004 | 異常 | **もし** ソリューションを 1 つに決められない **ならば**、入口は、候補の一覧と `-Solution` の指定を促すメッセージで失敗すること。 |
| CFG-005 | 異常 | **もし** 決めたソリューションのファイルが存在しない **ならば**、入口は失敗すること。 |
| CFG-006 | 異常 | **もし** `.slnx` を開けない VS（版の表の `Slnx = $false`）が指定され、ソリューションが `.slnx` **ならば**、入口は、`.sln` の指定を促すメッセージで失敗すること。 |
| CFG-007 | 状態 | 構成・プラットフォームが未指定かつ未保存の間、入口は、ソリューションから読み取ること（`.sln` は `SolutionConfigurationPlatforms`、`.slnx` は `Configurations` の `BuildType` / `Platform`）。 |
| CFG-008 | 複合 | `.slnx` に `BuildType` が無い場合、入口は、構成を `Debug` と `Release` とみなすこと。 |
| CFG-009 | 異常 | **もし** 構成またはプラットフォームが 1 つも決まらない **ならば**、入口は、`-Configuration` / `-Platform` の指定を促すメッセージで失敗すること。 |
| CFG-010 | 常時 | `-VsVersion` は 4 桁の年で、版の表に載っている版だけを受け付けること。省略して未保存のときは「最新の VS」を意味すること。 |
| CFG-011 | 異常 | **もし** 指定された、または `target.json` に保存された VS の版が版の表に無い **ならば**、入口・収集スクリプト・ビルドスクリプトは、対応している版の一覧と版の表の場所を示すメッセージで、何も保存せずに失敗すること。 |
| CFG-012 | 常時 | VS の版ごとに違う値（範囲・標準ツールセット・`.slnx` の可否・レイアウトでの渡し方・ブートストラッパーの入手先・版の一致の範囲・SDK の ID の形・MSVC の版指定 ID の形）は、版の表だけに書き、各スクリプトは版の表から読むこと。新しい VS への対応は、版の表に 1 行足すことで済むこと。 |

## 3. 仕様ファイルの出し入れ

| ID | 型 | 要求 |
|---|---|---|
| SPF-001 | イベント | 仕様ファイルを置くとき、入口は、`work\<名前>\spec\` の `Directory.Build.props` と `.targets` をソリューションのフォルダにコピーし、コピー後の SHA256 を `target.json` に記録すること。 |
| SPF-002 | 異常 | **もし** 置こうとした仕様ファイルが `spec\` に無い **ならば**、入口は、Spec フェーズを先に実行するよう促して失敗すること。 |
| SPF-003 | 複合 | 置き先に同名のファイルがあり、その内容が生成物と同じ場合、入口は、コピーせずにハッシュだけを記録すること。 |
| SPF-004 | 複合 | 置き先に同名のファイルがあり、生成物とも記録したハッシュとも違い、マーカーを含む場合、入口は、手で統合されたものとみなして警告を出し、そのまま使うこと。 |
| SPF-005 | 異常 | **もし** 置き先に同名のファイルがあり、生成物とも記録したハッシュとも違い、マーカーを含まない **ならば**、入口は、上書きせずに、内容の統合を促して失敗すること。 |
| SPF-006 | イベント | 仕様ファイルを外すとき、入口は、記録したハッシュか現在の生成物のハッシュと一致するファイルだけを削除し、記録を消すこと。 |
| SPF-007 | 異常 | **もし** 外そうとしたファイルが一致せずマーカーを含む **ならば**、入口は、統合した部分を一時的に戻すよう促して失敗すること。 |
| SPF-008 | 常時 | 入口は、マーカーを含まず記録とも一致しない `Directory.Build.props` / `.targets`（プロジェクト自身のもの）を変更・削除しないこと。 |

## 4. フェーズ `All`

| ID | 型 | 要求 |
|---|---|---|
| ALL-001 | イベント | `All` を実行したとき、入口は、Inventory → Baseline → Triage → Spec → HostVerify の順に実行すること。 |
| ALL-002 | 複合 | `All` の実行中、`-Force` が無く、棚卸しの zip があり、棚卸しを作ったときの VS の版が現在の指定と同じ場合、入口は、Inventory を飛ばすこと。 |
| ALL-003 | 複合 | `All` の実行中、`-Force` が無く、全構成タグの基準があり、基準を作ったときの VS の版が現在の指定と同じ場合、入口は、Baseline を飛ばすこと。 |
| ALL-004 | 常時 | `All` は、Triage と HostVerify を毎回実行すること。 |
| ALL-005 | 複合 | `All` の実行中、`-Force` が無く、`build-spec.json` の `Source` が最新の棚卸しの zip を指す場合、入口は、Spec を飛ばすこと。 |
| ALL-006 | 常時 | フェーズ名を明示して実行したとき、入口は、飛ばす条件を見ずにそのフェーズを実行すること。 |

## 5. 棚卸し（Inventory / `Collect-BuildEnv.ps1`）

### 5.1 入口側

| ID | 型 | 要求 |
|---|---|---|
| INV-001 | 異常 | **もし** VS の版が指定されていて、vswhere でその版の範囲（MSBuild を含む VS または Build Tools）が見つからない **ならば**、入口は、棚卸しを始める前に失敗すること。 |
| INV-002 | イベント | Inventory を実行するとき、入口は、先に仕様ファイルを外すこと（SPF-006）。 |
| INV-003 | イベント | 棚卸しが終わったとき、入口は、そのときの VS の版を `InventoryVs` として記録すること。 |

### 5.2 収集スクリプト

| ID | 型 | 要求 |
|---|---|---|
| COL-001 | 常時 | 収集スクリプトは、結果を `<出力先>\<PC名>_<yyyyMMdd-HHmmss>\` に書き、`-NoZip` が無ければ同名の `.zip` も作ること。 |
| COL-002 | 常時 | 収集スクリプトは、各収集ステップを独立に実行し、ステップごとの結果を `OK (<秒>s)` / `SKIPPED: <理由>` / `FAILED: <メッセージ>` のいずれかで `summary.json` に記録すること。 |
| COL-003 | 異常 | **もし** 収集ステップが例外を出した **ならば**、収集スクリプトは、それを `errors.log` に記録して次のステップへ進むこと。 |
| COL-004 | 常時 | 収集スクリプトは、OS・ロケール・システムロケール・ANSI コードページ・タイムゾーン・CPU・メモリ・適用済み KB を収集すること。 |
| COL-005 | 常時 | 収集スクリプトは、vswhere の全インスタンス（プレリリースを含む）の情報を UTF-8 で収集すること。 |
| COL-006 | 異常 | **もし** vswhere.exe が無い **ならば**、収集スクリプトは、VS のステップを失敗として記録すること。 |
| COL-007 | 複合 | `-SkipVsConfigExport` が無い場合、収集スクリプトは、VS インスタンスごとに `.vsconfig` を書き出すこと。管理者のときは `--quiet`、それ以外は `--passive` で実行すること。 |
| COL-008 | 常時 | 収集スクリプトは、VS 2015 以前の VS（レジストリ）、MSVC ツールセット（ATL/MFC・ホストの有無を含む）、既定の VCTools の版、PlatformToolsets、Windows SDK（8.1 と 10 系の Include/Lib/bin）、旧 Microsoft SDKs、.NET Framework 参照アセンブリを収集すること。 |
| COL-009 | 常時 | 収集スクリプトは、Uninstall レジストリ（HKLM 64/32bit・HKCU）と `Get-Package` の一覧を収集すること。 |
| COL-010 | オプション | winget がある場合、収集スクリプトは、`winget export` と `winget list` の結果を収集すること。無い場合はそのステップを SKIPPED とすること。 |
| COL-011 | 常時 | 収集スクリプトは、Process / Machine / User の環境変数、PATH の各エントリと展開後の存在、ビルドに影響しがちな環境変数の抜粋を収集すること。 |
| COL-012 | オプション | ソリューションまたは `-RepoRoot` がある場合、収集スクリプトは、リポジトリ内のプロジェクト関連ファイル（`.git` / `.vs` / `packages` / `node_modules` を除く）を一覧にし、vcxproj / props / targets の主要な設定とその Condition を抜き出すこと。 |
| COL-013 | オプション | ソリューションまたは `-RepoRoot` がある場合、収集スクリプトは、リポジトリより上のフォルダにある `Directory.Build.props` / `.targets` を一覧にし、無ければ `(none)` と書くこと。 |
| COL-014 | オプション | ソリューションまたは `-RepoRoot` がある場合、収集スクリプトは、プロジェクトファイル内の絶対パス・UNC パス・`$(Registry:...)`・環境変数の参照（`$(X)` と `%X%`）を行番号付きで抜き出し、リポジトリ・VS・SDK・Windows 以外に分類されたものを `external-references-to-check.csv` に分けること。 |
| COL-015 | 複合 | ソリューションがあり `-SkipBuild` が無い場合、収集スクリプトは、構成タグごとに `msbuild /t:<Target> /m /nr:false` を binlog・詳細テキストログ付きで実行し、終了コードを `build-results.csv` に記録すること。`<Target>` の既定は `Rebuild` とすること。 |
| COL-016 | 複合 | VS の版が指定されている場合、収集スクリプトは、その版の範囲の MSBuild を使うこと。指定が無い場合は最新の MSBuild、それも無ければ PATH 上の `msbuild.exe` を使うこと。 |
| COL-017 | 異常 | **もし** 指定の VS の版の MSBuild が見つからない **ならば**、収集スクリプトは、他の MSBuild で代用せずにビルドのステップを失敗とすること。 |
| COL-018 | 常時 | 収集スクリプトは、MSBuild の完了を MSBuild 本体のプロセスだけで待つこと（ビルドが起動して残る `mspdbsrv.exe` を待たない）。 |
| COL-019 | 異常 | **もし** いずれかの構成タグのビルドが失敗した **ならば**、収集スクリプトは、ログを残したうえでビルドのステップを失敗とすること。 |
| COL-020 | 状態 | ビルドを実行した間、収集スクリプトは、テキストログから cl / link / lib / rc / mt / midl / signtool / cvtres / ml / ml64 のコマンドラインと、実際に呼ばれた実行ファイルのパスとファイルバージョン（`tools-used.csv`）を抜き出すこと。 |
| COL-021 | 状態 | ビルドを実行した間、収集スクリプトは、ログに出たパスをフォルダ単位で数え、Repo / VisualStudio / WindowsSDK / Windows / MSBuild/.NET / UserProfile / Temp / UNC / Inventory / OTHER(要確認) に分類すること。 |
| COL-022 | 常時 | 収集スクリプトは、自身の出力先のパスを `Inventory` に分類し、確認対象（`paths-used-to-check.csv`）に含めないこと。 |
| COL-023 | 常時 | 収集スクリプトは、CSV を BOM 付き UTF-8 で書き、行が無い CSV には `(none)` とだけ書くこと。 |
| COL-024 | 常時 | 収集スクリプトは、管理者権限が無くても動くこと。 |

## 6. 基準（Baseline）

| ID | 型 | 要求 |
|---|---|---|
| BAS-001 | イベント | Baseline を実行するとき、入口は、仕様ファイルを外し、前回の `baseline-build\` を消してから、指定の VS の版で `Invoke-Build.ps1` を実行すること（仕様・基準・`-IsolateEnv` なし）。 |
| BAS-002 | 異常 | **もし** 基準ビルドが 0 以外で終わった **ならば**、入口は、binlog の場所を示して失敗すること。 |
| BAS-003 | イベント | 基準ビルドが成功したとき、入口は、構成タグごとの `report.json` を `baseline\<構成タグ>.json` にコピーし、そのときの VS の版を `BaselineVs` として記録すること。 |

## 7. 依存の仕分け（Triage / `Step1-New-DependencyTriage.ps1`）

### 7.1 仕分け表の生成

| ID | 型 | 要求 |
|---|---|---|
| TRI-001 | 常時 | Step1 は、棚卸しのフォルダまたは zip を入力とし、zip のときは一時フォルダに展開して読むこと。一時フォルダが無いか、ファイルが 1 つも無ければ展開し直すこと（Step2・レポートも同じ）。 |
| TRI-002 | 常時 | Step1 は、`Id, Kind, Item, Evidence, Exists, SuggestedDecision, Decision, Owner, Notes` の列を持つ `triage.csv` と、種類ごとの件数をまとめた `triage-summary.md` を書くこと。`Decision` と `Owner` は空で出すこと。 |
| TRI-003 | 常時 | Step1 は、プロジェクトファイル内の外部参照を種類と値ごとに 1 行にまとめ、出現箇所を最大 5 件まで `Evidence` に書くこと。 |
| TRI-004 | 常時 | Step1 は、次の行を作ること: ビルドログに出た確認対象のフォルダ（`BuildLogPath`）、ビルドイベント（`BuildEvent(<種類>)`、200 文字で切る）、上位フォルダの Directory.Build.*（`AncestorBuildFile`）、ビルドに関係する環境変数（`EnvVar`、`名前=値`）。 |
| TRI-005 | 常時 | Step1 は、VS の開発者コマンドプロンプトが設定する環境変数（`VS*COMNTOOLS`、`VCINSTALLDIR`、`WindowsSdk*` など）の推奨を `OK` に、それ以外を `Props or Remove` にすること。 |
| TRI-006 | 常時 | Step1 は、ビルドに使った VS の標準ツールセット以外の古いツールセット（`*_xp`、`v100`〜`v142`）を `LegacyToolset` として、旧 Microsoft SDKs（v7.x / v8.x）を `LegacySDK` として行にすること。 |
| TRI-007 | イベント | signtool がビルドログかビルドイベントに出たとき、Step1 は、`CodeSigning` の行を作ること。 |
| TRI-008 | オプション | `system.json` がある場合、Step1 は、ロケールの行（`Locale`）を推奨 `Image` で作り、MBCS のプロジェクトがあればその旨を `Notes` に書くこと。 |

### 7.2 判断の引き継ぎ（入口側）

| ID | 型 | 要求 |
|---|---|---|
| TRI-101 | イベント | Triage を実行したとき、入口は、新しい仕分け表のうち前回の表と同じものを指す行に、前回の `Decision` / `Owner` / `Notes` を引き継ぐこと。 |
| TRI-102 | 常時 | 照合のキーは `Kind` と `Item` とすること。ただし `EnvVar` の行は `Item` の `=` より前（変数名）だけを使うこと。 |
| TRI-103 | イベント | 前回の表があったとき、入口は、それを `triage.prev.csv` にコピーし、引き継いだ件数と今回検出されなかった前回の行の件数を表示すること。 |
| TRI-104 | 異常 | **もし** 棚卸しの結果が無い **ならば**、入口は、Inventory を先に実行するよう促して失敗すること。 |

## 8. バージョン固定の仕様（Spec / `Step2-New-BuildSpec.ps1`）

### 8.1 版の決定

| ID | 型 | 要求 |
|---|---|---|
| SPC-001 | 常時 | Step2 は、判断の優先順位を「ビルドログ（実際に使われたもの）> プロジェクト設定 > インストール済みの一覧」とすること。 |
| SPC-002 | 常時 | Step2 は、MSVC の版を、実際に使われた `cl.exe` のパス（`\MSVC\<版>\`）から決めること。 |
| SPC-003 | 異常 | **もし** ビルドログから `cl.exe` を特定できない **ならば**、Step2 は、インストール済みの既定 VCTools の版で代用し、そのことを要確認に書くこと。 |
| SPC-004 | 異常 | **もし** 複数の MSVC が使われていた **ならば**、Step2 は、最初の版を採用し、そのことを要確認に書くこと。 |
| SPC-005 | 常時 | Step2 は、使われた `cl.exe` を含む VS インスタンスを採用し、見つからなければビルドに使った MSBuild を含むインスタンスを採用すること。 |
| SPC-006 | 異常 | **もし** どちらでも VS インスタンスを特定できない **ならば**、Step2 は、最新のインスタンスを採用し、そのことを要確認に書くこと。 |
| SPC-007 | 常時 | Step2 は、Windows SDK の版を、ビルドログで最も多く参照された版にすること。UCRT のパスは数に入れないこと。 |
| SPC-008 | 異常 | **もし** ログに複数の Windows SDK が出た **ならば**、Step2 は、採用した版を要確認に書くこと。 |
| SPC-009 | 異常 | **もし** ログから Windows SDK を特定できない **ならば**、Step2 は、プロジェクト設定の `WindowsTargetPlatformVersion` を使い、そのことを要確認に書くこと。 |
| SPC-010 | 複合 | SDK が 8.1 で UCRT が使われていた場合、Step2 は、その UCRT の版を要確認に書くこと。 |
| SPC-011 | 異常 | **もし** 版の表に版の一致の範囲（`MatchPrefix`。VS 2017 は 15.9）があり、VS の版がそれで始まらない **ならば**、Step2 は、その版のブートストラッパーは入手できない見込みである旨を要確認に書くこと。 |
| SPC-012 | 異常 | **もし** 採用した VS のメジャーバージョンが版の表に無い **ならば**、Step2 は、仕様は作り、版の表に足してから作り直すよう要確認に書くこと。 |

### 8.2 コンポーネント（`build.vsconfig`）

| ID | 型 | 要求 |
|---|---|---|
| SPC-101 | 常時 | Step2 は、`Workload.VCTools`、`VC.Tools.x86.x64`、`VC.CoreBuildTools` を必ず含めること。 |
| SPC-102 | オプション | MFC を使うプロジェクトがある場合は `VC.ATLMFC` と `VC.ATL` を、ATL だけを使う場合は `VC.ATL` を含めること。 |
| SPC-103 | 常時 | Step2 は、版指定のコンポーネント ID を VS の版から推測して作らず、使った MSVC（14.NN）に一致し、ビルドに使った VS の既存 `.vsconfig` に実在する ID だけを追加すること。 |
| SPC-104 | 複合 | ビルドに使った VS の `.vsconfig` が無い場合、Step2 は、全インスタンスの `.vsconfig` の和を候補にすること。 |
| SPC-105 | 常時 | Step2 は、その VS の標準ツールセット（版の表の `Toolset`。2017=v141、2019=v142、2022=v143、2026=v145）以外の PlatformToolset に、対応するコンポーネント（v142 / v141 / v140）を追加すること。 |
| SPC-106 | 異常 | **もし** `*_xp` のツールセットが使われている **ならば**、Step2 は、`WinXP` コンポーネントを追加し、サポート終了の旨を要確認に書くこと。 |
| SPC-107 | 異常 | **もし** v100〜v139 のツールセットが使われている **ならば**、Step2 は、Build Tools では入手できない旨を要確認に書くこと。 |
| SPC-108 | 常時 | Step2 は、SDK 8.1 なら `Windows81SDK` を、10.0.N.0 なら N ≥ 22000 で `Windows11SDK.N`、それ以外で `Windows10SDK.N` を追加すること。版の表の `SdkDesktopSuffix` にあるビルド番号（VS 2017 の 15063 / 16299）には `.Desktop` を付けること。 |
| SPC-109 | オプション | SpectreMitigation が有効な場合、Step2 は、Spectre 版のランタイム（MFC を使うなら ATLMFC も）を追加し、要確認に書くこと。 |
| SPC-110 | オプション | C++/CLI を使う場合、Step2 は、`VC.CLI.Support` を追加し、Targeting Pack の要否を要確認に書くこと。 |
| SPC-111 | 複合 | MBCS かつ MFC の場合、Step2 は、MBCS 版 MFC の有無とシステムロケールの確認を要確認に書くこと。 |
| SPC-112 | 異常 | **もし** 旧 SDK（v7.x / v8.x）がビルドで使われていた **ならば**、Step2 は、レイアウトに含まれない旨を要確認に書くこと。 |
| SPC-113 | 常時 | Step2 は、ビルドに使った VS の既存 `.vsconfig` にあって最小構成に無いものを `removed-components.txt` に書くこと。 |
| SPC-114 | 異常 | **もし** 最小構成に、Build Tools 専用の ID 以外で、どの既存 `.vsconfig` にも無い ID がある **ならば**、Step2 は、ID の実在確認を要確認に書くこと。 |

### 8.3 出力ファイル

| ID | 型 | 要求 |
|---|---|---|
| SPC-201 | 常時 | Step2 は、`build-spec.json` に、生成日時・元の棚卸し（`Source`）・VS の版（完全な版・表示用の版・製品 ID・`[メジャー.マイナー, メジャー.マイナー+1)` の範囲・版の一致の範囲 `VsVersionMatchPrefix`）・MSVC の版と出所・使われた cl.exe・PlatformToolset・Windows SDK・旧 SDK・MFC・文字セット・OS（キャプション・版・UI ロケール・システムロケール・コードページ・タイムゾーン）・コンポーネントを書くこと。 |
| SPC-202 | 常時 | Step2 は、`Directory.Build.props` で、`BuildEnvPin` が `false` でない間、`WindowsTargetPlatformVersion` を仕様の SDK に固定すること。 |
| SPC-203 | 複合 | ビルドログから MSVC が 1 つだけ特定でき、それが旧来の VC でない場合、Step2 は、`Directory.Build.props` で `VCToolsVersion` も固定すること。そうでない場合は固定せず、その旨を要確認に書くこと。 |
| SPC-204 | 常時 | Step2 は、`Directory.Build.targets` に、`BuildEnvGuard` が `false` でない `.vcxproj` で `PrepareForBuild` の前に動くターゲットを置き、PlatformToolset が許可リストに無いとき、または SDK が仕様と違うときにエラーでビルドを止めること。 |
| SPC-205 | 複合 | `VCToolsVersion` を固定した場合、ガードは、`VCToolsVersion` が仕様と違うときもエラーにすること。 |
| SPC-206 | 常時 | ガードは、MSBuild の版が仕様の VS の `メジャー.マイナー.` で始まらないとき警告を出すこと。この判定に MSBuild 16.5 以降の関数を使わないこと（VS 2017 でも動くこと）。 |
| SPC-207 | 常時 | Step2 は、`spec.md` に固定する版の表・「要確認」・「メモ」・「次にやること」の節を書き、要確認が無ければ `- なし` と書くこと。 |
| SPC-208 | 常時 | `spec.md` の「次にやること」には、版の表に固定のリンク（`FixedBootstrapper`。VS 2017 は 15.9 の最新版）があればその URL を、無ければその版のリリース履歴ページ（`HistoryUrl`）の URL を書くこと。 |

### 8.4 入口側

| ID | 型 | 要求 |
|---|---|---|
| SPC-301 | イベント | Spec を実行するとき、入口は、前回の `spec\` があれば `spec.bak-<yyyyMMdd-HHmmss>\` に移してから Step2 を実行すること。 |
| SPC-302 | 異常 | **もし** 棚卸しの結果が無いか、Step2 が 0 以外で終わった **ならば**、入口は失敗すること。 |

## 9. ビルドと比較（HostVerify / `Invoke-Build.ps1`・`Get-ArtifactReport.ps1`・`Compare-ArtifactReport.ps1`）

### 9.1 入口側

| ID | 型 | 要求 |
|---|---|---|
| HV-001 | 異常 | **もし** 基準が無い **ならば**、入口は、Baseline を先に実行するよう促して失敗すること。 |
| HV-002 | イベント | HostVerify を実行するとき、入口は、仕様ファイルを置き（SPF-001）、前回の `host-verify\` を消し、仕様・基準・`-IsolateEnv` 付きで `Invoke-Build.ps1` を実行すること。 |
| HV-003 | イベント | HostVerify が終わったとき、入口は、仕様ファイルを置いたままにすること（VM ビルドでも使うため）。 |

### 9.2 ビルド（`Invoke-Build.ps1`）

| ID | 型 | 要求 |
|---|---|---|
| BLD-001 | 常時 | ビルドスクリプトは、vswhere で MSBuild を選ぶこと。範囲は、仕様の `VsVersionRange`、それが無ければ `-VsVersion` の範囲、どちらも無ければ最新とすること。 |
| BLD-002 | 異常 | **もし** vswhere が無いか、範囲に合う MSBuild が無い **ならば**、ビルドスクリプトは失敗すること。 |
| BLD-003 | 常時 | ビルドスクリプトは、成果物の解析に、選んだ MSBuild と同じ VS の `dumpbin.exe`（Hostx64\x64）を使うこと。 |
| BLD-004 | オプション | `-IsolateEnv` がある場合、ビルドスクリプトは、OS とユーザーの基本的な変数（`SystemRoot`、`TEMP`、`ProgramFiles*`、`USERPROFILE` など）以外の環境変数をプロセスから外し、PATH を `system32`・`Windows`・`Wbem`・`WindowsPowerShell\v1.0` だけにし、外した変数名を `isolated-env-removed.txt` に書くこと。 |
| BLD-005 | 常時 | ビルドスクリプトは、構成タグごとに `<出力先>\<構成タグ>\` に binlog とテキストログを書くこと。 |
| BLD-006 | 異常 | **もし** ある構成タグのビルドが失敗した **ならば**、ビルドスクリプトは、警告を出してその構成タグを飛ばし、残りを続け、最後に終了コード 1 で終わること。 |
| BLD-007 | イベント | 構成タグのビルドが成功したとき、ビルドスクリプトは、ソリューション（`.sln` / `.slnx`）に載った各プロジェクトの `TargetPath` を、ソリューション経由のビルドと同じ `SolutionDir` などを渡して評価し、PE（`.exe` / `.dll` / `.ocx` / `.sys` / `.cpl` / `.scr`）の成果物とその `.pdb` だけを `files\<プロジェクト名>\` にコピーすること。 |
| BLD-008 | 常時 | ビルドスクリプトは、前回の残りを拾わないよう、構成タグごとの `files\` を毎回作り直すこと。 |
| BLD-009 | 複合 | MSBuild が `-getProperty` に対応しない場合、ビルドスクリプトは、`TargetPath` を表示するだけのターゲットを差し込んで取得すること。 |
| BLD-010 | 異常 | **もし** `TargetPath` を取得できないか、PE の `TargetPath` がビルド後に存在しないか、PE を出すプロジェクトが 1 つも無い **ならば**、ビルドスクリプトは失敗すること。 |
| BLD-011 | 異常 | **もし** ソリューションにプロジェクトが 1 つも見つからない **ならば**、ビルドスクリプトは失敗すること。 |
| BLD-012 | イベント | 成果物を集めたとき、ビルドスクリプトは、`report.json` を作り、基準のフォルダが指定されていれば `compare.md` を作ること。 |
| BLD-013 | 異常 | **もし** 指定された基準のフォルダにその構成タグの基準が無い **ならば**、ビルドスクリプトは、警告を出して比較を飛ばすこと。 |
| BLD-014 | 常時 | ビルドスクリプトは、すべての構成タグがビルドでき、比較が合格（または比較なし）なら 0、それ以外なら 1 で終わること。 |

### 9.3 成果物レポート（`Get-ArtifactReport.ps1`）

| ID | 型 | 要求 |
|---|---|---|
| ART-001 | 常時 | レポートは、フォルダ配下の PE ファイルごとに、相対パス・サイズ・SHA256・FileVersion・ProductVersion・ヘッダー（Machine、LinkerVersion、OSVersion、ImageVersion、SubsystemVersion、Subsystem、DllCharacteristics、FileType）・依存 DLL（遅延ロードは `(delay)` 付き）・インポート（`dll!関数名` または `dll!#序数`）を記録すること。 |
| ART-002 | 常時 | レポートは、dumpbin の出力を英語に固定（`VSLANG=1033`）して解析すること。 |
| ART-003 | 異常 | **もし** dumpbin.exe が指定も検出もできない **ならば**、レポートは失敗すること。 |

### 9.4 比較（`Compare-ArtifactReport.ps1`）

| ID | 型 | 要求 |
|---|---|---|
| CMP-001 | 常時 | 比較は、ファイルを相対パスで対応づけ、見つからなければファイル名で対応づけること。 |
| CMP-002 | 常時 | 比較は、SHA256 が一致すれば `Identical` とすること。 |
| CMP-003 | 常時 | 比較は、SHA256 が違い、Machine・LinkerVersion・OSVersion・SubsystemVersion・Subsystem・FileType・DllCharacteristics・FileVersion・ProductVersion・依存 DLL・インポートがすべて一致すれば `Match`、どれかが違えば `Diff` とすること。 |
| CMP-004 | 常時 | 比較は、サイズの違いを判定に使わず、差分率を参考として書くだけにすること。 |
| CMP-005 | 常時 | 比較は、基準にだけあるものを `Missing`、比較対象にだけあるものを `Extra` とすること。 |
| CMP-006 | 常時 | 比較は、`compare.md` に `- 結果: <判定>=<件数> …` の行と、ファイルごとの表を書くこと。 |
| CMP-007 | 常時 | 比較は、すべて `Identical` か `Match` なら 0、それ以外なら 1 で終わること。 |

## 10. オフラインレイアウト（Layout / `Step3-New-VsLayout.ps1`）

### 10.1 入口側

| ID | 型 | 要求 |
|---|---|---|
| LAY-001 | 異常 | **もし** `-Bootstrapper` が無いか、`build-spec.json` が無い **ならば**、入口は失敗すること。 |
| LAY-002 | 異常 | **もし** ブートストラッパーの署名が `Valid` でないか、署名者が `O=Microsoft Corporation` でない **ならば**、入口は失敗すること。 |
| LAY-003 | オプション | `-BootstrapperSha256` がある場合、入口は、ブートストラッパーの SHA256 と照合し（大文字小文字を区別しない）、違えば失敗すること。無い場合は照合していない旨を警告すること。 |
| LAY-004 | 状態 | レイアウトの場所が未決定の間、入口は、`C:\VSLayout\BuildTools_<VS の表示用の版>` を採用して記録すること。 |
| LAY-005 | 複合 | `-LayoutPath` が無く、記録済みの場所に別の版の VS の `build-spec.json` がある場合、入口は、その場所を使わずに新しい場所を決めること。 |
| LAY-006 | オプション | `oscdimg.exe` が PATH か Windows ADK の既定の場所にある場合、入口は、`<レイアウト>.iso` も作らせること。無い場合は ISO を作らない旨を警告すること。 |
| LAY-007 | イベント | レイアウトの作成が終わったとき、入口は、Packer の変数ファイル `vm.pkrvars.hcl` が無ければ作ること（LAY-008）。 |
| LAY-008 | 常時 | 変数ファイルには、仕様の OS から UI 言語・システムロケール・タイムゾーン・入力ロケール（ja-JP / en-US 以外は `REPLACE_ME`）を、ISO の場所と `msvc-build-<版>` の VM 名を入れ、Windows の ISO の 3 項目を `REPLACE_ME` にすること。パスワードは書かないこと。 |
| LAY-009 | 複合 | 変数ファイルが既にある場合、入口は、それを変更しないこと。そのうえで今回の ISO の場所を含まなければ警告すること。 |

### 10.2 レイアウトの作成

| ID | 型 | 要求 |
|---|---|---|
| LAY-101 | 異常 | **もし** `build.vsconfig` が無い **ならば**、Step3 は失敗すること。 |
| LAY-102 | 常時 | Step3 は、ブートストラッパーの版と仕様の VS の版を表示し、該当バージョンのリンクから取得したものか目視で確認するよう警告すること。 |
| LAY-103 | 常時 | Step3 は、`--layout <場所> --lang <言語…> --passive --wait` でレイアウトを作ること。言語の既定は `ja-JP` と `en-US` とすること。 |
| LAY-104 | 複合 | 仕様の VS が版の表で `LayoutUsesAdd = $true`（現在は 2017 / 2019）の場合、Step3 は、コンポーネントを `--add` で 1 つずつ渡すこと。それ以外の版では `--config <build.vsconfig>` で渡すこと。 |
| LAY-105 | 異常 | **もし** レイアウトの作成が 0 / 3010 以外で終わった **ならば**、Step3 は失敗すること。 |
| LAY-106 | 複合 | `-SkipVerify` が無い場合、Step3 は、レイアウト内のブートストラッパーで `--verify` を実行し、その終了コードを記録すること。 |
| LAY-110 | 異常 | **もし** `--verify` が 0 以外で終わった **ならば**、Step3 は、`--fix` での修復を促す警告を出し、レイアウトの作成は続けること（合否は判定 ST-021 で出す）。 |
| LAY-111 | 常時 | Step3 は、`build.vsconfig` のコンポーネント ID を、レイアウトの `Catalog.json` のパッケージ ID と大文字小文字を区別せずに照合し、無いものを警告すること（ブートストラッパーはカタログに無い ID を飛ばして終了コード 0 で終わるため）。`Catalog.json` が無ければ、照合できない旨を警告すること（合否は判定 ST-022 で出す）。 |
| LAY-107 | 常時 | Step3 は、`build.vsconfig`・`build-spec.json`・`Install-FromLayout.ps1` をレイアウトのルートに同梱すること。 |
| LAY-108 | 常時 | Step3 は、`layout-manifest.json` に作成日時・作成 PC・ブートストラッパーの名前・SHA256・版・言語・`--verify` の終了コード（`VerifyExitCode`。実行しなかったときは null）・コンポーネント・カタログに無いコンポーネント（`MissingComponents`。照合できなかったときは null）・ファイル数・合計サイズ（GB）を書くこと。 |
| LAY-109 | オプション | `-IsoPath` がある場合、Step3 は、oscdimg でラベル `VSLAYOUT` の UDF ISO を作ること。oscdimg が無いか失敗したら失敗すること。 |

## 11. レイアウトからのインストール（`Install-FromLayout.ps1`）

| ID | 型 | 要求 |
|---|---|---|
| INS-001 | 異常 | **もし** 管理者として実行されていない **ならば**、インストールスクリプトは失敗すること。 |
| INS-002 | 状態 | `-LayoutPath` が無い間、インストールスクリプトは、自身のフォルダ、次に全ドライブのルートから `build.vsconfig` のある場所を探すこと。 |
| INS-003 | 異常 | **もし** レイアウトが見つからないか、レイアウトにブートストラッパー（`vs_setup.exe` 以外の `vs_*.exe`）が無い **ならば**、インストールスクリプトは失敗すること。 |
| INS-004 | 複合 | レイアウトが CD-ROM ドライブ（ISO）にある場合、インストールスクリプトは、ローカル（既定 `C:\VSLayout`）にコピーしてから使い、`-KeepLocalCopy` が無ければ最後に削除すること。 |
| INS-005 | オプション | レイアウトに `certificates` フォルダがある場合、インストールスクリプトは、その証明書を LocalMachine の信頼済みルートに登録すること。 |
| INS-006 | 常時 | インストールスクリプトは、`--quiet --wait --norestart --nocache --noWeb --installPath <既定 C:\BuildTools> --config build.vsconfig` でインストールし、0 と 3010 を成功とすること。 |
| INS-007 | 常時 | インストールスクリプトは、インストール後にポリシー `BackgroundDownloadDisabled=1` を設定すること。 |
| INS-008 | オプション | レイアウトに `build-spec.json` があり vswhere がある場合、インストールスクリプトは、入った VS の版（仕様に `VsVersionMatchPrefix` があれば、それで始まる版同士は一致とみなす。VS 2017 は 15.9）・MSVC のフォルダ・SDK の Include フォルダを仕様と照合し、どれかが違えば失敗すること。 |

## 12. VM（VmImage・VmBuild・Packer）

### 12.1 VM イメージ

| ID | 型 | 要求 |
|---|---|---|
| VMI-001 | 異常 | **もし** `vm.pkrvars.hcl` が無いか、`REPLACE_ME` が残っているか、`PKR_VAR_admin_password` が未設定か、`packer` が PATH に無い **ならば**、入口は、Packer を実行せずに失敗すること。 |
| VMI-002 | 常時 | 入口は、`packer\` で `packer init .` と `packer build -var-file=<vm.pkrvars.hcl> .` を実行し、どちらかが 0 以外なら失敗すること。 |
| VMI-003 | イベント | Packer が終わったとき、入口は、`packer\output-<vm_name>\Virtual Hard Disks\<vm_name>.vhdx` があればそのパスを `ParentVhdx` として記録すること。 |
| PKR-001 | 常時 | Packer テンプレートは、第 2 世代・セキュアブート・固定メモリの Hyper-V VM に、autounattend で Windows を無人インストールし、UI 言語・システムロケール・入力ロケール・タイムゾーンを変数から設定すること。 |
| PKR-002 | 常時 | Packer テンプレートは、レイアウトの ISO を 2 枚目の DVD として付け、`Install-FromLayout.ps1 -InstallPath C:\BuildTools` で Build Tools を入れて再起動すること。 |
| PKR-003 | 常時 | Packer テンプレートは、`packer\deps\` を VM にコピーし、`install.ps1` があれば実行して再起動すること。 |
| PKR-004 | 常時 | Packer テンプレートは、VM の中で棚卸し（ビルドなし・.vsconfig の書き出しなし）を行い、`output-<vm_name>-vm-inventory.zip` としてホストに取り出すこと。 |
| PKR-005 | 常時 | Packer テンプレートは、管理者パスワードを sensitive な変数として受け取り、ファイルに既定値を持たないこと。 |

### 12.2 VM ビルド

| ID | 型 | 要求 |
|---|---|---|
| VMB-001 | 常時 | 入口は、VM ビルドのスクリプトを同じプロセスで実行すること（資格情報を `-File` で渡せないため）。 |
| VMB-002 | 異常 | **もし** 親 VHDX が未指定かつ未記録 **ならば**、入口は失敗すること。 |
| VMB-003 | 状態 | `-Credential` が無い間、入口は、VM の Administrator のパスワードを対話で求めること。 |
| VMB-004 | 常時 | VM ビルドは、毎回、親 VHDX を書き換えずに差分ディスクを作り、`vmbuild-<日時>` という名前の第 2 世代 VM（既定 4 CPU・8 GB 固定・セキュアブート）を作ること。 |
| VMB-005 | 常時 | VM ビルドは、VM にネットワークアダプターを付けず、PowerShell Direct で通信すること。 |
| VMB-006 | 異常 | **もし** 15 分以内に PowerShell Direct で接続できない **ならば**、VM ビルドは失敗すること。 |
| VMB-007 | 常時 | VM ビルドは、`.git` と `.vs` を除いたソース・スクリプト・仕様・基準を VM にコピーし、VM の中で `Invoke-Build.ps1`（仕様・基準付き）を実行し、出力を zip にしてホストの `vm-build\<VM 名>\` に展開すること。 |
| VMB-008 | 常時 | VM ビルドは、成功・失敗にかかわらず、`-KeepVm` が無ければ VM・差分ディスク・ソースの zip を削除すること。 |
| VMB-009 | 常時 | VM ビルドは、VM の中の `Invoke-Build.ps1` の終了コードで終わること。 |

## 13. 判定（Status / `STATUS.md`）

| ID | 型 | 要求 |
|---|---|---|
| ST-001 | 常時 | 判定は、各項目を `OK` / `FAIL` / `TODO` / `WARN` / `NOTYET` / `INFO` のいずれかで判定し、画面に色付きで出し、`STATUS.md` に書くこと。 |
| ST-002 | 常時 | `STATUS.md` には、更新日時・対象・構成タグ・FAIL と TODO/WARN の件数、「対応が必要なもの」（FAIL、TODO、WARN）、「次のフェーズ」（最初の NOTYET）、「すべての判定」の表を書くこと。 |
| ST-003 | 状態 | 棚卸しの zip が無い間、判定は、棚卸しを `NOTYET` とすること。 |
| ST-004 | 異常 | **もし** `summary.json` に `FAILED` のステップがある **ならば**、判定は、そのステップ名を挙げて `FAIL` とすること。 |
| ST-005 | 異常 | **もし** `build-results.csv` に終了コード 0 以外の構成タグがある **ならば**、判定は `FAIL` とすること。 |
| ST-006 | 常時 | 判定は、使われた cl.exe / link.exe とその版を `INFO` で出すこと。 |
| ST-007 | 異常 | **もし** プロジェクト内の外部参照（確認対象）がある **ならば**、判定は、件数を挙げて `TODO` とすること。 |
| ST-008 | 異常 | **もし** 上位フォルダの `Directory.Build.*` がある **ならば**、判定は `FAIL` とすること。 |
| ST-009 | 異常 | **もし** 棚卸しまたは基準を作ったときの VS の版が現在の指定と違う **ならば**、判定は `WARN` とすること。 |
| ST-010 | 常時 | 判定は、基準が全構成タグにあれば `OK`、1 つも無ければ `NOTYET`、一部だけなら無い構成タグを挙げて `FAIL` とすること。 |
| ST-011 | 異常 | **もし** 仕分け表に `Decision` が空の行がある **ならば**、判定は、件数を挙げて `TODO` とすること。 |
| ST-012 | 異常 | **もし** `Decision` が `Repo` / `Package` / `Image` / `Props` / `Remove` / `OK` 以外の値の行がある **ならば**、判定は `FAIL` とすること。 |
| ST-013 | 異常 | **もし** `Locale` 以外で `Decision` が `Image` の行がある **ならば**、判定は、`packer\deps\install.ps1` に手順を書くよう `TODO` とすること。 |
| ST-014 | 異常 | **もし** 仕分け表が最新の棚卸しより古い、または仕様が最新の棚卸しから作られていない **ならば**、判定は `WARN` とすること。 |
| ST-015 | 常時 | 判定は、固定する版（VS / MSVC / SDK / PlatformToolset）と外したコンポーネントの件数を `INFO` で出すこと。 |
| ST-016 | 常時 | 判定は、`spec.md` の「要確認」の節の項目（`なし` を除く）があれば `TODO`、無ければ `OK` とすること。 |
| ST-017 | 常時 | 判定は、ソリューションのフォルダに置かれている仕様ファイルを `INFO` で出すこと。 |
| ST-018 | 常時 | 判定は、ホスト検証と VM ビルド（最新の実行）の各構成タグについて、`compare.md` の結果が合格なら `OK`、不合格か `compare.md` が無ければ `FAIL` とすること。 |
| ST-019 | 常時 | 判定は、レイアウトの `layout-manifest.json` があれば `OK`（ファイル数とサイズ付き）、記録した場所にそれが無ければ `FAIL`、ISO が無ければ `TODO` とすること。 |
| ST-020 | 常時 | 判定は、`vm.pkrvars.hcl` に `REPLACE_ME` が残っていれば `TODO`、記録した VHDX が無ければ `FAIL` とすること。 |
| ST-021 | 常時 | 判定は、`layout-manifest.json` の `VerifyExitCode` が 0 なら `OK`、0 以外なら `FAIL`、無いか null なら検証していないものとして `INFO` とすること。 |
| ST-022 | 常時 | 判定は、`layout-manifest.json` の `MissingComponents` が空の配列なら `OK`、1 件以上なら `FAIL`、無いか null なら照合していないものとして `INFO` とすること。 |

## 14. ビルド環境レポート（Report / `New-BuildEnvReport.ps1`）

| ID | 型 | 要求 |
|---|---|---|
| REP-001 | 状態 | 棚卸しの結果が無い間、入口は、レポートを作らずにその旨を表示すること。 |
| REP-002 | 常時 | レポートは、`build-env-report.md` と `build-env-report.json` を `work\<名前>\` に書くこと。 |
| REP-003 | 常時 | レポートは、未実行のステップの情報を「未取得」「未作成」「未実行」として飛ばし、どの時点でも作れること。 |
| REP-004 | 常時 | レポートは、使われたツールの役割・版・由来（MSVC / Windows SDK）・ホストとターゲットのアーキテクチャ・パス、MSBuild のパスと版を書くこと。 |
| REP-005 | 常時 | レポートは、構成タグとツールごとのコマンドラインから入力ファイルを除き（link の `.lib` 名は残す）、同じ内容をまとめて件数を付け、主なオプションの一覧も書くこと。 |
| REP-006 | 常時 | レポートは、MSVC・VS・Windows Kits\10・対象のソースのパスを `$(VCToolsInstallDir)` / `$(VSInstallDir)` / `$(WindowsSdkDir)` / `$(SourceRoot)` に置き換えること。 |
| REP-007 | 常時 | レポートは、FileTracker（`Tracker.exe`）経由の重複したコマンドラインを除くこと。 |
| REP-008 | 常時 | レポートは、固定する版、プロジェクト設定ごとの値と件数、基準の成果物の PE ヘッダーと依存 DLL（`api-ms-win-*` を除く）、仕分け表の判断ごとの件数と再現先で用意が必要なもの（Repo / Package / Image / Props と未記入）を書くこと。 |
| REP-009 | 常時 | レポートは、再現先のイメージとして、OS とロケール、Build Tools の版とコンポーネント、レイアウト（`--verify` の結果を含む）、Packer の変数（テンプレートの既定値に変数ファイルを重ねたもの）、未設定の変数、VM に焼き込む外部依存、VHDX を書くこと。 |
| REP-010 | 常時 | レポートは、`admin_password` と `product_key` を出力しないこと。 |
| REP-011 | オプション | VM の中で取った棚卸しの zip がある場合、レポートは、VS・MSVC・SDK・ロケール・コードページ・タイムゾーンを仕様と照合した結果を書くこと。 |
| REP-012 | 常時 | レポートは、ホスト検証と VM ビルド（最新の実行）の構成タグごとの比較結果と合否を書くこと。 |
| REP-013 | 異常 | **もし** レポートの作成に失敗した **ならば**、入口は、警告を出すだけで終了コードを変えないこと。 |

## 15. 非機能

| ID | 型 | 要求 |
|---|---|---|
| NF-001 | 常時 | すべてのスクリプトは、追加のモジュールなしで Windows PowerShell 5.1 で動くこと（`VmBuild` は Hyper-V モジュールを使う）。 |
| NF-002 | 常時 | すべてのスクリプトは、`Set-StrictMode -Version 2.0` と `$ErrorActionPreference = 'Stop'` で動くこと。 |
| NF-003 | 常時 | 人が開くファイル（CSV・Markdown・JSON）は BOM 付き UTF-8 で書くこと。ただし `build.vsconfig` と `vm.pkrvars.hcl` は BOM なしで書くこと。 |
| NF-004 | 常時 | `targets\`（README を除く）、`work\`、`scripts\inventory\` は git の管理外とすること。 |
| NF-005 | 常時 | パスワードは、ファイルに保存せず、環境変数（`PKR_VAR_admin_password`）か資格情報オブジェクトで受け取ること。 |
| NF-006 | 状態 | 管理者権限で実行されている間、`run.cmd <名前>`（`All`）は人の操作なしで完了すること。一般ユーザーのときは、.vsconfig の書き出しで UAC の確認が 1 回出ることを許容すること（`-SkipVsConfigExport` で避けられる）。 |
| NF-007 | 常時 | 入口は、対象のソースを書き換えないこと。ただし仕様ファイルの出し入れ（§3）と、ビルドによる出力は除く。 |

---

## 付録 A. 実装との差異

文書と実装が食い違っているところ、または意図を確認したいところを書きます。現在は、未解決のものはありません。

版の表（`VsVersions.psd1`）を入れたときに見つかったものも、解決済みです。

| # | 内容 | 対応 |
|---|---|---|
| A-6 | Step1 の標準ツールセットの対応に 2022 / 2026 が無く、TRI-006 と食い違っていた（v143 以降は対象外なので、結果には影響しなかった） | 版の表から読むようにした（CFG-012） |
| A-7 | zip の展開先が %TEMP% に空のまま残っていると、Step1 / Step2 が何も読まないまま進んでいた | ファイルが無ければ展開し直すようにした（TRI-001） |
| A-8 | VS 2017 15.9 のブートストラッパーは、カタログに無い ID（`Windows10SDK.17763`）を黙って飛ばし、終了コード 0 で終わった（実機で確認）。レイアウトでも同じことが起きると、Layout が `OK` のまま SDK などが抜ける | Step3 でカタログと照合し、判定で `FAIL` にするようにした（LAY-111、ST-022） |

仕様を起こしたときに見つかったものは、次のように解決済みです。

| # | 内容 | 対応 |
|---|---|---|
| A-1 | RUNBOOK は Layout で「版と仕様の照合」を自動で行うと書いていたが、Step3 は版を表示するだけだった | 文書を実装に合わせた。ブートストラッパーのファイルバージョンは VS の版と一致しないことがあるので、自動では照合しない（LAY-102） |
| A-2 | `--verify` が失敗しても、判定はレイアウトを `OK` にしていた | 終了コードを `layout-manifest.json` に記録し、判定で `FAIL` にするよう実装を変えた（LAY-106、LAY-108、LAY-110、ST-021） |
| A-3 | RUNBOOK の表に、Inventory / Baseline を飛ばす条件「同じ VS の版で作ったこと」が無かった | RUNBOOK を直した（ALL-002、ALL-003） |
| A-4 | RUNBOOK の `WARN` の説明に、VS の指定との不一致が無かった | RUNBOOK を直した（ST-009） |
| A-5 | `Compare-ArtifactReport.ps1` の冒頭コメントの重要な項目に `FileType` が無かった | コメントを直した（CMP-003） |

## 付録 B. 未検証の要求

次の要求は、実機で動作を確認していません（README・RUNBOOK の記載による）。

- §11、§12 のすべて（Install-FromLayout、Packer、VmImage、VmBuild）
- VS 2017 / 2019 のうち、レイアウトからのインストール以降と、.vsconfig の書き出しに関わる要求（COL の .vsconfig の書き出し、SPC-108 の `.Desktop`、INS-008 の 15.9）。棚卸しからレイアウトの作成まで（CFG-006、COL-016、SPC-206 の VS 2017、LAY-104、LAY-111 など）は、2026-12-17 に実機で確認した（RUNBOOK「VS 2017 / 2019 の確認状況」）
