# build-env-inventory — MSVC/MFC ビルド環境の棚卸しと VM 化

Windows の MSVC/MFC プロジェクトについて、今のビルドマシンで「実際に使われている」VS・MSVC・Windows SDK・外部依存を棚卸しし、版を固定した仕様を作り、オフラインレイアウトと Packer で同じ成果物が出る VM を作るためのスクリプト一式です。

> **注意:** ステップ0〜4は、VS 2026 の MFC プロジェクト（MFCApplication1）で実機での動作を確認済みです。ステップ5（Packer による VM 化）は未検証です。

対応する Visual Studio は **2017 / 2019 / 2022 / 2026** です。2017 と 2019 は、棚卸しからレイアウトの作成までを実機で確認済みで、レイアウトからのインストール以降は未確認です。版ごとの違いは [scripts/VsVersions.psd1](scripts/VsVersions.psd1) の表にまとめてあり、新しい VS にはこの表に 1 行足して対応します（[RUNBOOK](docs/RUNBOOK.md#新しい-vs-に対応する)）。

## 使い方

```powershell
git clone <このリポジトリの URL> build-env-inventory
cd build-env-inventory
git clone <対象リポジトリの URL> targets\MyApp     # 対象のソースを targets\<名前>\ に置く

.\run.cmd MyApp                                     # 棚卸し → 基準 → 仕分け表 → 仕様 → ホスト検証
```

- 複数の VS が入っている PC では、`.\run.cmd MyApp -VsVersion 2017` のように使う VS を指定します（省略時は最新の VS）。
- たたくのは `run.cmd` だけで、出力はすべて `work\<名前>\` にまとまります。
- 毎回、最後に結果を自動で判定して `work\<名前>\STATUS.md` に書きます。人が見るのは、そこに `TODO` / `FAIL` と出た行だけです。
- 同じく毎回、取得した情報を `work\<名前>\build-env-report.md`（と `.json`）にまとめます。実際に使われたコンパイラ・リンカ・リソースコンパイラの実体と版、構成ごとのオプション、成果物の PE ヘッダー、再現先のイメージ（OS・ロケール、Build Tools の版とコンポーネント、レイアウト、Packer の変数、VHDX）が1つにまとまっています。
- 続き（オフラインレイアウト、VM イメージ、VM ビルド）も `run.cmd <名前> <フェーズ>` で実行します。

手順の全体と人が判断するものは [docs/RUNBOOK.md](docs/RUNBOOK.md)、各ステップの考え方と個々のスクリプトの詳細は [docs/GUIDE.md](docs/GUIDE.md)、満たすべき振る舞いの一覧（EARS 形式）は [docs/SPEC.md](docs/SPEC.md) にあります。

## フェーズ

| コマンド | 内容 |
|---|---|
| `run.cmd <名前>` | `All`: 下の Inventory〜HostVerify を順に実行（済んでいるものは飛ばす） |
| `run.cmd <名前> Inventory` | ステップ0: 棚卸し（Rebuild する） |
| `run.cmd <名前> Baseline` | 仕様を置く前の環境で基準ビルド |
| `run.cmd <名前> Triage` | ステップ1: 依存の仕分け表（記入済みの判断は引き継ぐ） |
| `run.cmd <名前> Spec` | ステップ2: バージョン固定の仕様 |
| `run.cmd <名前> HostVerify` | ステップ4: 仕様を置き、環境を絞ってビルドし、基準と比べる |
| `run.cmd <名前> Layout -Bootstrapper <exe>` | ステップ3: オフラインレイアウトと ISO |
| `run.cmd <名前> VmImage` | ステップ5: Packer で VM イメージ（Hyper-V ホスト） |
| `run.cmd <名前> VmBuild` | ステップ5: 使い捨ての VM でビルドして基準と比べる（Hyper-V ホスト） |
| `run.cmd <名前> Status` | 判定だけ行う |
| `run.cmd <名前> Report` | ビルド環境レポートだけ作る（どのフェーズの後にも最後に作られる） |

## フォルダ構成

```
run.cmd / run.ps1  入口。targets\<名前>\ を入力、work\<名前>\ を出力として各スクリプトを呼ぶ
scripts\           個々のスクリプト (Collect-BuildEnv.ps1, Step1〜3, Invoke-Build.ps1 など)
packer\            build-vm.pkr.hcl, autounattend.xml.pkrtpl, deps\install.ps1
docs\              RUNBOOK.md (実行手順), GUIDE.md (考え方とスクリプトの詳細)
targets\           対象のソース置き場 (git 管理外, targets\README.md)
work\              出力 (git 管理外。環境変数などを含むので共有するときは中身を確認する)
```

スクリプトはどれも Windows PowerShell 5.1 で動きます（追加モジュール不要）。`run.cmd` は PowerShell 5.1 / 7 のどちらのターミナルから実行しても構いません。
