# 编辑器 Neovim —— LazyVim (lazy.nvim 运行时配置框架)
# starter 由 fetchFromGitHub 拉取, 部署到 ~/.config/nvim;
# 插件由 lazy.nvim 首次启动时自动安装 (LazyVim 官方方式, 非声明式)。
# init.lua (LazyVim) 优先于 home-manager 的 init.vim, 自定义 extraConfig 移除。
{ pkgs, ... }:
let
  lazyvimStarter = pkgs.fetchFromGitHub {
    owner = "LazyVim";
    repo = "starter";
    rev = "803bc181d7c0d6d5eeba9274d9be49b287294d99";
    sha256 = "sha256-QrpnlDD4r1X4C8PqBhQ+S3ar5C+qDrU1Jm/lPqyMIFM=";
  };
in {
  programs.neovim = {
    enable = true;
    defaultEditor = true;
    vimAlias = true;
    viAlias = true;
    # 不设 extraConfig/plugins —— LazyVim 完整接管 (init.lua 优先)
  };

  # 文件管理器"用 Neovim 打开"修复 —— 上游 nvim.desktop 是 Terminal=true
  # (文本编辑器的标准写法, 由桌面环境负责"帮我开个终端"); 但 niri 不是桌面
  # 环境、无人处理该字段, Nautilus 遂直接 exec `nvim` → TUI 无 tty 立即退出
  # (表现为右键"用 Neovim wrapper 打开"毫无反应, Name 还显示上游包名)。
  # 用户级 ~/.local/share/applications 优先于 profile 级, 此处覆盖: 显式在
  # kitty 中启动 + Terminal=false; MimeType 沿用上游列表并补 text/x-log。
  # 用 xdg.dataFile 直接写文件 (同 wework.desktop 的既有写法) ——
  # xdg.desktopEntries 在本仓库实测未产出文件, 不采用。
  xdg.dataFile."applications/nvim.desktop".text = ''
    [Desktop Entry]
    Type=Application
    Name=Neovim
    GenericName=Text Editor
    Comment=Edit text files
    Exec=${pkgs.kitty}/bin/kitty nvim %F
    Terminal=false
    Icon=nvim
    Categories=Utility;TextEditor;Development;
    StartupNotify=false
    MimeType=text/english;text/plain;text/x-log;text/x-makefile;text/x-c++hdr;text/x-c++src;text/x-chdr;text/x-csrc;text/x-java;text/x-moc;text/x-pascal;text/x-tcl;text/x-tex;text/x-c;text/x-c++;application/x-shellscript;
  '';

  # LazyVim 运行依赖 (git 系统已有; lazygit/fd/rg 为 LazyVim 工具集成)
  # fd/ripgrep 由 modules/home/default.nix 统一提供, 此处只补 lazygit
  home.packages = with pkgs; [ lazygit ];

  # LazyVim starter 配置 (lazy.nvim 首次启动自动安装插件)
  xdg.configFile."nvim" = {
    source = lazyvimStarter;
    recursive = true;
  };
}
