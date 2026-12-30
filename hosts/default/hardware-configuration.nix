# 硬件配置 —— 当前主机的静态快照
# install.sh 安装时会调用 nixos-generate-config 按目标硬件重写本文件；
# 本文件不是跨硬件通用模板，换机后不要直接沿用。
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
  # 具体内核模块在安装时自动检测; 当前静态列表只覆盖本机根盘/输入。
  # 平台固定 x86_64-linux；ARM (aarch64) 需要新增 flake output 和硬件配置，
  # 不能省略 hostPlatform，否则 nixpkgs 没有默认值。
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
}
