{ lib, profile ? "headless", ... }:
{
  imports = [
    ./networking.nix
  ] ++ lib.optionals (profile != "minimal") [
    # mihomo 代理链: 测试 VM / 纯服务器 (minimal) 不需要代理与 LAN 共享;
    # 依赖它的 Flatpak 补装 (desktop) 与 magpie 安装器 (非 minimal HM) 同样被档位裁掉。
    ./mihomo.nix
    ./proxy-lan.nix
  ];
}
