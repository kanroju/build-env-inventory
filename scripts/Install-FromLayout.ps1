<#
.SYNOPSIS
    ステップ3/5: オフラインレイアウトから Build Tools を無人インストールする (VM またはホストで実行)。

.DESCRIPTION
    1. レイアウトを探す (指定がなければ、全ドライブから build.vsconfig のあるルートを探す。ISO 対応)
    2. 読み取り専用メディア (ISO) の場合はローカルディスクにコピーする
    3. レイアウトの certificates フォルダの証明書を信頼済みルートに入れる (オフライン環境向け)
    4. --quiet --wait --norestart --noWeb でインストール (終了コード 3010 は「再起動が必要」= 成功)
    5. ポリシーで VS Installer の自動ダウンロードを止める
    6. build-spec.json があれば、入った VS / MSVC / SDK が仕様どおりか確認する
    管理者権限が必要。

.PARAMETER LayoutPath
    レイアウトのルート。省略時は自動検出。

.PARAMETER InstallPath
    インストール先。既定は C:\BuildTools

.EXAMPLE
    # レイアウトのルートで
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Install-FromLayout.ps1
#>
[CmdletBinding()]
param(
    [string] $LayoutPath,
    [string] $InstallPath = 'C:\BuildTools',
    [string] $LocalCopy   = 'C:\VSLayout',
    [switch] $KeepLocalCopy
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw '管理者として実行してください。'
}

# --- 1. レイアウトを探す ---------------------------------------------------------
if (-not $LayoutPath) {
    if (Test-Path (Join-Path $PSScriptRoot 'build.vsconfig')) { $LayoutPath = $PSScriptRoot }
    else {
        $LayoutPath = Get-PSDrive -PSProvider FileSystem | ForEach-Object { $_.Root } |
            Where-Object { Test-Path (Join-Path $_ 'build.vsconfig') } | Select-Object -First 1
    }
}
if (-not $LayoutPath) { throw 'レイアウトが見つかりません。-LayoutPath を指定してください。' }
Write-Host "レイアウト: $LayoutPath"

# --- 2. ISO ならローカルにコピー -------------------------------------------------
$copied = $false
$drive = Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $LayoutPath.StartsWith("$($_.DriveLetter):") }
if ($drive -and $drive.DriveType -eq 'CD-ROM') {
    Write-Host "ISO からローカルにコピー中: $LocalCopy"
    robocopy $LayoutPath $LocalCopy /MIR /NFL /NDL /NJH /NP /R:2 /W:5 | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy 失敗 (exit=$LASTEXITCODE)" }
    $LayoutPath = $LocalCopy; $copied = $true
}

# --- 3. 証明書 -----------------------------------------------------------------
$certDir = Join-Path $LayoutPath 'certificates'
if (Test-Path $certDir) {
    foreach ($c in Get-ChildItem $certDir -Include *.cer, *.crt -Recurse) {
        Import-Certificate -FilePath $c.FullName -CertStoreLocation Cert:\LocalMachine\Root | Out-Null
        Write-Host "  証明書を登録: $($c.Name)"
    }
}

# --- 4. インストール -----------------------------------------------------------
$boot = Get-ChildItem $LayoutPath -Filter 'vs_*.exe' | Where-Object Name -ne 'vs_setup.exe' | Select-Object -First 1
if (-not $boot) { throw 'レイアウトにブートストラッパー (vs_*.exe) がありません。' }
$cfg = Join-Path $LayoutPath 'build.vsconfig'
$argList = @('--quiet', '--wait', '--norestart', '--nocache', '--noWeb',
             '--installPath', "`"$InstallPath`"", '--config', "`"$cfg`"")
Write-Host "インストール中: $($boot.Name) $($argList -join ' ')"
$p = Start-Process $boot.FullName -ArgumentList $argList -Wait -PassThru
switch ($p.ExitCode) {
    0       { Write-Host 'インストール完了' }
    3010    { Write-Host 'インストール完了 (再起動が必要)' }
    default { throw "インストール失敗 (exit=$($p.ExitCode))。%TEMP% の dd_*.log を確認してください。" }
}

# --- 5. 自動更新を止める -------------------------------------------------------
# レイアウトから入れた VS は更新元もレイアウトになるが、念のためバックグラウンドのダウンロードも止める。
$pol = 'HKLM:\SOFTWARE\Policies\Microsoft\VisualStudio\Setup'
New-Item -Path $pol -Force | Out-Null
Set-ItemProperty -Path $pol -Name BackgroundDownloadDisabled -Value 1 -Type DWord

# --- 6. 仕様との照合 -----------------------------------------------------------
$specFile = Join-Path $LayoutPath 'build-spec.json'
$vswhere  = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
if ((Test-Path $specFile) -and (Test-Path $vswhere)) {
    $spec = Get-Content $specFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $installedVersion = & $vswhere -path $InstallPath -property installationVersion | Select-Object -First 1
    $ok = $true
    # VS 2017 は 15.9 の最新版のブートストラッパーしか使えないので、仕様の VsVersionMatchPrefix (15.9) まで一致すればよい
    # (MSVC と SDK は下で完全一致を見る)
    $prefix = if ($spec.PSObject.Properties['VsVersionMatchPrefix']) { $spec.VsVersionMatchPrefix } else { '' }
    $sameVs = $installedVersion -eq $spec.VisualStudioVersion -or
              ($prefix -and $spec.VisualStudioVersion -like "$prefix.*" -and $installedVersion -like "$prefix.*")
    if ($spec.VisualStudioVersion -and -not $sameVs) {
        Write-Warning "VS のバージョンが仕様と違います: 入った=$installedVersion 仕様=$($spec.VisualStudioVersion)"; $ok = $false
    }
    if ($spec.MsvcToolsVersion -and $spec.MsvcToolsVersion -notlike 'legacy*' -and
        -not (Test-Path (Join-Path $InstallPath "VC\Tools\MSVC\$($spec.MsvcToolsVersion)"))) {
        Write-Warning "MSVC $($spec.MsvcToolsVersion) が入っていません"; $ok = $false
    }
    $sdkInclude = if ($spec.WindowsSdkVersion -eq '8.1') { 'Windows Kits\8.1\Include\um' } else { "Windows Kits\10\Include\$($spec.WindowsSdkVersion)" }
    if ($spec.WindowsSdkVersion -and -not (Test-Path (Join-Path ${env:ProgramFiles(x86)} $sdkInclude))) {
        Write-Warning "Windows SDK $($spec.WindowsSdkVersion) が入っていません"; $ok = $false
    }
    if ($ok) { Write-Host '仕様どおりにインストールされました。' } else { throw '仕様と一致しません (上の警告を参照)' }
}

if ($copied -and -not $KeepLocalCopy) { Remove-Item $LocalCopy -Recurse -Force }
exit 0
