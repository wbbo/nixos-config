{ lib, profile ? "headless", ... }:
{
  imports = [
    ./networking.nix
    # mihomo 代理链全档保留: 测试 VM / 纯服务器同样需要 GitHub/缓存加速,
    # 装完即自带代理, 不依赖局域网内其它机器的代理转发 (2027-01 minimal
    # VM 实装实测: 无代理时 flake 输入拉取频繁超时/断流)。
    ./mihomo.nix
  ] ++ lib.optionals (profile != "minimal") [
    # LAN 代理共享仅非 minimal: minimal 是端点机器, 不对外提供代理。
    ./proxy-lan.nix
  ];
}
