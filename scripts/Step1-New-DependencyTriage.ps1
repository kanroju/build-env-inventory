<#
.SYNOPSIS
    ステップ1: 棚卸し結果から「外部依存の仕分け表」(triage.csv) を作る。

.DESCRIPTION
    Collect-BuildEnv.ps1 の出力 (フォルダまたは zip) を読み、新しい VM に存在しない可能性があるものを
    1行1件の表にまとめる。各行の Decision 列を人が埋めて仕分けを完了させる。

    集める対象:
      - プロジェクトファイル内の絶対パス / UNC / $(Registry:...) / 環境変数参照
      - ビルドログに出てきたリポジトリ・VS・SDK 以外のフォルダ
      - ビルドイベント (PreBuild / PostBuild / CustomBuild のコマンド)
      - リポジトリより上の Directory.Build.props/targets
      - ビルドに関係する環境変数 (INCLUDE, LIB, 独自変数など)
      - 標準インストールに入らない古いツールセット / SDK (v141_xp, v140, v7.1A など)
      - 署名 (signtool)
      - ロケール (MBCS の MFC では特に重要)

    Decision に入れる値 (SuggestedDecision は機械的な推測で、あくまで目安):
      Repo      … リポジトリに取り込む
      Package   … vcpkg / NuGet などで取得する
      Image     … VM イメージに焼き込む (packer\deps に置く)
      Props     … Directory.Build.props に値を書いて固定する (環境変数など)
      Remove    … 不要なので削除する
      OK        … 問題なし (VM でも同じになる)

.PARAMETER InventoryPath
    Collect-BuildEnv.ps1 の出力フォルダ、または zip。

.PARAMETER OutDir
    出力先。既定は InventoryPath と同じ場所の triage フォルダ。

.EXAMPLE
    .\Step1-New-DependencyTriage.ps1 -InventoryPath .\inventory\BUILDPC_20261201-170000.zip
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $InventoryPath,
    [string] $OutDir
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'VsVersions.ps1')

# --- 入力を開く (zip なら一時フォルダへ展開) ---------------------------------
$InventoryPath = (Resolve-Path $InventoryPath).Path
if ($InventoryPath -like '*.zip') {
    $inv = Join-Path $env:TEMP ("inv_" + [IO.Path]::GetFileNameWithoutExtension($InventoryPath))
    if (-not (Get-ChildItem $inv -Recurse -File -ErrorAction SilentlyContinue | Select-Object -First 1)) { Expand-Archive $InventoryPath $inv -Force }   # 中身が消えた展開先 (%TEMP% の掃除など) は展開し直す
} else { $inv = $InventoryPath }
if (-not $OutDir) { $OutDir = Join-Path (Split-Path $InventoryPath -Parent) 'triage' }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

function Read-Csv([string]$rel) {
    $p = Join-Path $inv $rel
    if (-not (Test-Path $p)) { return @() }
    $first = Get-Content $p -TotalCount 1
    if ($first -eq '(none)') { return @() }
    @(Import-Csv $p -Encoding UTF8)
}
function Read-Json([string]$rel) {
    $p = Join-Path $inv $rel
    if (Test-Path $p) { Get-Content $p -Raw -Encoding UTF8 | ConvertFrom-Json } else { $null }
}

$rows = New-Object System.Collections.Generic.List[object]
function Add-Row($Kind, $Item, $Evidence, $Exists, $Suggested, $Hint) {
    $rows.Add([pscustomobject]@{
        Id = $rows.Count + 1; Kind = $Kind; Item = $Item; Evidence = $Evidence; Exists = $Exists
        SuggestedDecision = $Suggested; Decision = ''; Owner = ''; Notes = $Hint
    })
}

# --- 1. プロジェクトファイル内の外部参照 (同じ値はまとめる) ------------------
$refs = Read-Csv '2-build\projects\external-references-to-check.csv'
foreach ($g in $refs | Group-Object Type, Value) {
    $r = $g.Group[0]
    $ev = ($g.Group | Select-Object -First 5 | ForEach-Object { "$(Split-Path $_.File -Leaf):$($_.Line)" }) -join ' / '
    if ($g.Count -gt 5) { $ev += " ほか$($g.Count - 5)件" }
    switch -Wildcard ($r.Type) {
        'AbsolutePath' { Add-Row 'ProjectPath' $r.Value $ev $r.Exists 'Repo or Image' 'ヘッダー/lib ならリポジトリか packer\deps へ。出力先なら $(SolutionDir) 基準の相対パスへ' }
        'UNC'          { Add-Row 'NetworkShare' $r.Value $ev '' 'Repo or Image' 'VM からは見えない前提で考える。中身をリポジトリかイメージに取り込む' }
        'Registry'     { Add-Row 'Registry' $r.Value $ev '' 'Props' '値を Directory.Build.props に直接書くのが確実' }
        'EnvVarRef*'   { Add-Row 'EnvVarInProject' $r.Value $ev '' 'Props' 'VM には無い。Directory.Build.props で定義するか、ビルドスクリプトで設定する' }
    }
}

# --- 2. ビルドログに出てきた外部フォルダ ---------------------------------------
foreach ($r in Read-Csv '2-build\build-logs\paths-used-to-check.csv') {
    Add-Row 'BuildLogPath' $r.Directory "hits=$($r.Hits) category=$($r.Category)" (Test-Path -LiteralPath $r.Directory) 'Repo or Image' '実際のビルドで参照されたフォルダ。プロジェクト側の参照元は binlog で検索'
}

# --- 3. ビルドイベント ---------------------------------------------------------
$settings = Read-Csv '2-build\projects\project-settings.csv'
foreach ($r in $settings | Where-Object { $_.Setting -eq 'Command' -and $_.Value }) {
    $cmd = ($r.Value -replace '\s+', ' ')
    if ($cmd.Length -gt 200) { $cmd = $cmd.Substring(0, 200) + '...' }
    Add-Row "BuildEvent($($r.Group))" $cmd "$($r.File) [$($r.Condition)]" '' 'Review' 'コピー先、呼んでいる exe/bat、使っている環境変数を確認'
}

# --- 4. リポジトリ外の Directory.Build.* ---------------------------------------
$anc = Join-Path $inv '2-build\projects\ancestor-directory-build-files.txt'
if (Test-Path $anc) {
    foreach ($l in Get-Content $anc -Encoding UTF8 | Where-Object { $_ -and $_ -ne '(none)' }) {
        Add-Row 'AncestorBuildFile' $l.Trim() '' '' 'Repo or Remove' 'リポジトリの外から効いている。中身を確認してリポジトリに移す'
    }
}

# --- 5. ビルドに関係する環境変数 -----------------------------------------------
foreach ($r in Read-Csv '2-build\environment\env-build-related.csv') {
    # VS の開発者コマンドプロンプトが自動で設定するものは、VS が入っていれば再現される
    $auto = $r.Name -match '^(VS\d+COMNTOOLS|VCINSTALLDIR|VCToolsVersion|WindowsSdk.*|UCRTVersion|VisualStudioVersion|Platform)$'
    Add-Row 'EnvVar' "$($r.Name)=$($r.Value)" '2-build\environment\env-build-related.csv' '' $(if ($auto) { 'OK' } else { 'Props or Remove' }) `
        $(if ($r.Name -match '^(INCLUDE|LIB|LIBPATH|CL|_CL_|LINK|_LINK_)$') { 'グローバルに設定されていると cl/link に暗黙で効く。要注意' } else { '' })
}

# --- 6. 古い / 標準外のツールセットと SDK --------------------------------------
# ビルドに使った VS の標準ツールセットは、VS と一緒に入るので対象外
$native = ''
$p = Join-Path $inv '2-build\build-logs\msbuild-path.txt'
if ((Test-Path $p) -and (Get-Content $p -Raw -Encoding UTF8) -match '(?m)^\s*(\d+)\.\d+\.\d+') {
    $i = Get-VsInfo -Major ([int]$Matches[1])
    if ($i) { $native = $i.Toolset }
}
foreach ($v in $settings | Where-Object Setting -eq 'PlatformToolset' | Select-Object -ExpandProperty Value -Unique) {
    if ($v -ne $native -and $v -match '_xp$|^v1[0-3]\d$|^v14[0-2]$') {
        Add-Row 'LegacyToolset' $v 'project-settings.csv' '' 'Image' 'Build Tools に個別コンポーネントとして追加が必要 (ステップ2の .vsconfig に反映)'
    }
}
foreach ($r in Read-Csv '1-installed\toolsets-sdks\windows-sdks.csv' | Where-Object Kind -eq 'MicrosoftSDKs') {
    if ($r.Part -match '^v[78]') {
        $used = @(Read-Csv '2-build\build-logs\paths-used.csv' | Where-Object { $_.Directory -like "*Microsoft SDKs\Windows\$($r.Part)*" }).Count -gt 0
        Add-Row 'LegacySDK' "$($r.Part) $($r.Version)" "used_in_build=$used" '' $(if ($used) { 'Image' } else { 'OK' }) '旧 SDK はレイアウトに含められないことがある。ビルドで使われていればイメージ側で用意'
    }
}

# --- 7. 署名 -----------------------------------------------------------------
$tools = Read-Csv '2-build\build-logs\tool-commandlines.csv'
if (@($tools | Where-Object Tool -eq 'signtool.exe').Count -gt 0 -or
    @($settings | Where-Object { $_.Setting -eq 'Command' -and $_.Value -match 'signtool' }).Count -gt 0) {
    Add-Row 'CodeSigning' 'signtool' 'tool-commandlines.csv / build events' '' 'Review' '証明書と秘密鍵はイメージに焼き込まず、ビルド後に別工程で署名するのが安全'
}

# --- 8. ロケール ---------------------------------------------------------------
$sys = Read-Json '1-installed\system\system.json'
$mbcs = @($settings | Where-Object { $_.Setting -eq 'CharacterSet' -and $_.Value -eq 'MultiByte' }).Count -gt 0
if ($sys) {
    Add-Row 'Locale' "SystemLocale=$($sys.SystemLocale) ACP=$($sys.CodePageANSI) UI=$($sys.Locale) TZ=$($sys.TimeZone)" 'system.json' '' 'Image' `
        ("VM の OS 言語とシステムロケールをこれに合わせる (packer の変数)。" + $(if ($mbcs) { 'MBCS のプロジェクトがあるので必須' } else { '' }))
}

# --- 出力 --------------------------------------------------------------------
$csv = Join-Path $OutDir 'triage.csv'
$rows | Export-Csv $csv -NoTypeInformation -Encoding UTF8

$md = @("# 外部依存の仕分け表", "", "元データ: $InventoryPath", "",
        "| 種類 | 件数 |", "|---|---|")
$md += $rows | Group-Object Kind | Sort-Object Name | ForEach-Object { "| $($_.Name) | $($_.Count) |" }
$md += @("", "triage.csv の Decision 列を Repo / Package / Image / Props / Remove / OK のいずれかで埋めてください。",
         "Image にしたものは packer\deps に置き、packer\deps\install.ps1 にインストール手順を書きます。")
[IO.File]::WriteAllLines((Join-Path $OutDir 'triage-summary.md'), $md, (New-Object Text.UTF8Encoding($true)))

Write-Host "仕分け表: $csv ($($rows.Count) 件)"
$rows | Group-Object Kind | Sort-Object Name | ForEach-Object { Write-Host ("  {0,-24} {1}" -f $_.Name, $_.Count) }
