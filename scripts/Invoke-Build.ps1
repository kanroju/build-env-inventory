<#
.SYNOPSIS
    ステップ4/5: 固定した環境でビルドし、成果物を集めてレポートを作り、基準と比べる。
    ホスト (ステップ4) でも VM の中 (ステップ5) でも同じスクリプトを使う。

.DESCRIPTION
    1. build-spec.json の VS バージョン範囲に合う MSBuild を vswhere で選ぶ (無ければ失敗)
    2. -IsolateEnv 指定時は INCLUDE / LIB / 独自の環境変数などを外し、PATH を最小にしてビルドする
       (ホスト上で「VM にはないもの」への依存をあぶり出すため)
    3. msbuild /bl でビルド (Directory.Build.props/targets の固定とガードが効く)
    4. ソリューション内の各プロジェクトの TargetPath (とその .pdb) を ArtifactsDir に集める
    5. Get-ArtifactReport.ps1 でレポートを作り、-BaselineDir があれば Compare-ArtifactReport.ps1 で比べる

.PARAMETER Solution
    .sln のパス。

.PARAMETER Spec
    Step2 の build-spec.json。省略時は -VsVersion の VS、それもなければ最新の VS を使う。

.PARAMETER VsVersion
    使う VS (2017 / 2019 / 2022 / 2026)。-Spec があるときは、仕様の版を優先する。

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
    [ValidateSet('2017', '2019', '2022', '2026')]
    [string]   $VsVersion,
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
if (-not $range -and $VsVersion) {
    $range = @{ '2017' = '[15.0,16.0)'; '2019' = '[16.0,17.0)'; '2022' = '[17.0,18.0)'; '2026' = '[18.0,19.0)' }[$VsVersion]
}
$q = @('-latest', '-products', '*', '-requires', 'Microsoft.Component.MSBuild', '-find', 'MSBuild\**\Bin\MSBuild.exe')
if ($range) { $q += '-version', $range }
$msbuild = & $vswhere @q | Select-Object -First 1
if (-not $msbuild) { throw "VS ($range) の MSBuild が見つかりません" }
Write-Host "MSBuild: $msbuild"
# dumpbin も同じ VS のものを使う (無ければ Get-ArtifactReport.ps1 が探す)
$dumpbin = Get-ChildItem (Join-Path ($msbuild -replace '\\MSBuild\\.*$', '') 'VC\Tools\MSVC\*\bin\Hostx64\x64\dumpbin.exe') -ErrorAction SilentlyContinue |
    Sort-Object FullName | Select-Object -Last 1 | ForEach-Object { $_.FullName }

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
$PeExtensions = @('.exe', '.dll', '.ocx', '.sys', '.cpl', '.scr')   # Get-ArtifactReport.ps1 の既定 Include と同じ

# ソリューション (.sln / .slnx) に載っているプロジェクトファイルの絶対パス一覧
function Get-SolutionProjects {
    $slnDir = Split-Path $Solution -Parent
    $projects = New-Object System.Collections.Generic.List[string]
    if ([IO.Path]::GetExtension($Solution) -ieq '.slnx') {
        $xml = [xml](Get-Content $Solution -Raw -Encoding UTF8)
        foreach ($node in $xml.SelectNodes('//*[local-name()="Project"]')) {
            $path = $node.GetAttribute('Path')
            if (-not $path) { continue }
            $fullPath = [IO.Path]::Combine($slnDir, $path)   # 絶対パスが書かれていてもそのまま使える
            if (Test-Path $fullPath -PathType Leaf) { $projects.Add((Resolve-Path $fullPath).Path) }
        }
    } else {
        foreach ($line in Get-Content $Solution -Encoding UTF8) {
            # ソリューション フォルダの行もここに当たるが、パスがファイルでないので Test-Path で落ちる
            if ($line -match '^\s*Project\("[^"]+"\)\s*=\s*"[^"]+",\s*"([^"]+)"') {
                $fullPath = [IO.Path]::Combine($slnDir, $Matches[1])
                if (Test-Path $fullPath -PathType Leaf) { $projects.Add((Resolve-Path $fullPath).Path) }
            }
        }
    }
    @($projects | Sort-Object -Unique)
}

# 各プロジェクトの TargetPath (最終成果物) と .pdb を $filesDir\<プロジェクト名>\ にコピーし、コピーした数を返す
function Copy-TargetPaths($cfg, $plat, $projects, $filesDir) {
    # プロジェクト単体で評価すると SolutionDir などが未設定になり、$(SolutionDir)x64\Release\ のような
    # 出力先がソリューション経由のビルドとずれる。ソリューションからビルドしたときと同じ値を渡す。
    $slnDir = (Split-Path $Solution -Parent).TrimEnd('\') + '\'
    # PS 5.1 は空白を含む引数を "..." で囲むが、末尾の \" がエスケープと解釈されるので \ を重ねる
    if ($slnDir -match '\s') { $slnDir += '\' }
    $slnProps = @("/p:SolutionDir=$slnDir", "/p:SolutionPath=$Solution",
                  "/p:SolutionName=$([IO.Path]::GetFileNameWithoutExtension($Solution))",
                  "/p:SolutionFileName=$([IO.Path]::GetFileName($Solution))",
                  "/p:SolutionExt=$([IO.Path]::GetExtension($Solution))")
    $count = 0
    foreach ($project in $projects) {
        # MSBuild 17.8 以降は -getProperty で直接取れる
        $propertyOutput = @(& $msbuild $project "/p:Configuration=$cfg" "/p:Platform=$plat" @slnProps `
                              '-getProperty:TargetPath' '-nologo' '-verbosity:quiet')
        $targetPath = ''
        if ($LASTEXITCODE -eq 0) {
            $targetPath = (@($propertyOutput | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) | Select-Object -Last 1) -join ''
        } else {
            # 古い MSBuild 向け: TargetPath を表示するだけのターゲットを差し込んで実行する
            $importProperty = if ([IO.Path]::GetExtension($project) -ieq '.vcxproj') { 'ForceImportAfterCppTargets' } else { 'CustomAfterMicrosoftCommonTargets' }
            $propertyOutput = @(& $msbuild $project '/t:BuildEnvInventoryReportTargetPath' `
                                  "/p:Configuration=$cfg" "/p:Platform=$plat" @slnProps "/p:$importProperty=$targetQueryFile" `
                                  '-nologo' '-verbosity:normal')
            if ($LASTEXITCODE -ne 0) {
                throw "TargetPath の取得に失敗しました: $project ($cfg|$plat, exit=$LASTEXITCODE)"
            }
            $match = $propertyOutput | Where-Object { $_ -match 'BUILD_ENV_TARGET_PATH=(.+)' } | Select-Object -Last 1
            if ($match -and $match -match 'BUILD_ENV_TARGET_PATH=(.+)') { $targetPath = $Matches[1].Trim() }
        }

        # 静的ライブラリやユーティリティ プロジェクトなど、PE を出さないものは飛ばす
        $targetPath = "$targetPath".Trim()
        if (-not $targetPath -or $PeExtensions -notcontains [IO.Path]::GetExtension($targetPath).ToLowerInvariant()) { continue }
        if (-not (Test-Path $targetPath -PathType Leaf)) {
            throw "$cfg-$plat の TargetPath がビルド後に存在しません: $targetPath"
        }

        $destDir = Join-Path $filesDir ([IO.Path]::GetFileNameWithoutExtension($project))
        New-Item -ItemType Directory -Force -Path $destDir | Out-Null
        $dest = Join-Path $destDir ([IO.Path]::GetFileName($targetPath))
        Copy-Item $targetPath $dest -Force
        $pdb = [IO.Path]::ChangeExtension($targetPath, '.pdb')
        if (Test-Path $pdb) { Copy-Item $pdb ([IO.Path]::ChangeExtension($dest, '.pdb')) -Force }
        $count++
    }
    $count
}

$solutionProjects = @(Get-SolutionProjects)
if (-not $solutionProjects.Count) { throw "ソリューション内にプロジェクトが見つかりません: $Solution" }
$targetQueryFile = Join-Path $env:TEMP "build-env-inventory-targetpath-$PID.targets"
@'
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <Target Name="BuildEnvInventoryReportTargetPath">
    <Message Text="BUILD_ENV_TARGET_PATH=$(TargetPath)" Importance="high" />
  </Target>
</Project>
'@ | Set-Content $targetQueryFile -Encoding UTF8

$exitCode = 0
try {
foreach ($cfg in $Configuration) {
    foreach ($plat in $Platform) {
        $tag = "$cfg-$plat"
        $out = Join-Path $ArtifactsDir $tag
        # 前回の残りを拾わないよう files は作り直す
        $filesDir = Join-Path $out 'files'
        if (Test-Path $filesDir) { Remove-Item $filesDir -Recurse -Force }
        New-Item -ItemType Directory -Force -Path $filesDir | Out-Null

        $argList = @("`"$Solution`"", "/t:$Target", "/p:Configuration=$cfg", "/p:Platform=$plat", '/m', '/nr:false', '/nologo',
                     "/bl:`"$out\build.binlog`"", "/flp:LogFile=`"$out\build.log`";Verbosity=normal;Encoding=UTF-8", '/clp:Summary;Verbosity=minimal') + $ExtraMSBuildArgs
        Write-Host "==== $tag ===="
        # -Wait は子孫プロセスの終了まで待つ (PS 5.1)。ビルドが起動した mspdbsrv.exe は約10分残るので、
        # MSBuild 本体だけを待つ。Handle を先に取っておかないと ExitCode が取れない。
        $p = Start-Process $msbuild -ArgumentList $argList -PassThru -NoNewWindow
        $null = $p.Handle; $p.WaitForExit()
        if ($p.ExitCode -ne 0) { Write-Warning "$tag のビルドに失敗 (exit=$($p.ExitCode))。$out\build.binlog を確認"; $exitCode = 1; continue }

        # ソリューション内の各プロジェクトの最終成果物 (TargetPath) だけを集める
        $copied = Copy-TargetPaths $cfg $plat $solutionProjects $filesDir
        if ($copied -eq 0) { throw "$tag の PE 成果物を持つプロジェクトがありません" }

        $report = Join-Path $out 'report.json'
        & (Join-Path $PSScriptRoot 'Get-ArtifactReport.ps1') -Path $filesDir -OutFile $report -DumpBin $dumpbin

        if ($BaselineDir) {
            $base = Join-Path $BaselineDir "$tag.json"
            if (Test-Path $base) {
                & (Join-Path $PSScriptRoot 'Compare-ArtifactReport.ps1') -Baseline $base -Candidate $report -OutFile (Join-Path $out 'compare.md')
                if ($LASTEXITCODE -ne 0) { $exitCode = 1 }
            } else { Write-Warning "基準がありません: $base" }
        }
    }
}
} finally {
    Remove-Item $targetQueryFile -Force -ErrorAction SilentlyContinue
}
exit $exitCode
