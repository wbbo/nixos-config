# 基础系统（全 profile 共用） —— 仅聚合本目录模块（目录导入入口）。
# profile 分层: minimal 裁掉 CJK 字体（本地 VT 已英文适配, ssh 界面由客户端渲染;
# 本地要看中文可用 scripts/vt-cjk.sh 现拉 fbterm）。
{ lib, profile ? "headless", ... }:
{
  imports = [
    ./features.nix
    ./main-user.nix
    ./git-identity.nix
    ./locale.nix
    ./nix.nix
    ./services.nix
    ./users.nix
    ./packages.nix
    ./home-manager.nix
  ] ++ lib.optionals (profile != "minimal") [
    ./fonts.nix
  ];
}
