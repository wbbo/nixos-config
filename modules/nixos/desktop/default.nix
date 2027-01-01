# desktop profile 模块集合 —— 仅由上级 default.nix 在 `desktop` 为真时导入。
# 无桌面安装（nixos-headless）不加载本目录任何模块。
{
  imports = [
    ./desktop-hardware.nix
    ./desktop.nix
    ./desktop-packages.nix
    ./greetd.nix
    ./ime.nix
    ./flatpak.nix
    ./steam.nix
    ./udisks.nix
    ./printing.nix
    ./btrfs-assistant.nix
  ];
}
