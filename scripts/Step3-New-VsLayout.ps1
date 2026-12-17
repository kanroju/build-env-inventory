<#
.SYNOPSIS
    ステップ3: バージョン固定の Build Tools オフラインレイアウトを作る (ネットワークにつながった PC で実行)。

.DESCRIPTION
    1. ブートストラッパーのバージョンを表示し、build-spec.json の VS バージョンと照合する
    2. vs_buildtools.exe --layout で、build.vsconfig のコンポーネントだけをダウンロードする
    3. --verify でレイアウトを検証し、build.vsconfig の ID がレイアウトの Catalog.json にあるか照合する
    4. build.vsconfig / build-spec.json / Install-FromLayout.ps1 をレイアウトのルートに同梱する
    5. layout-manifest.json (ブートストラッパーのハッシュ、ファイル数、サイズ) を書く
    6. (任意) Packer に渡すための ISO を作る (Windows ADK の oscdimg.exe が必要)

.PARAMETER Bootstrapper
    VS のリリース履歴ページから入手した、バージョン固定の vs_buildtools.exe。

.PARAMETER SpecDir
    Step2 の出力フォルダ (build.vsconfig と build-spec.json がある場所)。

.PARAMETER LayoutPath
    レイアウトの作成先。例: D:\VSLayout\BuildTools_17.8.3

.PARAMETER Lang
    言語パック。既定は ja-JP と en-US。

.PARAMETER IsoPath
    指定すると、レイアウトから ISO を作る。

.EXAMPLE
    .\Step3-New-VsLayout.ps1 -Bootstrapper .\vs_buildtools_17.8.3.exe -SpecDir .\inventory\spec `
        -LayoutPath D:\VSLayout\BuildTools_17.8.3 -IsoPath D:\VSLayout\BuildTools_17.8.3.iso
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Bootstrapper,
    [Parameter(Mandatory)] [string] $SpecDir,
    [Parameter(Mandatory)] [string] $LayoutPath,
    [string[]] $Lang = @('ja-JP', 'en-US'),
    [string]   $IsoPath,
    [switch]   $SkipVerify
)
# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
$Lang = @($Lang -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'VsVersions.ps1')

$Bootstrapper = (Resolve-Path $Bootstrapper).Path
$vsconfig = Join-Path (Resolve-Path $SpecDir).Path 'build.vsconfig'
$specFile = Join-Path (Resolve-Path $SpecDir).Path 'build-spec.json'
if (-not (Test-Path $vsconfig)) { throw "build.vsconfig がありません: $vsconfig" }

# --- 1. ブートストラッパーの確認 -----------------------------------------------
$bi = (Get-Item $Bootstrapper).VersionInfo
Write-Host "ブートストラッパー: $Bootstrapper"
Write-Host "  FileVersion=$($bi.FileVersion) ProductVersion=$($bi.ProductVersion)"
$vsMajor = 0
if (Test-Path $specFile) {
    $spec = Get-Content $specFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host "  仕様の VS: $($spec.VisualStudioDisplay) ($($spec.VisualStudioVersion))"
    if ($spec.VisualStudioVersion -match '^(\d+)\.') { $vsMajor = [int]$Matches[1] }
    # ブートストラッパー自体のファイルバージョンは VS のバージョンと一致しないことがあるため、警告のみ
    Write-Warning 'ブートストラッパーがリリース履歴ページの「該当バージョン」のリンクから取得したものか、目視で確認してください。最新版用を使うと最新版が入ります。'
}

# --- 2. レイアウト作成 ---------------------------------------------------------
New-Item -ItemType Directory -Force -Path $LayoutPath | Out-Null
# --passive: 進行状況は表示するが操作は求めない (付けないと完了画面を手で閉じるまで戻らない)
# VS 2017 の資料には --layout と --config の併用がない (2019 は未確認) ので、表の LayoutUsesAdd の版ではコンポーネントを --add で渡す
$vsInfo = if ($vsMajor) { Get-VsInfo -Major $vsMajor }
$what = if ($vsInfo -and $vsInfo.LayoutUsesAdd) { (Get-Content $vsconfig -Raw | ConvertFrom-Json).components | ForEach-Object { '--add', $_ } } else { '--config', "`"$vsconfig`"" }
$argList = @('--layout', "`"$LayoutPath`"") + $what + @('--lang') + $Lang + @('--passive', '--wait')
Write-Host "レイアウト作成中 (数GB、時間がかかります): $Bootstrapper $($argList -join ' ')"
$p = Start-Process $Bootstrapper -ArgumentList $argList -Wait -PassThru
if ($p.ExitCode -notin 0, 3010) { throw "レイアウト作成に失敗しました (exit=$($p.ExitCode))。%TEMP% の dd_*.log を確認してください。" }

# --- 3. 検証 -------------------------------------------------------------------
# 結果は layout-manifest.json の VerifyExitCode に残す (省略時は null)。run.ps1 の判定が 0 以外を FAIL にする
$verifyExit = $null
if (-not $SkipVerify) {
    $exe = Get-ChildItem $LayoutPath -Filter 'vs_*.exe' | Select-Object -First 1
    Write-Host "レイアウトを検証中: $($exe.FullName) --layout $LayoutPath --verify"
    $p = Start-Process $exe.FullName -ArgumentList @('--layout', "`"$LayoutPath`"", '--verify', '--passive', '--wait') -Wait -PassThru
    $verifyExit = $p.ExitCode
    if ($verifyExit -ne 0) { Write-Warning "検証で問題が見つかりました (exit=$verifyExit)。--fix での修復を検討してください。" }
}

# カタログに無い ID は、ブートストラッパーが警告だけ出して飛ばし、終了コード 0 で終わる
# (VS 2017 15.9 の Windows10SDK.17763 で確認)。レイアウトの Catalog.json と照合し、
# 結果を layout-manifest.json の MissingComponents に残す (照合できなければ null)。run.ps1 の判定が 1 件以上を FAIL にする
$components = @((Get-Content $vsconfig -Raw | ConvertFrom-Json).components)
$missingComponents = $null
$catalog = Join-Path $LayoutPath 'Catalog.json'
if (Test-Path $catalog) {
    $ids = @{}
    foreach ($pk in (Get-Content $catalog -Raw -Encoding UTF8 | ConvertFrom-Json).packages) { $ids[$pk.id.ToLowerInvariant()] = $true }
    $missingComponents = @($components | Where-Object { -not $ids.ContainsKey($_.ToLowerInvariant()) })
    if ($missingComponents.Count) { Write-Warning "レイアウトのカタログに無いコンポーネントがあります (入りません): $($missingComponents -join ', ')。build.vsconfig を直して作り直してください。" }
    else { Write-Host "コンポーネント: $($components.Count) 件すべてカタログにあります" }
} else { Write-Warning "Catalog.json が無いので、コンポーネント ID を照合できません: $catalog" }

# --- 4. 同梱 -------------------------------------------------------------------
Copy-Item $vsconfig (Join-Path $LayoutPath 'build.vsconfig') -Force
if (Test-Path $specFile) { Copy-Item $specFile (Join-Path $LayoutPath 'build-spec.json') -Force }
Copy-Item (Join-Path $PSScriptRoot 'Install-FromLayout.ps1') $LayoutPath -Force

# --- 5. マニフェスト -----------------------------------------------------------
$files = Get-ChildItem $LayoutPath -Recurse -File
$manifest = [ordered]@{
    CreatedAt           = (Get-Date).ToString('o')
    CreatedOn           = $env:COMPUTERNAME
    Bootstrapper        = (Split-Path $Bootstrapper -Leaf)
    BootstrapperSha256  = (Get-FileHash $Bootstrapper -Algorithm SHA256).Hash
    BootstrapperVersion = $bi.FileVersion
    Languages           = $Lang
    VerifyExitCode      = $verifyExit
    Components          = $components
    MissingComponents   = $missingComponents
    FileCount           = $files.Count
    TotalSizeGB         = [math]::Round(($files | Measure-Object Length -Sum).Sum / 1GB, 2)
}
[IO.File]::WriteAllText((Join-Path $LayoutPath 'layout-manifest.json'), ($manifest | ConvertTo-Json -Depth 4), (New-Object Text.UTF8Encoding($true)))
Write-Host "レイアウト完成: $LayoutPath ($($manifest.FileCount) files, $($manifest.TotalSizeGB) GB)"

# --- 6. ISO (任意) -------------------------------------------------------------
if ($IsoPath) {
    $oscdimg = Get-Command oscdimg.exe -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
    if (-not $oscdimg) {
        $cand = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe'
        if (Test-Path $cand) { $oscdimg = $cand }
    }
    if (-not $oscdimg) { throw 'oscdimg.exe が見つかりません。Windows ADK の Deployment Tools を入れてください。' }
    & $oscdimg -m -o -u2 -udfver102 -lVSLAYOUT $LayoutPath $IsoPath
    if ($LASTEXITCODE -ne 0) { throw "ISO 作成に失敗しました (exit=$LASTEXITCODE)" }
    Write-Host "ISO: $IsoPath"
}
Write-Host '社内の共有フォルダか成果物の保管庫に、レイアウト (と ISO) を保管してください。古い版のレイアウトは消さずに残します。'
