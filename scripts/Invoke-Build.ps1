<#
.SYNOPSIS
    ステップ4/5: 固定した環境でビルドし、成果物を集めてレポートを作り、基準と比べる。
    ホスト (ステップ4) でも VM の中 (ステップ5) でも同じスクリプトを使う。

.DESCRIPTION
    1. build-spec.json の VS バージョン範囲に合う MSBuild を vswhere で選ぶ (無ければ失敗)
    2. -IsolateEnv 指定時は INCLUDE / LIB / 独自の環境変数などを外し、PATH を最小にしてビルドする
       (ホスト上で「VM にはないもの」への依存をあぶり出すため)
    3. msbuild /bl でビルド (Directory.Build.props/targets の固定とガードが効く)
    4. ビルド開始後に更新された PE ファイルを ArtifactsDir に集める
    5. Get-ArtifactReport.ps1 でレポートを作り、-BaselineDir があれば Compare-ArtifactReport.ps1 で比べる

.PARAMETER Solution
    .sln のパス。

.PARAMETER Spec
    Step2 の build-spec.json。省略時は最新の VS を使う (非推奨)。

.PARAMETER ArtifactsDir
    成果物・ログ・レポートの出力先。

.PARAMETER BaselineDir
    基準レポート (<構成>-<プラットフォーム>.json) のあるフォルダ。

.EXAMPLE
    .\Invoke-Build.ps1 -Solution C:\src\MyApp\MyApp.sln -Configuration Release -Platform Win32 `
        -Spec .\inventory\spec\build-spec.json -ArtifactsDir .\host-verify -BaselineDir .\baseline -IsolateEnv
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Solution,
    [string[]] $Configuration = @('Release'),
    [string[]] $Platform      = @('Win32'),
    [string]   $Target        = 'Rebuild',
    [string]   $Spec,
    [Parameter(Mandatory)] [string] $ArtifactsDir,
    [string]   $BaselineDir,
    [switch]   $IsolateEnv,
    [string[]] $ExtraMSBuildArgs = @()
)
# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
$Configuration = @($Configuration -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Platform = @($Platform -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Solution = (Resolve-Path $Solution).Path
$SrcRoot  = Split-Path $Solution -Parent
New-Item -ItemType Directory -Force -Path $ArtifactsDir | Out-Null
$ArtifactsDir = (Resolve-Path $ArtifactsDir).Path

# --- 1. MSBuild を選ぶ ----------------------------------------------------------
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if (-not (Test-Path $vswhere)) { throw 'vswhere.exe がありません (VS / Build Tools 未インストール?)' }
$range = ''
if ($Spec) {
    $specObj = Get-Content $Spec -Raw -Encoding UTF8 | ConvertFrom-Json
    $range = $specObj.VsVersionRange
}
$q = @('-products', '*', '-requires', 'Microsoft.Component.MSBuild', '-find', 'MSBuild\**\Bin\MSBuild.exe')
$q += $(if ($range) { @('-version', $range) } else { @('-latest') })
$msbuild = & $vswhere @q | Select-Object -First 1
if (-not $msbuild) { throw "仕様の VS ($range) の MSBuild が見つかりません" }
Write-Host "MSBuild: $msbuild"

# --- 2. 環境を絞る ----------------------------------------------------------------
if ($IsolateEnv) {
    $keep = '^(ALLUSERSPROFILE|APPDATA|COMPUTERNAME|ComSpec|CommonProgramFiles.*|HOMEDRIVE|HOMEPATH|LOCALAPPDATA|NUMBER_OF_PROCESSORS|OS|PATHEXT|PROCESSOR_.*|ProgramData|ProgramFiles.*|ProgramW6432|PSExecutionPolicyPreference|PSModulePath|PUBLIC|SystemDrive|SystemRoot|TEMP|TMP|USERDOMAIN|USERNAME|USERPROFILE|windir)$'
    $removed = @()
    foreach ($v in Get-ChildItem env:) {
        # Remove-Item env:X は、大文字小文字違いの同名変数が先に消えていると例外になるので .NET で消す
        if ($v.Name -notmatch $keep -and $v.Name -ne 'Path') { $removed += $v.Name; [Environment]::SetEnvironmentVariable($v.Name, $null, 'Process') }
    }
    $env:Path = "$env:SystemRoot\system32;$env:SystemRoot;$env:SystemRoot\System32\Wbem;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
    [IO.File]::WriteAllLines((Join-Path $ArtifactsDir 'isolated-env-removed.txt'), [string[]]$removed)
    Write-Host "環境変数を $($removed.Count) 個外し、PATH を最小にしました (isolated-env-removed.txt)"
}

# --- 3〜5. 構成ごとにビルド ----------------------------------------------------------
function Get-PeFiles {
    Get-ChildItem $SrcRoot -Recurse -File -Include *.exe, *.dll, *.ocx, *.sys, *.cpl, *.scr -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notlike "$ArtifactsDir*" }
}
function Get-PeStamp($f) { "$($f.LastWriteTimeUtc.Ticks)|$($f.Length)" }
function Get-PeSnapshot {
    $s = @{}
    foreach ($f in Get-PeFiles) { $s[$f.FullName] = Get-PeStamp $f }
    $s
}

$exitCode = 0
foreach ($cfg in $Configuration) {
    foreach ($plat in $Platform) {
        $tag = "$cfg-$plat"
        $out = Join-Path $ArtifactsDir $tag
        New-Item -ItemType Directory -Force -Path "$out\files" | Out-Null
        # ビルド前の PE ファイルの状態を記録し、ビルドで新しくできたか更新されたものだけを集める
        # (時刻のしきい値だと、直前に別の構成でビルドした出力まで拾ってしまう)
        $before = Get-PeSnapshot

        $argList = @("`"$Solution`"", "/t:$Target", "/p:Configuration=$cfg", "/p:Platform=$plat", '/m', '/nr:false', '/nologo',
                     "/bl:`"$out\build.binlog`"", "/flp:LogFile=`"$out\build.log`";Verbosity=normal;Encoding=UTF-8", '/clp:Summary;Verbosity=minimal') + $ExtraMSBuildArgs
        Write-Host "==== $tag ===="
        # -Wait は子孫プロセスの終了まで待つ (PS 5.1)。ビルドが起動した mspdbsrv.exe は約10分残るので、
        # MSBuild 本体だけを待つ。Handle を先に取っておかないと ExitCode が取れない。
        $p = Start-Process $msbuild -ArgumentList $argList -PassThru -NoNewWindow
        $null = $p.Handle; $p.WaitForExit()
        if ($p.ExitCode -ne 0) { Write-Warning "$tag のビルドに失敗 (exit=$($p.ExitCode))。$out\build.binlog を確認"; $exitCode = 1; continue }

        # ビルドで更新された PE ファイルを集める (中間フォルダの重複はハッシュで除く)
        $seen = @{}
        Get-PeFiles | Where-Object { $before[$_.FullName] -ne (Get-PeStamp $_) } |
            ForEach-Object {
                $h = (Get-FileHash $_.FullName -Algorithm SHA256).Hash
                if ($seen.ContainsKey($h)) { return }
                $seen[$h] = $true
                $rel  = $_.FullName.Substring($SrcRoot.Length + 1)
                $dest = Join-Path "$out\files" $rel
                New-Item -ItemType Directory -Force -Path (Split-Path $dest -Parent) | Out-Null
                Copy-Item $_.FullName $dest
                $pdb = [IO.Path]::ChangeExtension($_.FullName, '.pdb')
                if (Test-Path $pdb) { Copy-Item $pdb ([IO.Path]::ChangeExtension($dest, '.pdb')) }
            }

        $report = Join-Path $out 'report.json'
        & (Join-Path $PSScriptRoot 'Get-ArtifactReport.ps1') -Path "$out\files" -OutFile $report

        if ($BaselineDir) {
            $base = Join-Path $BaselineDir "$tag.json"
            if (Test-Path $base) {
                & (Join-Path $PSScriptRoot 'Compare-ArtifactReport.ps1') -Baseline $base -Candidate $report -OutFile (Join-Path $out 'compare.md')
                if ($LASTEXITCODE -ne 0) { $exitCode = 1 }
            } else { Write-Warning "基準がありません: $base" }
        }
    }
}
exit $exitCode
