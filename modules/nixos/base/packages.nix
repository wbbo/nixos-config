# 系统级程序与软件包 (基础 profile; 桌面专用包见 desktop-packages.nix)
# profile 分层 (2027-01 minimal 精简): minimal 只留最小可维护集 ——
# 硬件巡检 (lspci/lsusb) / 取回文件 (curl) / btrfs 根文件系统维护 / ping;
# CLI 增强与多媒体工具全部归非 minimal (与 HM 层同界)。
{ pkgs, lib, profile ? "headless", ... }:
{
  ### /bin/bash 兼容链
  # NixOS 的根上只有 /bin/sh (指向 bash-interactive 的 sh), 没有 /bin/bash。
  # 第三方脚本/npm bin 常写死 #!/bin/bash, 这里用 tmpfiles 建强制软链。
  systemd.tmpfiles.rules = [
    "L+ /bin/bash - - - - ${pkgs.bashInteractive}/bin/bash"
  ];

  ### 基础程序(系统级安装;/etc/shells、vendor 补全由此注册)
  # git / neovim 等用户程序由 Home Manager 统一管理。
  programs = {
    bash.enable = true;
    fish.enable = profile != "minimal";  # minimal 回落 bash
    # git-lfs: 装包 + /etc/gitconfig 自动写 filter.lfs。
    # package 换 git.override: svnSupport 加 git svn 子命令; withLibsecret
    # 加凭据助手; withSsh 硬编码 ssh 路径。与 HM programs.git 同一 store 路径。
    # minimal 用 gitMinimal —— pkgs.git 即使不开 svnSupport 也拖 python3
    # (git-p4, 实测 ~137 MiB) 与 perl; gitMinimal 只保留核心 git。
    git = {
      enable = true;
      lfs.enable = profile != "minimal";
      package =
        if profile == "minimal"
        then pkgs.gitMinimal
        else pkgs.git.override {
          svnSupport = true;
          withLibsecret = true;
          withSsh = true;
        };
    };
  };

  ### 基础系统工具
  environment.systemPackages = with pkgs;
    # minimal 保留: 最小可维护集
    [
      pciutils   # lspci: 硬件巡检
      usbutils   # lsusb: 外设巡检
      curl       # 取回文件/脚本 (nix 自带 curl 仅内部用)
      btrfs-progs # 根文件系统是 btrfs (disko), 维护必备
      iputils    # ping
    ]
    ++ lib.optionals (profile != "minimal") [
      jq
      yq
      wget
      cachix

      # CLI / 终端增强
      ffmpeg-full
      starship
      cmatrix
      yazi                         # TUI 文件管理器
      tmux                         # 终端复用
      libva-utils                  # vainfo: 硬件解码诊断

      # 无线 / 网络诊断
      iw
      dnsutils
    ];
}
