<#
.SYNOPSIS
    targets\<名前>\ に置いたプロジェクトに対して、棚卸しから検証までを順に実行する入口スクリプト。

.DESCRIPTION
    個々のスクリプト (scripts\*.ps1) を、決まった入出力の場所で呼び出す。
      入力: targets\<名前>\   (対象のソース。clone して置く)
      出力: work\<名前>\      (棚卸し・仕分け表・仕様・基準・検証結果。git 管理外)
    どのフェーズの後にも Status を実行し、自動で判定できるものは判定して work\<名前>\STATUS.md に書く。
    人が見る必要があるのは STATUS.md の「TODO」の行だけ。

    フェーズ:
      All        Inventory → Baseline → Triage → Spec → HostVerify → Status
                 (済んでいるフェーズは飛ばす。やり直すときはフェーズ名を指定するか -Force)
      Inventory  ステップ0: 棚卸し (Collect-BuildEnv.ps1。Rebuild する)
      Baseline   基準ビルド (仕様ファイルを外した状態で Invoke-Build.ps1)
      Triage     ステップ1: 仕分け表。既存の Decision / Owner / Notes は引き継ぐ
      Spec       ステップ2: バージョン固定の仕様
      HostVerify ステップ4: 仕様ファイルを置き、環境を絞ってビルドし、基準と比べる
      Layout     ステップ3: オフラインレイアウト (-Bootstrapper が必要)
      VmImage    ステップ5: Packer で VM イメージを作る (Hyper-V ホスト・管理者)
      VmBuild    ステップ5: VM でビルドして基準と比べる (Hyper-V ホスト・管理者)
      Status     判定だけ行う
      Report     ビルド環境レポートだけ作る (どのフェーズの後にも最後に作られる)

    最後に、取得した情報 (使われたコンパイラ・リンカなどのツールと版、オプション、成果物、
    再現先のイメージの情報) を work\<名前>\build-env-report.md / .json にまとめる。

.PARAMETER Name
    targets\ の下のフォルダ名。

.PARAMETER Solution
    targets\<名前>\ からの .sln / .slnx の相対パス。省略時は自動で探す (1つだけのとき)。
    一度決めた値は work\<名前>\target.json に保存され、次回から省略できる。

.PARAMETER VsVersion
    ビルドに使う VS (2017 / 2019 / 2022 / 2026 など、scripts\VsVersions.psd1 に載っている版)。省略時は入っている中で最新のもの。target.json に保存される。
    前回と違う版を指定すると、All は棚卸しと基準からやり直す。

.PARAMETER Configuration
    省略時はソリューションから読み取る。target.json に保存される。

.PARAMETER Platform
    省略時はソリューションから読み取る (ソリューション側の名前。32bit は x86 のことが多い)。target.json に保存される。

.EXAMPLE
    .\run.cmd MyApp              # All
    .\run.cmd MyApp -VsVersion 2017
    .\run.cmd MyApp Status
    .\run.cmd MyApp Layout -Bootstrapper C:\VSLayout\vs_buildtools_18.12.1.exe
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory, Position = 0)] [string] $Name,
    [Parameter(Position = 1)]
    [ValidateSet('All', 'Inventory', 'Baseline', 'Triage', 'Spec', 'HostVerify', 'Layout', 'VmImage', 'VmBuild', 'Status', 'Report')]
    [string]   $Phase = 'All',
    [string]   $Solution,
    [string[]] $Configuration,
    [string[]] $Platform,
    [ValidatePattern('^\d{4}$')]   # 対応する版は scripts\VsVersions.psd1
    [string]   $VsVersion,
    [switch]   $Force,
    [switch]   $SkipVsConfigExport,
    # Layout
    [string]   $Bootstrapper,
    [string]   $BootstrapperSha256,
    [string]   $LayoutPath,
    # VmImage / VmBuild
    [string]   $ParentVhdx,
    [pscredential] $Credential
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
function Split-List($v) { @($v -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
if ($Configuration) { $Configuration = Split-List $Configuration }
if ($Platform)      { $Platform      = Split-List $Platform }

# PowerShell 7 から起動すると、PS7 のモジュールのパスが PSModulePath に残り、Windows PowerShell 5.1 で
# Get-FileHash などの標準コマンドが読み込めなくなる。5.1 の既定に戻す (子プロセスにも引き継がれる)。
if ($PSVersionTable.PSEdition -ne 'Core') {
    $env:PSModulePath = (@(
        (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'WindowsPowerShell\Modules'),
        (Join-Path $env:ProgramFiles 'WindowsPowerShell\Modules')
    ) + ([Environment]::GetEnvironmentVariable('PSModulePath', 'Machine') -split ';') | Where-Object { $_ } | Select-Object -Unique) -join ';'
}

$Root      = $PSScriptRoot
$Scripts   = Join-Path $Root 'scripts'
$TargetDir = Join-Path $Root "targets\$Name"
$Work      = Join-Path $Root "work\$Name"
$Utf8Bom   = New-Object Text.UTF8Encoding($true)
. (Join-Path $Scripts 'VsVersions.ps1')

if (-not (Test-Path $TargetDir -PathType Container)) {
    throw "targets\$Name がありません。対象のソースを置いてください: git clone <URL> targets\$Name"
}
New-Item -ItemType Directory -Force -Path $Work | Out-Null

$P = @{   # work\<名前>\ の中の決まった場所
    Config       = Join-Path $Work 'target.json'
    Inventory    = Join-Path $Work 'inventory'
    Triage       = Join-Path $Work 'triage'
    Spec         = Join-Path $Work 'spec'
    BaselineBld  = Join-Path $Work 'baseline-build'
    Baseline     = Join-Path $Work 'baseline'
    HostVerify   = Join-Path $Work 'host-verify'
    VmBuild      = Join-Path $Work 'vm-build'
    PkrVars      = Join-Path $Work 'vm.pkrvars.hcl'
    Status       = Join-Path $Work 'STATUS.md'
    Report       = Join-Path $Work 'build-env-report.md'
}
$SpecFiles = @('Directory.Build.props', 'Directory.Build.targets')

function Write-Phase([string]$t) { Write-Host ''; Write-Host "######## $t ########" -ForegroundColor Cyan }

# --- 設定 (target.json) -----------------------------------------------------------
function Get-SolutionConfigs([string]$sln) {
    $cfgs = @(); $plats = @()
    if ([IO.Path]::GetExtension($sln) -ieq '.slnx') {
        $xml = [xml](Get-Content $sln -Raw -Encoding UTF8)
        $cfgs  = @($xml.SelectNodes('//*[local-name()="Configurations"]/*[local-name()="BuildType"]') | ForEach-Object { $_.GetAttribute('Name') })
        $plats = @($xml.SelectNodes('//*[local-name()="Configurations"]/*[local-name()="Platform"]')  | ForEach-Object { $_.GetAttribute('Name') })
        if (-not $cfgs) { $cfgs = @('Debug', 'Release') }   # .slnx で省略時の既定
    } else {
        $in = $false
        foreach ($line in Get-Content $sln -Encoding UTF8) {
            if ($line -match 'GlobalSection\(SolutionConfigurationPlatforms\)') { $in = $true; continue }
            if ($in -and $line -match 'EndGlobalSection') { break }
            if ($in -and $line -match '^\s*([^|=]+)\|([^=]+?)\s*=') { $cfgs += $Matches[1].Trim(); $plats += $Matches[2].Trim() }
        }
    }
    @{ Configuration = @($cfgs | Select-Object -Unique); Platform = @($plats | Select-Object -Unique) }
}

$cfg = [ordered]@{ Name = $Name; Solution = ''; Configuration = @(); Platform = @(); LayoutPath = ''; ParentVhdx = ''; PlacedSpec = @{}
                   VsVersion = ''; InventoryVs = ''; BaselineVs = '' }   # InventoryVs / BaselineVs: その結果を作ったときの VsVersion
if (Test-Path $P.Config) {
    $saved = Get-Content $P.Config -Raw -Encoding UTF8 | ConvertFrom-Json
    foreach ($k in @($cfg.Keys)) {
        if ($saved.PSObject.Properties[$k] -and $null -ne $saved.$k) {
            if ($k -eq 'PlacedSpec') { foreach ($pr in $saved.PlacedSpec.PSObject.Properties) { $cfg.PlacedSpec[$pr.Name] = $pr.Value } }
            elseif ($k -in 'Configuration', 'Platform') { $cfg[$k] = @($saved.$k) }
            else { $cfg[$k] = $saved.$k }
        }
    }
}
function Save-Config { [IO.File]::WriteAllText($P.Config, ($cfg | ConvertTo-Json -Depth 4), $Utf8Bom) }

if ($VsVersion) { $cfg.VsVersion = $VsVersion }
Assert-VsVersion $cfg.VsVersion   # target.json に保存された版も確かめる
$oldVs = $cfg.VsVersion -and -not (Get-VsInfo $cfg.VsVersion).Slnx   # .slnx を開けない VS
$slnTypes = if ($oldVs) { @('*.sln') } else { @('*.sln', '*.slnx') }

if ($Solution) { $cfg.Solution = $Solution }
if (-not $cfg.Solution) {
    $found = @(Get-ChildItem $TargetDir -File -Include $slnTypes -Recurse -Depth 3 -ErrorAction SilentlyContinue)
    $top = @($found | Where-Object { $_.DirectoryName -eq (Get-Item $TargetDir).FullName })
    if ($top.Count -eq 1) { $found = $top }
    if ($found.Count -ne 1) {
        throw "ソリューションを1つに決められません ($($found.Count) 件)。-Solution <targets\$Name からの相対パス> を指定してください。`n" + (($found | ForEach-Object { '  ' + $_.FullName }) -join "`n")
    }
    $cfg.Solution = $found[0].FullName.Substring((Get-Item $TargetDir).FullName.Length).TrimStart('\')
}
$SolutionPath = Join-Path $TargetDir $cfg.Solution
if (-not (Test-Path $SolutionPath -PathType Leaf)) { throw "ソリューションがありません: $SolutionPath" }
if ($oldVs -and [IO.Path]::GetExtension($SolutionPath) -ieq '.slnx') {
    throw "VS $($cfg.VsVersion) は .slnx を開けません。-Solution で .sln を指定してください: $SolutionPath"
}
$SolutionDir = Split-Path $SolutionPath -Parent

$detected = Get-SolutionConfigs $SolutionPath
if ($Configuration) { $cfg.Configuration = $Configuration } elseif (-not @($cfg.Configuration).Count) { $cfg.Configuration = $detected.Configuration }
if ($Platform)      { $cfg.Platform = $Platform }           elseif (-not @($cfg.Platform).Count)      { $cfg.Platform = $detected.Platform }
if (-not @($cfg.Configuration).Count -or -not @($cfg.Platform).Count) {
    throw "構成またはプラットフォームをソリューションから読み取れません。-Configuration / -Platform を指定してください。"
}
if ($LayoutPath) { $cfg.LayoutPath = $LayoutPath }
if ($ParentVhdx) { $cfg.ParentVhdx = $ParentVhdx }
Save-Config
$Tags = @(foreach ($cf in $cfg.Configuration) { foreach ($pl in $cfg.Platform) { "$cf-$pl" } })

Write-Host "対象: targets\$Name\$($cfg.Solution)"
Write-Host "構成: $($cfg.Configuration -join ',') / プラットフォーム: $($cfg.Platform -join ',')"
Write-Host "VS: $(if ($cfg.VsVersion) { $cfg.VsVersion } else { '最新 (-VsVersion で指定できる)' })"
Write-Host "出力: work\$Name\"

# --- 子プロセスでスクリプトを実行する ------------------------------------------------
# Invoke-Build.ps1 -IsolateEnv は環境変数を消すので、各スクリプトは別プロセスで動かす。
function Invoke-Script([string]$script, [hashtable]$params) {
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Scripts $script))
    foreach ($k in $params.Keys) {
        $v = $params[$k]
        if ($v -is [switch] -or $v -is [bool]) { if ($v) { $argList += "-$k" } }
        elseif ($null -ne $v -and "$v" -ne '') { $argList += "-$k"; $argList += (@($v) -join ',') }
    }
    & powershell.exe @argList | Out-Host   # 出力を戻り値に混ぜない
    $LASTEXITCODE
}

function Get-LatestInventory {
    if (-not (Test-Path $P.Inventory)) { return $null }
    Get-ChildItem $P.Inventory -Filter *.zip | Sort-Object LastWriteTime | Select-Object -Last 1
}
function Get-Sha256([string]$f) { (Get-FileHash $f -Algorithm SHA256).Hash }
function Test-SpecMarker([string]$f) { (Get-Content $f -Raw -Encoding UTF8) -match 'BuildEnvPin|BuildEnvGuard' }

# --- 仕様ファイル (Directory.Build.props/targets) の出し入れ ------------------------------
# 置いたファイルのハッシュを target.json に記録し、手を加えていないものだけを自動で入れ替え・削除する。
function Remove-PlacedSpec {
    foreach ($f in $SpecFiles) {
        $dst = Join-Path $SolutionDir $f
        if (-not (Test-Path $dst)) { continue }
        $h = Get-Sha256 $dst
        $gen = Join-Path $P.Spec $f
        if ($cfg.PlacedSpec[$f] -eq $h -or ((Test-Path $gen) -and (Get-Sha256 $gen) -eq $h)) {
            Remove-Item $dst -Force
            $cfg.PlacedSpec.Remove($f)
            Write-Host "仕様ファイルを外しました: $dst"
        } elseif (Test-SpecMarker $dst) {
            throw "$dst に仕様の固定 (BuildEnvPin/BuildEnvGuard) が入っています。基準・棚卸しは仕様を置く前の状態で取る必要があるので、統合した部分を一時的に戻してから再実行してください。"
        }   # マーカーのないものはプロジェクト自身のファイルなので触らない
    }
    Save-Config
}
function Install-Spec {
    foreach ($f in $SpecFiles) {
        $src = Join-Path $P.Spec $f
        $dst = Join-Path $SolutionDir $f
        if (-not (Test-Path $src)) { throw "仕様ファイルがありません: $src (Spec フェーズを先に実行)" }
        if (Test-Path $dst) {
            $h = Get-Sha256 $dst
            if ($h -eq (Get-Sha256 $src)) { $cfg.PlacedSpec[$f] = $h; continue }
            if ($cfg.PlacedSpec[$f] -ne $h) {
                if (Test-SpecMarker $dst) { Write-Warning "$dst は手で統合されたものとみなし、そのまま使います。仕様を作り直した場合は $src の内容を反映してください。"; continue }
                throw "$dst が既にあります (プロジェクト自身のもの)。$src の内容を統合してから再実行してください。"
            }
        }
        Copy-Item $src $dst -Force
        $cfg.PlacedSpec[$f] = Get-Sha256 $dst
        Write-Host "仕様ファイルを置きました: $dst"
    }
    Save-Config
}

# --- 各フェーズ ---------------------------------------------------------------------
function Invoke-Inventory {
    Write-Phase 'ステップ0: 棚卸し'
    if ($cfg.VsVersion) {   # 入っていない VS を指定したまま、棚卸しだけ終わってしまうのを防ぐ
        $range = Get-VsRange $cfg.VsVersion
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        if (-not (Test-Path $vswhere) -or -not (& $vswhere -products * -requires Microsoft.Component.MSBuild -version $range -property installationPath)) {
            throw "VS $($cfg.VsVersion) (または Build Tools) がこの PC に入っていません"
        }
    }
    Remove-PlacedSpec
    $null = Invoke-Script 'Collect-BuildEnv.ps1' @{
        Solution = $SolutionPath; Configuration = $cfg.Configuration; Platform = $cfg.Platform
        OutputRoot = $P.Inventory; RepoRoot = $TargetDir; SkipVsConfigExport = [bool]$SkipVsConfigExport
        VsVersion = $cfg.VsVersion
    }
    $cfg.InventoryVs = $cfg.VsVersion; Save-Config
}

function Invoke-Baseline {
    Write-Phase '基準ビルド (仕様を置く前の環境)'
    Remove-PlacedSpec
    if (Test-Path $P.BaselineBld) { Remove-Item $P.BaselineBld -Recurse -Force }
    $code = Invoke-Script 'Invoke-Build.ps1' @{
        Solution = $SolutionPath; Configuration = $cfg.Configuration; Platform = $cfg.Platform; ArtifactsDir = $P.BaselineBld
        VsVersion = $cfg.VsVersion
    }
    if ($code -ne 0) { throw "基準ビルドに失敗しました (exit=$code)。$($P.BaselineBld)\<構成>\build.binlog を確認してください。" }
    New-Item -ItemType Directory -Force -Path $P.Baseline | Out-Null
    foreach ($t in $Tags) { Copy-Item (Join-Path $P.BaselineBld "$t\report.json") (Join-Path $P.Baseline "$t.json") -Force }
    $cfg.BaselineVs = $cfg.VsVersion; Save-Config
    Write-Host "基準: $($P.Baseline)"
}

function Invoke-Triage {
    Write-Phase 'ステップ1: 依存の仕分け'
    $zip = Get-LatestInventory
    if (-not $zip) { throw '棚卸しの結果がありません (Inventory フェーズを先に実行)' }
    $tmp = Join-Path $P.Triage '.new'
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    $code = Invoke-Script 'Step1-New-DependencyTriage.ps1' @{ InventoryPath = $zip.FullName; OutDir = $tmp }
    if ($code -ne 0) { throw "Step1 に失敗しました (exit=$code)" }

    # 人が埋めた Decision / Owner / Notes を、同じものを指す行に引き継ぐ。
    # 照合キーは Kind と Item。ただし環境変数 (Item = 名前=値) は、値が版などで変わるので名前だけで照合する。
    function Get-TriageKey($r) {
        if ($r.Kind -eq 'EnvVar') { "$($r.Kind)|$(($r.Item -split '=', 2)[0])" } else { "$($r.Kind)|$($r.Item)" }
    }
    $csv = Join-Path $P.Triage 'triage.csv'
    $new = @(Import-Csv (Join-Path $tmp 'triage.csv') -Encoding UTF8)
    $kept = 0; $dropped = 0
    if (Test-Path $csv) {
        $old = @{}
        foreach ($r in Import-Csv $csv -Encoding UTF8) { $old[(Get-TriageKey $r)] = $r }
        $matched = @{}
        foreach ($r in $new) {
            $key = Get-TriageKey $r
            $o = $old[$key]
            if ($o) { $r.Decision = $o.Decision; $r.Owner = $o.Owner; $r.Notes = $o.Notes; $matched[$key] = 1; if ($o.Decision) { $kept++ } }
        }
        $dropped = @($old.Keys | Where-Object { -not $matched.ContainsKey($_) }).Count
        Copy-Item $csv (Join-Path $P.Triage 'triage.prev.csv') -Force
    }
    $new | Export-Csv $csv -NoTypeInformation -Encoding UTF8
    Copy-Item (Join-Path $tmp 'triage-summary.md') $P.Triage -Force
    Remove-Item $tmp -Recurse -Force
    Write-Host "仕分け表: $csv ($($new.Count) 件。判断を引き継いだもの $kept 件、今回検出されなかった前回の行 $dropped 件 → triage.prev.csv)"
}

function Invoke-Spec {
    Write-Phase 'ステップ2: バージョン固定の仕様'
    $zip = Get-LatestInventory
    if (-not $zip) { throw '棚卸しの結果がありません (Inventory フェーズを先に実行)' }
    if (Test-Path $P.Spec) {   # build.vsconfig などを手で直していることがあるので、前回分は残す
        $bak = "$($P.Spec).bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        Move-Item $P.Spec $bak
        Write-Host "前回の仕様を退避しました: $bak"
    }
    $code = Invoke-Script 'Step2-New-BuildSpec.ps1' @{ InventoryPath = $zip.FullName; OutDir = $P.Spec }
    if ($code -ne 0) { throw "Step2 に失敗しました (exit=$code)" }
}

function Invoke-HostVerify {
    Write-Phase 'ステップ4: ホストで検証'
    if (-not (Test-Path $P.Baseline)) { throw '基準がありません (Baseline フェーズを先に実行)' }
    Install-Spec
    if (Test-Path $P.HostVerify) { Remove-Item $P.HostVerify -Recurse -Force }
    $code = Invoke-Script 'Invoke-Build.ps1' @{
        Solution = $SolutionPath; Configuration = $cfg.Configuration; Platform = $cfg.Platform
        Spec = (Join-Path $P.Spec 'build-spec.json'); BaselineDir = $P.Baseline; ArtifactsDir = $P.HostVerify; IsolateEnv = $true
    }
    Write-Host "ホスト検証: exit=$code (仕様ファイルは VM ビルドでも使うので、置いたままにします)"
}

function Invoke-Layout {
    Write-Phase 'ステップ3: オフラインレイアウト'
    if (-not $Bootstrapper) { throw '-Bootstrapper <VS のリリース履歴から入手した vs_buildtools.exe> を指定してください' }
    $specJson = Join-Path $P.Spec 'build-spec.json'
    if (-not (Test-Path $specJson)) { throw '仕様がありません (Spec フェーズを先に実行)' }
    $spec = Get-Content $specJson -Raw -Encoding UTF8 | ConvertFrom-Json

    # ブートストラッパーの確認 (RUNBOOK で手で行っていたもの)
    $f = Get-Item $Bootstrapper
    $sig = Get-AuthenticodeSignature $f.FullName
    if ($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch 'O=Microsoft Corporation') {
        throw "ブートストラッパーの署名が正しくありません: $($sig.Status) $($sig.SignerCertificate.Subject)"
    }
    $hash = Get-Sha256 $f.FullName
    Write-Host "ブートストラッパー: $($f.Name) ProductVersion=$($f.VersionInfo.ProductVersion) 署名=Valid SHA256=$hash"
    if ($BootstrapperSha256 -and $hash -ne $BootstrapperSha256.ToUpperInvariant()) { throw "SHA256 が一致しません (期待値 $BootstrapperSha256)" }
    if (-not $BootstrapperSha256) { Write-Warning 'SHA256 は照合していません。ダウンロード URL 中の 64 桁と比べるには -BootstrapperSha256 を付けてください。' }

    # 記録済みの場所に別の版の VS のレイアウトがあれば、混ぜずに新しい場所に作る
    $oldSpec = if ($cfg.LayoutPath) { Join-Path $cfg.LayoutPath 'build-spec.json' }
    if (-not $LayoutPath -and $oldSpec -and (Test-Path $oldSpec) -and
        (Get-Content $oldSpec -Raw -Encoding UTF8 | ConvertFrom-Json).VisualStudioVersion -ne $spec.VisualStudioVersion) { $cfg.LayoutPath = '' }
    if (-not $cfg.LayoutPath) { $cfg.LayoutPath = "C:\VSLayout\BuildTools_$($spec.VisualStudioDisplay)"; Save-Config }
    $iso = "$($cfg.LayoutPath).iso"
    $params = @{ Bootstrapper = $f.FullName; SpecDir = $P.Spec; LayoutPath = $cfg.LayoutPath }
    $oscdimg = Get-Command oscdimg.exe -ErrorAction SilentlyContinue
    if (-not $oscdimg) { $oscdimg = Get-Item "${env:ProgramFiles(x86)}\Windows Kits\10\Assessment and Deployment Kit\Deployment Tools\amd64\Oscdimg\oscdimg.exe" -ErrorAction SilentlyContinue }
    if ($oscdimg) {
        $params.IsoPath = $iso
        if (-not (Get-Command oscdimg.exe -ErrorAction SilentlyContinue)) { $env:Path += ';' + (Split-Path $oscdimg.FullName -Parent) }
    } else { Write-Warning 'oscdimg.exe がないので ISO は作りません (Windows ADK の Deployment Tools を入れて再実行すると作れます)' }
    $code = Invoke-Script 'Step3-New-VsLayout.ps1' $params
    if ($code -ne 0) { throw "Step3 に失敗しました (exit=$code)" }
    Write-PkrVars $spec $(if ($params.ContainsKey('IsoPath')) { $iso } else { '' })
}

# Packer の変数ファイルを、仕様から分かる値で作る (Windows の ISO の情報は人が埋める)
function Write-PkrVars($spec, [string]$iso) {
    if (Test-Path $P.PkrVars) {
        Write-Host "Packer の変数ファイルは既にあるので触りません: $($P.PkrVars)"
        if ($iso -and -not (Get-Content $P.PkrVars -Raw -Encoding UTF8).Contains(($iso -replace '\\', '/'))) {
            Write-Warning "layout_iso が今回の ISO ($iso) と違います。layout_iso と vm_name を直してください。"
        }
        return
    }
    $inputLocale = switch ($spec.Os.UiLocale) { 'ja-JP' { '0411:00000411' } 'en-US' { '0409:00000409' } default { 'REPLACE_ME' } }
    $lines = @(
        '# run.ps1 が生成。REPLACE_ME を埋めてから VmImage フェーズを実行する。',
        '# パスワードはファイルに書かず、$env:PKR_VAR_admin_password で渡す。',
        'iso_url      = "REPLACE_ME"   # Windows の ISO',
        'iso_checksum = "sha256:REPLACE_ME"   # (Get-FileHash <ISO> -Algorithm SHA256).Hash',
        'image_name   = "REPLACE_ME"   # dism /Get-WimInfo /WimFile:<ISO>\sources\install.wim の名前',
        "layout_iso   = `"$(if ($iso) { $iso -replace '\\', '/' } else { 'REPLACE_ME' })`"",
        'switch_name  = "Default Switch"',
        "vm_name      = `"msvc-build-$($spec.VisualStudioDisplay -replace '\.', '-')`"",
        '',
        "ui_language   = `"$($spec.Os.UiLocale)`"",
        "system_locale = `"$($spec.Os.SystemLocale)`"",
        "input_locale  = `"$inputLocale`"",
        "time_zone     = `"$($spec.Os.TimeZone)`""
    )
    [IO.File]::WriteAllLines($P.PkrVars, [string[]]$lines, (New-Object Text.UTF8Encoding($false)))
    Write-Host "Packer の変数ファイル: $($P.PkrVars) (REPLACE_ME を埋める)"
}

function Invoke-VmImage {
    Write-Phase 'ステップ5: VM イメージ (Packer)'
    if (-not (Test-Path $P.PkrVars)) { throw "変数ファイルがありません: $($P.PkrVars) (Layout フェーズで作られます)" }
    if ((Get-Content $P.PkrVars -Raw) -match 'REPLACE_ME') { throw "$($P.PkrVars) に REPLACE_ME が残っています" }
    if (-not $env:PKR_VAR_admin_password) { throw '$env:PKR_VAR_admin_password に VM の Administrator のパスワードを設定してください' }
    if (-not (Get-Command packer -ErrorAction SilentlyContinue)) { throw 'packer が PATH にありません' }
    Push-Location (Join-Path $Root 'packer')
    try {
        & packer init .
        if ($LASTEXITCODE -ne 0) { throw "packer init に失敗しました (exit=$LASTEXITCODE)" }
        & packer build "-var-file=$($P.PkrVars)" .
        if ($LASTEXITCODE -ne 0) { throw "packer build に失敗しました (exit=$LASTEXITCODE)" }
    } finally { Pop-Location }
    $vmName = ((Get-Content $P.PkrVars) | Where-Object { $_ -match '^\s*vm_name\s*=\s*"([^"]+)"' } | ForEach-Object { $Matches[1] }) | Select-Object -First 1
    $vhdx = Join-Path $Root "packer\output-$vmName\Virtual Hard Disks\$vmName.vhdx"
    if (Test-Path $vhdx) { $cfg.ParentVhdx = $vhdx; Save-Config; Write-Host "VHDX: $vhdx (target.json に記録)" }
}

function Invoke-VmBuild {
    Write-Phase 'ステップ5: VM でビルド'
    if (-not $cfg.ParentVhdx) { throw '-ParentVhdx <Packer の出力した VHDX> を指定してください (target.json に記録されます)' }
    if (-not $Credential) { $Credential = Get-Credential Administrator -Message 'VM の Administrator のパスワード' }
    $sln = $SolutionPath.Substring((Get-Item $TargetDir).FullName.Length).TrimStart('\')
    # PowerShell Direct の資格情報は -File では渡せないので、このプロセスで呼ぶ (環境変数は変更しないスクリプト)
    & (Join-Path $Scripts 'Invoke-VmBuild.ps1') -ParentVhdx $cfg.ParentVhdx -SourceDir $TargetDir -Solution $sln `
        -Configuration $cfg.Configuration -Platform $cfg.Platform -Spec (Join-Path $P.Spec 'build-spec.json') `
        -BaselineDir $P.Baseline -OutDir $P.VmBuild -Credential $Credential
    Write-Host "VM ビルド: exit=$LASTEXITCODE"
}

# --- 判定 ---------------------------------------------------------------------------
function Get-CompareResult([string]$md) {
    $line = Get-Content $md -Encoding UTF8 | Where-Object { $_ -like '- 結果:*' } | Select-Object -First 1
    "$line" -replace '^- 結果:\s*', ''
}
function Test-CompareOk([string]$result) {
    $result -and -not ($result -split '\s+' | Where-Object { $_ -and $_ -notmatch '^(Identical|Match)=' })
}

function Invoke-Status {
    Write-Phase '判定'
    $rows = New-Object System.Collections.Generic.List[object]
    function Add-Check([string]$step, [string]$item, [string]$result, [string]$detail) {
        $rows.Add([pscustomobject]@{ Step = $step; Item = $item; Result = $result; Detail = ($detail -replace '<名前>', $Name) })
    }

    # ステップ0
    $zip = Get-LatestInventory
    if (-not $zip) { Add-Check '0 棚卸し' '実行' 'NOTYET' 'run.cmd <名前> Inventory' }
    else {
        $dir = [IO.Path]::ChangeExtension($zip.FullName, $null).TrimEnd('.')
        Add-Check '0 棚卸し' '実行' 'OK' $zip.Name
        $sum = Join-Path $dir 'summary.json'
        if (Test-Path $sum) {
            $steps = (Get-Content $sum -Raw -Encoding UTF8 | ConvertFrom-Json).Steps
            $failed = @($steps.PSObject.Properties | Where-Object { "$($_.Value)" -like 'FAILED*' } | ForEach-Object { $_.Name })
            if ($failed) { Add-Check '0 棚卸し' 'summary.json' 'FAIL' ("失敗したステップ: " + ($failed -join ', ') + " (errors.log)") }
            else { Add-Check '0 棚卸し' 'summary.json' 'OK' '全ステップ OK/SKIPPED' }
        }
        $br = Join-Path $dir '2-build\build-logs\build-results.csv'
        if (Test-Path $br) {
            $bad = @(Import-Csv $br -Encoding UTF8 | Where-Object { $_.ExitCode -ne '0' } | ForEach-Object { $_.Tag })
            if ($bad) { Add-Check '0 棚卸し' 'ビルド' 'FAIL' ("失敗: " + ($bad -join ', ')) } else { Add-Check '0 棚卸し' 'ビルド' 'OK' '全構成 ExitCode=0' }
        }
        $tools = Join-Path $dir '2-build\build-logs\tools-used.csv'
        if (Test-Path $tools) {
            if ((Get-Content $tools -TotalCount 1 -Encoding UTF8) -ne '(none)') {
                $cl = @(Import-Csv $tools -Encoding UTF8 | Where-Object { $_.Path -match '\\(cl|link)\.exe$' } |
                        ForEach-Object { "$(Split-Path $_.Path -Leaf) $($_.FileVersion)" } | Sort-Object -Unique)
                Add-Check '0 棚卸し' '使われた cl/link' 'INFO' ($cl -join ', ')
            }
        }
        $ext = Join-Path $dir '2-build\projects\external-references-to-check.csv'
        if ((Test-Path $ext) -and (Get-Content $ext -TotalCount 1) -ne '(none)') {
            Add-Check '0 棚卸し' 'プロジェクト内の外部参照' 'TODO' "$(@(Import-Csv $ext -Encoding UTF8).Count) 件。絶対パスがあると targets\ に置いた時点で元の環境と結果が変わる: $ext"
        } else { Add-Check '0 棚卸し' 'プロジェクト内の外部参照' 'OK' 'なし' }
        $anc = Join-Path $dir '2-build\projects\ancestor-directory-build-files.txt'
        if ((Test-Path $anc) -and ((Get-Content $anc -Raw -Encoding UTF8).Trim() -ne '(none)')) {
            Add-Check '0 棚卸し' '上位フォルダの Directory.Build.*' 'FAIL' "対象の外にあるファイルがビルドに効いている: $anc"
        } else { Add-Check '0 棚卸し' '上位フォルダの Directory.Build.*' 'OK' 'なし' }
    }

    if ($zip -and $cfg.InventoryVs -ne $cfg.VsVersion) { Add-Check '0 棚卸し' 'VS の指定との対応' 'WARN' '別の VS の指定で取った棚卸し。run.cmd <名前> でやり直す' }

    # 基準
    $missing = @($Tags | Where-Object { -not (Test-Path (Join-Path $P.Baseline "$_.json")) })
    if ($missing.Count -eq $Tags.Count) { Add-Check '基準' '基準レポート' 'NOTYET' 'run.cmd <名前> Baseline' }
    elseif ($missing) { Add-Check '基準' '基準レポート' 'FAIL' ("ない構成: " + ($missing -join ', ')) }
    else { Add-Check '基準' '基準レポート' 'OK' "$($Tags.Count) 構成" }
    if ($missing.Count -lt $Tags.Count -and $cfg.BaselineVs -ne $cfg.VsVersion) { Add-Check '基準' 'VS の指定との対応' 'WARN' '別の VS の指定で作った基準。run.cmd <名前> でやり直す' }

    # ステップ1
    $csv = Join-Path $P.Triage 'triage.csv'
    if (-not (Test-Path $csv)) { Add-Check '1 仕分け' 'triage.csv' 'NOTYET' 'run.cmd <名前> Triage' }
    else {
        $t = @(Import-Csv $csv -Encoding UTF8)
        $empty = @($t | Where-Object { -not $_.Decision.Trim() })
        if ($empty) { Add-Check '1 仕分け' 'Decision 未記入' 'TODO' "$($empty.Count) / $($t.Count) 件: $csv (Excel では「CSV UTF-8」で保存)" }
        else { Add-Check '1 仕分け' 'Decision 未記入' 'OK' "$($t.Count) 件すべて記入済み" }
        $invalid = @($t | Where-Object { $_.Decision.Trim() -and $_.Decision.Trim() -notin 'Repo', 'Package', 'Image', 'Props', 'Remove', 'OK' })
        if ($invalid) { Add-Check '1 仕分け' 'Decision の値' 'FAIL' ("不正な値: " + (($invalid | ForEach-Object { "#$($_.Id)=$($_.Decision)" }) -join ', ')) }
        $img = @($t | Where-Object { $_.Decision -eq 'Image' -and $_.Kind -ne 'Locale' })
        if ($img) { Add-Check '1 仕分け' 'Image (VM に焼き込む)' 'TODO' ("packer\deps\install.ps1 に手順を書く: " + (($img | ForEach-Object { $_.Item }) -join ', ')) }
        if ($zip -and (Get-Item $csv).LastWriteTime -lt $zip.LastWriteTime) { Add-Check '1 仕分け' '最新の棚卸しとの対応' 'WARN' '棚卸しのほうが新しい。run.cmd <名前> Triage で更新 (Decision は引き継がれる)' }
    }

    # ステップ2
    $specJson = Join-Path $P.Spec 'build-spec.json'
    if (-not (Test-Path $specJson)) { Add-Check '2 仕様' 'build-spec.json' 'NOTYET' 'run.cmd <名前> Spec' }
    else {
        $spec = Get-Content $specJson -Raw -Encoding UTF8 | ConvertFrom-Json
        Add-Check '2 仕様' '固定する版' 'INFO' "VS $($spec.VisualStudioDisplay) / MSVC $($spec.MsvcToolsVersion) / SDK $($spec.WindowsSdkVersion) / $(@($spec.PlatformToolsets) -join ',')"
        if ($zip -and $spec.Source -ne $zip.FullName) { Add-Check '2 仕様' '最新の棚卸しとの対応' 'WARN' "仕様は別の棚卸しから作られている ($($spec.Source))。run.cmd <名前> Spec で作り直す" }
        $md = Get-Content (Join-Path $P.Spec 'spec.md') -Encoding UTF8
        $in = $false; $todo = @()
        foreach ($l in $md) {
            if ($l -match '^## ') { $in = ($l -eq '## 要確認'); continue }
            if ($in -and $l -match '^- (.+)$' -and $Matches[1] -ne 'なし') { $todo += $Matches[1] }
        }
        if ($todo) { Add-Check '2 仕様' 'spec.md の要確認' 'TODO' ($todo -join ' / ') } else { Add-Check '2 仕様' 'spec.md の要確認' 'OK' 'なし' }
        $removed = Join-Path $P.Spec 'removed-components.txt'
        if (Test-Path $removed) { Add-Check '2 仕様' 'build.vsconfig' 'INFO' "外したコンポーネント $(@(Get-Content $removed | Where-Object { $_ }).Count) 件 (removed-components.txt)。足りなければ HostVerify ではなく VmBuild で失敗して分かる" }
    }

    # ステップ4
    $placed = @($SpecFiles | Where-Object { Test-Path (Join-Path $SolutionDir $_) })
    Add-Check '4 ホスト検証' '仕様ファイルの配置' 'INFO' $(if ($placed) { "$SolutionDir に $($placed -join ', ')" } else { 'なし' })
    if (-not (Test-Path $P.HostVerify)) { Add-Check '4 ホスト検証' '比較' 'NOTYET' 'run.cmd <名前> HostVerify' }
    else {
        foreach ($tag in $Tags) {
            $cmp = Join-Path $P.HostVerify "$tag\compare.md"
            if (-not (Test-Path $cmp)) { Add-Check '4 ホスト検証' $tag 'FAIL' "compare.md がない (ビルド失敗?): $($P.HostVerify)\$tag\build.binlog" ; continue }
            $r = Get-CompareResult $cmp
            Add-Check '4 ホスト検証' $tag $(if (Test-CompareOk $r) { 'OK' } else { 'FAIL' }) "$r ($cmp)"
        }
    }

    # ステップ3
    if (-not $cfg.LayoutPath) { Add-Check '3 レイアウト' 'レイアウト' 'NOTYET' 'run.cmd <名前> Layout -Bootstrapper <vs_buildtools.exe>' }
    elseif (Test-Path (Join-Path $cfg.LayoutPath 'layout-manifest.json')) {
        $m = Get-Content (Join-Path $cfg.LayoutPath 'layout-manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        Add-Check '3 レイアウト' 'レイアウト' 'OK' "$($cfg.LayoutPath) ($($m.FileCount) files, $($m.TotalSizeGB) GB)"
        # VerifyExitCode が無い (古い manifest) か null (-SkipVerify) のときは、検証していないものとして INFO にする
        $ve = if ($m.PSObject.Properties['VerifyExitCode']) { $m.VerifyExitCode } else { $null }
        if ($null -eq $ve) { Add-Check '3 レイアウト' '--verify' 'INFO' '検証の結果が記録されていない (-SkipVerify か、記録する前のレイアウト)' }
        elseif ($ve -ne 0) { Add-Check '3 レイアウト' '--verify' 'FAIL' "exit=$ve。--fix で修復するか、run.cmd <名前> Layout で作り直す" }
        else { Add-Check '3 レイアウト' '--verify' 'OK' 'exit=0' }
        # MissingComponents: カタログに無い (= 黙って入らない) ID。無いか null なら照合していない
        # (if 式で受けると空の配列が $null になるので、プロパティを直接見る)
        $mcProp = $m.PSObject.Properties['MissingComponents']
        $mc = @(); if ($mcProp -and $null -ne $mcProp.Value) { $mc = @($mcProp.Value) }
        if (-not $mcProp -or $null -eq $mcProp.Value) { Add-Check '3 レイアウト' 'カタログとの照合' 'INFO' 'コンポーネント ID の照合結果が記録されていない (Catalog.json が無いか、記録する前のレイアウト)' }
        elseif ($mc.Count) { Add-Check '3 レイアウト' 'カタログとの照合' 'FAIL' "カタログに無い ID (入らない): $($mc -join ', ')。build.vsconfig を直して run.cmd <名前> Layout" }
        else { Add-Check '3 レイアウト' 'カタログとの照合' 'OK' "$(@($m.Components).Count) 件すべてあり" }
        Add-Check '3 レイアウト' 'ISO' $(if (Test-Path "$($cfg.LayoutPath).iso") { 'OK' } else { 'TODO' }) "$($cfg.LayoutPath).iso"
    } else { Add-Check '3 レイアウト' 'レイアウト' 'FAIL' "layout-manifest.json がない: $($cfg.LayoutPath)" }

    # ステップ5
    if (Test-Path $P.PkrVars) {
        $left = @(Select-String -Path $P.PkrVars -Pattern 'REPLACE_ME').Count
        Add-Check '5 VM' 'vm.pkrvars.hcl' $(if ($left) { 'TODO' } else { 'OK' }) $(if ($left) { "REPLACE_ME が $left か所: $($P.PkrVars)" } else { $P.PkrVars })
    }
    if (-not $cfg.ParentVhdx) { Add-Check '5 VM' 'VHDX' 'NOTYET' 'run.cmd <名前> VmImage' }
    else { Add-Check '5 VM' 'VHDX' $(if (Test-Path $cfg.ParentVhdx) { 'OK' } else { 'FAIL' }) $cfg.ParentVhdx }
    $vmRun = if (Test-Path $P.VmBuild) { Get-ChildItem $P.VmBuild -Directory | Sort-Object LastWriteTime | Select-Object -Last 1 }
    if (-not $vmRun) { Add-Check '5 VM' 'VM ビルドの比較' 'NOTYET' 'run.cmd <名前> VmBuild' }
    else {
        foreach ($tag in $Tags) {
            $cmp = @(Get-ChildItem $vmRun.FullName -Recurse -Filter compare.md | Where-Object { $_.Directory.Name -eq $tag }) | Select-Object -First 1
            if (-not $cmp) { Add-Check '5 VM' $tag 'FAIL' "compare.md がない: $($vmRun.FullName)"; continue }
            $r = Get-CompareResult $cmp.FullName
            Add-Check '5 VM' $tag $(if (Test-CompareOk $r) { 'OK' } else { 'FAIL' }) "$r ($($cmp.FullName))"
        }
    }

    # 出力
    $colors = @{ OK = 'Green'; FAIL = 'Red'; TODO = 'Yellow'; WARN = 'Yellow'; NOTYET = 'DarkGray'; INFO = 'Gray' }
    foreach ($r in $rows) { Write-Host ("{0,-7} {1,-12} {2,-26} {3}" -f $r.Result, $r.Step, $r.Item, $r.Detail) -ForegroundColor $colors[$r.Result] }
    $fail = @($rows | Where-Object Result -eq 'FAIL'); $todoRows = @($rows | Where-Object { $_.Result -in 'TODO', 'WARN' })
    $next = @($rows | Where-Object Result -eq 'NOTYET') | Select-Object -First 1
    $md = @("# $Name の状態", '', "更新: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') / 対象: targets\$Name\$($cfg.Solution) / $($Tags -join ', ')", '',
            "FAIL $($fail.Count) 件 / 人の確認 (TODO・WARN) $($todoRows.Count) 件", '')
    if ($fail -or $todoRows) {
        $md += '## 対応が必要なもの', ''
        $md += @($fail) + @($todoRows) | ForEach-Object { "- **$($_.Result)** $($_.Step) / $($_.Item): $($_.Detail)" }
        $md += ''
    }
    if ($next) { $md += "## 次のフェーズ", '', "- $($next.Step): ``$($next.Detail)``", '' }
    $md += '## すべての判定', '', '| 判定 | ステップ | 項目 | 内容 |', '|---|---|---|---|'
    $md += $rows | ForEach-Object { "| $($_.Result) | $($_.Step) | $($_.Item) | $(($_.Detail -replace '\|', '\|')) |" }
    [IO.File]::WriteAllLines($P.Status, [string[]]$md, $Utf8Bom)
    Write-Host ''
    Write-Host "FAIL $($fail.Count) 件 / 人の確認 $($todoRows.Count) 件 → $($P.Status)"
    if ($next) { Write-Host "次: $($next.Detail)" }
    $fail.Count
}

# --- ビルド環境レポート -------------------------------------------------------------------
# 取得した情報を1つにまとめる。未実行のステップは「未取得」として飛ばすので、どの時点でも作れる。
function Invoke-Report {
    $zip = Get-LatestInventory
    if (-not $zip) { Write-Host 'ビルド環境レポート: 棚卸しの結果がないので作りません'; return }
    $code = Invoke-Script 'New-BuildEnvReport.ps1' @{
        InventoryPath = $zip.FullName; OutDir = $Work; SpecDir = $P.Spec
        TriageCsv = (Join-Path $P.Triage 'triage.csv'); BaselineDir = $P.Baseline
        HostVerifyDir = $P.HostVerify; VmBuildDir = $P.VmBuild
        PackerDir = (Join-Path $Root 'packer'); PkrVars = $P.PkrVars
        LayoutPath = $cfg.LayoutPath; ParentVhdx = $cfg.ParentVhdx; Tags = $Tags
    }
    if ($code -ne 0) { Write-Warning "ビルド環境レポートの作成に失敗しました (exit=$code)" }
}

# --- 実行 ---------------------------------------------------------------------------
$phaseError = $null
try {
    switch ($Phase) {
        'All' {
            if ($Force -or $cfg.InventoryVs -ne $cfg.VsVersion -or -not (Get-LatestInventory)) { Invoke-Inventory } else { Write-Host '棚卸し: 済み (やり直すときは Inventory を指定)' }
            if ($Force -or $cfg.BaselineVs -ne $cfg.VsVersion -or @($Tags | Where-Object { -not (Test-Path (Join-Path $P.Baseline "$_.json")) }).Count) { Invoke-Baseline } else { Write-Host '基準: 済み (やり直すときは Baseline を指定)' }
            Invoke-Triage
            $specJson = Join-Path $P.Spec 'build-spec.json'
            $latest = Get-LatestInventory
            $upToDate = $latest -and (Test-Path $specJson) -and ((Get-Content $specJson -Raw -Encoding UTF8 | ConvertFrom-Json).Source -eq $latest.FullName)
            if ($Force -or -not $upToDate) { Invoke-Spec } else { Write-Host '仕様: 最新の棚卸しから作成済み (やり直すときは Spec を指定)' }
            Invoke-HostVerify
        }
        'Inventory'  { Invoke-Inventory }
        'Baseline'   { Invoke-Baseline }
        'Triage'     { Invoke-Triage }
        'Spec'       { Invoke-Spec }
        'HostVerify' { Invoke-HostVerify }
        'Layout'     { Invoke-Layout }
        'VmImage'    { Invoke-VmImage }
        'VmBuild'    { Invoke-VmBuild }
    }
} catch {
    $phaseError = $_
    Write-Host ''
    Write-Host "エラー: $($_.Exception.Message)" -ForegroundColor Red
}
$failCount = Invoke-Status
Invoke-Report
if ($phaseError -or $failCount) { exit 1 } else { exit 0 }
