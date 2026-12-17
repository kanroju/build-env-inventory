<#
.SYNOPSIS
    取得したビルド環境の情報を、1つのレポート (build-env-report.md / .json) にまとめる。

.DESCRIPTION
    各ステップの出力を読み、次の内容を書き出す。読めないもの (未実行のステップ) は「未取得」として飛ばす。

      1. 対象と元データ
      2. ビルドに使われたツール   … 実際に呼ばれたコンパイラ・リンカ・リソースコンパイラなどの実体と版、MSBuild
      3. 固定する版                … VS / MSVC / PlatformToolset / Windows SDK / MFC
      4. コンパイラ・リンカのオプション … 構成ごと・ツールごとの実際のコマンドライン (入力ファイルを除き、パスを $(...) に置き換え)
      5. プロジェクト設定          … vcxproj の設定ごとの値
      6. 成果物                    … 基準ビルドの PE ヘッダー (Machine / LinkerVersion / Subsystem) と依存 DLL
      7. 外部依存                  … 仕分け表で Repo / Package / Image / Props にしたもの
      8. 再現先のイメージ          … OS・ロケール、Build Tools とコンポーネント、レイアウト、Packer の変数、VHDX、
                                     VM 内で取った棚卸し (あれば) と仕様の照合
      9. 検証結果                  … ホスト検証・VM ビルドの比較結果

.PARAMETER InventoryPath
    Collect-BuildEnv.ps1 の出力フォルダ、または zip。

.PARAMETER OutDir
    出力先。build-env-report.md と build-env-report.json を書く。

.EXAMPLE
    .\New-BuildEnvReport.ps1 -InventoryPath ..\work\MyApp\inventory\PC_20261201-170000.zip -SpecDir ..\work\MyApp\spec -OutDir ..\work\MyApp
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $InventoryPath,
    [Parameter(Mandatory)] [string] $OutDir,
    [string]   $SpecDir,
    [string]   $TriageCsv,
    [string]   $BaselineDir,
    [string]   $HostVerifyDir,
    [string]   $VmBuildDir,
    [string]   $PackerDir,
    [string]   $PkrVars,
    [string]   $LayoutPath,
    [string]   $ParentVhdx,
    [string[]] $Tags
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
if ($Tags) { $Tags = @($Tags -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

function Test-Given([string]$p) { $p -and (Test-Path -LiteralPath $p) }

# --- 棚卸しの読み込み ---------------------------------------------------------------
$InventoryPath = (Resolve-Path $InventoryPath).Path
if ($InventoryPath -like '*.zip') {
    $sibling = $InventoryPath -replace '\.zip$', ''
    if (Test-Path (Join-Path $sibling 'summary.json')) { $inv = $sibling }
    else {
        $inv = Join-Path $env:TEMP ("inv_" + [IO.Path]::GetFileNameWithoutExtension($InventoryPath))
        if (-not (Get-ChildItem $inv -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1)) { Expand-Archive $InventoryPath $inv -Force }   # 中身が消えた展開先 (%TEMP% の掃除など) は展開し直す
    }
} else { $inv = $InventoryPath }

function Read-CsvAt([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    if ((Get-Content -LiteralPath $p -TotalCount 1 -Encoding UTF8) -eq '(none)') { return @() }
    @(Import-Csv -LiteralPath $p -Encoding UTF8)
}
function Read-Csv([string]$rel) { Read-CsvAt (Join-Path $inv $rel) }
function Read-JsonAt([string]$p) {
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    Get-Content -LiteralPath $p -Raw -Encoding UTF8 | ConvertFrom-Json
}
function Get-Prop($o, [string]$name) {
    if ($null -eq $o) { return $null }
    $pr = $o.PSObject.Properties[$name]
    if ($pr) { $pr.Value } else { $null }
}

$summary   = Read-JsonAt (Join-Path $inv 'summary.json')
$sys       = Read-JsonAt (Join-Path $inv '1-installed\system\system.json')
$vsInst    = @(Read-Csv '1-installed\visualstudio\vs-instances.csv')
$toolsUsed = @(Read-Csv '2-build\build-logs\tools-used.csv')
$cmdlines  = @(Read-Csv '2-build\build-logs\tool-commandlines.csv')
$settings  = @(Read-Csv '2-build\projects\project-settings.csv')
$results   = @(Read-Csv '2-build\build-logs\build-results.csv')
$msbuild   = @()
$p = Join-Path $inv '2-build\build-logs\msbuild-path.txt'
# Get-Content の文字列は PSPath などの隠しプロパティを持ち、PS 5.1 の ConvertTo-Json が深く辿って止まらなくなるので、素の文字列にする
if (Test-Path $p) { $msbuild = @(Get-Content $p -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { [string]$_.ToString() }) }
$repoRoot = Get-Prop (Get-Prop $summary 'Parameters') 'RepoRoot'
$solution = Get-Prop (Get-Prop $summary 'Parameters') 'Solution'
if (-not $Tags) { $Tags = @($results | ForEach-Object { $_.Tag }) }

$spec = $null
if ($SpecDir) { $spec = Read-JsonAt (Join-Path $SpecDir 'build-spec.json') }

# --- パスを MSBuild のマクロ風に置き換える (構成・マシンをまたいで比べやすくする) ----------
$pathMacros = New-Object System.Collections.Generic.List[object]
function Add-Macro([string]$path, [string]$macro) {
    if ($path) { $pathMacros.Add([pscustomobject]@{ Path = $path.TrimEnd('\'); Macro = $macro }) }
}
foreach ($t in $toolsUsed) {
    if ($t.Path -match '^(?<d>.+\\VC\\Tools\\MSVC\\[\d.]+)\\') { Add-Macro $Matches['d'] '$(VCToolsInstallDir)' }
}
foreach ($v in $vsInst) { Add-Macro $v.InstallPath '$(VSInstallDir)' }
Add-Macro "${env:ProgramFiles(x86)}\Windows Kits\10" '$(WindowsSdkDir)'
Add-Macro 'C:\Program Files (x86)\Windows Kits\10' '$(WindowsSdkDir)'
if ($repoRoot) { Add-Macro $repoRoot '$(SourceRoot)' }
$sortedMacros = @($pathMacros | Sort-Object { $_.Path.Length } -Descending)
function Convert-Paths([string]$s) {
    foreach ($m in $sortedMacros) {
        $s = [regex]::Replace($s, [regex]::Escape($m.Path), $m.Macro.Replace('$', '$$'), 'IgnoreCase')
    }
    $s
}

# --- 1. ビルドに使われたツール ---------------------------------------------------------
$roles = [ordered]@{
    'cl.exe' = 'コンパイラ'; 'link.exe' = 'リンカ'; 'lib.exe' = 'ライブラリアン'; 'rc.exe' = 'リソースコンパイラ'
    'cvtres.exe' = 'リソース変換'; 'mt.exe' = 'マニフェストツール'; 'midl.exe' = 'MIDL コンパイラ'
    'ml.exe' = 'アセンブラ (x86)'; 'ml64.exe' = 'アセンブラ (x64)'; 'signtool.exe' = '署名'
}
$tools = @(foreach ($t in $toolsUsed) {
    $leaf = (Split-Path $t.Path -Leaf).ToLower()
    $hostArch = ''; $targetArch = ''; $from = ''
    if ($t.Path -match '\\bin\\Host(?<h>[^\\]+)\\(?<t>[^\\]+)\\[^\\]+$') { $hostArch = $Matches['h']; $targetArch = $Matches['t'] }
    if ($t.Path -match '\\VC\\Tools\\MSVC\\(?<v>[\d.]+)\\') { $from = "MSVC $($Matches['v'])" }
    elseif ($t.Path -match '\\Windows Kits\\10\\bin\\(?<v>[\d.]+)\\(?<a>[^\\]+)\\') { $from = "Windows SDK $($Matches['v'])"; $hostArch = $Matches['a'] }
    elseif ($t.Path -match '\\Windows Kits\\10\\bin\\(?<a>[^\\]+)\\') { $from = 'Windows SDK'; $hostArch = $Matches['a'] }
    $role = $roles[$leaf]; if (-not $role) { $role = '' }
    [pscustomobject]@{
        Tool = $leaf; Role = $role; FileVersion = ($t.FileVersion -replace '\s*\(.*\)$', '')
        Source = $from; Host = $hostArch; Target = $targetArch; Path = $t.Path
    }
}) | Sort-Object @{ e = { $i = [array]::IndexOf(@($roles.Keys), $_.Tool); if ($i -lt 0) { 99 } else { $i } } }, Target, Path

# --- 2. コマンドライン (オプション) ------------------------------------------------------
# 1つのコマンドラインを、exe とその後の引数に分け、引数をトークンに分ける。
function Split-Args([string]$s) {
    @([regex]::Matches($s, '(?:[^\s"]+|"[^"]*")+') | ForEach-Object { $_.Value })
}
$optionSets = @(foreach ($c in $cmdlines) {
    $line = $c.CommandLine
    if ($line -match '(?i)\\Tracker\.exe\b') { continue }   # FileTracker 経由の行は同じ内容の重複
    if ($line -notmatch "(?i)^(?<exe>.*?\\$([regex]::Escape($c.Tool)))(?=\s|`"|$)\s*(?<args>.*)$") { continue }
    $exe = $Matches['exe'].Trim('"'); $argText = $Matches['args']
    $kept = New-Object System.Collections.Generic.List[string]
    $toks = @(Split-Args $argText)
    for ($i = 0; $i -lt $toks.Count; $i++) {
        $tok = $toks[$i]
        if ($tok -match '^[/-]') {
            # 値を次のトークンで取るスイッチ (/D NAME, /I dir など) は値ごと1つにする
            if ($tok -cmatch '^[/-](D|U|I|FI|AI)$' -and $i + 1 -lt $toks.Count -and $toks[$i + 1] -notmatch '^[/-]') {
                $tok = "$tok $($toks[$i + 1])"; $i++
            }
            $kept.Add((Convert-Paths $tok))
        } elseif ($c.Tool -eq 'link.exe' -and $tok -match '(?i)\.lib"?$' -and $tok -notmatch '\\') {
            $kept.Add($tok)   # リンカに渡すライブラリ名は残す。入力ファイル (ソース・obj・res) は除く
        }
    }
    [pscustomobject]@{
        Build = $c.Build; Tool = $c.Tool; Exe = $exe
        Tokens = @($kept); Options = (@($kept) -join ' ')
    }
})
$optionGroups = @($optionSets | Group-Object Build, Tool, Options | ForEach-Object {
    $f = $_.Group[0]
    [pscustomobject]@{ Build = $f.Build; Tool = $f.Tool; Exe = $f.Exe; Count = $_.Count; Options = $f.Options }
} | Sort-Object Build, @{ e = { $i = [array]::IndexOf(@($roles.Keys), $_.Tool); if ($i -lt 0) { 99 } else { $i } } }, Options)

# 構成をまたいで、主なオプションを抜き出して一覧にする
$keyPatterns = [ordered]@{
    'cl.exe'   = '^/(D |std:|M[DT]d?$|O[12dxsit]$|GL$|arch:|EH|Zc:|permissive|W[0-4X]$|WX|utf-8|source-charset|execution-charset|fp:|Gy|Z[7iI]$|guard:|Qspectre|sdl|analyze|openmp|clr)'
    'link.exe' = '^/(MACHINE|SUBSYSTEM|LTCG(:|$)|OPT:|DEBUG|INCREMENTAL|DYNAMICBASE|NXCOMPAT|HIGHENTROPYVA|SAFESEH|GUARD|CETCOMPAT|LARGEADDRESSAWARE|DLL$|MANIFESTUAC|DELAYLOAD|NODEFAULTLIB|ENTRY|STACK|BASE)'
    'lib.exe'  = '^/(MACHINE|LTCG|SUBSYSTEM)'
    'rc.exe'   = '^/(D |l|c\d|n$)'
}
$keyOptions = @(foreach ($g in ($optionSets | Group-Object Build, Tool)) {
    $f = $g.Group[0]
    $pat = $keyPatterns[$f.Tool]
    if (-not $pat) { continue }
    $opts = @($g.Group | ForEach-Object { $_.Tokens } | Where-Object { $_ -match "(?i)$pat" } | Sort-Object -Unique)
    [pscustomobject]@{ Build = $f.Build; Tool = $f.Tool; Options = ($opts -join ' ') }
})

# --- 3. プロジェクト設定 -----------------------------------------------------------------
$settingSummary = @($settings | Where-Object { $_.Value } | Group-Object Setting | ForEach-Object {
    $vals = @($_.Group | Group-Object Value | Sort-Object Count -Descending | ForEach-Object {
        [pscustomobject]@{ Value = $_.Name; Count = $_.Count; Projects = @($_.Group | ForEach-Object { $_.File } | Sort-Object -Unique) }
    })
    [pscustomobject]@{ Setting = $_.Name; Values = $vals }
} | Sort-Object Setting)

# --- 4. 成果物 (基準) --------------------------------------------------------------------
$artifacts = @()
if (Test-Given $BaselineDir) {
    $artifacts = @(foreach ($f in (Get-ChildItem $BaselineDir -Filter *.json | Sort-Object Name)) {
        $r = Read-JsonAt $f.FullName
        foreach ($a in @(Get-Prop $r 'Files')) {
            if ($null -eq $a) { continue }
            $h = Get-Prop $a 'Headers'
            [pscustomobject]@{
                Build = $f.BaseName; File = $a.RelativePath; Size = $a.Size; Sha256 = $a.Sha256
                Machine = Get-Prop $h 'Machine'; LinkerVersion = Get-Prop $h 'LinkerVersion'
                Subsystem = Get-Prop $h 'Subsystem'; OSVersion = Get-Prop $h 'OSVersion'; FileType = Get-Prop $h 'FileType'
                Dependents = @(Get-Prop $a 'Dependents' | Where-Object { $_ })
            }
        }
    })
}

# --- 5. 外部依存 (仕分け表) ---------------------------------------------------------------
$triage = @(); $triageCount = @()
if (Test-Given $TriageCsv) {
    $triage = @(Import-Csv $TriageCsv -Encoding UTF8)
    $triageCount = @($triage | Group-Object { if ($_.Decision.Trim()) { $_.Decision.Trim() } else { '(未記入)' } } |
                     Sort-Object Name | ForEach-Object { [pscustomobject]@{ Decision = $_.Name; Count = $_.Count } })
}
$deps = @($triage | Where-Object { $_.Decision.Trim() -in 'Repo', 'Package', 'Image', 'Props' -or -not $_.Decision.Trim() } |
          ForEach-Object {
              $d = $_.Decision.Trim(); if (-not $d) { $d = '(未記入)' }
              [pscustomobject]@{ Id = $_.Id; Decision = $d; Kind = $_.Kind; Item = $_.Item; Notes = $_.Notes }
          })

# --- 6. 再現先のイメージ -----------------------------------------------------------------
$image = [ordered]@{}

# OS
$os = Get-Prop $spec 'Os'
$image.Os = [ordered]@{
    Caption        = Get-Prop $os 'Caption'
    Version        = Get-Prop $os 'Version'
    DisplayVersion = Get-Prop $sys 'DisplayVersion'
    UBR            = Get-Prop $sys 'UBR'
    Architecture   = Get-Prop $sys 'OSArchitecture'
    UiLocale       = Get-Prop $os 'UiLocale'
    SystemLocale   = Get-Prop $os 'SystemLocale'
    CodePage       = Get-Prop $os 'CodePage'
    TimeZone       = Get-Prop $os 'TimeZone'
}
if (-not $os -and $sys) {
    $image.Os.Caption = $sys.OSCaption; $image.Os.Version = $sys.OSVersion; $image.Os.UiLocale = $sys.Locale
    $image.Os.SystemLocale = $sys.SystemLocale; $image.Os.CodePage = $sys.CodePageANSI; $image.Os.TimeZone = $sys.TimeZone
}

# Visual Studio Build Tools
$vsconfig = $null; $removed = @()
if ($SpecDir) {
    $vsconfig = Read-JsonAt (Join-Path $SpecDir 'build.vsconfig')
    $rp = Join-Path $SpecDir 'removed-components.txt'
    if (Test-Path $rp) { $removed = @(Get-Content $rp -Encoding UTF8 | Where-Object { $_.Trim() } | ForEach-Object { [string]$_.ToString() }) }
}
$image.BuildTools = [ordered]@{
    Version           = Get-Prop $spec 'VisualStudioDisplay'
    FullVersion       = Get-Prop $spec 'VisualStudioVersion'
    VersionRange      = Get-Prop $spec 'VsVersionRange'
    SourceProduct     = Get-Prop $spec 'VisualStudioProduct'
    InstallPath       = 'C:\BuildTools'
    Components        = @(Get-Prop $vsconfig 'components')
    RemovedComponents = $removed
}

# レイアウト
$image.Layout = $null
if ($LayoutPath) {
    $m = Read-JsonAt (Join-Path $LayoutPath 'layout-manifest.json')
    $iso = "$LayoutPath.iso"
    $image.Layout = [ordered]@{
        Path = $LayoutPath; Exists = [bool]$m
        Bootstrapper = Get-Prop $m 'Bootstrapper'; BootstrapperVersion = Get-Prop $m 'BootstrapperVersion'
        BootstrapperSha256 = Get-Prop $m 'BootstrapperSha256'; Languages = @(Get-Prop $m 'Languages')
        FileCount = Get-Prop $m 'FileCount'; TotalSizeGB = Get-Prop $m 'TotalSizeGB'
        VerifyExitCode = Get-Prop $m 'VerifyExitCode'
        Iso = $iso; IsoExists = (Test-Path -LiteralPath $iso)
    }
}

# Packer の変数 (build-vm.pkr.hcl の既定値に vm.pkrvars.hcl を重ねる。パスワード類は出さない)
$secret = 'admin_password', 'product_key'
$vars = [ordered]@{}
if ($PackerDir) {
    $hcl = Join-Path $PackerDir 'build-vm.pkr.hcl'
    if (Test-Path $hcl) {
        $text = Get-Content $hcl -Raw -Encoding UTF8
        foreach ($mm in [regex]::Matches($text, 'variable\s+"(?<n>[^"]+)"\s*\{(?<b>[^{}]*)\}')) {
            $n = $mm.Groups['n'].Value
            if ($n -in $secret) { continue }
            $d = [regex]::Match($mm.Groups['b'].Value, '(?m)\bdefault\s*=\s*(?<v>"[^"]*"|[^\s#}]+)')
            $vars[$n] = [ordered]@{ Value = $(if ($d.Success) { $d.Groups['v'].Value.Trim('"') } else { '' }); From = $(if ($d.Success) { '既定値' } else { '(必須・未設定)' }) }
        }
    }
}
$pkrExists = Test-Given $PkrVars
if ($pkrExists) {
    foreach ($l in (Get-Content $PkrVars -Encoding UTF8)) {
        if ($l -match '^\s*(?<n>[A-Za-z_][\w]*)\s*=\s*(?<v>"[^"]*"|[^#\s]+)') {
            $n = $Matches['n']; if ($n -in $secret) { continue }
            $vars[$n] = [ordered]@{ Value = $Matches['v'].Trim('"'); From = (Split-Path $PkrVars -Leaf) }
        }
    }
}
$image.PackerVariables = $vars
$image.PackerVarsFile  = $(if ($pkrExists) { $PkrVars } else { '' })
$image.Unresolved      = @($vars.Keys | Where-Object { $vars[$_].Value -match 'REPLACE_ME' -or $vars[$_].From -eq '(必須・未設定)' })

# VM に焼き込む外部依存
$image.ImageDependencies = @($triage | Where-Object { $_.Decision.Trim() -eq 'Image' } | ForEach-Object { [pscustomobject]@{ Kind = $_.Kind; Item = $_.Item; Notes = $_.Notes } })
$image.DepsScript = ''
if ($PackerDir) {
    $ds = Join-Path $PackerDir 'deps\install.ps1'
    if (Test-Path $ds) {
        $active = @(Get-Content $ds -Encoding UTF8 | Where-Object { $_.Trim() -and $_.Trim() -notmatch '^(#|<#|#>|param\(|\$ErrorActionPreference|Write-Host|exit\b)' })
        $image.DepsScript = "$ds (手順 $($active.Count) 行)"
    }
}

# VHDX
$image.Vhdx = $null
if ($ParentVhdx) {
    $vi = Get-Item -LiteralPath $ParentVhdx -ErrorAction SilentlyContinue
    $image.Vhdx = [ordered]@{
        Path = $ParentVhdx; Exists = [bool]$vi
        SizeGB = $(if ($vi) { [math]::Round($vi.Length / 1GB, 2) } else { $null })
        LastWriteTime = $(if ($vi) { $vi.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss') } else { $null })
    }
}

# VM の中で取った棚卸し (packer\output-<vm_name>-vm-inventory.zip)
$image.VmInventory = $null
$vmName = $(if ($vars.Contains('vm_name')) { $vars['vm_name'].Value } else { '' })
if ($PackerDir -and $vmName) {
    $vz = Join-Path $PackerDir "output-$vmName-vm-inventory.zip"
    if (Test-Path $vz) {
        $vd = Join-Path $env:TEMP ("vminv_" + (Get-FileHash $vz -Algorithm SHA256).Hash.Substring(0, 12))
        if (-not (Get-ChildItem $vd -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1)) { Expand-Archive $vz $vd -Force }   # 中身が消えた展開先 (%TEMP% の掃除など) は展開し直す
        $root = Get-ChildItem $vd -Recurse -Filter summary.json | Select-Object -First 1
        $base = $(if ($root) { $root.DirectoryName } else { $vd })
        $vvs  = @(Read-CsvAt (Join-Path $base '1-installed\visualstudio\vs-instances.csv'))
        $vtl  = @(Read-CsvAt (Join-Path $base '1-installed\toolsets-sdks\msvc-toolsets.csv') | Where-Object Kind -eq 'MSVC')
        $vsdk = @(Read-CsvAt (Join-Path $base '1-installed\toolsets-sdks\windows-sdks.csv') | Where-Object Part -eq 'Include')
        $vsys = Read-JsonAt (Join-Path $base '1-installed\system\system.json')
        $checks = @()
        if ($spec) {
            $vsVers = @($vvs | ForEach-Object { $_.InstallVersion })
            $prefix = Get-Prop $spec 'VsVersionMatchPrefix'   # VS 2017 は 15.9 まで一致すればよい (Install-FromLayout.ps1 と同じ)
            $checks += [pscustomobject]@{ Item = 'Visual Studio'; Spec = $spec.VisualStudioVersion; Vm = ($vsVers -join ', '); Ok = ($vsVers -contains $spec.VisualStudioVersion -or
                            ($prefix -and $spec.VisualStudioVersion -like "$prefix.*" -and @($vsVers -like "$prefix.*").Count -gt 0)) }
            $msvc = @($vtl | ForEach-Object { $_.Version })
            $checks += [pscustomobject]@{ Item = 'MSVC'; Spec = $spec.MsvcToolsVersion; Vm = ($msvc -join ', '); Ok = ($msvc -contains $spec.MsvcToolsVersion) }
            $sdks = @($vsdk | ForEach-Object { $_.Version })
            $checks += [pscustomobject]@{ Item = 'Windows SDK'; Spec = $spec.WindowsSdkVersion; Vm = ($sdks -join ', '); Ok = ($sdks -contains $spec.WindowsSdkVersion) }
            if ($vsys -and $os) {
                foreach ($k in @(@('UiLocale', 'Locale'), @('SystemLocale', 'SystemLocale'), @('CodePage', 'CodePageANSI'), @('TimeZone', 'TimeZone'))) {
                    $sv = "$(Get-Prop $os $k[0])"; $vv = "$(Get-Prop $vsys $k[1])"
                    $checks += [pscustomobject]@{ Item = $k[0]; Spec = $sv; Vm = $vv; Ok = ($sv -eq $vv) }
                }
            }
        }
        $image.VmInventory = [ordered]@{
            Zip = $vz; OS = "$(Get-Prop $vsys 'OSCaption') $(Get-Prop $vsys 'OSVersion')".Trim()
            CollectedAt = Get-Prop $vsys 'CollectedAt'; Checks = $checks
        }
    }
}

# --- 7. 検証結果 -------------------------------------------------------------------------
function Get-CompareLine([string]$md) {
    $line = Get-Content $md -Encoding UTF8 | Where-Object { $_ -like '- 結果:*' } | Select-Object -First 1
    "$line" -replace '^- 結果:\s*', ''
}
function Test-CompareOk([string]$r) { $r -and -not ($r -split '\s+' | Where-Object { $_ -and $_ -notmatch '^(Identical|Match)=' }) }
$verify = @()
if (Test-Given $HostVerifyDir) {
    foreach ($t in $Tags) {
        $cmp = Join-Path $HostVerifyDir "$t\compare.md"
        $r = $(if (Test-Path $cmp) { Get-CompareLine $cmp } else { '(compare.md なし)' })
        $verify += [pscustomobject]@{ Where = 'ホスト'; Build = $t; Result = $r; Ok = [bool](Test-CompareOk $r); Path = $cmp }
    }
}
if (Test-Given $VmBuildDir) {
    $run = Get-ChildItem $VmBuildDir -Directory | Sort-Object LastWriteTime | Select-Object -Last 1
    if ($run) {
        foreach ($t in $Tags) {
            $cmp = @(Get-ChildItem $run.FullName -Recurse -Filter compare.md | Where-Object { $_.Directory.Name -eq $t }) | Select-Object -First 1
            $r = $(if ($cmp) { Get-CompareLine $cmp.FullName } else { '(compare.md なし)' })
            $verify += [pscustomobject]@{ Where = "VM ($($run.Name))"; Build = $t; Result = $r; Ok = [bool](Test-CompareOk $r); Path = $(if ($cmp) { $cmp.FullName } else { $run.FullName }) }
        }
    }
}

# --- 出力: JSON --------------------------------------------------------------------------
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$Utf8Bom = New-Object Text.UTF8Encoding($true)
$report = [ordered]@{
    GeneratedAt  = (Get-Date).ToString('o')
    Inventory    = $InventoryPath
    Solution     = $solution
    Builds       = $Tags
    CollectedOn  = [ordered]@{ Computer = Get-Prop $sys 'ComputerName'; CollectedAt = Get-Prop $sys 'CollectedAt' }
    MSBuild      = [ordered]@{ Path = $(if ($msbuild.Count) { $msbuild[0] } else { '' }); Version = $(if ($msbuild.Count -gt 1) { $msbuild[1] } else { '' }) }
    Tools        = $tools
    Spec         = $(if ($spec) { [ordered]@{
                        VisualStudio = $spec.VisualStudioDisplay; VisualStudioVersion = $spec.VisualStudioVersion
                        MsvcToolsVersion = $spec.MsvcToolsVersion; PlatformToolsets = @($spec.PlatformToolsets)
                        WindowsSdkVersion = $spec.WindowsSdkVersion; LegacySdks = @($spec.LegacySdks)
                        UseOfMfc = @($spec.UseOfMfc); CharacterSets = @($spec.CharacterSets) } } else { $null })
    KeyOptions   = $keyOptions
    CommandLines = $optionGroups
    ProjectSettings = $settingSummary
    Artifacts    = $artifacts
    Dependencies = [ordered]@{ Counts = $triageCount; Items = $deps }
    Image        = $image
    Verification = $verify
}
$jsonPath = Join-Path $OutDir 'build-env-report.json'
[IO.File]::WriteAllText($jsonPath, ($report | ConvertTo-Json -Depth 8), $Utf8Bom)

# --- 出力: Markdown ----------------------------------------------------------------------
function Esc($v) { ("$v" -replace '\|', '\|' -replace "`r?`n", ' ') }
function Show($v) { if ($null -eq $v -or "$v" -eq '') { '—' } else { Esc $v } }
$md = New-Object System.Collections.Generic.List[string]
function W([string[]]$lines) { foreach ($l in $lines) { $md.Add($l) } }

W "# ビルド環境レポート", ''
W "- 生成: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
W "- ソリューション: $(Show $solution)"
W "- 構成: $(Show ($Tags -join ', '))"
W "- 元データ: $InventoryPath (取得: $(Show (Get-Prop $sys 'ComputerName')) / $(Show (Get-Prop $sys 'CollectedAt')))"
W '- パスの表記: `$(VCToolsInstallDir)` = MSVC ツールセットのフォルダ、`$(VSInstallDir)` = VS のインストール先、`$(WindowsSdkDir)` = Windows Kits\10、`$(SourceRoot)` = 対象のソース'
W ''

W '## 1. ビルドに使われたツール', ''
W '実際のビルドログに出たコマンドの実体です (棚卸しの Rebuild 時)。', ''
if ($tools) {
    W '| 役割 | ツール | 版 (FileVersion) | 由来 | ホスト | ターゲット | パス |', '|---|---|---|---|---|---|---|'
    foreach ($t in $tools) { W "| $(Show $t.Role) | $($t.Tool) | $(Show $t.FileVersion) | $(Show $t.Source) | $(Show $t.Host) | $(Show $t.Target) | ``$($t.Path)`` |" }
} else { W '- 未取得 (棚卸しでビルドを実行していない)' }
W ''
if ($msbuild.Count) { W "- MSBuild: ``$($msbuild[0])`` $(if ($msbuild.Count -gt 1) { $msbuild[1] })", '' }

W '## 2. 固定する版', ''
if ($spec) {
    W '| 項目 | 値 |', '|---|---|'
    W "| Visual Studio | $($spec.VisualStudioDisplay) ($($spec.VisualStudioVersion)) $($spec.VisualStudioProduct) |"
    W "| MSVC ツールセット (VCToolsVersion) | $($spec.MsvcToolsVersion) |"
    W "| PlatformToolset | $(Show (@($spec.PlatformToolsets) -join ', ')) |"
    W "| Windows SDK (WindowsTargetPlatformVersion) | $($spec.WindowsSdkVersion) |"
    W "| 旧 SDK | $(Show (@($spec.LegacySdks) -join ', ')) |"
    W "| MFC / 文字セット | $(Show (@($spec.UseOfMfc) -join ', ')) / $(Show (@($spec.CharacterSets) -join ', ')) |"
} else { W '- 未取得 (Spec フェーズ未実行)' }
W ''

W '## 3. コンパイラ・リンカのオプション', ''
if ($keyOptions) {
    W '### 主なオプション (構成ごと)', ''
    W '| 構成 | ツール | オプション |', '|---|---|---|'
    foreach ($k in ($keyOptions | Sort-Object Build, Tool)) { W "| $($k.Build) | $($k.Tool) | ``$(Esc $k.Options)`` |" }
    W ''
}
if ($optionGroups) {
    W '### コマンドライン (入力ファイルを除いたもの)', ''
    W '同じ内容のものは1つにまとめ、件数を付けています。', ''
    foreach ($b in ($optionGroups | Group-Object Build)) {
        W "#### $($b.Name)", ''
        foreach ($tg in ($b.Group | Group-Object Tool)) {
            W "**$($tg.Name)** ``$(Convert-Paths $tg.Group[0].Exe)``", '', '```text'
            foreach ($o in $tg.Group) { W "[$($o.Count)] $($o.Options)" }
            W '```', ''
        }
    }
} else { W '- 未取得', '' }

W '## 4. プロジェクト設定', ''
if ($settingSummary) {
    W '| 設定 | 値 (件数) |', '|---|---|'
    foreach ($s in $settingSummary) {
        W "| $($s.Setting) | $((@($s.Values | ForEach-Object { "``$(Esc $_.Value)`` ($($_.Count))" })) -join '<br>') |"
    }
} else { W '- 未取得' }
W ''

W '## 5. 成果物 (基準ビルド)', ''
if ($artifacts) {
    W '| 構成 | ファイル | 種類 | Machine | LinkerVersion | Subsystem | OSVersion | 依存 DLL |', '|---|---|---|---|---|---|---|---|'
    foreach ($a in $artifacts) {
        $dep = @($a.Dependents | Where-Object { $_ -notmatch '^api-ms-win-' })
        W "| $($a.Build) | $(Esc $a.File) | $(Show $a.FileType) | $(Show $a.Machine) | $(Show $a.LinkerVersion) | $(Show $a.Subsystem) | $(Show $a.OSVersion) | $(Show ($dep -join ', ')) |"
    }
} else { W '- 未取得 (Baseline フェーズ未実行)' }
W ''

W '## 6. 外部依存 (仕分け表)', ''
if ($triage) {
    W ("- 件数: " + ((@($triageCount | ForEach-Object { "$($_.Decision) $($_.Count)" })) -join ' / ')), ''
    if ($deps) {
        W '再現先で用意が必要なもの (Repo / Package / Image / Props) と未記入のもの:', ''
        W '| # | 判断 | 種類 | 項目 | メモ |', '|---|---|---|---|---|'
        foreach ($d in $deps) { W "| $($d.Id) | $($d.Decision) | $($d.Kind) | $(Esc $d.Item) | $(Show $d.Notes) |" }
    } else { W '- 再現先で用意が必要な外部依存はありません (すべて OK / Remove)' }
} else { W '- 未取得 (Triage フェーズ未実行)' }
W ''

W '## 7. 再現先のイメージ', ''
W '### OS とロケール', ''
W '| 項目 | 値 |', '|---|---|'
W "| OS (元マシン) | $(Show $image.Os.Caption) $(Show $image.Os.Version) $(if ($image.Os.DisplayVersion) { "($($image.Os.DisplayVersion), UBR $($image.Os.UBR))" }) $(Show $image.Os.Architecture) |"
$imgName = $(if ($vars.Contains('image_name')) { $vars['image_name'].Value } else { '' })
W "| OS (VM のイメージ) | $(Show $imgName) |"
W "| UI 言語 / システムロケール | $(Show $image.Os.UiLocale) / $(Show $image.Os.SystemLocale) |"
W "| ANSI コードページ | $(Show $image.Os.CodePage) |"
W "| タイムゾーン | $(Show $image.Os.TimeZone) |"
W ''
W '### Visual Studio Build Tools', ''
W '| 項目 | 値 |', '|---|---|'
W "| 版 | $(Show $image.BuildTools.Version) ($(Show $image.BuildTools.FullVersion)) 範囲 $(Show $image.BuildTools.VersionRange) |"
W "| 元マシンの製品 | $(Show $image.BuildTools.SourceProduct) |"
W "| VM のインストール先 | $($image.BuildTools.InstallPath) |"
W "| コンポーネント (build.vsconfig) | $(Show (@($image.BuildTools.Components) -join '<br>')) |"
W "| 外したコンポーネント | $($removed.Count) 件 (removed-components.txt) |"
W ''
W '### オフラインレイアウト', ''
if ($image.Layout) {
    $L = $image.Layout
    W '| 項目 | 値 |', '|---|---|'
    W "| 場所 | $($L.Path) $(if (-not $L.Exists) { '(layout-manifest.json なし)' }) |"
    W "| ブートストラッパー | $(Show $L.Bootstrapper) $(Show $L.BootstrapperVersion) |"
    W "| SHA256 | $(Show $L.BootstrapperSha256) |"
    W "| 言語 | $(Show (@($L.Languages) -join ', ')) |"
    W "| ファイル数 / サイズ | $(Show $L.FileCount) / $(Show $L.TotalSizeGB) GB |"
    W "| --verify | $(if ($null -eq $L.VerifyExitCode) { '— (記録なし)' } elseif ($L.VerifyExitCode -eq 0) { 'OK (exit=0)' } else { "**失敗 (exit=$($L.VerifyExitCode))**" }) |"
    W "| ISO | $($L.Iso) $(if ($L.IsoExists) { '(あり)' } else { '(なし)' }) |"
} else { W '- 未作成 (Layout フェーズ未実行)' }
W ''
W '### Packer の変数', ''
if ($vars.Count) {
    W "変数ファイル: $(if ($pkrExists) { $PkrVars } else { '未作成 (Layout フェーズで作られます)' })。パスワードは載せていません。", ''
    W '| 変数 | 値 | 出所 |', '|---|---|---|'
    foreach ($k in $vars.Keys) { W "| $k | $(Show $vars[$k].Value) | $($vars[$k].From) |" }
    if ($image.Unresolved) { W '', "- **未設定:** $($image.Unresolved -join ', ')" }
} else { W '- 未取得' }
W ''
W '### VM に焼き込む外部依存', ''
if ($image.ImageDependencies) {
    foreach ($d in $image.ImageDependencies) { W "- $($d.Kind): $($d.Item)$(if ($d.Notes) { " — $($d.Notes)" })" }
} else { W '- なし (仕分け表で Image にしたものはありません)' }
if ($image.DepsScript) { W "- 手順: $($image.DepsScript)" }
W ''
W '### VM イメージ (VHDX)', ''
if ($image.Vhdx) {
    W "- $($image.Vhdx.Path) $(if ($image.Vhdx.Exists) { "($($image.Vhdx.SizeGB) GB, $($image.Vhdx.LastWriteTime))" } else { '(見つかりません)' })"
} else { W '- 未作成 (VmImage フェーズ未実行)' }
if ($image.VmInventory) {
    W '', "VM の中で取った棚卸し: $($image.VmInventory.Zip) ($(Show $image.VmInventory.OS), $(Show $image.VmInventory.CollectedAt))", ''
    W '| 項目 | 仕様 | VM | 判定 |', '|---|---|---|---|'
    foreach ($c in $image.VmInventory.Checks) { W "| $($c.Item) | $(Show $c.Spec) | $(Show $c.Vm) | $(if ($c.Ok) { 'OK' } else { '**不一致**' }) |" }
}
W ''

W '## 8. 検証結果', ''
if ($verify) {
    W '| 場所 | 構成 | 結果 | 判定 |', '|---|---|---|---|'
    foreach ($v in $verify) { W "| $($v.Where) | $($v.Build) | $(Show $v.Result) | $(if ($v.Ok) { 'OK' } else { '**FAIL**' }) |" }
} else { W '- 未実行 (HostVerify / VmBuild)' }

$mdPath = Join-Path $OutDir 'build-env-report.md'
[IO.File]::WriteAllLines($mdPath, [string[]]$md, $Utf8Bom)
Write-Host "ビルド環境レポート: $mdPath"
Write-Host "                    $jsonPath"
