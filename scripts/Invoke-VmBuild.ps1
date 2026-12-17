<#
.SYNOPSIS
    ステップ5: Packer で作った VHDX から使い捨ての VM を起動し、その中でビルドして成果物を取り出す (Hyper-V ホストで実行)。

.DESCRIPTION
    1. Packer が作った VHDX を親にして差分ディスクを作る (親イメージは書き換えない = 毎回まっさらな環境)
    2. VM を作って起動し、PowerShell Direct (ネットワーク不要) で接続できるまで待つ
    3. ソース (zip にして) とスクリプトを VM にコピー
    4. VM の中で Invoke-Build.ps1 を実行 (固定した仕様と基準を使って比較まで行う)
    5. 成果物・binlog・レポート・比較結果を zip でホストに取り出す
    6. VM と差分ディスクを削除する
    管理者権限と Hyper-V モジュールが必要。

.PARAMETER ParentVhdx
    Packer の出力 (output-<vm_name>\Virtual Hard Disks\<vm_name>.vhdx)。読み取り専用にしておくとよい。

.PARAMETER SourceDir
    リポジトリのルート (Directory.Build.props/targets を置いた状態)。

.PARAMETER Solution
    SourceDir からの .sln の相対パス。

.PARAMETER Spec
    build-spec.json。

.PARAMETER BaselineDir
    基準レポートのフォルダ。

.PARAMETER Credential
    VM の Administrator の資格情報。

.EXAMPLE
    $cred = Get-Credential Administrator
    .\Invoke-VmBuild.ps1 -ParentVhdx 'D:\packer\output-msvc-build\Virtual Hard Disks\msvc-build.vhdx' `
        -SourceDir C:\src\MyApp -Solution MyApp.sln -Configuration Release -Platform Win32,x64 `
        -Spec .\inventory\spec\build-spec.json -BaselineDir .\baseline -OutDir .\vm-build -Credential $cred
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ParentVhdx,
    [Parameter(Mandatory)] [string] $SourceDir,
    [Parameter(Mandatory)] [string] $Solution,
    [string[]] $Configuration = @('Release'),
    [string[]] $Platform      = @('Win32'),
    [string]   $Spec,
    [string]   $BaselineDir,
    [Parameter(Mandatory)] [string] $OutDir,
    [Parameter(Mandatory)] [pscredential] $Credential,
    [string]   $WorkDir   = (Join-Path $env:TEMP 'vmbuild'),
    [int]      $Cpus      = 4,
    [long]     $MemoryBytes = 8GB,
    [switch]   $KeepVm
)
# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
$Configuration = @($Configuration -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Platform = @($Platform -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
Import-Module Hyper-V

$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$vmName = "vmbuild-$stamp"
New-Item -ItemType Directory -Force -Path $WorkDir, $OutDir | Out-Null
$OutDir = (Resolve-Path $OutDir).Path
$diff   = Join-Path $WorkDir "$vmName.vhdx"
$srcZip = Join-Path $WorkDir "$vmName-src.zip"
$vm = $null; $s = $null; $code = 1

try {
    # --- 1. 差分ディスクと VM ----------------------------------------------------
    New-VHD -Path $diff -ParentPath $ParentVhdx -Differencing | Out-Null
    $vm = New-VM -Name $vmName -Generation 2 -MemoryStartupBytes $MemoryBytes -VHDPath $diff -Path $WorkDir
    Set-VMProcessor $vm -Count $Cpus
    Set-VMMemory $vm -DynamicMemoryEnabled $false
    Set-VMFirmware $vm -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows
    # ネットワークアダプターは付けない (ビルドがネットワークに依存していないことの確認にもなる)
    Get-VMNetworkAdapter $vm | Remove-VMNetworkAdapter
    Enable-VMIntegrationService $vm -Name 'Guest Service Interface' -ErrorAction SilentlyContinue
    Start-VM $vm

    # --- 2. PowerShell Direct で接続できるまで待つ -----------------------------
    Write-Host "VM $vmName の起動を待っています..."
    $deadline = (Get-Date).AddMinutes(15)
    while (-not $s) {
        try { $s = New-PSSession -VMName $vmName -Credential $Credential -ErrorAction Stop }
        catch { if ((Get-Date) -gt $deadline) { throw "VM に接続できません: $($_.Exception.Message)" }; Start-Sleep 10 }
    }

    # --- 3. ソースとスクリプトをコピー -----------------------------------------
    Write-Host 'ソースを圧縮しています...'
    $items = Get-ChildItem $SourceDir -Force | Where-Object { $_.Name -notin '.git', '.vs' }
    Compress-Archive -Path $items.FullName -DestinationPath $srcZip -Force
    Invoke-Command -Session $s { New-Item -ItemType Directory -Force -Path C:\build\src, C:\build\scripts, C:\build\baseline, C:\build\out | Out-Null }
    Copy-Item $srcZip -Destination 'C:\build\src.zip' -ToSession $s
    Copy-Item (Join-Path $PSScriptRoot '*.ps1'), (Join-Path $PSScriptRoot '*.psd1') -Destination 'C:\build\scripts' -ToSession $s   # Invoke-Build.ps1 が VsVersions.psd1 を読む
    if ($Spec)        { Copy-Item $Spec -Destination 'C:\build\build-spec.json' -ToSession $s }
    if ($BaselineDir) { Copy-Item (Join-Path $BaselineDir '*.json') -Destination 'C:\build\baseline' -ToSession $s }

    # --- 4. ビルド ---------------------------------------------------------------
    Write-Host 'VM の中でビルドしています...'
    $hasSpec = [bool]$Spec; $hasBase = [bool]$BaselineDir
    $code = Invoke-Command -Session $s -ArgumentList $Solution, $Configuration, $Platform, $hasSpec, $hasBase -ScriptBlock {
        param($sln, $cfgs, $plats, $hasSpec, $hasBase)
        Expand-Archive C:\build\src.zip C:\build\src -Force
        $a = @{ Solution = (Join-Path 'C:\build\src' $sln); Configuration = $cfgs; Platform = $plats; ArtifactsDir = 'C:\build\out' }
        if ($hasSpec) { $a.Spec = 'C:\build\build-spec.json' }
        if ($hasBase) { $a.BaselineDir = 'C:\build\baseline' }
        & C:\build\scripts\Invoke-Build.ps1 @a
        $rc = $LASTEXITCODE
        Compress-Archive C:\build\out\* C:\build\out.zip -Force
        $rc
    }
    $code = @($code)[-1]

    # --- 5. 取り出し -------------------------------------------------------------
    $outZip = Join-Path $OutDir "$vmName-out.zip"
    Copy-Item 'C:\build\out.zip' -Destination $outZip -FromSession $s
    Expand-Archive $outZip (Join-Path $OutDir $vmName) -Force
    Write-Host "成果物: $(Join-Path $OutDir $vmName) (exit=$code)"
    Get-ChildItem (Join-Path $OutDir $vmName) -Recurse -Filter compare.md | ForEach-Object { Write-Host "  比較結果: $($_.FullName)" }
}
finally {
    if ($s) { Remove-PSSession $s }
    if ($vm -and -not $KeepVm) {
        Stop-VM -Name $vmName -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $vmName -Force -ErrorAction SilentlyContinue
        Remove-Item $diff, $srcZip -Force -ErrorAction SilentlyContinue
        Remove-Item (Join-Path $WorkDir $vmName) -Recurse -Force -ErrorAction SilentlyContinue
    }
}
exit $code
