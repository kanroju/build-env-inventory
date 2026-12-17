# VS の版の表 (VsVersions.psd1) を引く関数。各スクリプトから dot-source する:
#   . (Join-Path $PSScriptRoot 'VsVersions.ps1')

$VsVersionTable = Import-PowerShellDataFile (Join-Path $PSScriptRoot 'VsVersions.psd1')

# 年 (例: '2022') かメジャーバージョン (例: 17) で表の 1 行を返す。無ければ $null。
# 省略された項目は既定値で埋める (StrictMode でも参照できるように)。
function Get-VsInfo([string]$Year, [int]$Major = 0) {
    foreach ($k in $VsVersionTable.Keys) {
        $v = $VsVersionTable[$k]
        if (($Year -and $k -eq $Year) -or ($Major -and $v.Major -eq $Major)) {
            $o = [ordered]@{
                Year = $k; Major = 0; Toolset = ''; Slnx = $true; LayoutUsesAdd = $false; HistoryUrl = ''
                FixedBootstrapper = ''; MatchPrefix = ''; SdkDesktopSuffix = @(); PinnedToolsId = $false
            }
            foreach ($p in $v.Keys) { $o[$p] = $v[$p] }
            return [pscustomobject]$o
        }
    }
    $null
}

# vswhere の -version に渡す範囲 (例: '[17.0,18.0)')
function Get-VsRange([string]$Year) {
    $i = Get-VsInfo $Year
    if ($i) { "[$($i.Major).0,$($i.Major + 1).0)" }
}

function Get-VsYears { @($VsVersionTable.Keys | Sort-Object) }

# 表に無い版なら止める
function Assert-VsVersion([string]$Year) {
    if ($Year -and -not (Get-VsInfo $Year)) {
        throw "VS $Year には対応していません。対応している版: $((Get-VsYears) -join ' / ')。新しい VS は scripts\VsVersions.psd1 に足せます。"
    }
}
