<#
    ステップ1で「Image」に仕分けた外部依存を VM に入れるスクリプト (ひな形)。
    このフォルダ (packer\deps) に置いたファイルは、VM の C:\buildenv\deps にコピーされてから、これが実行される。
    triage.csv の Image の行ごとに、下の例にならって手順を書き足してください。
#>
param([string] $DepsDir = 'C:\buildenv\deps')
$ErrorActionPreference = 'Stop'

# 例1: 社内の共通ライブラリを、元のマシンと同じ絶対パスに置く (いずれはリポジトリ相対に直すのが理想)
# robocopy (Join-Path $DepsDir 'libs') 'C:\libs' /MIR /NFL /NDL /NJH /NP
# if ($LASTEXITCODE -ge 8) { throw "robocopy failed: $LASTEXITCODE" }

# 例2: サードパーティ SDK の MSI を無人インストール
# $p = Start-Process msiexec.exe -ArgumentList '/i', "`"$DepsDir\ThirdPartySdk.msi`"", '/qn', '/norestart' -Wait -PassThru
# if ($p.ExitCode -notin 0, 3010) { throw "msi failed: $($p.ExitCode)" }

# 例3: ビルドが参照する環境変数 (Directory.Build.props に移せないもの)
# [Environment]::SetEnvironmentVariable('MYLIB_ROOT', 'C:\libs\mylib', 'Machine')

# 例4: VC++ 再頒布パッケージ (ビルド後のテスト実行に必要な場合)
# Start-Process "$DepsDir\vc_redist.x86.exe" -ArgumentList '/install', '/quiet', '/norestart' -Wait

Write-Host 'deps\install.ps1: 完了'
exit 0
