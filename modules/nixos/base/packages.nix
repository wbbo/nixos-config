# 系统级程序与软件包 (基础 profile; 桌面专用包见 desktop-packages.nix)
{ pkgs, profile ? "headless", ... }:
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
    git = {
      enable = true;
      lfs.enable = true;
      package = pkgs.git.override {
        svnSupport = true;
        withLibsecret = true;
        withSsh = true;
      };
    };
  };

  ### 基础系统工具
  environment.systemPackages = with pkgs; [
    pciutils
    usbutils
    curl
    jq
    yq
    wget
    cachix
    btrfs-progs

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
    iputils
  ];
}
