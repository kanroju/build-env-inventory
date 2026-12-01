# 別のプロジェクトで実行する手順（実行記録つき）

`targets\MFCApplication1` で実際にステップ0〜4を実行した手順と、そこで分かった注意点をまとめたものです。別の VS プロジェクトに対して同じことをするときは、上から順に実行してください。ステップ5（VM 化）は、必要なものと実行するコマンドを最後にまとめています。

各ステップの考え方や出力の詳細は [GUIDE.md](GUIDE.md) を参照してください。

コマンドの `<名前>` は対象プロジェクトの名前（例: `MyApp`）、`<ソリューション>` は `.sln` または `.slnx` のファイル名に置き換えます。

---

## 実行前の準備

- **PowerShell の起動方法**: Windows PowerShell 5.1 を使い、スクリプトは `powershell -NoProfile -ExecutionPolicy Bypass -File <スクリプト> ...` で起動します（ExecutionPolicy が Restricted のままでも動きます）。
- **普通の PowerShell から実行する**: Claude Code などのツールのシェルから実行すると、そのツールの環境変数（`CLAUDE_*` など）が棚卸し結果に混ざります。棚卸し（ステップ0）は、普段ビルドに使う環境のシェルから実行してください。
- **対象のソースを置く**: `targets\<名前>\` に clone します（[targets/README.md](../targets/README.md)）。
  - ただし、元のビルドマシンで棚卸しをする場合は、元の場所のまま実行してください。vcxproj に絶対パスがあると、場所を移しただけで結果が変わります。
- **出力先をプロジェクトごとに分ける**: ステップ1・2の出力（`triage\`、`spec\`）は、棚卸しの zip と同じフォルダに作られます。既定のままだと、別のプロジェクトを実行したときに上書きされます。下のコマンドのように、棚卸しの `-OutputRoot` を `scripts\inventory\<名前>` にしてください（`scripts\inventory\` は git の管理外です）。
- **ソリューションプラットフォームの名前を確認する**: `-Platform` には、ソリューション側のプラットフォーム名を指定します。VS のテンプレートで作ったソリューションでは、32bit は `Win32` ではなく `x86` のことが多いです。`.sln` の `GlobalSection(SolutionConfigurationPlatforms)` か、`.slnx` の `<Platform Name=...>` を確認してください。
- **全構成がビルドできることを確認する**: 棚卸しの前に、対象にする全構成が今の環境でビルドできることを確かめます。MFCApplication1 では、`Dll1` への追加インクルードディレクトリが Debug|x64 にしか設定されておらず、ほかの3構成が失敗しました。こうした設定漏れは、基準を作る前にソース側で直しておきます。

---

## ステップ0: 棚卸し

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Collect-BuildEnv.ps1 `
    -Solution .\targets\<名前>\<ソリューション> -Configuration Debug,Release -Platform x64,x86 `
    -OutputRoot .\scripts\inventory\<名前>
```

- 出力は `scripts\inventory\<名前>\<PC名>_<日時>\` と、同じ名前の `.zip` です。
- 管理者でない場合、.vsconfig の書き出しで UAC の確認が出ます。承認してください（`-SkipVsConfigExport` を付ければ省略できます）。
- 既定のターゲットは `Rebuild` なので、今ある成果物は上書きされます。
- 結果の確認:
  - `summary.json`: 全ステップが `OK` か。
  - `2-build\build-logs\build-results.csv`: 全構成の `ExitCode` が 0 か。
  - `2-build\build-logs\tools-used.csv`: 実際に使われた cl.exe と link.exe のバージョン。
  - `*-to-check.csv`: 要確認の項目。PATH 環境変数の各エントリもここに出ますが、ビルドの依存ではありません。

**MFCApplication1 の結果:** VS Community 2026 18.12.1、MSVC 14.52.37025（v145）、Windows SDK 10.0.26100.0。プロジェクトファイル内の外部参照も、上位フォルダの Directory.Build.props/targets もありませんでした。

---

## ステップ1: 依存の仕分け

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Step1-New-DependencyTriage.ps1 `
    -InventoryPath .\scripts\inventory\<名前>\<PC名>_<日時>.zip
```

- 出力は `scripts\inventory\<名前>\triage\triage.csv` です。
- `Decision` 列を1行ずつ埋めます（`Repo` / `Package` / `Image` / `Props` / `Remove` / `OK`）。判断の理由は `Notes` 列に書き足しておくと、あとで見直せます。
- 判断の目安（MFCApplication1 での判断）:
  - `BuildLogPath` で、PATH 環境変数がログに出ただけのもの（Git、JDK など）→ `Remove`
  - `HTML Help Workshop` → `Remove`（MSBuild の VC 設定が既定で検索パスに入れているだけ）
  - `UNC(network)` に分類された `\\?\...` や `\\ImportAfter\...` → `Remove`（スクリプトの誤判定で、ネットワーク参照ではない）
  - 一時フォルダ → `OK`
  - `Locale` → `Image`（VM の言語とロケールを合わせる）
- Excel で編集して保存し直す場合は、文字化けを防ぐため「CSV UTF-8」形式で保存してください。
- `Image` にしたものは、ステップ5で `packer\deps\` に置き、`packer\deps\install.ps1` にインストール手順を書きます。

---

## ステップ2: バージョン固定の仕様

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Step2-New-BuildSpec.ps1 `
    -InventoryPath .\scripts\inventory\<名前>\<PC名>_<日時>.zip
```

- 出力は `scripts\inventory\<名前>\spec\` です。まず `spec.md` の「要確認」を読みます。
- VS 2022（v143）と VS 2026（v145）では、ツールセットと MSVC がそれぞれ1つなら `VCToolsVersion` も自動で固定されます。それ以外の組み合わせでは固定されないので、`spec.md` の指示に従って確認してください。
- `build.vsconfig` が最小構成です。`removed-components.txt` は、ビルドに使った VS から外したコンポーネントの一覧です。必要なものがあれば `build.vsconfig` に戻します。

---

## ステップ3: オフラインレイアウト

1. **ブートストラッパーを入手する**: VS のリリース履歴ページで、`spec.md` に書かれた版の行にある Build Tools のリンクからダウンロードします。
   - VS 2026: https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-history
   - VS 2022: https://learn.microsoft.com/en-us/visualstudio/releases/2022/release-history
   - `https://aka.ms/vs/stable/vs_buildtools.exe` などの固定でないリンクは使わないでください。最新版が入ってしまいます。
2. **ダウンロードしたファイルを確認する**:

```powershell
$f = Get-Item C:\VSLayout\vs_buildtools_<版>.exe
$f.VersionInfo.ProductVersion                       # spec.md の VS の版と一致すること
(Get-AuthenticodeSignature $f).Status               # Valid であること (署名者は Microsoft Corporation)
(Get-FileHash $f -Algorithm SHA256).Hash            # ダウンロード URL の途中にある 64 桁のハッシュと一致すること
```

3. **レイアウトを作る**:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Step3-New-VsLayout.ps1 `
    -Bootstrapper C:\VSLayout\vs_buildtools_<版>.exe -SpecDir .\scripts\inventory\<名前>\spec `
    -LayoutPath C:\VSLayout\BuildTools_<版> -IsoPath C:\VSLayout\BuildTools_<版>.iso
```

- `-IsoPath` を付けるには Windows ADK の `oscdimg.exe` が必要です。ない場合は `-IsoPath` を外して実行し、ISO はあとで作れます（下の「ステップ5の準備」を参照）。
- ISO はステップ5の Packer で使います。
- MFCApplication1 では、6コンポーネント＋言語パック ja-JP / en-US で 651 ファイル、1.99 GB でした。
- 結果の確認: 最後に `--verify` が実行されます。`%TEMP%\dd_setup_*.log` の末尾が `Verification completed. No problem was found.` なら正常です。

---

## ステップ4: ホストで検証

**① 基準を作る**（仕様ファイルを置く「前」に、今の環境のままビルドする）

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Invoke-Build.ps1 `
    -Solution .\targets\<名前>\<ソリューション> -Configuration Debug,Release -Platform x64,x86 `
    -ArtifactsDir .\scripts\inventory\<名前>\baseline-build

New-Item -ItemType Directory -Force .\scripts\inventory\<名前>\baseline | Out-Null
foreach ($t in 'Debug-x64', 'Debug-x86', 'Release-x64', 'Release-x86') {
    Copy-Item ".\scripts\inventory\<名前>\baseline-build\$t\report.json" ".\scripts\inventory\<名前>\baseline\$t.json"
}
```

- 対象のソリューションのフォルダに、`Directory.Build.props` / `.targets` がまだ置かれていないことを確認してから実行します。

**② 仕様ファイルを置いて、環境を絞ってビルドし、基準と比べる**

```powershell
Copy-Item .\scripts\inventory\<名前>\spec\Directory.Build.props, .\scripts\inventory\<名前>\spec\Directory.Build.targets .\targets\<名前>\

powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Invoke-Build.ps1 `
    -Solution .\targets\<名前>\<ソリューション> -Configuration Debug,Release -Platform x64,x86 `
    -Spec .\scripts\inventory\<名前>\spec\build-spec.json -BaselineDir .\scripts\inventory\<名前>\baseline `
    -ArtifactsDir .\scripts\inventory\<名前>\host-verify -IsolateEnv
```

- 仕様ファイルは、ソリューションのあるフォルダに置きます。すでに Directory.Build.props/targets がある場合は、中身を統合してください。
- 結果は `host-verify\<構成>\compare.md` です。全ファイルが `Match` か `Identical` なら合格で、終了コードは 0 になります。
- 固定した値が効いているかは、次のコマンドで確認できます。

```powershell
& "<MSBuild.exe のパス>" .\targets\<名前>\<プロジェクト>\<プロジェクト>.vcxproj /p:Configuration=Release /p:Platform=x64 `
    -getProperty:VCToolsVersion -getProperty:WindowsTargetPlatformVersion -getProperty:PlatformToolset -nologo
```

**ステップ4で確かめられること・確かめられないこと**
- 確かめられること: 仕様ファイルで固定した値が効いていて、成果物が変わらないこと。ビルドが、外した環境変数や PATH 上のツールに依存していないこと。
- 確かめられないこと: 同じマシンの同じ VS を使うので、別のマシンで同じ成果物になるかは分かりません。レイアウトから入れた Build Tools だけでビルドできるかも分かりません。レジストリやインストール済みのソフトへの依存も残ったままです。これらはステップ5で確かめます。

**MFCApplication1 の結果:** 4構成とも `Dll1.dll` と `MFCApplication1.exe` が `Match`（サイズ、リンカーのバージョン、依存 DLL、インポート、ファイルバージョンが一致）。

---

## ステップ5: VM 化（未実行）

### 必要なもの

| 必要なもの | 内容 |
|---|---|
| Hyper-V が使えるホスト | Windows 10/11 Pro・Enterprise・Education、または Windows Server。**Windows 11 Home では Hyper-V を使えません。** 管理者権限で実行します。CPU の仮想化支援（BIOS/UEFI で有効）も必要です |
| ホストの資源 | VM 1台につきメモリ 8 GB 程度（`memory_mb` で変更可）、ディスクは Windows ＋ Build Tools で数十 GB。Packer の出力と差分ディスクの分の空きも必要です |
| Packer | HashiCorp 公式から入手し、PATH に通します。Hyper-V プラグインは `packer init` で入ります |
| Windows ADK の `oscdimg.exe` | Deployment Tools だけ入れれば足ります。Packer が autounattend.xml の ISO を作るのに使うので、PATH に通します |
| VM に入れる Windows の ISO | 例: Windows Server 2022/2025（評価版は Microsoft Evaluation Center から入手でき、180日間使えます）。SHA256 と、install.wim 内のイメージ名を控えておきます |
| レイアウトの ISO | ステップ3で `-IsoPath` を付けて作ったもの |
| ステップ1で `Image` にしたもの | `packer\deps\` に置き、`packer\deps\install.ps1` に手順を書きます |

### 準備

1. **レイアウトの ISO を作る**（ステップ3で作らなかった場合）:

```powershell
& "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe" `
    -m -o -u2 -udfver102 -lVSLAYOUT C:\VSLayout\BuildTools_<版> C:\VSLayout\BuildTools_<版>.iso
```

2. **Windows の ISO の情報を控える**:

```powershell
(Get-FileHash D:\iso\<Windows>.iso -Algorithm SHA256).Hash        # iso_checksum に使う
$m = Mount-DiskImage D:\iso\<Windows>.iso -PassThru
$d = ($m | Get-Volume).DriveLetter
dism /Get-WimInfo /WimFile:${d}:\sources\install.wim              # image_name に使う「名前」
Dismount-DiskImage D:\iso\<Windows>.iso
```

3. **変数ファイルを作る**: `packer\example.pkrvars.hcl` をコピーして `packer\<名前>.pkrvars.hcl` にし、値を埋めます。
   - `iso_url`、`iso_checksum`（`"sha256:<ハッシュ>"`）、`image_name`
   - `layout_iso`: レイアウトの ISO
   - `vm_name`: 例 `msvc-build-18-12-1`
   - `ui_language`、`system_locale`、`input_locale`、`time_zone`: `build-spec.json` の `Os` に合わせる（MFCApplication1 では ja-JP / ACP 932 / Tokyo Standard Time）
   - `switch_name`: 既定は `Default Switch`（Packer 実行中だけネットワークを使います）
4. **autounattend を確認する**: `packer\autounattend.xml.pkrtpl` は、Windows Server を Administrator で使う前提です。Windows 10/11 を入れる場合は、ローカルアカウントの作成（`LocalAccounts`）や TPM の設定が必要になることがあります。

### 実行するコマンド

**① VM イメージを作る**（Hyper-V ホストの管理者 PowerShell で）

```powershell
cd .\packer
$env:PKR_VAR_admin_password = '<強いパスワード>'
packer init .
packer build -var-file=<名前>.pkrvars.hcl .
```

- Windows の無人インストール → Build Tools のインストール → deps のインストール → VM 内での棚卸し、の順に進みます。
- DVD から起動しない場合は、`build-vm.pkr.hcl` の `boot_wait` を調整してください。
- 出力は `packer\output-<vm_name>\`（VHDX）と `packer\output-<vm_name>-vm-inventory.zip` です。

**② VM の棚卸しと、ステップ0の棚卸しを比べる**

`output-<vm_name>-vm-inventory.zip` と、ステップ0の zip とで、次のファイルを見比べます。
- `1-installed\toolsets-sdks\msvc-toolsets.csv`: MSVC のバージョン
- `1-installed\toolsets-sdks\windows-sdks.csv`: Windows SDK のバージョン
- `1-installed\system\system.json`: ロケール

**③ VM でビルドして基準と比べる**

```powershell
$cred = Get-Credential Administrator
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Invoke-VmBuild.ps1 `
    -ParentVhdx '<リポジトリ>\packer\output-<vm_name>\Virtual Hard Disks\<vm_name>.vhdx' `
    -SourceDir .\targets\<名前> -Solution <ソリューション> -Configuration Debug,Release -Platform x64,x86 `
    -Spec .\scripts\inventory\<名前>\spec\build-spec.json -BaselineDir .\scripts\inventory\<名前>\baseline `
    -OutDir .\scripts\inventory\<名前>\vm-build -Credential $cred
```

- `-File` で起動すると `-Credential` を渡せないので、管理者 PowerShell で `Set-ExecutionPolicy -Scope Process Bypass` を実行してから、`.\scripts\Invoke-VmBuild.ps1 ...` と直接呼んでも構いません。
- `-SourceDir` は、Directory.Build.props/targets を置いた状態のソリューションのフォルダです。
- 親の VHDX から差分ディスクを作り、ネットワークアダプターなしの VM でビルドして、終わったら VM ごと削除します。親の VHDX は読み取り専用にしておくと安全です。
- 結果は `vm-build\<VM名>\` の `compare.md` です。全構成が `Match` 以上なら、移行は完了です。

### 未検証の点

ステップ5のスクリプト（`build-vm.pkr.hcl`、`Install-FromLayout.ps1`、`Invoke-VmBuild.ps1`）は、まだ一度も実行していません。ステップ0〜4では、実機で動かして初めて分かった不具合がいくつもありました。最初の実行では、各段階の出力を確認しながら進めてください。
