# 基础系统（全 profile 共用） —— 仅聚合本目录模块（目录导入入口）。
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
    ./fonts.nix
  ];
}
