# 硬件配置 —— 通用示例 (分发模板)
# 真实硬件配置由 install.sh 在安装时自动检测生成并覆盖本文件
{ lib, modulesPath, ... }:
{
  # 文件系统支持 —— 从 hosts/default/disks.nix 自动推导
  boot.initrd.supportedFilesystems = [ "btrfs" "vfat" ];
  boot.initrd.availableKernelModules = [
    # 当前主机实际根盘/输入所需的最小集合；安装时 nixos-generate-config 会按
    # 目标硬件重写本文件。不要在这里恢复 iwlwifi/mpt*/megaraid 等通用 HBA、
    # 网络模块：它们不会被 initrd 加载，却会扩大 initrd 和攻击面。
    "xhci_pci" "ahci" "nvme" "usbhid" "sd_mod" "sr_mod"
  ];
  # 具体内核模块在安装时自动检测, 此处保持通用 (CPU 微码固定双开于 modules/nixos/hardware.nix)
  # 分发默认 x86_64; install.sh 安装时按 Live CD 架构 (uname -m) 重写,
  # ARM 机器 (aarch64 等) 自动适配。不能省略: nixpkgs 的 hostPlatform 无默认值。
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
