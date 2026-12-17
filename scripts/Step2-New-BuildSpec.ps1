<#
.SYNOPSIS
    ステップ2: 既存環境を正として「バージョン固定の仕様」を書き出す。

.DESCRIPTION
    Collect-BuildEnv.ps1 の出力から、実際のビルドで使われた VS / MSVC ツールセット / Windows SDK /
    MFC の設定を読み取り、次のファイルを生成する。

      build-spec.json            … 固定する版の一覧 (以降のステップ3〜5がこれを読む)
      build.vsconfig             … Build Tools 用の最小構成 (レイアウト作成とインストールに使う)
      Directory.Build.props      … VCToolsVersion と WindowsTargetPlatformVersion を固定する
      Directory.Build.targets    … ずれていたらビルドを止めるガード
      removed-components.txt     … 既存の .vsconfig にあって最小構成から外したもの (見直し用)
      spec.md                    … 人が読む要約。要確認事項もここに出る

    判定の優先順位: ビルドログ (実際に使われたもの) > プロジェクト設定 > インストール済みの一覧。
    コンポーネント ID の対応付けは推測を含むので、spec.md の「要確認」を必ず見ること。

.PARAMETER InventoryPath
    Collect-BuildEnv.ps1 の出力フォルダ、または zip。

.PARAMETER OutDir
    出力先。既定は InventoryPath と同じ場所の spec フォルダ。

.EXAMPLE
    .\Step2-New-BuildSpec.ps1 -InventoryPath .\inventory\BUILDPC_20261201-170000.zip
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $InventoryPath,
    [string] $OutDir
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'VsVersions.ps1')

$InventoryPath = (Resolve-Path $InventoryPath).Path
if ($InventoryPath -like '*.zip') {
    $inv = Join-Path $env:TEMP ("inv_" + [IO.Path]::GetFileNameWithoutExtension($InventoryPath))
    if (-not (Get-ChildItem $inv -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1)) { Expand-Archive $InventoryPath $inv -Force }   # 中身が消えた展開先 (%TEMP% の掃除など) は展開し直す
} else { $inv = $InventoryPath }
if (-not $OutDir) { $OutDir = Join-Path (Split-Path $InventoryPath -Parent) 'spec' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$Utf8 = New-Object Text.UTF8Encoding($true)

function Read-Csv([string]$rel) {
    $p = Join-Path $inv $rel
    if (-not (Test-Path $p)) { return @() }
    if ((Get-Content $p -TotalCount 1) -eq '(none)') { return @() }
    @(Import-Csv $p -Encoding UTF8)
}
$todo  = New-Object System.Collections.Generic.List[string]   # 要確認事項
$notes = New-Object System.Collections.Generic.List[string]

$settings  = @(Read-Csv '2-build\projects\project-settings.csv')
$toolsUsed = @(Read-Csv '2-build\build-logs\tools-used.csv')
$pathsUsed = @(Read-Csv '2-build\build-logs\paths-used.csv')
$sys       = $null
$p = Join-Path $inv '1-installed\system\system.json'
if (Test-Path $p) { $sys = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json }
$vs = @()
$p = Join-Path $inv '1-installed\visualstudio\vswhere.json'
if (Test-Path $p) { $parsed = Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json; $vs = @($parsed) }

function Get-Values([string]$name) {
    @($settings | Where-Object { $_.Setting -eq $name -and $_.Value } | Select-Object -ExpandProperty Value | Sort-Object -Unique)
}

# --- MSVC ツールセット (実際に使われた cl.exe から) --------------------------
$msvcVersions = @($toolsUsed | Where-Object { $_.Path -match '\\cl\.exe$' } | ForEach-Object {
    if ($_.Path -match '\\MSVC\\(\d+\.\d+\.\d+)\\') { $Matches[1] }
    elseif ($_.Path -match 'Microsoft Visual Studio (\d+)\.0\\VC') { "legacy-v$($Matches[1])0" }
} | Sort-Object -Unique)
$clPaths = @($toolsUsed | Where-Object { $_.Path -match '\\cl\.exe$' } | Select-Object -ExpandProperty Path | Sort-Object -Unique)
$msvcSource = 'BuildLog'
if ($msvcVersions.Count -eq 0) {
    $todo.Add('ビルドログから cl.exe を特定できませんでした (ビルドを省略した?)。インストール済みの既定ツールセットで代用しています。')
    $def = @(Read-Csv '1-installed\toolsets-sdks\msvc-toolsets.csv' | Where-Object Kind -eq 'DefaultVCTools' | Select-Object -ExpandProperty Version)
    $msvcVersions = $def | Select-Object -First 1
    $msvcSource = 'InstalledDefault'
}
if (@($msvcVersions).Count -gt 1) { $todo.Add("複数の MSVC が使われています: $($msvcVersions -join ', ')。プロジェクトごとに意図したものか確認してください。") }
$msvc = @($msvcVersions)[0]

# --- VS インスタンス (cl.exe を含むもの) ---------------------------------------
$vsInst = $null
foreach ($i in $vs) { foreach ($c in $clPaths) { if ($c -like "$($i.installationPath)*") { $vsInst = $i } } }
if (-not $vsInst) {   # v140 などは cl.exe が VS の外にあるので、ビルドに使った MSBuild の場所で決める
    $p = Join-Path $inv '2-build\build-logs\msbuild-path.txt'
    $msbuildPath = if (Test-Path $p) { Get-Content $p -TotalCount 1 -Encoding UTF8 }
    foreach ($i in $vs) { if ("$msbuildPath" -like "$($i.installationPath)\*") { $vsInst = $i } }
}
if (-not $vsInst -and $vs.Count) { $vsInst = $vs | Sort-Object { [version]$_.installationVersion } | Select-Object -Last 1; $todo.Add('使われた VS インスタンスを特定できず、最新のものを採用しました。') }
$vsVersion = if ($vsInst) { $vsInst.installationVersion } else { '' }
$vsShort   = if ($vsInst -and $vsInst.PSObject.Properties['catalog']) { $vsInst.catalog.productDisplayVersion } else { $vsVersion }
$vsMajor = $null; $vsMinor = $null
if ($vsVersion -match '^(\d+)\.(\d+)') { $vsMajor = [int]$Matches[1]; $vsMinor = [int]$Matches[2] }
# その VS の標準ツールセットと、ブートストラッパーの入手先 (VsVersions.psd1)
$vsInfo = if ($vsMajor) { Get-VsInfo -Major $vsMajor }
if ($vsMajor -and -not $vsInfo) {
    $todo.Add("VS $vsShort (メジャー $vsMajor) は scripts\VsVersions.psd1 に載っていません。表に 1 行足してから仕様を作り直してください (標準ツールセット・ブートストラッパーの入手先が決まらないため)。")
    $vsInfo = [pscustomobject]@{ Year = ''; Toolset = ''; HistoryUrl = ''; FixedBootstrapper = ''; MatchPrefix = ''; SdkDesktopSuffix = @(); PinnedToolsId = $false }
}
$nativeToolset = if ($vsInfo) { $vsInfo.Toolset } else { $null }
$historyUrl    = if ($vsInfo) { $vsInfo.HistoryUrl } else { $null }
$matchPrefix   = if ($vsInfo) { $vsInfo.MatchPrefix } else { '' }
if ($matchPrefix -and $vsVersion -notlike "$matchPrefix.*") { $todo.Add("VS $($vsInfo.Year) $vsShort 用のブートストラッパーは入手できない見込みです (確認できたのは $matchPrefix の最新版だけ)。VS を $matchPrefix に更新してから棚卸しをやり直すことを検討してください。") }

# --- Windows SDK (ログで一番多く参照された版) ---------------------------------
# SDK 8.1 のビルドでも UCRT だけは Windows Kits\10 から来るので、ucrt は分けて数える
$sdkHits = @{}; $ucrtVersions = @()
foreach ($r in $pathsUsed) {
    if ($r.Directory -match 'Windows Kits\\10\\(?:Include|Lib)\\(10\.0\.\d+\.\d+)\\ucrt') { $ucrtVersions += $Matches[1] }
    elseif ($r.Directory -match 'Windows Kits\\(?:10\\(?:Include|Lib|bin)\\(?<v>10\.0\.\d+\.\d+)|(?<v>8\.1)\\(?:Include|Lib)\\)') {
        $v = $Matches['v']; if (-not $sdkHits.ContainsKey($v)) { $sdkHits[$v] = 0 }; $sdkHits[$v] += [int]$r.Hits
    }
}
$sdk = ($sdkHits.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1).Key
if ($sdkHits.Count -gt 1) { $todo.Add("ログに複数の Windows SDK が出ています: $(($sdkHits.Keys | Sort-Object) -join ', ')。$sdk を採用しました。") }
if (-not $sdk) {
    $w = Get-Values 'WindowsTargetPlatformVersion' | Where-Object { $_ -match '^(10\.0\.\d+\.\d+|8\.1)$' }
    $sdk = @($w)[0]
    $todo.Add("ビルドログから Windows SDK を特定できず、プロジェクト設定の値 ($sdk) を使いました。")
}
$ucrt = $null
if ($sdk -eq '8.1') {
    $ucrt = $ucrtVersions | Sort-Object { [version]$_ } | Select-Object -Last 1
    if ($ucrt) { $todo.Add("Windows SDK 8.1 のビルドで、UCRT は $ucrt が使われています。VM にも同じ版の UCRT が入ることを確認してください。") }
}
$legacySdk = @($pathsUsed | Where-Object { $_.Directory -match 'Microsoft SDKs\\Windows\\(v7\.\dA?|v8\.\dA?)' } | ForEach-Object { $Matches[1] } | Sort-Object -Unique)

# --- プロジェクト設定 ---------------------------------------------------------
$toolsets  = Get-Values 'PlatformToolset'
$useOfMfc  = Get-Values 'UseOfMfc'  | Where-Object { $_ -ne 'false' }
$useOfAtl  = Get-Values 'UseOfAtl'  | Where-Object { $_ -ne 'false' }
$charsets  = Get-Values 'CharacterSet'
$spectre   = Get-Values 'SpectreMitigation' | Where-Object { $_ -ne 'false' }
$clr       = Get-Values 'CLRSupport' | Where-Object { $_ -ne 'false' }
$needMfc   = @($useOfMfc).Count -gt 0
$needAtl   = $needMfc -or @($useOfAtl).Count -gt 0

# --- 既存の .vsconfig の読み込み ---------------------------------------------
# 版指定 ID は VS の版から組み立てず、使用した VS に実際に入っていた ID だけを候補にする。
$existing = @(); $existingUsed = @()
foreach ($f in Get-ChildItem (Join-Path $inv '1-installed\visualstudio') -Filter *.vsconfig -ErrorAction SilentlyContinue) {
    $c = @((Get-Content $f.FullName -Raw | ConvertFrom-Json).components)
    $existing += $c
    if ($vsVersion -and $f.BaseName -like "*_$vsVersion") { $existingUsed += $c }
}
$existing = @($existing | Sort-Object -Unique)
if (-not $existingUsed.Count) { $existingUsed = $existing }
$existingUsed = @($existingUsed | Sort-Object -Unique)

# 使った MSVC (14.NN) に一致する版指定 ID のうち、既存の .vsconfig に実在するもの
$msvcMmRe = $null
if ($msvc -match '^14\.(\d+)\.') { $msvcMmRe = [regex]::Escape("14.$($Matches[1])") }
function Get-PinnedIds([string]$suffixRe) {
    if (-not $msvcMmRe) { return @() }
    @($existingUsed | Where-Object { $_ -match "^Microsoft\.VisualStudio\.Component\.VC\.$msvcMmRe\.\d+\.\d+\.$suffixRe$" })
}

# --- コンポーネント ID の組み立て ---------------------------------------------
# VS の版から MSVC や版指定コンポーネントを推測しない。
# ビルドで使われた MSVC は VCToolsVersion として直接固定し、
# .vsconfig は標準 ID と、棚卸しで実在が確認できた ID だけに限定する。
$comp = New-Object System.Collections.Generic.List[string]
$comp.Add('Microsoft.VisualStudio.Workload.VCTools')
$comp.Add('Microsoft.VisualStudio.Component.VC.Tools.x86.x64')
$comp.Add('Microsoft.VisualStudio.Component.VC.CoreBuildTools')
if ($needAtl) { $comp.Add('Microsoft.VisualStudio.Component.VC.ATL') }
if ($needMfc) { $comp.Add('Microsoft.VisualStudio.Component.VC.ATLMFC') }
$pinned = @(Get-PinnedIds 'x86\.x64')
if ($needAtl) { $pinned += Get-PinnedIds 'ATL' }
if ($needMfc) { $pinned += Get-PinnedIds 'MFC' }
# VS 2017 の版指定 ID は形が違う (VC.Tools.14.15 など)
if ($vsInfo -and $vsInfo.PinnedToolsId -and $msvcMmRe) { $pinned += @($existingUsed | Where-Object { $_ -match "^Microsoft\.VisualStudio\.Component\.VC\.Tools\.$msvcMmRe$" }) }
foreach ($id in $pinned) { $comp.Add($id) }
if ($pinned.Count) { $notes.Add("MSVC $msvc の版指定コンポーネントが既存の .vsconfig にあったので追加しました: $($pinned -join ', ')") }
foreach ($t in $toolsets) {
    $base = $t -replace '_xp$', ''
    if ($t -like '*_xp') { $comp.Add('Microsoft.VisualStudio.Component.WinXP'); $todo.Add("$t はサポート終了済みです。レイアウトに含められるか確認してください。") }
    if ($base -eq $nativeToolset) { continue }   # VC.Tools.x86.x64 と ATL / ATLMFC に含まれる
    switch ($base) {
        'v142'    { $comp.Add('Microsoft.VisualStudio.Component.VC.14.29.16.11.x86.x64'); if ($needMfc) { $comp.Add('Microsoft.VisualStudio.Component.VC.14.29.16.11.MFC') } }
        'v141'    { $comp.Add('Microsoft.VisualStudio.Component.VC.v141.x86.x64');        if ($needMfc) { $comp.Add('Microsoft.VisualStudio.Component.VC.v141.MFC') } }
        'v140'    { $comp.Add('Microsoft.VisualStudio.Component.VC.140') }
        { $_ -match '^v1[0-3]\d$' } { $todo.Add("ツールセット $t は Build Tools では入手できません。旧 VS を別途イメージに入れる必要があります。") }
    }
}
if ($sdk -eq '8.1') { $comp.Add('Microsoft.VisualStudio.Component.Windows81SDK') }
elseif ($sdk -match '^10\.0\.(\d+)\.0$') {
    $b = [int]$Matches[1]
    $id = if ($b -ge 22000) { "Microsoft.VisualStudio.Component.Windows11SDK.$b" } else { "Microsoft.VisualStudio.Component.Windows10SDK.$b" }
    if ($vsInfo -and $b -in $vsInfo.SdkDesktopSuffix) { $id += '.Desktop' }   # VS 2017 では 15063 / 16299 だけ Desktop / UWP に分かれている
    $comp.Add($id)
}
if ($spectre) {
    $comp.Add('Microsoft.VisualStudio.Component.VC.Runtimes.x86.x64.Spectre'); if ($needMfc) { $comp.Add('Microsoft.VisualStudio.Component.VC.ATLMFC.Spectre') }
    $pinnedSpectre = @(Get-PinnedIds 'x86\.x64\.Spectre')
    if ($needMfc) { $pinnedSpectre += Get-PinnedIds 'MFC\.Spectre' }
    foreach ($id in $pinnedSpectre) { $comp.Add($id) }
    $todo.Add('SpectreMitigation が有効なので Spectre 版ライブラリを追加しました。ID が存在するか確認してください。')
}
if ($clr) { $comp.Add('Microsoft.VisualStudio.Component.VC.CLI.Support'); $todo.Add('C++/CLI が使われています。.NET Framework の Targeting Pack も追加が必要か確認してください。') }
if ($charsets -contains 'MultiByte' -and $needMfc) {
    $todo.Add('MBCS の MFC を使っています。ATLMFC コンポーネントで MBCS 版ライブラリ (mfc140.dll 系) が入るか、ステップ4のビルドで確認してください。VM のシステムロケールも合わせること。')
}
if ($legacySdk.Count) { $todo.Add("旧 SDK ($($legacySdk -join ', ')) が使われています。Build Tools のレイアウトには含まれないので、別途イメージに入れてください。") }
$components = @($comp | Sort-Object -Unique)

# --- 既存の .vsconfig と比較 -------------------------------------------------
# removed は「ビルドに使った VS」の .vsconfig と比べる (別の VS のコンポーネントを混ぜない)。
# missing (ID の誤り検出) は、Build Tools にしか無い ID もあるので全インスタンスの和と比べる。
$removed = @($existingUsed | Where-Object { $components -notcontains $_ })
# VS 本体の .vsconfig には出ない Build Tools 専用の ID は missing から除く
$buildToolsOnly = @(
    'Microsoft.VisualStudio.Workload.VCTools',
    'Microsoft.VisualStudio.Component.VC.CoreBuildTools'
)
$missing = @($components | Where-Object {
    $existing.Count -and
    $buildToolsOnly -notcontains $_ -and $existing -notcontains $_
})
if ($missing.Count) { $todo.Add("最小構成にあって既存の .vsconfig に無い ID があります。レイアウト作成前に ID の実在を確認してください: $($missing -join ', ')") }

# --- 出力 --------------------------------------------------------------------
$spec = [ordered]@{
    GeneratedAt          = (Get-Date).ToString('o')
    Source               = $InventoryPath
    VisualStudioVersion  = $vsVersion          # 例: 17.8.34330.188
    VisualStudioDisplay  = $vsShort            # 例: 17.8.3
    VisualStudioProduct  = $(if ($vsInst) { $vsInst.productId } else { '' })
    VsVersionRange       = $(if ($vsMajor) { "[$vsMajor.$vsMinor,$vsMajor.$($vsMinor + 1))" } else { '' })
    VsVersionMatchPrefix = $matchPrefix         # 例: 15.9 (入った VS の版はこの先頭まで一致すればよい。空なら完全一致)
    MsvcToolsVersion     = $msvc
    MsvcToolsVersionSource = $msvcSource       # BuildLog / InstalledDefault
    MsvcToolsPaths       = @($clPaths)
    PlatformToolsets     = @($toolsets)
    WindowsSdkVersion    = $sdk
    LegacySdks           = $legacySdk
    UseOfMfc             = @($useOfMfc)
    CharacterSets        = @($charsets)
    Os = [ordered]@{
        Caption = $(if ($sys) { $sys.OSCaption } else { '' }); Version = $(if ($sys) { $sys.OSVersion } else { '' })
        UiLocale = $(if ($sys) { $sys.Locale } else { '' }); SystemLocale = $(if ($sys) { $sys.SystemLocale } else { '' })
        CodePage = $(if ($sys) { $sys.CodePageANSI } else { '' }); TimeZone = $(if ($sys) { $sys.TimeZone } else { '' })
    }
    Components           = $components
}
[IO.File]::WriteAllText((Join-Path $OutDir 'build-spec.json'), ($spec | ConvertTo-Json -Depth 5), $Utf8)

$vsconfig = [ordered]@{ version = '1.0'; components = $components }
[IO.File]::WriteAllText((Join-Path $OutDir 'build.vsconfig'), ($vsconfig | ConvertTo-Json -Depth 3), (New-Object Text.UTF8Encoding($false)))

[IO.File]::WriteAllLines((Join-Path $OutDir 'removed-components.txt'), [string[]]$removed, $Utf8)

# Directory.Build.props: vcxproj の Globals より後、Configuration グループより前に読み込まれる。
#   → WindowsTargetPlatformVersion と VCToolsVersion は上書きできる。PlatformToolset は上書きできないので targets で検査する。
#   ビルドログで MSVC が 1 版だけ特定できた場合、Visual Studio の版とは独立して VCToolsVersion を固定する。
$pinVcTools = ($msvcSource -eq 'BuildLog' -and @($msvcVersions).Count -eq 1 -and $msvc -and $msvc -notlike 'legacy*')
if (-not $pinVcTools) {
    $todo.Add('ビルドログから実際に使われた MSVC を一意に特定できなかったため、VCToolsVersion は固定していません。')
}
$props = @"
<Project>
  <!-- Step2-New-BuildSpec.ps1 が生成。既存の Directory.Build.props がある場合は中身を統合すること。 -->
  <!-- 固定を一時的に外すとき: msbuild /p:BuildEnvPin=false -->
  <PropertyGroup>
    <BuildEnvSpecVs>$vsShort</BuildEnvSpecVs>
    <BuildEnvSpecMsvc>$msvc</BuildEnvSpecMsvc>
    <BuildEnvSpecSdk>$sdk</BuildEnvSpecSdk>
  </PropertyGroup>
  <PropertyGroup Condition="'`$(BuildEnvPin)' != 'false'">
    <WindowsTargetPlatformVersion>$sdk</WindowsTargetPlatformVersion>
$(if ($pinVcTools) { "    <VCToolsVersion>$msvc</VCToolsVersion>" } else { "    <!-- VCToolsVersion は固定していません (spec.md 参照) -->" })
  </PropertyGroup>
</Project>
"@
[IO.File]::WriteAllText((Join-Path $OutDir 'Directory.Build.props'), $props, $Utf8)

$tsCond = (@($toolsets) | ForEach-Object { "'`$(PlatformToolset)' != '$_'" }) -join ' and '
if (-not $tsCond) { $tsCond = 'false' }
$vcToolsCheck = ''
if ($pinVcTools) {
    $vcToolsCheck = "    <Error Condition=`"'`$(VCToolsVersion)' != '$msvc'`"`r`n" +
                    "           Text=`"[BuildEnvGuard] MSVC '`$(VCToolsVersion)' は仕様外です (仕様: $msvc)`" />"
}
$msbuildCheck = ''
if ($vsMajor) {
    # [MSBuild]::VersionLessThan などは MSBuild 16.5 以降にしかないので、VS 2017 でも使える文字列の比較にする
    $msbuildCheck = "    <Warning Condition=`"'`$(MSBuildVersion)' != '' and !`$(MSBuildVersion.StartsWith('$vsMajor.$vsMinor.'))`"`r`n" +
                    "             Text=`"[BuildEnvGuard] MSBuild `$(MSBuildVersion) は仕様の VS $vsShort と異なります`" />"
}
$targets = @"
<Project>
  <!-- Step2-New-BuildSpec.ps1 が生成。固定した版とずれていたらビルドを止める。 -->
  <!-- 検査を一時的に外すとき: msbuild /p:BuildEnvGuard=false -->
  <Target Name="BuildEnvGuard" BeforeTargets="PrepareForBuild" Condition="'`$(BuildEnvGuard)' != 'false' and '`$(MSBuildProjectExtension)' == '.vcxproj'">
    <Error Condition="$tsCond"
           Text="[BuildEnvGuard] PlatformToolset '`$(PlatformToolset)' は仕様外です (許可: $($toolsets -join ', '))" />
    <Error Condition="'`$(WindowsTargetPlatformVersion)' != '$sdk'"
           Text="[BuildEnvGuard] Windows SDK '`$(WindowsTargetPlatformVersion)' は仕様外です (仕様: $sdk)" />
$vcToolsCheck
$msbuildCheck
  </Target>
</Project>
"@
[IO.File]::WriteAllText((Join-Path $OutDir 'Directory.Build.targets'), $targets, $Utf8)

$md = @(
    '# ビルド環境の仕様 (固定する版)', '',
    "元データ: $InventoryPath", '',
    '| 項目 | 値 |', '|---|---|',
    "| Visual Studio | $vsShort ($vsVersion) $($spec.VisualStudioProduct) |",
    "| MSVC ツールセット | $msvc |",
    "| PlatformToolset | $($toolsets -join ', ') |",
    "| Windows SDK | $sdk |",
    "| 旧 SDK | $($legacySdk -join ', ') |",
    "| MFC | $($useOfMfc -join ', ') / CharacterSet: $($charsets -join ', ') |",
    "| OS | $($spec.Os.Caption) $($spec.Os.Version) |",
    "| ロケール | UI=$($spec.Os.UiLocale) System=$($spec.Os.SystemLocale) ACP=$($spec.Os.CodePage) TZ=$($spec.Os.TimeZone) |",
    '', '## 要確認', ''
)
$md += $(if ($todo.Count) { $todo | ForEach-Object { "- $_" } } else { '- なし' })
$md += @('', '## メモ', '')
$md += $(if ($notes.Count) { $notes | ForEach-Object { "- $_" } } else { '- なし' })
$getBoot = if ($vsInfo -and $vsInfo.FixedBootstrapper) { "- VS $($vsInfo.Year) は版ごとのブートストラッパーを確認できていないので、$(if ($matchPrefix) { "$matchPrefix の" })最新版を使う: $($vsInfo.FixedBootstrapper)" }
           else { "- Visual Studio のリリース履歴のページから、**$vsShort** 固定のブートストラッパー (vs_buildtools.exe) を入手する$(if ($historyUrl) { ": $historyUrl" } else { '。' })" }
$md += @('', '## 次にやること', '', $getBoot,
    '- build.vsconfig を見直す (removed-components.txt に、既存環境から外したコンポーネントが並んでいます)。',
    '- Directory.Build.props / .targets をリポジトリのルートに置き (既存があれば統合)、今のマシンでビルドが通ることを確認する。')
[IO.File]::WriteAllLines((Join-Path $OutDir 'spec.md'), [string[]]$md, $Utf8)

Write-Host "仕様: $OutDir"
Write-Host "  VS $vsShort / MSVC $msvc / SDK $sdk / Toolset $($toolsets -join ',')"
if ($todo.Count) { Write-Host "  要確認 $($todo.Count) 件 (spec.md 参照)" -ForegroundColor Yellow }
