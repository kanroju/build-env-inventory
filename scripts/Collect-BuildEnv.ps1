<#
.SYNOPSIS
    ビルドマシンの棚卸し（インストール内容 + 実際のビルドが使っているもの）を1フォルダに集めて zip にする。

.DESCRIPTION
    段階1: インストール内容
      - OS / マシン情報
      - Visual Studio (vswhere の JSON、インスタンスごとの .vsconfig エクスポート、VS2015以前のレジストリ)
      - MSVC ツールセット / Windows SDK / 旧 SDK / .NET Framework 参照アセンブリのバージョン
      - インストール済みソフト (Uninstall レジストリ, winget export, Get-Package)
    段階2: 実際のビルドが使うもの
      - 環境変数 (プロセス / Machine / User) と PATH の各エントリの存在チェック
      - vcxproj / props / targets の設定 (PlatformToolset, SDK, MFC, include/lib, ビルドイベント 等)
      - プロジェクトから参照される「リポジトリ外のパス」「UNC パス」「$(Registry:...)」「環境変数参照」
      - msbuild /bl による binlog と詳細テキストログ
      - ログから cl.exe / link.exe などのコマンドラインと、参照されたパスの一覧 (分類付き)

    どのステップも失敗しても止まらず、errors.log に記録して次へ進む。
    管理者権限は不要 (あると .vsconfig エクスポートが --quiet で完全無人になる)。

.PARAMETER Solution
    ビルドする .sln (または .vcxproj)。省略時は段階2のビルドを行わず、環境情報のみ収集。

.PARAMETER Configuration
    例: Release。複数指定可 (-Configuration Debug,Release)。

.PARAMETER Platform
    例: Win32, x64。複数指定可。

.PARAMETER Target
    MSBuild ターゲット。既定は Rebuild (全コマンドラインをログに出すため)。

.PARAMETER VsVersion
    ビルドに使う VS (2017 / 2019 / 2022 / 2026)。省略時は最新のもの。

.PARAMETER OutputRoot
    出力先の親フォルダ。既定はスクリプトと同じ場所の .\inventory

.PARAMETER RepoRoot
    「リポジトリ内」とみなすルート。既定は .sln のあるフォルダ。

.PARAMETER SkipBuild
    ビルドを実行せず、プロジェクトファイルの静的解析だけ行う。

.PARAMETER SkipVsConfigExport
    VS Installer による .vsconfig エクスポートを行わない。

.PARAMETER NoZip
    zip を作らない。

.PARAMETER ExtraMSBuildArgs
    msbuild に追加で渡す引数 (例: '/p:SomeProp=1')。

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File .\Collect-BuildEnv.ps1 `
        -Solution C:\src\MyApp\MyApp.sln -Configuration Release -Platform Win32,x64
#>
[CmdletBinding()]
param(
    [string]   $Solution,
    [string[]] $Configuration = @('Release'),
    [string[]] $Platform      = @('Win32'),
    [string]   $Target        = 'Rebuild',
    [ValidateSet('2017', '2019', '2022', '2026')]
    [string]   $VsVersion,
    [string]   $OutputRoot,
    [string]   $RepoRoot,
    [switch]   $SkipBuild,
    [switch]   $SkipVsConfigExport,
    [switch]   $NoZip,
    [string[]] $ExtraMSBuildArgs = @()
)
# powershell -File で渡すと 'A,B' が1つの文字列になるため、カンマで分割する
$Configuration = @($Configuration -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
$Platform = @($Platform -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# ---------------------------------------------------------------------------
# 出力フォルダ
# ---------------------------------------------------------------------------
if (-not $OutputRoot) { $OutputRoot = Join-Path $PSScriptRoot 'inventory' }
$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$OutDir = Join-Path $OutputRoot ("{0}_{1}" -f $env:COMPUTERNAME, $stamp)
$dirs = @{
    System   = Join-Path $OutDir '1-installed\system'
    VS       = Join-Path $OutDir '1-installed\visualstudio'
    Toolsets = Join-Path $OutDir '1-installed\toolsets-sdks'
    Software = Join-Path $OutDir '1-installed\software'
    Env      = Join-Path $OutDir '2-build\environment'
    Projects = Join-Path $OutDir '2-build\projects'
    Build    = Join-Path $OutDir '2-build\build-logs'
}
foreach ($d in $dirs.Values) { New-Item -ItemType Directory -Force -Path $d | Out-Null }

$ErrorLog = Join-Path $OutDir 'errors.log'
$Summary  = [ordered]@{}
$Utf8     = New-Object System.Text.UTF8Encoding($true)   # Excel で開けるよう BOM 付き

function Write-Text([string]$Path, $Content) {
    $text = ($Content | Out-String -Width 4096)
    [System.IO.File]::WriteAllText($Path, $text, $Utf8)
}
function Write-Csv([string]$Path, $Rows) {
    if ($null -eq $Rows -or @($Rows).Count -eq 0) { Write-Text $Path '(none)'; return }
    $Rows | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
}
function Write-Json([string]$Path, $Obj) {
    Write-Text $Path ($Obj | ConvertTo-Json -Depth 8)
}

# 各ステップを実行し、例外は記録して続行する
function Invoke-Step([string]$Name, [scriptblock]$Body) {
    Write-Host ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $Name)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    # ステップ内で $script:StepSkipReason = '理由'; return とすると SKIPPED 扱い
    $script:StepSkipReason = $null
    try {
        & $Body
        if ($script:StepSkipReason) {
            $Summary[$Name] = "SKIPPED: $($script:StepSkipReason)"
            Write-Host "  SKIPPED: $($script:StepSkipReason)"
        } else {
            $Summary[$Name] = "OK ({0:n1}s)" -f $sw.Elapsed.TotalSeconds
        }
    } catch {
        $msg = "[{0}] {1}`r`n{2}`r`n" -f $Name, $_.Exception.Message, $_.ScriptStackTrace
        Add-Content -Path $ErrorLog -Value $msg -Encoding UTF8
        Write-Warning "$Name : $($_.Exception.Message)"
        $Summary[$Name] = "FAILED: $($_.Exception.Message)"
    }
}

function Get-RegValues([string]$Key) {
    if (-not (Test-Path $Key)) { return $null }
    $p = Get-ItemProperty -Path $Key
    $o = [ordered]@{}
    foreach ($prop in $p.PSObject.Properties) {
        if ($prop.Name -notlike 'PS*') { $o[$prop.Name] = $prop.Value }
    }
    [pscustomobject]$o
}

$ProgramFilesX86 = ${env:ProgramFiles(x86)}
if (-not $ProgramFilesX86) { $ProgramFilesX86 = $env:ProgramFiles }
$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
           ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$VsWhere = Join-Path $ProgramFilesX86 'Microsoft Visual Studio\Installer\vswhere.exe'
$VsInstances = @()

# ===========================================================================
# 段階1: インストール内容
# ===========================================================================

Invoke-Step 'System info' {
    $os  = Get-CimInstance Win32_OperatingSystem
    $cs  = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $cv  = Get-RegValues 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Write-Json (Join-Path $dirs.System 'system.json') ([ordered]@{
        ComputerName   = $env:COMPUTERNAME
        UserName       = "$env:USERDOMAIN\$env:USERNAME"
        IsAdmin        = $IsAdmin
        OSCaption      = $os.Caption
        OSVersion      = $os.Version
        DisplayVersion = $(if ($cv -and $cv.PSObject.Properties['DisplayVersion']) { $cv.DisplayVersion }
                           elseif ($cv -and $cv.PSObject.Properties['ReleaseId']) { $cv.ReleaseId } else { '' })
        UBR            = $(if ($cv -and $cv.PSObject.Properties['UBR']) { $cv.UBR } else { '' })
        OSArchitecture = $os.OSArchitecture
        Locale         = (Get-Culture).Name
        SystemLocale   = (Get-WinSystemLocale).Name
        CodePageANSI   = [Text.Encoding]::Default.CodePage
        TimeZone       = (Get-TimeZone).Id
        CPU            = $cpu.Name
        Cores          = $cpu.NumberOfLogicalProcessors
        MemoryGB       = [math]::Round($cs.TotalPhysicalMemory / 1GB, 1)
        PSVersion      = $PSVersionTable.PSVersion.ToString()
        CollectedAt    = (Get-Date).ToString('o')
    })
    Get-HotFix | Select-Object HotFixID, Description, InstalledOn |
        Sort-Object InstalledOn | Export-Csv (Join-Path $dirs.System 'hotfixes.csv') -NoTypeInformation -Encoding UTF8
}

Invoke-Step 'Visual Studio (vswhere)' {
    if (-not (Test-Path $VsWhere)) { throw "vswhere.exe が見つかりません: $VsWhere (VS2017 以降が無い可能性)" }
    # コンソールのコードページが 932 だと、-utf8 の出力が文字化けして JSON が壊れる
    $enc = [Console]::OutputEncoding
    try {
        [Console]::OutputEncoding = New-Object Text.UTF8Encoding($false)
        $json = & $VsWhere -all -prerelease -products * -format json -utf8
    } finally { [Console]::OutputEncoding = $enc }
    [System.IO.File]::WriteAllText((Join-Path $dirs.VS 'vswhere.json'), ($json -join "`n"), $Utf8)
    # PS5.1 の ConvertFrom-Json は配列を1オブジェクトとして流すため、一度変数に受ける
    $parsed = ConvertFrom-Json ($json -join "`n")
    $script:VsInstances = @($parsed)
    $script:VsInstances | ForEach-Object {
        [pscustomobject]@{
            DisplayName     = $_.displayName
            InstallVersion  = $_.installationVersion
            ProductId       = $_.productId
            Channel         = $_.channelId
            InstallPath     = $_.installationPath
            IsComplete      = $_.isComplete
            IsLaunchable    = $_.isLaunchable
        }
    } | Export-Csv (Join-Path $dirs.VS 'vs-instances.csv') -NoTypeInformation -Encoding UTF8
}

Invoke-Step 'Visual Studio (.vsconfig export)' {
    if ($SkipVsConfigExport) { $script:StepSkipReason = '-SkipVsConfigExport 指定'; return }
    $installer = Join-Path $ProgramFilesX86 'Microsoft Visual Studio\Installer\setup.exe'
    if (-not (Test-Path $installer)) { $installer = Join-Path $ProgramFilesX86 'Microsoft Visual Studio\Installer\vs_installer.exe' }   # 古いインストーラー
    if (-not (Test-Path $installer)) { throw "VS Installer (setup.exe / vs_installer.exe) が見つかりません" }
    # 管理者なら --quiet (UIなし)、それ以外は --passive (進捗のみ表示・操作不要)
    $mode = if ($IsAdmin) { '--quiet' } else { '--passive' }
    foreach ($vs in $VsInstances) {
        $name = ($vs.productId -replace '^Microsoft\.VisualStudio\.Product\.', '') + '_' + $vs.installationVersion
        $cfg  = Join-Path $dirs.VS ("{0}.vsconfig" -f $name)
        $argList = @('export', '--installPath', "`"$($vs.installationPath)`"", '--config', "`"$cfg`"", $mode)
        $p = Start-Process -FilePath $installer -ArgumentList $argList -Wait -PassThru -WindowStyle Hidden
        if ($p.ExitCode -ne 0 -or -not (Test-Path $cfg)) {
            Add-Content $ErrorLog "[vsconfig] $name exit=$($p.ExitCode)" -Encoding UTF8
        }
    }
}

Invoke-Step 'Visual Studio (legacy / registry)' {
    # VS2015 以前は vswhere に出ないためレジストリから
    $rows = foreach ($key in 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\SxS\VS7',
                             'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\SxS\VC7',
                             'HKLM:\SOFTWARE\Microsoft\VisualStudio\SxS\VS7') {
        $v = Get-RegValues $key
        if ($v) { foreach ($p in $v.PSObject.Properties) { [pscustomobject]@{ Key = $key; Version = $p.Name; Path = $p.Value } } }
    }
    Write-Csv (Join-Path $dirs.VS 'vs-legacy-registry.csv') $rows
}

Invoke-Step 'MSVC toolsets' {
    $rows = @()
    foreach ($vs in $VsInstances) {
        $msvcRoot = Join-Path $vs.installationPath 'VC\Tools\MSVC'
        if (Test-Path $msvcRoot) {
            foreach ($d in Get-ChildItem $msvcRoot -Directory) {
                $rows += [pscustomobject]@{
                    VSInstance = $vs.displayName; Kind = 'MSVC'; Version = $d.Name; Path = $d.FullName
                    HasATLMFC  = Test-Path (Join-Path $d.FullName 'atlmfc')
                    Hostx86    = Test-Path (Join-Path $d.FullName 'bin\Hostx86')
                    Hostx64    = Test-Path (Join-Path $d.FullName 'bin\Hostx64')
                }
            }
        }
        # 既定のツールセットバージョン
        $def = Join-Path $vs.installationPath 'VC\Auxiliary\Build\Microsoft.VCToolsVersion.default.txt'
        if (Test-Path $def) {
            $rows += [pscustomobject]@{ VSInstance = $vs.displayName; Kind = 'DefaultVCTools'; Version = (Get-Content $def -Raw).Trim(); Path = $def }
        }
        # v140/v141 等の旧ツールセット (MSBuild の PlatformToolsets フォルダ)
        foreach ($ts in Get-ChildItem (Join-Path $vs.installationPath 'MSBuild\Microsoft\VC') -Recurse -Directory -Filter 'PlatformToolsets' -ErrorAction SilentlyContinue) {
            foreach ($t in Get-ChildItem $ts.FullName -Directory) {
                $rows += [pscustomobject]@{ VSInstance = $vs.displayName; Kind = 'PlatformToolset'; Version = $t.Name; Path = $t.FullName }
            }
        }
    }
    # VS2015 以前の VC (例: Microsoft Visual Studio 14.0\VC)
    foreach ($d in Get-ChildItem $ProgramFilesX86 -Directory -Filter 'Microsoft Visual Studio *.0' -ErrorAction SilentlyContinue) {
        if (Test-Path (Join-Path $d.FullName 'VC\bin\cl.exe')) {
            $rows += [pscustomobject]@{ VSInstance = $d.Name; Kind = 'LegacyVC'; Version = (Get-Item (Join-Path $d.FullName 'VC\bin\cl.exe')).VersionInfo.FileVersion; Path = $d.FullName }
        }
    }
    Write-Csv (Join-Path $dirs.Toolsets 'msvc-toolsets.csv') ($rows | Select-Object VSInstance, Kind, Version, Path, HasATLMFC, Hostx86, Hostx64)
}

Invoke-Step 'Windows SDKs' {
    $rows = @()
    $kits = Get-RegValues 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots'
    if ($kits) {
        foreach ($prop in $kits.PSObject.Properties | Where-Object { $_.Name -like 'KitsRoot*' }) {
            $root = $prop.Value
            # 8.1 は Include の下に版のフォルダがない
            if ($prop.Name -eq 'KitsRoot81' -and (Test-Path (Join-Path $root 'Include\um'))) {
                $rows += [pscustomobject]@{ Kind = "Kits($($prop.Name))"; Part = 'Include'; Version = '8.1'; Path = (Join-Path $root 'Include') }
            }
            foreach ($sub in 'Include', 'Lib', 'bin') {
                $p = Join-Path $root $sub
                if (Test-Path $p) {
                    foreach ($d in Get-ChildItem $p -Directory | Where-Object Name -match '^\d+\.\d+') {
                        $rows += [pscustomobject]@{ Kind = "Kits($($prop.Name))"; Part = $sub; Version = $d.Name; Path = $d.FullName }
                    }
                }
            }
        }
    }
    # 旧来の Microsoft SDKs\Windows\vX.X (v7.1A など)
    foreach ($base in 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Microsoft SDKs\Windows', 'HKLM:\SOFTWARE\Microsoft\Microsoft SDKs\Windows') {
        if (Test-Path $base) {
            foreach ($k in Get-ChildItem $base) {
                $v = Get-RegValues $k.PSPath
                $rows += [pscustomobject]@{ Kind = 'MicrosoftSDKs'; Part = $k.PSChildName
                    Version = $(if ($v -and $v.PSObject.Properties['ProductVersion']) { $v.ProductVersion } else { '' })
                    Path    = $(if ($v -and $v.PSObject.Properties['InstallationFolder']) { $v.InstallationFolder } else { '' }) }
            }
        }
    }
    Write-Csv (Join-Path $dirs.Toolsets 'windows-sdks.csv') $rows

    # .NET Framework 参照アセンブリ (C++/CLI や混在ソリューション向け)
    $ref = Join-Path $ProgramFilesX86 'Reference Assemblies\Microsoft\Framework\.NETFramework'
    if (Test-Path $ref) {
        Get-ChildItem $ref -Directory | Select-Object Name, FullName |
            Export-Csv (Join-Path $dirs.Toolsets 'netfx-reference-assemblies.csv') -NoTypeInformation -Encoding UTF8
    }
}

Invoke-Step 'Installed software (registry)' {
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    $rows = foreach ($k in $keys) {
        Get-ItemProperty $k -ErrorAction SilentlyContinue | Where-Object { $_.PSObject.Properties['DisplayName'] -and $_.DisplayName } |
            ForEach-Object {
                [pscustomobject]@{
                    DisplayName     = $_.DisplayName
                    DisplayVersion  = $(if ($_.PSObject.Properties['DisplayVersion'])  { $_.DisplayVersion }  else { '' })
                    Publisher       = $(if ($_.PSObject.Properties['Publisher'])       { $_.Publisher }       else { '' })
                    InstallDate     = $(if ($_.PSObject.Properties['InstallDate'])     { $_.InstallDate }     else { '' })
                    InstallLocation = $(if ($_.PSObject.Properties['InstallLocation']) { $_.InstallLocation } else { '' })
                    Hive            = ($k -split '\\')[0] + $(if ($k -like '*WOW6432Node*') { ' (32bit)' } else { '' })
                    KeyName         = $_.PSChildName
                }
            }
    }
    Write-Csv (Join-Path $dirs.Software 'uninstall-registry.csv') ($rows | Sort-Object DisplayName, DisplayVersion -Unique)
}

Invoke-Step 'Installed software (winget)' {
    $winget = Get-Command winget -ErrorAction SilentlyContinue
    if (-not $winget) { $script:StepSkipReason = 'winget が見つかりません'; return }
    $out = Join-Path $dirs.Software 'winget-export.json'
    & winget export -o $out --include-versions --accept-source-agreements --disable-interactivity 2>&1 |
        Out-File (Join-Path $dirs.Software 'winget-export.log') -Encoding UTF8
    & winget list --accept-source-agreements --disable-interactivity 2>&1 |
        Out-File (Join-Path $dirs.Software 'winget-list.txt') -Encoding UTF8 -Width 400
}

Invoke-Step 'Installed software (Get-Package)' {
    Get-Package -ErrorAction SilentlyContinue | Select-Object Name, Version, ProviderName, Source |
        Sort-Object Name | Export-Csv (Join-Path $dirs.Software 'get-package.csv') -NoTypeInformation -Encoding UTF8
}

# ===========================================================================
# 段階2: 実際のビルドが使っているもの
# ===========================================================================

Invoke-Step 'Environment variables' {
    $proc = Get-ChildItem env: | Sort-Object Name | Select-Object Name, Value
    Write-Csv (Join-Path $dirs.Env 'env-process.csv') $proc
    foreach ($scope in 'Machine', 'User') {
        $h = [Environment]::GetEnvironmentVariables($scope)
        $rows = $h.Keys | Sort-Object | ForEach-Object { [pscustomobject]@{ Name = $_; Value = $h[$_] } }
        Write-Csv (Join-Path $dirs.Env "env-$($scope.ToLower()).csv") $rows
    }
    # PATH を1行1エントリにして存在チェック
    $i = 0
    $rows = foreach ($scope in 'Process', 'Machine', 'User') {
        $val = [Environment]::GetEnvironmentVariable('PATH', $scope)
        if ($val) {
            foreach ($p in $val -split ';' | Where-Object { $_ }) {
                $i++
                $exp = [Environment]::ExpandEnvironmentVariables($p)
                [pscustomobject]@{ Scope = $scope; Order = $i; Entry = $p; Expanded = $exp; Exists = (Test-Path -LiteralPath $exp) }
            }
        }
    }
    Write-Csv (Join-Path $dirs.Env 'path-entries.csv') $rows
    # ビルドに影響しがちな変数だけ抜き出し
    $interesting = '^(INCLUDE|LIB|LIBPATH|CL|_CL_|LINK|_LINK_|VS\d+COMNTOOLS|VCINSTALLDIR|VCToolsVersion|WindowsSdk.*|UCRTVersion|Platform|Configuration|MSBuild.*|NUGET.*|VCPKG.*|BOOST.*|QTDIR|.*_ROOT|.*_HOME|.*SDK.*)$'
    Write-Csv (Join-Path $dirs.Env 'env-build-related.csv') ($proc | Where-Object Name -match $interesting)
}

# --- プロジェクト解析 -------------------------------------------------------
$ProjectFiles = @()
if ($Solution) {
    $Solution = (Resolve-Path $Solution).Path
    if (-not $RepoRoot) { $RepoRoot = Split-Path $Solution -Parent }
}
if ($RepoRoot) { $RepoRoot = (Resolve-Path $RepoRoot).Path.TrimEnd('\') }

# パスの分類 (リポジトリ内 / VS / SDK / システム / UNC / その他)
$VsRoots = @($VsInstances | ForEach-Object { $_.installationPath.TrimEnd('\') })
function Get-PathCategory([string]$p) {
    if ($p -like '\\*') { return 'UNC(network)' }
    # このスクリプト自身の出力先 (binlog やログの書き込み先としてログに出る)。ビルドの依存ではない
    if ($p -like "$OutDir*") { return 'Inventory' }
    if ($RepoRoot -and $p -like "$RepoRoot*") { return 'Repo' }
    foreach ($r in $VsRoots) { if ($p -like "$r*") { return 'VisualStudio' } }
    if ($p -like "*\Windows Kits\*" -or $p -like "*\Microsoft SDKs\*") { return 'WindowsSDK' }
    if ($p -like "*\Microsoft Visual Studio*") { return 'VisualStudio(other)' }
    if ($p -like "$env:windir*") { return 'Windows' }
    if ($p -like "*\Reference Assemblies\*" -or $p -like "*\dotnet\*" -or $p -like "*\MSBuild\*") { return 'MSBuild/.NET' }
    if ($p -like "$env:USERPROFILE*") { return 'UserProfile' }
    if ($p -like "$env:TEMP*") { return 'Temp' }
    return 'OTHER(要確認)'
}

Invoke-Step 'Project files (static analysis)' {
    if (-not $RepoRoot) { $script:StepSkipReason = '-Solution / -RepoRoot 未指定'; return }
    $script:ProjectFiles = @(Get-ChildItem $RepoRoot -Recurse -File -Include *.sln, *.slnx, *.vcxproj, *.vcxproj.filters, *.props, *.targets, *.csproj, *.vcproj, packages.config, vcpkg.json, nuget.config -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -notmatch '\\(\.git|\.vs|packages|node_modules)\\' })
    Write-Csv (Join-Path $dirs.Projects 'project-files.csv') ($ProjectFiles | Select-Object FullName, Length, LastWriteTime)

    # 祖先フォルダにある Directory.Build.props/targets も (リポジトリ外から効いてしまうもの)
    $anc = @()
    $d = Split-Path $RepoRoot -Parent
    while ($d) {
        foreach ($n in 'Directory.Build.props', 'Directory.Build.targets') {
            $f = Join-Path $d $n
            if (Test-Path $f) { $anc += $f }
        }
        $d = Split-Path $d -Parent
    }
    Write-Text (Join-Path $dirs.Projects 'ancestor-directory-build-files.txt') $(if ($anc) { $anc } else { '(none)' })

    # vcxproj の主要設定を構成ごとに抜き出し
    $settings = @()
    $propNames = 'PlatformToolset', 'WindowsTargetPlatformVersion', 'CharacterSet', 'UseOfMfc', 'UseOfAtl',
                 'ConfigurationType', 'WholeProgramOptimization', 'VCToolsVersion', 'PreferredToolArchitecture',
                 'OutDir', 'IntDir', 'TargetName', 'SpectreMitigation', 'CLRSupport'
    $itemNames = 'AdditionalIncludeDirectories', 'AdditionalLibraryDirectories', 'AdditionalDependencies',
                 'PreprocessorDefinitions', 'RuntimeLibrary', 'AdditionalOptions', 'ModuleDefinitionFile',
                 'ResourceOutputFileName', 'Command'
    foreach ($f in $ProjectFiles | Where-Object Extension -in '.vcxproj', '.props', '.targets') {
        try { [xml]$x = Get-Content -LiteralPath $f.FullName -Raw } catch { continue }
        foreach ($n in $x.SelectNodes('//*')) {
            $ln = $n.LocalName
            $isProp = $propNames -contains $ln
            $isItem = $itemNames -contains $ln
            if (-not ($isProp -or $isItem)) { continue }
            # Condition は自分か親 (PropertyGroup / ItemDefinitionGroup) から
            $cond = ''
            $c = $n
            while (($null -ne $c) -and -not $cond) {
                if ($c.Attributes -and $c.Attributes['Condition']) { $cond = $c.Attributes['Condition'].Value }
                $c = $c.ParentNode
            }
            $group = if ($n.ParentNode) { $n.ParentNode.LocalName } else { '' }
            if ($ln -eq 'Command') { $group = $n.ParentNode.LocalName }   # PreBuildEvent / PostBuildEvent / CustomBuild
            $settings += [pscustomobject]@{
                File = $f.FullName.Substring($RepoRoot.Length + 1); Setting = $ln; Group = $group
                Condition = $cond; Value = $n.InnerText.Trim()
            }
        }
    }
    Write-Csv (Join-Path $dirs.Projects 'project-settings.csv') $settings

    # 外部依存の候補を正規表現で抽出
    $deps = @()
    $envNames = @(Get-ChildItem env: | ForEach-Object Name)
    $msbuildWellKnown = 'SolutionDir|ProjectDir|Configuration|Platform|OutDir|IntDir|TargetName|TargetDir|ProjectName|VCInstallDir|WindowsSdkDir|ProgramFiles|VCToolsInstallDir'
    foreach ($f in $ProjectFiles) {
        $lines = Get-Content -LiteralPath $f.FullName -ErrorAction SilentlyContinue
        $ln = 0
        foreach ($line in $lines) {
            $ln++
            foreach ($m in [regex]::Matches($line, '(?<![\w$])([A-Za-z]:\\[^";<>|\r\n]*)')) {
                $p = $m.Groups[1].Value.Trim()
                $deps += [pscustomobject]@{ File = $f.FullName; Line = $ln; Type = 'AbsolutePath'; Value = $p; Category = (Get-PathCategory $p); Exists = (Test-Path -LiteralPath $p) }
            }
            foreach ($m in [regex]::Matches($line, '(\\\\[\w.\-$]+\\[^";<>|\r\n]*)')) {
                $deps += [pscustomobject]@{ File = $f.FullName; Line = $ln; Type = 'UNC'; Value = $m.Groups[1].Value; Category = 'UNC(network)'; Exists = '' }
            }
            foreach ($m in [regex]::Matches($line, '\$\(Registry:([^)]+)\)')) {
                $deps += [pscustomobject]@{ File = $f.FullName; Line = $ln; Type = 'Registry'; Value = $m.Groups[1].Value; Category = 'Registry'; Exists = '' }
            }
            foreach ($m in [regex]::Matches($line, '\$\(([A-Za-z_][\w]*)\)')) {
                $name = $m.Groups[1].Value
                if ($name -notmatch "^($msbuildWellKnown)$" -and $envNames -contains $name) {
                    $deps += [pscustomobject]@{ File = $f.FullName; Line = $ln; Type = 'EnvVarRef'; Value = $name; Category = 'Environment'; Exists = '' }
                }
            }
            foreach ($m in [regex]::Matches($line, '%([A-Za-z_][\w]*)%')) {   # ビルドイベント内のバッチ変数
                $deps += [pscustomobject]@{ File = $f.FullName; Line = $ln; Type = 'EnvVarRef(%)'; Value = $m.Groups[1].Value; Category = 'Environment'; Exists = '' }
            }
        }
    }
    Write-Csv (Join-Path $dirs.Projects 'external-references.csv') $deps
    Write-Csv (Join-Path $dirs.Projects 'external-references-to-check.csv') (
        $deps | Where-Object { $_.Category -notin 'Repo', 'VisualStudio', 'WindowsSDK', 'Windows' })
}

# --- ビルド (binlog + 詳細ログ) ---------------------------------------------
$BuildLogs = @()
Invoke-Step 'Build (msbuild /bl)' {
    if (-not $Solution) { $script:StepSkipReason = '-Solution 未指定'; return }
    if ($SkipBuild)     { $script:StepSkipReason = '-SkipBuild 指定'; return }

    # MSBuild を探す: vswhere → PATH
    $msbuild = $null
    if (Test-Path $VsWhere) {
        $q = @('-latest', '-prerelease', '-products', '*', '-requires', 'Microsoft.Component.MSBuild', '-find', 'MSBuild\**\Bin\MSBuild.exe')
        if ($VsVersion) { $q += '-version', @{ '2017' = '[15.0,16.0)'; '2019' = '[16.0,17.0)'; '2022' = '[17.0,18.0)'; '2026' = '[18.0,19.0)' }[$VsVersion] }
        $msbuild = & $VsWhere @q | Select-Object -First 1
    }
    if (-not $msbuild -and $VsVersion) { throw "VS $VsVersion の MSBuild.exe が見つかりません" }
    if (-not $msbuild) { $c = Get-Command msbuild.exe -ErrorAction SilentlyContinue; if ($c) { $msbuild = $c.Source } }
    if (-not $msbuild) { throw 'MSBuild.exe が見つかりません' }
    Write-Text (Join-Path $dirs.Build 'msbuild-path.txt') @($msbuild, (& $msbuild -version -nologo | Out-String))

    foreach ($cfg in $Configuration) {
        foreach ($plat in $Platform) {
            $tag  = "$cfg-$plat"
            $bl   = Join-Path $dirs.Build "$tag.binlog"
            $txt  = Join-Path $dirs.Build "$tag.detailed.log"
            $argList = @("`"$Solution`"", "/t:$Target", "/p:Configuration=$cfg", "/p:Platform=$plat",
                      '/m', '/nr:false', '/nologo', "/bl:`"$bl`"",
                      "/flp:LogFile=`"$txt`";Verbosity=detailed;Encoding=UTF-8", '/clp:Summary;Verbosity=minimal') + $ExtraMSBuildArgs
            Write-Host "  msbuild $($argList -join ' ')"
            # -Wait は子孫プロセスの終了まで待つ (PS 5.1)。ビルドが起動した mspdbsrv.exe は約10分残るので、
            # MSBuild 本体だけを待つ。Handle を先に取っておかないと ExitCode が取れない。
            $p = Start-Process -FilePath $msbuild -ArgumentList $argList -PassThru -NoNewWindow `
                    -RedirectStandardOutput (Join-Path $dirs.Build "$tag.console.log")
            $null = $p.Handle; $p.WaitForExit()
            $script:BuildLogs += [pscustomobject]@{ Tag = $tag; ExitCode = $p.ExitCode; BinLog = $bl; TextLog = $txt }
        }
    }
    Write-Csv (Join-Path $dirs.Build 'build-results.csv') $BuildLogs
    if (@($BuildLogs | Where-Object ExitCode -ne 0).Count) { throw 'ビルドが失敗した構成があります (build-results.csv 参照)。ログは収集済み' }
}

Invoke-Step 'Build log analysis' {
    if (-not $Solution -or $SkipBuild) { $script:StepSkipReason = 'ビルドを実行していないため'; return }
    $logs = @($BuildLogs | Where-Object { Test-Path $_.TextLog })
    if (-not $logs) { throw '解析対象のビルドログがありません' }
    $tools = 'cl\.exe|link\.exe|lib\.exe|rc\.exe|mt\.exe|midl\.exe|signtool\.exe|cvtres\.exe|ml\.exe|ml64\.exe'
    $cmds  = @()
    $paths = @{}
    # パス抽出: (1) "..." で囲まれたパス、(2) 区切り(空白 ; = , などや /I /LIBPATH:)の直後から、
    #           ; " , 行末 / " /xxx" / "(12)" の手前まで (Program Files のような空白入りも拾う)
    $PathRegex = '"(?<p>[A-Za-z]:\\[^"]+)"' +
                 '|(?:^|[\s;=,(])(?:/[A-Za-z]+:?)?(?<p>[A-Za-z]:\\[^";<>|*?\r\n]*?)(?=\s+/|\s+-|;|"|,|\(\d|\s*$)' +
                 '|(?<p>\\\\[\w.\-$]+\\[^";<>|\r\n\s]+)'
    foreach ($l in $logs) {
        foreach ($line in [System.IO.File]::ReadLines($l.TextLog)) {
            if ($line -match "(?i)\\($tools)\b" -or $line -match "(?i)^\s*($tools)\s") {
                $cmds += [pscustomobject]@{ Build = $l.Tag; Tool = $Matches[1].ToLower(); CommandLine = $line.Trim() }
            }
            foreach ($m in [regex]::Matches($line, $PathRegex)) {
                $p = $m.Groups['p'].Value.Trim().TrimEnd('.', ',', '\')
                if (-not $p) { continue }
                # ファイルならディレクトリに丸める (集計を小さくするため)
                try { $dir = if ([IO.Path]::HasExtension($p)) { Split-Path $p -Parent } else { $p } } catch { $dir = $p }
                if (-not $dir) { continue }
                if ($paths.ContainsKey($dir)) { $paths[$dir]++ } else { $paths[$dir] = 1 }
            }
        }
    }
    Write-Csv (Join-Path $dirs.Build 'tool-commandlines.csv') $cmds
    # 実際に使われたツールの実体 (例: どの cl.exe か)
    $exe = $cmds | ForEach-Object {
        if ($_.CommandLine -match "(?i)([A-Za-z]:\\[^""]*?\\($tools))") { $Matches[1] }
    } | Sort-Object -Unique | ForEach-Object {
        $fi = Get-Item -LiteralPath $_ -ErrorAction SilentlyContinue
        [pscustomobject]@{ Path = $_; FileVersion = $(if ($fi) { $fi.VersionInfo.FileVersion } else { '' }) }
    }
    Write-Csv (Join-Path $dirs.Build 'tools-used.csv') $exe

    $rows = $paths.GetEnumerator() | ForEach-Object {
        [pscustomobject]@{ Directory = $_.Key; Hits = $_.Value; Category = (Get-PathCategory $_.Key) }
    } | Sort-Object Category, Directory
    Write-Csv (Join-Path $dirs.Build 'paths-used.csv') $rows
    Write-Csv (Join-Path $dirs.Build 'paths-used-to-check.csv') ($rows | Where-Object { $_.Category -notin 'Repo', 'Inventory', 'VisualStudio', 'WindowsSDK', 'Windows', 'Temp', 'MSBuild/.NET' })
}

# ===========================================================================
# まとめ
# ===========================================================================
$Summary['OutputDirectory'] = $OutDir
Write-Json (Join-Path $OutDir 'summary.json') ([ordered]@{
    Parameters = [ordered]@{ Solution = $Solution; Configuration = $Configuration; Platform = $Platform; Target = $Target; RepoRoot = $RepoRoot }
    Steps      = $Summary
})

if (-not $NoZip) {
    $zip = "$OutDir.zip"
    try {
        Compress-Archive -Path (Join-Path $OutDir '*') -DestinationPath $zip -Force
        Write-Host "ZIP: $zip"
    } catch { Write-Warning "zip 作成に失敗: $($_.Exception.Message)" }
}

Write-Host ''
Write-Host '==== 結果 ===='
$Summary.GetEnumerator() | ForEach-Object { Write-Host ("{0,-38} {1}" -f $_.Key, $_.Value) }
if (Test-Path $ErrorLog) { Write-Host "詳細なエラー: $ErrorLog" }
