# 対応する Visual Studio の版の表。新しい VS に対応するときは、ここに 1 行足す。
# 読み込みは VsVersions.ps1 (Get-VsInfo など)。省略した項目は VsVersions.ps1 の既定値になる。
#
#   Major             : VS のメジャーバージョン (installationVersion の先頭)。範囲 [Major.0,Major+1.0) はここから計算する
#   Toolset           : その VS の標準の PlatformToolset (VS と一緒に入るので、追加のコンポーネントは要らない)
#   Slnx              : .slnx を開けるか (既定 $true)
#   LayoutUsesAdd     : レイアウト作成でコンポーネントを --config ではなく --add で渡すか (既定 $false)
#   HistoryUrl        : 版固定のブートストラッパーを入手するリリース履歴のページ
#   FixedBootstrapper : 版ごとのブートストラッパーが無く、このリンクを使うとき (既定 なし)
#   MatchPrefix       : 入った VS の版を、仕様の版とこの先頭までの一致で合格にするとき (既定 なし = 完全一致)
#   SdkDesktopSuffix  : Windows SDK のコンポーネント ID に .Desktop が付くビルド番号 (既定 なし)
#   PinnedToolsId     : MSVC の版指定 ID が VC.Tools.14.NN の形か (既定 $false)
@{
    '2017' = @{
        Major = 15; Toolset = 'v141'; Slnx = $false; LayoutUsesAdd = $true
        HistoryUrl        = 'https://learn.microsoft.com/en-us/visualstudio/releasenotes/vs2017-relnotes-history'
        FixedBootstrapper = 'https://aka.ms/vs/15/release/vs_buildtools.exe'   # 版ごとのリンクを確認できていないので、15.9 の最新版を使う
        MatchPrefix       = '15.9'
        SdkDesktopSuffix  = @(15063, 16299)
        PinnedToolsId     = $true
    }
    '2019' = @{
        Major = 16; Toolset = 'v142'; Slnx = $false; LayoutUsesAdd = $true   # --layout と --config の併用を確認できていない
        HistoryUrl = 'https://learn.microsoft.com/en-us/visualstudio/releases/2019/history'
    }
    '2022' = @{
        Major = 17; Toolset = 'v143'
        HistoryUrl = 'https://learn.microsoft.com/en-us/visualstudio/releases/2022/release-history'
    }
    '2026' = @{
        Major = 18; Toolset = 'v145'
        HistoryUrl = 'https://learn.microsoft.com/en-us/visualstudio/releases/2026/release-history'
    }
}
