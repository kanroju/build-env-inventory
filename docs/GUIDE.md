# 移行手順書: 棚卸しから Packer による VM 化まで

> **注意:** ステップ0〜4は、VS 2026 の MFC プロジェクトで実機での動作を確認済みです。実際に実行したコマンドと注意点は [RUNBOOK.md](RUNBOOK.md) にまとめています。ステップ5（VM 化）はまだ実行していないので、小さな構成で試してから広げてください。推測を含む部分には「要確認」と書いています。

## 全体の流れ

| ステップ | どこで実行 | スクリプト | できるもの |
|---|---|---|---|
| 0. 棚卸し | 今のビルドマシン | `scripts\Collect-BuildEnv.ps1` | `inventory\<PC名>_<日時>.zip` |
| 基準 | 今のビルドマシン | `scripts\Invoke-Build.ps1`（Spec なし） | `baseline\<構成>-<プラットフォーム>.json` |
| 1. 依存の仕分け | どこでも | `scripts\Step1-New-DependencyTriage.ps1` | `triage\triage.csv`（Decision 列を人が埋める） |
| 2. バージョン固定 | どこでも | `scripts\Step2-New-BuildSpec.ps1` | `spec\build-spec.json`, `build.vsconfig`, `Directory.Build.props/.targets` |
| 3. オフラインレイアウト | ネットにつながった PC | `scripts\Step3-New-VsLayout.ps1` | レイアウトフォルダと ISO |
| 4. ホストで検証 | 今のビルドマシン | `scripts\Invoke-Build.ps1 -IsolateEnv` | 比較結果 `compare.md` |
| 5. VM 化 | Hyper-V ホスト | `packer\build-vm.pkr.hcl` → `scripts\Invoke-VmBuild.ps1` | VHDX と、VM でビルドした成果物の比較結果 |

スクリプトはどれも Windows PowerShell 5.1 で動くように書いています。実行するときは `powershell -NoProfile -ExecutionPolicy Bypass -File <スクリプト> ...` で起動してください。

---

## 0. 棚卸しと基準づくり

```powershell
# 棚卸し（ビルドも行う。既定は Rebuild）
.\scripts\Collect-BuildEnv.ps1 -Solution C:\src\MyApp\MyApp.sln -Configuration Release -Platform Win32,x64

# 基準の成果物レポート。Directory.Build.props/.targets を置く「前」に、今の環境のまま作る
.\scripts\Invoke-Build.ps1 -Solution C:\src\MyApp\MyApp.sln -Configuration Release -Platform Win32,x64 -ArtifactsDir .\baseline-build
mkdir .\baseline
Copy-Item .\baseline-build\Release-Win32\report.json .\baseline\Release-Win32.json
Copy-Item .\baseline-build\Release-x64\report.json   .\baseline\Release-x64.json
```

基準は、同じ `Invoke-Build.ps1` で作るのがポイントです。成果物の集め方（ファイルの相対パス）がそろうので、あとの比較が正確になります。`baseline-build` には成果物そのもの（exe/dll/pdb）も残るので、一緒に保管してください。

---

## 1. 外部依存の仕分け

```powershell
.\scripts\Step1-New-DependencyTriage.ps1 -InventoryPath .\inventory\BUILDPC_20261201-170000.zip
```

`triage\triage.csv` を Excel で開いて、1行ずつ `Decision` 列を埋めます。

| Decision | 意味 | その後の作業 |
|---|---|---|
| `Repo` | リポジトリに取り込む | ファイルを移し、vcxproj のパスを `$(SolutionDir)` などの相対パスに直す |
| `Package` | vcpkg / NuGet で取得 | マニフェスト（vcpkg.json / packages.config）を追加する |
| `Image` | VM イメージに焼き込む | ファイルを `packer\deps` に置き、`packer\deps\install.ps1` に手順を書く |
| `Props` | Directory.Build.props で固定 | 環境変数やレジストリの値をプロパティとして書く |
| `Remove` | 不要 | 参照を削除する |
| `OK` | VM でも同じになる | なし |

`SuggestedDecision` 列は機械的な推測です。目安として使ってください。

**見落としやすいもの**
- `BuildEvent` 行：ビルド前後のイベントのコマンドです。呼んでいる bat や exe、コピー先を確認してください。
- `EnvVar` 行の `INCLUDE` / `LIB` / `CL` / `LINK`：グローバルに設定されていると、cl や link に暗黙のうちに効きます。
- `Locale` 行：VM の言語とシステムロケールを、これに合わせます（ステップ5の変数）。MBCS の MFC では必須です。
- `CodeSigning` 行：証明書はイメージに焼き込まず、ビルド後の別工程で署名するのが安全です。

---

## 2. バージョン固定の仕様

```powershell
.\scripts\Step2-New-BuildSpec.ps1 -InventoryPath .\inventory\BUILDPC_20261201-170000.zip
```

`spec\` に次のファイルができます。

- **`spec.md`**：最初に読むファイルです。「要確認」の項目を必ず確認してください。
- **`build-spec.json`**：固定する版の一覧です。ステップ3〜5のスクリプトがこれを読みます。
- **`build.vsconfig`**：Build Tools の最小構成です。実際に使われた MSVC と SDK、MFC の有無から組み立てています。
- **`removed-components.txt`**：既存の .vsconfig にあって、最小構成から外したものです。必要なものがあれば `build.vsconfig` に戻してください。
- **`Directory.Build.props`**：`WindowsTargetPlatformVersion` と `VCToolsVersion` を固定します。
- **`Directory.Build.targets`**：PlatformToolset、SDK、MSVC が仕様とずれていたら、ビルドをエラーで止めます。MSBuild の版がずれているときは警告を出します。

`Directory.Build.props` と `.targets` は、リポジトリのルート（.sln と同じ場所）に置きます。すでにある場合は、中身を統合してください。一時的に外したいときは、`/p:BuildEnvPin=false` または `/p:BuildEnvGuard=false` を付けます。

**仕組みのメモ：** vcxproj の読み込み順は「Globals → Directory.Build.props → Configuration グループ」です。そのため props で上書きできるのは SDK と VCToolsVersion だけで、PlatformToolset は上書きできません。PlatformToolset は targets で検査します。

**要確認（推測を含む部分）**
- コンポーネント ID の対応づけ。例えば MSVC 14.38 は VS 17.8 の `VC.14.38.17.8.*` に対応すると仮定しています。生成された ID が実在するかは、ステップ3のレイアウト作成でエラーにならないことで確認できます。
- VS 2022 の ATLMFC コンポーネントに、MBCS 版の MFC ライブラリが含まれるかどうか。ステップ4のビルドが通るかで確認してください。

---

## 3. オフラインレイアウト

1. Microsoft の「Visual Studio 2022 リリース履歴」のページから、`spec.md` に書かれた VS バージョン用の `vs_buildtools.exe` をダウンロードします。必ずそのバージョン専用のブートストラッパーを使ってください。最新版用のものを使うと、最新版が入ってしまいます。
2. ネットワークにつながった PC で、次を実行します。

```powershell
.\scripts\Step3-New-VsLayout.ps1 -Bootstrapper .\vs_buildtools_17.8.3.exe -SpecDir .\spec `
    -LayoutPath D:\VSLayout\BuildTools_17.8.3 -IsoPath D:\VSLayout\BuildTools_17.8.3.iso
```

- 中身は「レイアウト作成 → `--verify` で検証 → `build.vsconfig`、`build-spec.json`、`Install-FromLayout.ps1` の同梱 → `layout-manifest.json` の作成 → ISO の作成」の順です。
- ISO の作成には、Windows ADK の `oscdimg.exe` が必要です。ステップ5で Packer に渡すために使います。
- 出来上がったレイアウトと ISO は、社内の共有フォルダか成果物の保管庫に保存します。古い版のレイアウトも消さずに残しておきます。

**インストール方法**（VM でもホストでも、管理者権限で実行します）

```powershell
D:\VSLayout\BuildTools_17.8.3\Install-FromLayout.ps1          # レイアウトのルートで実行
```

- まず証明書を登録し、`--quiet --wait --norestart --noWeb` でインストールします。終了コード 3010 は「再起動が必要」という意味なので、成功として扱います。
- インストール後は自動ダウンロードを止め、`build-spec.json` と照合して、VS、MSVC、SDK が仕様どおりに入ったかを確認します。

---

## 4. ホストで検証

まず、今のマシンで「固定した設定」と「最小限の環境変数」でビルドが通り、成果物が基準と一致することを確認します。

検証用の作業コピーは、このリポジトリの `targets\<名前>\` に置くこともできます（[targets/README.md](../targets/README.md)）。

```powershell
# Directory.Build.props/.targets をリポジトリのルートに置いた状態で
.\scripts\Invoke-Build.ps1 -Solution C:\src\MyApp\MyApp.sln -Configuration Release -Platform Win32,x64 `
    -Spec .\spec\build-spec.json -BaselineDir .\baseline -ArtifactsDir .\host-verify -IsolateEnv
```

- `-IsolateEnv` を付けると、`INCLUDE`、`LIB`、独自の環境変数などを外し、PATH も最小にしてビルドします。これで「VM には無いもの」への依存が、ここでエラーとして見つかります。
- 結果は `host-verify\<構成>\compare.md` に出ます。終了コードは、全件が一致すれば 0、それ以外は 1 です。

| 判定 | 意味 |
|---|---|
| `Identical` | ハッシュまで一致 |
| `Match` | ハッシュは違うが、重要な項目はすべて一致。PE のタイムスタンプなどが違うだけなので、**通常はこれで合格** |
| `Diff` | linker version、依存 DLL、import（MFC の序数を含む）、ファイルバージョンなどに差がある。理由を説明できるか確認する |
| `Missing` / `Extra` | 片方にしかない |

ハッシュまで完全に一致させたい場合は、コンパイラとリンカーに `/Brepro` を付ける方法があります。ただし、これを付けると基準のほうも作り直しになります。

---

## 5. Packer で VM 化

**準備**
- Hyper-V（管理者権限）、Packer、Windows ADK の oscdimg を用意します。oscdimg は `cd_content` の ISO を作るのに使い、PATH が通っている必要があります。
- `packer\deps` に、ステップ1で `Image` に仕分けたファイルと `install.ps1` を置きます。
- `packer\example.pkrvars.hcl` をコピーして値を埋めます。ロケールは `build-spec.json` の `Os` に合わせてください。パスワードは環境変数で渡します。

```powershell
cd packer
$env:PKR_VAR_admin_password = '<強いパスワード>'
packer init .
packer build -var-file=my.pkrvars.hcl .
```

Packer は次の順で動きます。

1. Windows の無人インストール
2. WinRM で接続し、スクリプトをコピー
3. レイアウトの ISO から Build Tools をインストールし、再起動
4. deps をインストールし、再起動
5. VM の中で `Collect-BuildEnv.ps1` を実行し、`output-<vm_name>-vm-inventory.zip` をホストへ取り出す
6. シャットダウン

5で取り出した zip を、ステップ0の棚卸し結果と比べてください。特に `1-installed\toolsets-sdks\msvc-toolsets.csv` と `windows-sdks.csv`、`system\system.json`（ロケール）を見比べます。

**VM でビルドして比較する**（以後のビルドもこの方法で行います）

`-SourceDir` には `.\targets\<名前>` も指定できます。

```powershell
$cred = Get-Credential Administrator
.\scripts\Invoke-VmBuild.ps1 -ParentVhdx 'D:\packer\output-msvc-build-17-8-3\Virtual Hard Disks\msvc-build-17-8-3.vhdx' `
    -SourceDir C:\src\MyApp -Solution MyApp.sln -Configuration Release -Platform Win32,x64 `
    -Spec .\spec\build-spec.json -BaselineDir .\baseline -OutDir .\vm-build -Credential $cred
```

- 毎回、親の VHDX から差分ディスクを作り、まっさらな VM でビルドします。終わったら VM ごと削除します。親の VHDX は読み取り専用にしておくと安全です。
- VM との通信は PowerShell Direct で行い、**VM にはネットワークアダプターを付けません**。ビルドがネットワーク共有などに依存していれば、ここで失敗するので気づけます。
- 成果物、binlog、`compare.md` は `vm-build\<VM名>\` に取り出されます。ここで `Match` 以上になれば、移行は完了です。

**要確認（環境によって調整が必要なところ）**
- `autounattend.xml.pkrtpl` は、Windows Server を Administrator で使う前提で書いています。Windows 10/11 で使う場合は、ローカルアカウントの作成（`LocalAccounts`）を追加し、TPM の設定も必要になることがあります。
- `boot_command` のキー入力のタイミングは、ホストによって合わないことがあります。うまく DVD から起動しないときは、`boot_wait` を調整してください。
- Packer 用の WinRM は、HTTP と Basic 認証で有効にしています。イメージをほかの用途に使う場合は、最後に無効にする手順を追加してください。
