# ステップ5: ビルド用 VM イメージを Hyper-V 上に作る Packer テンプレート
#
#   packer init  .
#   packer build -var-file=my.pkrvars.hcl .
#
# 流れ:
#   1. Windows を autounattend.xml で無人インストール (言語・ロケールは変数で指定)
#   2. WinRM で接続し、スクリプト類を C:\buildenv\scripts にコピー
#   3. 2枚目の DVD (Step3 で作ったレイアウトの ISO) から Build Tools をインストール
#   4. packer\deps (ステップ1で Image に仕分けたもの) をコピーし、deps\install.ps1 を実行
#   5. VM の中で Collect-BuildEnv.ps1 を実行し、棚卸し結果をホストへ取り出す (ホストの結果と比べられる)
#   6. シャットダウン。output_directory に VHDX ができる
#
# 必要なもの: Hyper-V が有効な Windows、管理者権限、Packer、Windows ADK の oscdimg.exe (cd_content の ISO 作成に使う)
# 未検証: この環境では実行確認していません。

packer {
  required_plugins {
    hyperv = {
      source  = "github.com/hashicorp/hyperv"
      version = ">= 1.1.0"
    }
  }
}

variable "iso_url"         { type = string }                       # Windows のインストール ISO
variable "iso_checksum"    { type = string }                       # 例: "sha256:...."
variable "image_name"      { type = string }                       # install.wim のイメージ名。例: "Windows Server 2022 SERVERSTANDARD"
variable "product_key"     {
  type    = string
  default = ""
}
variable "layout_iso"      { type = string }                       # Step3-New-VsLayout.ps1 -IsoPath で作った ISO
variable "switch_name"     {
  type    = string
  default = "Default Switch"
}
variable "vm_name"         {
  type    = string
  default = "msvc-build"
}
variable "cpus"            {
  type    = number
  default = 4
}
variable "memory_mb"       {
  type    = number
  default = 8192
}
variable "disk_size_mb"    {
  type    = number
  default = 102400
}
variable "admin_password"  {
  type      = string
  sensitive = true
}
# ロケール: build-spec.json の Os を見て合わせる (MBCS の MFC では必須)
variable "ui_language"     {
  type    = string
  default = "ja-JP"
}
variable "system_locale"   {
  type    = string
  default = "ja-JP"
}
variable "input_locale"    {
  type    = string
  default = "0411:00000411"
}
variable "time_zone"       {
  type    = string
  default = "Tokyo Standard Time"
}

locals {
  output_dir = "output-${var.vm_name}"
}

source "hyperv-iso" "build" {
  vm_name              = var.vm_name
  iso_url              = var.iso_url
  iso_checksum         = var.iso_checksum
  generation           = 2
  enable_secure_boot   = true
  secure_boot_template = "MicrosoftWindows"
  cpus                 = var.cpus
  memory               = var.memory_mb
  enable_dynamic_memory = false
  disk_size            = var.disk_size_mb
  switch_name          = var.switch_name
  output_directory     = local.output_dir
  headless             = true

  # autounattend.xml を ISO にして渡す (Gen2 はフロッピーが使えないため)
  cd_content = {
    "autounattend.xml" = templatefile("${path.root}/autounattend.xml.pkrtpl", {
      image_name     = var.image_name
      product_key    = var.product_key
      admin_password = var.admin_password
      ui_language    = var.ui_language
      system_locale  = var.system_locale
      input_locale   = var.input_locale
      time_zone      = var.time_zone
      computer_name  = var.vm_name
    })
  }
  cd_label = "UNATTEND"

  # Build Tools のレイアウト
  secondary_iso_images = [var.layout_iso]

  # Gen2 の「Press any key to boot from CD or DVD」を抜ける
  boot_wait    = "2s"
  boot_command = ["<spacebar><wait><spacebar><wait><spacebar>"]

  communicator   = "winrm"
  winrm_username = "Administrator"
  winrm_password = var.admin_password
  winrm_timeout  = "2h"
  winrm_use_ssl  = false

  shutdown_command = "shutdown /s /t 10 /f /d p:4:1 /c \"Packer shutdown\""
  shutdown_timeout = "30m"
}

build {
  sources = ["source.hyperv-iso.build"]

  provisioner "powershell" {
    inline = ["New-Item -ItemType Directory -Force -Path C:\\buildenv\\scripts, C:\\buildenv\\deps, C:\\buildenv\\out | Out-Null"]
  }

  provisioner "file" {
    source      = "${path.root}/../scripts/"
    destination = "C:\\buildenv\\scripts"
  }

  # 3. Build Tools (レイアウトの ISO を自動検出してローカルにコピーしてからインストール)
  provisioner "powershell" {
    inline = [
      "$ErrorActionPreference = 'Stop'",
      "& C:\\buildenv\\scripts\\Install-FromLayout.ps1 -InstallPath C:\\BuildTools",
      "if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }"
    ]
    valid_exit_codes = [0, 3010]
  }

  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  # 4. 外部依存 (ステップ1で Image に仕分けたもの)
  provisioner "file" {
    source      = "${path.root}/deps/"
    destination = "C:\\buildenv\\deps"
  }

  provisioner "powershell" {
    inline = [
      "$ErrorActionPreference = 'Stop'",
      "if (Test-Path C:\\buildenv\\deps\\install.ps1) { & C:\\buildenv\\deps\\install.ps1 -DepsDir C:\\buildenv\\deps }",
      "if ($LASTEXITCODE) { exit $LASTEXITCODE }"
    ]
    valid_exit_codes = [0, 3010]
  }

  provisioner "windows-restart" {
    restart_timeout = "30m"
  }

  # 5. VM の棚卸し (ホストの結果と比べるため)
  provisioner "powershell" {
    inline = [
      "& C:\\buildenv\\scripts\\Collect-BuildEnv.ps1 -OutputRoot C:\\buildenv\\out -SkipVsConfigExport",
      "Get-ChildItem C:\\buildenv\\out\\*.zip | Select-Object -First 1 | Copy-Item -Destination C:\\buildenv\\vm-inventory.zip"
    ]
  }

  provisioner "file" {
    direction   = "download"
    source      = "C:\\buildenv\\vm-inventory.zip"
    destination = "${local.output_dir}-vm-inventory.zip"
  }

  # 後片付け (スクリプトは Invoke-VmBuild.ps1 が毎回コピーするので残さなくてよい)
  provisioner "powershell" {
    inline = ["Remove-Item C:\\buildenv\\out, C:\\buildenv\\vm-inventory.zip -Recurse -Force -ErrorAction SilentlyContinue"]
  }
}
