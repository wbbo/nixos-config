{ lib, profile ? "headless", ... }:
{
  imports = [
    # sops secrets 全档保留: 主用户密码 / SSH 私钥 / GitHub netrc 是登录与
    # git push 的根基, 属于"最小可维护系统"本身。
    ./secrets.nix
  ] ++ lib.optionals (profile != "minimal") [
    # SSH 临时密码开关: 依赖 base/services.nix 的 Match 块与 temp-ssh-password
    # 组, 两者成对裁剪 (minimal 固定 key-only)。
    ./ssh-temp-password.nix
  ];
}
