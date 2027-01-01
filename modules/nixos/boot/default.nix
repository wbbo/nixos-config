# 引导、文件系统、快照与持久化（disk-helpers.nix 是函数库, 由 data-disk/media-disk import, 不在此列） —— 仅聚合本目录模块（目录导入入口）。
{
  imports = [
    ./bootloader.nix
    ./boot.nix
    ./snapper.nix
    ./persist.nix
    ./data-disk.nix
    ./media-disk.nix
  ];
}
