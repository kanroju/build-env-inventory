# コピーして my.pkrvars.hcl などにし、値を埋めてください。パスワードはファイルに書かず、
#   $env:PKR_VAR_admin_password = '...'
# のように環境変数で渡すのがおすすめです。

iso_url      = "D:/iso/ja_windows_server_2022_x64.iso"
iso_checksum = "sha256:REPLACE_ME"
image_name   = "Windows Server 2022 SERVERSTANDARD"   # dism /Get-WimInfo /WimFile:<ISO>\sources\install.wim で確認
layout_iso   = "D:/VSLayout/BuildTools_17.8.3.iso"
switch_name  = "Default Switch"
vm_name      = "msvc-build-17-8-3"

# build-spec.json の Os に合わせる
ui_language   = "ja-JP"
system_locale = "ja-JP"
input_locale  = "0411:00000411"
time_zone     = "Tokyo Standard Time"
