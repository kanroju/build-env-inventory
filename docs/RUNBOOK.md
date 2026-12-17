# 実行手順書

このリポジトリを clone し、`targets\<名前>\` に対象のソースを置いて、`run.cmd` を順に実行します。
各ステップの考え方や、個々のスクリプトの詳細は [GUIDE.md](GUIDE.md) を参照してください。

- **たたくのは `run.cmd` だけ**です。`scripts\` の個々のスクリプトを直接呼ぶ必要はありません。
- **確認するのは `work\<名前>\STATUS.md` だけ**です。`run.cmd` は毎回、最後に結果を自動で判定して書き出します（判定だけなら `run.cmd <名前> Status`）。
- 人の作業が必要なのは、STATUS.md に `TODO` / `WARN` / `FAIL` と出た行だけです。

---

## 全体の流れ

| # | コマンド | どこで | 人の作業 |
|---|---|---|---|
| 1 | `run.cmd <名前>` | 今のビルドマシン | なし（棚卸し → 基準 → 仕分け表 → 仕様 → ホスト検証 を一気に実行） |
| 2 | — | — | STATUS.md の TODO を片づける（仕分け表の Decision、spec.md の要確認） |
| 3 | `run.cmd <名前> Layout -Bootstrapper <exe>` | ネットにつながった PC | ブートストラッパーのダウンロード |
| 4 | `run.cmd <名前> VmImage` | Hyper-V ホスト（管理者） | `work\<名前>\vm.pkrvars.hcl` の Windows ISO の欄を埋める |
| 5 | `run.cmd <名前> VmBuild` | Hyper-V ホスト（管理者） | VM の Administrator のパスワード入力 |

STATUS.md の判定:

| 判定 | 意味 |
|---|---|
| `OK` | 自動で確認済み。見なくてよい |
| `FAIL` | 失敗。内容欄のファイルを見て直し、そのフェーズを再実行する |
| `TODO` | 人の判断が必要 |
| `WARN` | 結果が今の状態と合っていない（棚卸しをやり直したのに仕様が古い、`-VsVersion` を変えたのに前の版で作った棚卸し・基準が残っている、など） |
| `NOTYET` | まだ実行していないフェーズ。「次のフェーズ」にコマンドが出る |
| `INFO` | 参考情報（固定する版、使われた cl.exe の版など） |

終了コードは、フェーズが失敗したか `FAIL` が1つでもあれば 1、それ以外は 0 です。

---

## 準備

```powershell
git clone <このリポジトリの URL> build-env-inventory
cd build-env-inventory
git clone <対象リポジトリの URL> targets\<名前>
```

- **普通のターミナルから実行する**: Claude Code などのツールのシェルから実行すると、そのツールの環境変数が棚卸し結果に混ざります。普段ビルドしている環境のターミナル（PowerShell 5.1 / 7 どちらでも可）から実行してください。
- **管理者で実行すると完全に無人になります**: 一般ユーザーだと、棚卸し中の .vsconfig の書き出しで UAC の確認が1回出ます。出したくなければ `-SkipVsConfigExport` を付けます（その場合、`removed-components.txt` は作られません）。
- **全構成がビルドできることを先に確かめる**: 棚卸しの前に、対象の全構成が今の環境でビルドできる状態にしておきます。MFCApplication1 では、`Dll1` への追加インクルードディレクトリが Debug|x64 にしか設定されておらず、ほかの3構成が失敗しました。
- **このリポジトリのルートに `Directory.Build.props` / `.targets` を置かない**: MSBuild が上位フォルダから自動で読み込み、`targets\` 配下のビルドに効いてしまいます（STATUS.md で `FAIL` になります）。

### 自動で決まるもの（`work\<名前>\target.json`）

初回の実行で次の値を決めて `target.json` に保存し、2回目からはそれを使います。変えたいときは、オプションで指定し直すか `target.json` を直接書き換えます。

| 値 | 決め方 | 指定し直すとき |
|---|---|---|
| ソリューション | `targets\<名前>\` の下の `.sln` / `.slnx`（直下に1つあればそれ。複数あるとエラー） | `-Solution sub\MyApp.sln` |
| 構成 | ソリューションに書かれているもの | `-Configuration Release` |
| プラットフォーム | ソリューションに書かれているもの（32bit は `x86` のことが多い） | `-Platform x64,x86` |
| 使う VS | 入っている中で最新のもの | `-VsVersion 2017`（`2019` / `2022` / `2026`） |

`-VsVersion` を前回と違う版にすると、`run.cmd <名前>` は棚卸しと基準からやり直します。VS 2017 / 2019 では `.slnx` を使えないので、`.sln` が必要です。

### 出力先（`work\<名前>\`、git の管理外）

```
work\<名前>\
  STATUS.md         判定結果 (毎回更新)
  build-env-report.md / .json
                    ビルド環境レポート (毎回更新): 使われたコンパイラ・リンカなどの実体と版、
                    構成ごとのオプション、成果物の PE ヘッダー、外部依存、再現先のイメージ (OS・ロケール、
                    Build Tools とコンポーネント、レイアウト、Packer の変数、VHDX)、検証結果
  target.json       上の設定と、置いた仕様ファイルのハッシュ
  inventory\        ステップ0: <PC名>_<日時>\ と .zip
  baseline-build\   基準ビルドの成果物とログ
  baseline\         基準レポート (<構成>-<プラットフォーム>.json)
  triage\           ステップ1: triage.csv (人が Decision を埋める)
  spec\             ステップ2: build-spec.json, build.vsconfig, Directory.Build.props/.targets, spec.md
  host-verify\      ステップ4: <構成>\compare.md
  vm.pkrvars.hcl    ステップ5: Packer の変数 (Layout で作られる)
  vm-build\         ステップ5: VM ビルドの成果物と compare.md
```

---

## 1. 今のビルドマシンで一気に実行する

```powershell
.\run.cmd <名前>
```

フェーズ `All` として、次を順に実行します。済んでいるものは飛ばすので、途中で失敗しても、直して同じコマンドを実行し直せば続きから進みます。

| フェーズ | 中身 | 飛ばす条件 |
|---|---|---|
| Inventory | ステップ0 棚卸し（`Collect-BuildEnv.ps1`。**Rebuild** するので今ある成果物は上書き） | 棚卸しの zip があり、今と同じ `-VsVersion` で作ったもの |
| Baseline | 仕様ファイルを外した状態でビルドし、基準レポートを作る | 全構成の基準があり、今と同じ `-VsVersion` で作ったもの |
| Triage | ステップ1 仕分け表。前回の Decision / Owner / Notes は引き継ぐ | 飛ばさない |
| Spec | ステップ2 バージョン固定の仕様 | 最新の棚卸しから作ってある |
| HostVerify | ステップ4 仕様ファイルを置き、環境変数と PATH を絞ってビルドし、基準と比べる | 飛ばさない |

- フェーズ名を指定すると、そのフェーズだけを必ず実行します（例: `.\run.cmd <名前> Inventory` で棚卸しをやり直す）。`-Force` を付けると、`All` でも全部やり直します。
- **仕様ファイル（`Directory.Build.props` / `.targets`）の出し入れは自動です。** HostVerify でソリューションのフォルダに置き、Inventory と Baseline の前には外します。外すのは「run.ps1 が置いたまま手を加えていないもの」だけで、プロジェクトにもともとあるファイルには触りません。
  - プロジェクトにもともと `Directory.Build.props` / `.targets` がある場合、HostVerify はエラーで止まります。`work\<名前>\spec\` の中身を手で統合してから、もう一度実行してください。統合したファイルはそれ以降そのまま使います。
- 仕様を作り直すと、前回の `spec\` は `spec.bak-<日時>\` に退避されます（`build.vsconfig` を手で直していた場合に戻せるように）。

**ここで自動で確認されること**（STATUS.md の `OK` の行）

- 棚卸しの全ステップが成功し、全構成のビルドが通ったこと
- プロジェクトファイルに外部への絶対パスなどの参照がないこと（あれば `TODO`。`targets\` に置いた時点で、元の場所とはビルド結果が変わりうる）
- 上位フォルダの `Directory.Build.*` が効いていないこと
- 全構成の基準があること
- 仕様が最新の棚卸しから作られていること
- ホスト検証で全構成の成果物が `Match` か `Identical` であること（仕様のガード `BuildEnvGuard` があるので、ビルドが通った時点で、固定した MSVC / SDK / ツールセットが効いていることも確認済み）

**ホスト検証で確かめられないこと**: 同じマシンの同じ VS を使うので、別のマシンで同じ成果物になるか、レイアウトから入れた Build Tools だけでビルドできるか、レジストリやインストール済みのソフトへの依存がないかは分かりません。これらはステップ5で確かめます。

---

## 2. 人が判断するもの

STATUS.md の「対応が必要なもの」に出たものを片づけます。終わったら `.\run.cmd <名前> Status` で `TODO` が消えたことを確認します。

**仕分け表 `work\<名前>\triage\triage.csv`** — `Decision` 列を全行埋めます（`Repo` / `Package` / `Image` / `Props` / `Remove` / `OK`）。意味は [GUIDE.md](GUIDE.md#1-外部依存の仕分け) を参照してください。

- Excel で編集したら「CSV UTF-8」形式で保存します。
- 判断は再実行しても消えません（Kind と Item が同じ行に引き継がれます。環境変数の行は、値が変わっても変数名が同じなら引き継がれます）。棚卸しをやり直して検出されなくなった行は `triage.prev.csv` に残ります。
- 棚卸し自身の出力先（binlog やログの書き込み先）は、ビルドの依存ではないので仕分け表には出ません。
- 判断の目安（MFCApplication1 での判断）:
  - `BuildLogPath` で、PATH 環境変数がログに出ただけのもの（Git、JDK など）→ `Remove`
  - `HTML Help Workshop` → `Remove`（MSBuild の VC 設定が既定で検索パスに入れているだけ）
  - `UNC(network)` に分類された `\\?\...` や `\\ImportAfter\...` → `Remove`（スクリプトの誤判定）
  - 一時フォルダ → `OK`
  - `Locale` → `Image`（VM の言語とロケールは `vm.pkrvars.hcl` に自動で入ります）
- `Image` にしたもの（Locale 以外）は、STATUS.md に `TODO` として残ります。`packer\deps\` に置き、`packer\deps\install.ps1` に手順を書きます。

**仕様 `work\<名前>\spec\spec.md` の「要確認」** — STATUS.md にそのまま転記されます。VS の標準のツールセット（2017 = v141、2019 = v142、2022 = v143、2026 = v145。`scripts\VsVersions.psd1` の `Toolset`）だけを使い、MSVC が1つなら、通常は「なし」です。

**`build.vsconfig`**（任意）— `removed-components.txt` は、ビルドに使った VS から外したコンポーネントの一覧です。足りないものがあればステップ5の VM ビルドで失敗するので、そのときに `build.vsconfig` に戻します。

---

## 3. オフラインレイアウト

1. **ブートストラッパーを入手する**: VS のリリース履歴ページで、STATUS.md の「固定する版」の VS の行にある Build Tools のリンクからダウンロードします（入手先は `spec.md` の「次にやること」にも出ます。元は `scripts\VsVersions.psd1` の `HistoryUrl` / `FixedBootstrapper`）。
   - VS 2026: https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-history
   - VS 2022: https://learn.microsoft.com/en-us/visualstudio/releases/2022/release-history
   - VS 2019: https://learn.microsoft.com/en-us/visualstudio/releases/2019/history
   - VS 2017: 版ごとのリンクを確認できていないので、15.9 の最新版 https://aka.ms/vs/15/release/vs_buildtools.exe を使います（これだけは固定でないリンクで構いません）。そのため、VM に入る VS の版は `15.9` まで一致すれば合格とし、MSVC と SDK は完全一致を確認します。
   - VS 2017 以外では、`https://aka.ms/vs/stable/vs_buildtools.exe` などの固定でないリンクは使わないでください。最新版が入ってしまいます。
2. **実行する**（ネットワークにつながった PC で）:

```powershell
.\run.cmd <名前> Layout -Bootstrapper C:\VSLayout\vs_buildtools_<版>.exe -BootstrapperSha256 <ダウンロード URL の途中にある 64 桁>
```

- 自動で行うこと: 署名が Microsoft Corporation の Valid であることの確認、SHA256 の照合（`-BootstrapperSha256` を付けたとき）、ブートストラッパーの版と仕様の VS の版の表示、レイアウトの作成と `--verify`（失敗すると STATUS.md で `FAIL`）、コンポーネント ID とレイアウトのカタログの照合（無い ID があると `FAIL`。ブートストラッパーは無い ID を黙って飛ばして成功扱いにするため）、ISO の作成（Windows ADK の `oscdimg.exe` があるとき）、`work\<名前>\vm.pkrvars.hcl` の作成。
- 作成先の既定は `C:\VSLayout\BuildTools_<版>\` と同名の `.iso` です。変えるときは `-LayoutPath` を付けます（`target.json` に記録されます）。
- `oscdimg.exe` がなかった場合は、Windows ADK の Deployment Tools を入れて同じコマンドをもう一度実行すれば ISO も作られます。
- MFCApplication1 では、6コンポーネント＋言語パック ja-JP / en-US で 651 ファイル、1.99 GB でした。

---

## 4. VM イメージ（未検証）

**必要なもの**

| 必要なもの | 内容 |
|---|---|
| Hyper-V が使えるホスト | Windows 10/11 Pro・Enterprise・Education、または Windows Server。**Windows 11 Home では使えません。** CPU の仮想化支援も必要。管理者で実行します |
| ホストの資源 | VM 1台につきメモリ 8 GB 程度、ディスクは数十 GB |
| Packer | PATH に通す。Hyper-V プラグインは自動で入ります |
| Windows ADK の `oscdimg.exe` | PATH に通す（Packer が autounattend.xml の ISO を作るのに使う） |
| VM に入れる Windows の ISO | 例: Windows Server 2022/2025 の評価版 |
| レイアウトの ISO | ステップ3で作ったもの（`vm.pkrvars.hcl` に自動で入っています） |

**手順**

1. `work\<名前>\vm.pkrvars.hcl` の `REPLACE_ME` を埋めます（Windows の ISO の3項目）。ロケール、タイムゾーン、レイアウトの ISO、VM 名は仕様から自動で入っています。

```powershell
(Get-FileHash D:\iso\<Windows>.iso -Algorithm SHA256).Hash        # iso_checksum
$m = Mount-DiskImage D:\iso\<Windows>.iso -PassThru
dism /Get-WimInfo /WimFile:"$(($m | Get-Volume).DriveLetter):\sources\install.wim"   # image_name
Dismount-DiskImage D:\iso\<Windows>.iso
```

2. 実行します（管理者 PowerShell）:

```powershell
$env:PKR_VAR_admin_password = '<強いパスワード>'
.\run.cmd <名前> VmImage
```

- できた VHDX のパスは `target.json` に記録され、次の VmBuild で使われます。
- `packer\autounattend.xml.pkrtpl` は Windows Server を Administrator で使う前提です。Windows 10/11 では `LocalAccounts` や TPM の設定が必要になることがあります。DVD から起動しない場合は `packer\build-vm.pkr.hcl` の `boot_wait` を調整します。
- Packer の出力 `packer\output-<vm_name>-vm-inventory.zip`（VM の中で取った棚卸し）は、ステップ0の結果と `msvc-toolsets.csv`、`windows-sdks.csv`、`system.json` を見比べてください。

---

## 5. VM でビルドして比べる（未検証）

```powershell
.\run.cmd <名前> VmBuild
```

- VM の Administrator のパスワードを聞かれます。VHDX を別に作った場合は `-ParentVhdx <パス>` を付けます。
- 親の VHDX から差分ディスクを作り、ネットワークアダプターなしの VM でビルドし、終わったら VM ごと削除します。
- STATUS.md の「5 VM」の全構成が `OK` なら、移行は完了です。

ステップ4・5のスクリプト（`build-vm.pkr.hcl`、`Install-FromLayout.ps1`、`Invoke-VmBuild.ps1`、`run.ps1` の VmImage / VmBuild）はまだ実行していません。最初の実行では各段階の出力を確認しながら進めてください。

---

## 新しい VS に対応する

VS の版ごとに違う値は、`scripts\VsVersions.psd1` の表だけに書いてあります。新しい VS が出たら、次の手順で対応します。

1. 表に 1 行足す（例: `'2028' = @{ Major = 19; Toolset = 'v150'; HistoryUrl = '<リリース履歴のページ>' }`）。項目の意味は表の冒頭のコメントにあります。省略した項目は既定値（`.slnx` を開ける、`--config` で渡す、版は完全一致）になります。
2. その VS が入った PC で `.\run.cmd <名前> -VsVersion 2028` を実行し、STATUS.md の 0〜4 が `OK` になることを確かめる。
3. `Layout` を実行し、コンポーネント ID のエラーが出ないことを確かめる。ID の形が変わっていた場合は、表の項目を足すか `Step2-New-BuildSpec.ps1` を直す。

表に無い版を `-VsVersion` に指定すると、対応している版の一覧を出して止まります。表に無い VS で棚卸しをすると、spec.md の「要確認」に表に足すよう出ます。

---

## VS 2017 / 2019 の確認状況

**棚卸しからレイアウトの作成まで（ステップ0〜4）は、実機で確認済みです**（2026-12-17）。VS 2026 / Build Tools 2022 / 2019 / 2017 を並べて入れた PC で、MFCApplication1 のコピーを使いました。

| | VS 2019 | VS 2017 |
|---|---|---|
| 入れたもの | Build Tools 16.11.65（16.11.38010.14） | Build Tools 15.9.87（15.9.38010.15） |
| 対象 | `.sln`、v142、SDK 10.0.19041.0 | `.sln`、v141、SDK 10.0.19041.0、C++17 |
| 使われた cl / link | 19.29.30159 / 14.29.30159（MSVC 14.29.30133） | 19.16.27054 / 14.16.27054（MSVC 14.16.27023） |
| ホスト検証 | 4 構成とも `Match` | 4 構成とも `Match` |
| `build.vsconfig` | VCTools、VC.Tools.x86.x64、CoreBuildTools、ATL、ATLMFC、Windows10SDK.19041 | 同じ |
| ブートストラッパー | リリース履歴の 16.11.65 の行の Build Tools（SHA256 を URL の 64 桁と照合） | `https://aka.ms/vs/15/release/vs_buildtools.exe`（15.9.38010.15） |
| レイアウト | 694 ファイル、2.02 GB。`--verify` exit=0、カタログとの照合 6 件すべてあり | 394 ファイル、1.37 GB。`--verify` exit=0、カタログとの照合 6 件すべてあり |

- `-VsVersion` で選んだ版の MSBuild と cl.exe が使われ、仕様の範囲（`[16.11,16.12)` / `[15.9,15.10)`）、VS 2017 の `VsVersionMatchPrefix = 15.9` と固定リンクも想定どおり出ました。ガード `BuildEnvGuard` は MSBuild 15.9 でも動きます。
- **VS 2017 の SDK**: 今の 15.9 のカタログには `Windows10SDK.17763` が無く、`19041` があります。ブートストラッパーはカタログに無い ID を**黙って飛ばし、終了コード 0 で終わります**（`%TEMP%\dd_installer_*.log` に `Cannot find package ... in product graph` とだけ出る）。そのため Layout はレイアウトの `Catalog.json` と照合し、無い ID があれば STATUS.md の「カタログとの照合」が `FAIL` になります。
- **VS 2017 の C++ 言語標準**: VS 2017 は `stdcpp20` を受け付けません（棚卸しのビルドで `FAIL` になります）。
- **レイアウト**: VS 2017 / 2019 では、部品を `--add` で 1 つずつ渡して作れます。どちらも、レイアウトに `Win10SDK_10.0.19041` と、MSVC の版（14.16 系 / 14.29 系）のパッケージが入っていることを確かめました。

まだ確認していないこと:

- `.vsconfig` の書き出し（管理者でなかったので `-SkipVsConfigExport` を付けた）。STATUS.md の `summary.json` の行と `errors.log` を見てください。
- レイアウトからのインストール（`Install-FromLayout.ps1`。VS 2017 の 15.9 の扱いを含む）と、それ以降（ステップ5）。
- ISO の作成（この PC には Windows ADK の `oscdimg.exe` が無い）。

---

## 実行記録（MFCApplication1）

- **ステップ0**: VS Community 2026 18.12.1、MSVC 14.52.37025（v145）、Windows SDK 10.0.26100.0。プロジェクトファイル内の外部参照も、上位フォルダの Directory.Build.props/targets もなし。
- **ステップ1**: 上の「判断の目安」のとおり。
- **ステップ2**: 要確認なし。
- **ステップ3**: 651 ファイル、1.99 GB。`--verify` で問題なし。
- **ステップ4**: 4構成とも `Dll1.dll` と `MFCApplication1.exe` が `Match`。`run.cmd` 経由でも同じ結果（2026-12-03、ソースのコピーで確認）。

`run.cmd` を作る前の結果は `scripts\inventory\` に残っています（git の管理外）。新しい流れでやり直すときは、`targets\MFCApplication1\` に置いてある `Directory.Build.props` / `.targets` を先に削除してから `.\run.cmd MFCApplication1` を実行します（run.ps1 が置いたものではないので、自動では外しません）。
