# targets — 対象プロジェクトのソース置き場

ビルド対象のソースを `targets\<名前>\` に置くためのフォルダです。この README 以外は git の管理外です（ルートの `.gitignore` で除外しています）。

```powershell
git clone <対象リポジトリの URL> targets\MyApp
.\run.cmd MyApp
```

`<名前>` が `run.cmd` に渡す名前になり、出力は `work\<名前>\` にまとまります。手順は [docs/RUNBOOK.md](../docs/RUNBOOK.md) を参照してください。

## 注意

- **プロジェクトファイルに絶対パスがあると、ここに置いた時点で元のビルドマシンとは結果が変わりえます。** 棚卸しで見つかると `work\<名前>\STATUS.md` に `TODO` として出ます。その場合は、元の場所（例: `C:\src\MyApp`）にあるものを基準にするか、先に相対パスに直してください。
- **run.cmd は、ソリューションのフォルダに `Directory.Build.props` / `.targets`（仕様ファイル）を置いたり外したりします。** 置いたまま手を加えていないものだけを自動で外し、プロジェクトにもともとあるファイルには触りません。対象リポジトリにコミットしないよう注意してください。
- **このリポジトリのルートに `Directory.Build.props` / `Directory.Build.targets` を置かないでください。** MSBuild は上位のフォルダにあるこれらのファイルを自動で読み込むため、`targets\` 配下の対象のビルドに効いてしまいます。
