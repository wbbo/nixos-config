# 网络与代理（mihomo-ruleset.nix 是 callPackage 表达式, 由 mihomo.nix 消费, 不在此列） —— 仅聚合本目录模块（目录导入入口）。
{
  imports = [
    ./networking.nix
    ./mihomo.nix
    ./proxy-lan.nix
  ];
}
