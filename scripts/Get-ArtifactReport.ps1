<#
.SYNOPSIS
    ステップ4/5: 成果物 (exe/dll/ocx など) のレポートを作る。基準づくりと比較の両方に使う。

.DESCRIPTION
    フォルダ配下の PE ファイルごとに次を記録して JSON に保存する。
      - サイズ、SHA256
      - ファイルバージョン / 製品バージョン (リソース)
      - dumpbin /headers: machine, linker version, OS version, subsystem, DLL characteristics など
      - dumpbin /dependents: 依存 DLL (遅延ロード含む)
      - dumpbin /imports: DLL ごとの関数名 / 序数 (MFC の版の違いは序数の違いとして現れる)

    ハッシュは PE のタイムスタンプや PDB の GUID のため、同じ環境で作り直しても普通は一致しない。
    比較は Compare-ArtifactReport.ps1 で、ハッシュ以外の項目を中心に行う。

.PARAMETER Path
    成果物のフォルダ。

.PARAMETER OutFile
    出力する JSON。

.PARAMETER DumpBin
    dumpbin.exe のパス。省略時は vswhere で探す。

.EXAMPLE
    # 段階3: 基準を作る (今のマシンの成果物)
    .\Get-ArtifactReport.ps1 -Path C:\src\MyApp\Release -OutFile .\baseline\Release-Win32.json
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Path,
    [Parameter(Mandatory)] [string] $OutFile,
    [string]   $DumpBin,
    [string[]] $Include = @('*.exe', '*.dll', '*.ocx', '*.sys', '*.cpl', '*.scr')
)
# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
$Include = @($Include -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$Path = (Resolve-Path $Path).Path.TrimEnd('\')
if (-not $DumpBin) {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (Test-Path $vswhere) {
        $DumpBin = & $vswhere -latest -products * -find 'VC\Tools\MSVC\**\bin\Hostx64\x64\dumpbin.exe' | Select-Object -Last 1
    }
    if (-not $DumpBin) { $c = Get-Command dumpbin.exe -ErrorAction SilentlyContinue; if ($c) { $DumpBin = $c.Source } }
}
if (-not $DumpBin) { throw 'dumpbin.exe が見つかりません。-DumpBin で指定してください。' }

function Invoke-DumpBin([string]$opt, [string]$file) {
    # dumpbin は他の言語の出力を返すことがあるので英語に固定
    $env:VSLANG = '1033'
    & $DumpBin /nologo $opt $file 2>&1 | ForEach-Object { "$_" }
}

function Get-Headers([string]$file) {
    $h = [ordered]@{ Machine = ''; LinkerVersion = ''; OSVersion = ''; ImageVersion = ''; SubsystemVersion = ''; Subsystem = ''; DllCharacteristics = @(); FileType = '' }
    $inDllChar = $false
    foreach ($l in Invoke-DumpBin '/headers' $file) {
        if     ($l -match '^File Type: (.+)$')                          { $h.FileType = $Matches[1].Trim() }
        elseif ($l -match '^\s+[0-9A-F]+ machine \((.+)\)')             { $h.Machine = $Matches[1] }
        elseif ($l -match '^\s+([\d.]+) linker version')                { $h.LinkerVersion = $Matches[1] }
        elseif ($l -match '^\s+([\d.]+) operating system version')      { $h.OSVersion = $Matches[1] }
        elseif ($l -match '^\s+([\d.]+) image version')                 { $h.ImageVersion = $Matches[1] }
        elseif ($l -match '^\s+([\d.]+) subsystem version')             { $h.SubsystemVersion = $Matches[1] }
        elseif ($l -match '^\s+[0-9A-F]+ subsystem \((.+)\)')           { $h.Subsystem = $Matches[1] }
        elseif ($l -match '^\s+[0-9A-F]+ DLL characteristics')          { $inDllChar = $true; continue }
        if ($inDllChar) {
            if ($l -match '^\s{10,}([A-Za-z].+)$' -and $l -notmatch 'size of') { $h.DllCharacteristics += $Matches[1].Trim() }
            else { $inDllChar = $false }
        }
    }
    $h
}

function Get-Dependents([string]$file) {
    $deps = @(); $section = ''
    foreach ($l in Invoke-DumpBin '/dependents' $file) {
        if ($l -match 'following dependencies')            { $section = 'normal'; continue }
        if ($l -match 'following delay load dependencies') { $section = 'delay';  continue }
        if ($l -match '^\s*Summary')                       { break }
        if ($section -and $l -match '^\s{4}(\S+)\s*$')     { $deps += $(if ($section -eq 'delay') { "$($Matches[1]) (delay)" } else { $Matches[1] }) }
    }
    @($deps | Sort-Object -Unique)
}

function Get-Imports([string]$file) {
    $imp = @(); $dll = ''
    foreach ($l in Invoke-DumpBin '/imports' $file) {
        if ($l -match '^\s*Summary') { break }
        if ($l -match '^\s{4}(\S+\.(dll|DLL|exe|EXE|ocx|OCX|drv|sys))\s*$') { $dll = $Matches[1].ToLower(); continue }
        if (-not $dll) { continue }
        if     ($l -match '^\s+Ordinal\s+(\d+)\s*$')          { $imp += "$dll!#$($Matches[1])" }
        elseif ($l -match '^\s+[0-9A-F]+\s+(\S+)\s*$')        { $imp += "$dll!$($Matches[1])" }
    }
    @($imp | Sort-Object -Unique)
}

$files = @(Get-ChildItem $Path -Recurse -File -Include $Include)
$items = foreach ($f in $files) {
    Write-Host "  $($f.FullName.Substring($Path.Length + 1))"
    $vi = $f.VersionInfo
    [ordered]@{
        RelativePath   = $f.FullName.Substring($Path.Length + 1)
        Size           = $f.Length
        Sha256         = (Get-FileHash $f.FullName -Algorithm SHA256).Hash
        FileVersion    = "$($vi.FileVersion)"
        ProductVersion = "$($vi.ProductVersion)"
        Headers        = Get-Headers $f.FullName
        Dependents     = Get-Dependents $f.FullName
        Imports        = Get-Imports $f.FullName
    }
}
$report = [ordered]@{
    CreatedAt = (Get-Date).ToString('o'); Computer = $env:COMPUTERNAME; Root = $Path; DumpBin = $DumpBin
    Files = @($items)
}
$dir = Split-Path $OutFile -Parent
if ($dir) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
[IO.File]::WriteAllText($OutFile, ($report | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($true)))
Write-Host "レポート: $OutFile ($($files.Count) files)"
