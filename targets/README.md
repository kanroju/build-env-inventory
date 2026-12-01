# targets — 対象プロジェクトのソース置き場

ビルド対象のソースを `targets\<名前>\` に置くためのフォルダです。この README 以外は git の管理外です（ルートの `.gitignore` で除外しています）。

```powershell
git clone <対象リポジトリの URL> targets\MyApp
```

## 使い方の例

```powershell
# ホストでの検証
.\scripts\Invoke-Build.ps1 -Solution .\targets\MyApp\MyApp.sln -Configuration Release -Platform Win32,x64 `
    -Spec .\spec\build-spec.json -BaselineDir .\baseline -ArtifactsDir .\host-verify -IsolateEnv

# VM でのビルド
.\scripts\Invoke-VmBuild.ps1 -ParentVhdx <親 VHDX> -SourceDir .\targets\MyApp -Solution MyApp.sln `
    -Configuration Release -Platform Win32,x64 -Spec .\spec\build-spec.json -BaselineDir .\baseline -OutDir .\vm-build -Credential $cred
```

## 注意

- **棚卸し（`Collect-BuildEnv.ps1`）と基準ビルドは、今のビルドマシンの元のパス（例: `C:\src\MyApp`）で実行してください。** vcxproj に絶対パスが含まれていると、ソースの場所を移した時点でビルド結果が変わり、正しい「今の仕様」が取れません。`targets\` は、ホストでの検証や VM ビルドに使う作業用コピーの置き場です。
- **このリポジトリのルートに `Directory.Build.props` / `Directory.Build.targets` を置かないでください。** MSBuild は上位のフォルダにあるこれらのファイルを自動で読み込むため、`targets\` 配下の対象のビルドに効いてしまいます（`Collect-BuildEnv.ps1` が `ancestor-directory-build-files.txt` で検出するのも、このファイルです）。
