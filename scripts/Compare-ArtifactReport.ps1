<#
.SYNOPSIS
    ステップ4/5: 基準のレポートと、新しい環境で作った成果物のレポートを比べる。

.DESCRIPTION
    ファイルは RelativePath で対応づけ、見つからなければファイル名で対応づける。
    判定:
      Identical … ハッシュまで一致
      Match     … ハッシュは違うが、重要な項目はすべて一致 (タイムスタンプ等の違いのみ。通常はこれで合格)
      Diff      … 重要な項目に違いがある。理由を説明できるか確認する
      Missing / Extra … 片方にしかない
    重要な項目: Machine, LinkerVersion, OSVersion, SubsystemVersion, Subsystem, FileType, DllCharacteristics,
                FileVersion, ProductVersion, Dependents, Imports
    サイズは参考として差分率を出すだけ。

    終了コード: 全件 Identical/Match なら 0、それ以外は 1。

.EXAMPLE
    .\Compare-ArtifactReport.ps1 -Baseline .\baseline\Release-Win32.json -Candidate .\vm\Release-Win32.json -OutFile .\compare.md
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Baseline,
    [Parameter(Mandatory)] [string] $Candidate,
    [string] $OutFile
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$b = Get-Content $Baseline  -Raw -Encoding UTF8 | ConvertFrom-Json
$c = Get-Content $Candidate -Raw -Encoding UTF8 | ConvertFrom-Json
$bFiles = @($b.Files); $cFiles = @($c.Files)

function Join-List($v) { if ($null -eq $v) { '' } else { (@($v) | Sort-Object) -join "`n" } }
function Get-ListDiff($x, $y) {
    $x = @($x); $y = @($y)
    $minus = @($x | Where-Object { $y -notcontains $_ }); $plus = @($y | Where-Object { $x -notcontains $_ })
    ((@($minus | Select-Object -First 10 | ForEach-Object { "-$_" }) + @($plus | Select-Object -First 10 | ForEach-Object { "+$_" })) -join ', ') +
        $(if ($minus.Count + $plus.Count -gt 20) { " ほか$($minus.Count + $plus.Count - 20)件" } else { '' })
}

$results = New-Object System.Collections.Generic.List[object]
$used = @{}
foreach ($bf in $bFiles) {
    $cf = $cFiles | Where-Object { $_.RelativePath -eq $bf.RelativePath } | Select-Object -First 1
    if (-not $cf) { $cf = $cFiles | Where-Object { (Split-Path $_.RelativePath -Leaf) -eq (Split-Path $bf.RelativePath -Leaf) } | Select-Object -First 1 }
    if (-not $cf) { $results.Add([pscustomobject]@{ File = $bf.RelativePath; Status = 'Missing'; Details = '新しい環境の成果物にありません' }); continue }
    $used[$cf.RelativePath] = $true
    if ($bf.Sha256 -eq $cf.Sha256) { $results.Add([pscustomobject]@{ File = $bf.RelativePath; Status = 'Identical'; Details = '' }); continue }

    $diffs = @()
    foreach ($k in 'Machine', 'LinkerVersion', 'OSVersion', 'SubsystemVersion', 'Subsystem', 'FileType') {
        if ("$($bf.Headers.$k)" -ne "$($cf.Headers.$k)") { $diffs += "$k : $($bf.Headers.$k) → $($cf.Headers.$k)" }
    }
    if ((Join-List $bf.Headers.DllCharacteristics) -ne (Join-List $cf.Headers.DllCharacteristics)) { $diffs += "DllCharacteristics : $(Get-ListDiff $bf.Headers.DllCharacteristics $cf.Headers.DllCharacteristics)" }
    foreach ($k in 'FileVersion', 'ProductVersion') { if ($bf.$k -ne $cf.$k) { $diffs += "$k : $($bf.$k) → $($cf.$k)" } }
    if ((Join-List $bf.Dependents) -ne (Join-List $cf.Dependents)) { $diffs += "Dependents : $(Get-ListDiff $bf.Dependents $cf.Dependents)" }
    if ((Join-List $bf.Imports) -ne (Join-List $cf.Imports))       { $diffs += "Imports : $(Get-ListDiff $bf.Imports $cf.Imports)" }
    $sizePct = if ($bf.Size) { [math]::Round(($cf.Size - $bf.Size) * 100.0 / $bf.Size, 2) } else { 0 }
    $results.Add([pscustomobject]@{
        File = $bf.RelativePath
        Status = $(if ($diffs.Count) { 'Diff' } else { 'Match' })
        Details = (@($diffs) + "Size: $($bf.Size) → $($cf.Size) ($sizePct%)") -join '; '
    })
}
foreach ($cf in $cFiles | Where-Object { -not $used.ContainsKey($_.RelativePath) }) {
    $results.Add([pscustomobject]@{ File = $cf.RelativePath; Status = 'Extra'; Details = '基準にありません' })
}

$results | Sort-Object Status, File | Format-Table -AutoSize -Wrap | Out-String -Width 300 | Write-Host
$summary = $results | Group-Object Status | ForEach-Object { "$($_.Name)=$($_.Count)" }
Write-Host ("結果: " + ($summary -join ' '))

if ($OutFile) {
    $md = @("# 成果物の比較", "", "- 基準: $Baseline ($($b.Computer), $($b.CreatedAt))", "- 比較対象: $Candidate ($($c.Computer), $($c.CreatedAt))",
            "- 結果: $($summary -join ' ')", "", "| ファイル | 判定 | 詳細 |", "|---|---|---|")
    $md += $results | Sort-Object Status, File | ForEach-Object { "| $($_.File) | $($_.Status) | $(($_.Details -replace '\|', '\|') -replace "`n", ' ') |" }
    [IO.File]::WriteAllLines($OutFile, [string[]]$md, (New-Object Text.UTF8Encoding($true)))
    Write-Host "比較結果: $OutFile"
}
if (@($results | Where-Object { $_.Status -notin 'Identical', 'Match' }).Count) { exit 1 } else { exit 0 }
