# Nix 包管理器本身:Flakes、自动 GC、镜像 substituter、unfree 许可
{ config, ... }:
{
  nix = {
    settings = {
      experimental-features = [ "nix-command" "flakes" ];
      # 教育网镜像优先, 官方 cache 兜底。
      # 2026-12-19 实测: mirrors.cernet.edu.cn/nix-channels/store 对新 nar 大量
      # 404/302 到坏镜像, 只剩 cache.nixos.org 裸连 ~125KB/s (1.7GiB 要 3.5h);
      # mirror.sjtu.edu.cn 同路径 ~8.5MB/s 且复用 cache.nixos.org 公钥/签名。
      substituters = [
        "https://mirror.sjtu.edu.cn/nix-channels/store"
        "https://cache.nixos.org/"
      ];
      trusted-public-keys = [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        # 教育网镜像复用 cache.nixos.org 的公钥,无需额外条目
      ];
      # netrc: 由 systemd github-netrc 服务从 github-username/token 生成
      # (见 secrets.nix)。三条目: api.github.com (API) + github.com (archive 入口)
      # + codeload.github.com (实际下载 tarball), 缺任一都会限流。
      netrc-file = "/run/secrets/github-netrc";
      auto-optimise-store = true;
    };

    # 每周自动清理:删除 7 天前的 generation 与垃圾
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 7d";
    };
  };

  ### 允许安装 unfree(非自由许可证)软件
  nixpkgs.config.allowUnfree = true;
}
