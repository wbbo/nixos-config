# 系统级模块集合 —— 主机通过 `imports = [ ../../modules/nixos ]` 引入。
{ desktop, lib, ... }:
{
  imports = [
    # 基础系统: 所有 profile 共用
    ./features.nix
    ./main-user.nix
    ./git-identity.nix
    ./bootloader.nix
    ./boot.nix
    ./nix.nix
    ./secrets.nix
    ./networking.nix
    ./locale.nix
    ./users.nix
    ./hardware.nix
    ./fonts.nix
    ./sound.nix
    ./kmscon.nix
    ./services.nix
    ./snapper.nix
    ./mihomo.nix
    ./packages.nix
    ./persist.nix
    ./docker.nix
    ./libvirt.nix
    ./proxy-lan.nix
    ./data-disk.nix
    ./media-disk.nix
    ./ssh-temp-password.nix
    ./home-manager.nix
  ] ++ lib.optionals desktop [
    # 桌面 profile: 无桌面安装时不加载
    ./desktop-hardware.nix
    ./ime.nix
    ./greetd.nix
    ./desktop.nix
    ./desktop-packages.nix
    ./flatpak.nix
    ./steam.nix
    ./udisks.nix
    ./printing.nix
    ./btrfs-assistant.nix
  ];
}
