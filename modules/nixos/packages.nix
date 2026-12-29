# 系统级程序与软件包
{ pkgs, ... }:
{
  ### /bin/bash 兼容链
  # NixOS 的根上只有 /bin/sh (指向 bash-interactive 的 sh), **没有 /bin/bash**。
  # 于是任何写死 `#!/bin/bash` 的脚本 (第三方 install.sh、npm 包的 bin 包装)
  # 都会 bad interpreter: No such file or directory —— 而 bash 其实早就装了
  # (programs.bash.enable 已把 bash-interactive 放进系统 profile,
  # /run/current-system/sw/bin/bash 存在, 也在 /etc/shells 里)。缺的只是这个路径。
  # 补法: /bin 是只读的, 也没有对应 NixOS 选项 (environment.binsh 只管 /bin/sh,
  # 且要求是能跑 login shell 的解释器), 所以用 tmpfiles L+ 建强制软链,
  # 每次 activation/启动重建。取 bashInteractive 而非 bash: 与 /bin/sh 同包,
  # 带 readline 等交互补全依赖。
  systemd.tmpfiles.rules = [
    "L+ /bin/bash - - - - ${pkgs.bashInteractive}/bin/bash"
  ];

  ### 基础程序(系统级安装;/etc/shells、vendor 补全由此注册)
  # git / neovim / kitty / firefox 等用户程序由 Home Manager 统一管理(见 modules/home)
  # 注: programs.git.enable 只是把 git 包放系统环境 + 生成 /etc/gitconfig,
  # 不涉及用户配置 (~/.gitconfig 仍归 HM); 二者并存无冲突。
  programs = {
    bash.enable = true;
    fish.enable = true;
    # git-lfs: 装包 + /etc/gitconfig 自动写 filter.lfs (clean/smudge/process)。
    # 系统默认 git 不带 lfs, git lfs 子命令会报 "'lfs' 不是一个 git 命令"。
    # package 换 git.override: svnSupport 加 git svn 子命令 (公司仓库走
    # SVN); withLibsecret 加凭据助手 (HTTPS 凭据存 GNOME keyring);
    # withSsh 硬编码 ssh 路径 (systemd 单元环境不依赖 PATH)。
    # 与 HM programs.git.package 参数一致 → 同一 store 路径, 只有一份 git。
    git = {
      enable = true;      # gitconfig 生成的必需前提 (模块源码 mkIf cfg.enable)
      lfs.enable = true;
      package = pkgs.git.override {
        svnSupport = true;
        withLibsecret = true;
        withSsh = true;
      };
    };
  };

  ### 系统软件包(参考 nixos-niri-noctalia)
  environment.systemPackages = with pkgs; [
    ### 系统工具
    btrfs-assistant # Snapper/btrfs 图形管理 (Qt)
    pciutils
    usbutils
    curl
    jq
    yq
    wget
    cachix
    btrfs-progs

    ### 多媒体
    ffmpeg-full
    libva-utils

    ### 办公
    # LibreOffice: nixpkgs 一等公民 + 原生 Wayland (GTK4/VCL 后端), 纯 Wayland
    # 下没有额外兼容层。默认 langs 已含 zh-CN (见 nixpkgs
    # pkgs/applications/office/libreoffice/default.nix 的 langs 列表), 中文
    # 界面随包附带, 无需 override。
    libreoffice
    # 注: onlyoffice-desktopeditors 与 wpsoffice 曾于 2026-09-13 一并安装对比,
    # 两者均已移除, 原因:
    #   OnlyOffice —— FHS env 内中文字体回退有问题, PPT 里输入中文显示方框。
    #   WPS      —— 自带私有 Qt 5.12, 不支持 niri 给 4K 屏选的 1.5 分数缩放,
    #               界面字体过小 (需用户级 wrapper 设 QT_FONT_DPI=144 绕行);
    #               且其 Option Center 用 Qt5 WebKit 渲染, 中文全显方框。
    # 两者都属"能用但要持续绕行"的状态, 日常文档 LibreOffice 已足够覆盖。
    # 若日后需要更好的 MS 格式保真, 优先考虑 rather than WPS:
    #   onlyoffice-desktopeditors (AGPL 自由软件, 但需先解决字体回退)。

    ### Wayland 工具链
    wl-clipboard
    # 剪贴板持久化守护: Wayland 剪贴板内容由"提供者进程"持有, 工具一退即空
    # (GTK4 应用如 Nautilus 的复制都这样)。
    # 它常驻接管内容, 使复制跨进程存活; 由 niri spawn-at-startup 拉起
    # (config.kdl 启动项区块), 不用 systemd 单元 —— 它依赖 Wayland 会话。
    wl-clip-persist
    # 注: grim / slurp / satty 曾构成截图链路 (slurp 框选 → grim 抓取 →
    # wl-copy → satty 标注)。2026-09-14 截图整体切到 noctalia 原生实现
    # (binds.kdl), 三者已无任何调用, 连同 satty 的配置模块与窗口规则一并移除。
    # 录屏: wlroots 系标准方案, 直接用 niri 的 zwlr_screencopy 协议 (无 portal
    # 中间层)。由 record-toggle 封装成 Mod+Alt+R 切换 (见 modules/home/niri/
    # default.nix), 输出到 ~/Videos (已持久化)。ffmpeg 支持 h264_nvenc, 故
    # 可用 4090 硬件编码。
    wf-recorder

    ### 美化 / 状态
    starship
    # 光标: Catppuccin Latte × Light —— 主体/描边取自 Latte 浅色调色板
    # (Latte 是 4 flavor 中唯一的浅色系, 描边为近白 base, 与 Mocha 系的
    # 深描边明暗相反; 曾试 Mocha × Rosewater/Light/Mauve)。
    # 造型基于 Volantes (小而轻的扁平简约系)。
    # 注意包名 (驼峰变体输出) 与 XCURSOR_THEME 主题目录名 (全小写连字符,
    # desktop.nix / niri config.kdl / home dconf 三处同名) 拼写不同:
    # latteLight ↔ catppuccin-latte-light-cursors。
    catppuccin-cursors.latteLight

    ### 文件管理
    # Nautilus override: 把 nautilus-python 加载器软链进**它自己的**扩展目录。
    # Nautilus 只在自身 store 路径的 lib/nautilus/extensions-4/ 扫描扩展
    # (二进制内该路径是单一硬编码值, 不搜索 XDG_DATA_DIRS), 不注入则第三方
    # python 扩展 (nautilus-open-any-terminal) 永远加载不到 —— 这正是"在终端
    # 中打开"只能退化为 scripts 子菜单的原因。override 是 NixOS 下实现顶层
    # 原生菜单项的唯一途径; 路径为 Nautilus 稳定约定, 升级时留意即可。
    (pkgs.nautilus.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        ln -sf ${pkgs.nautilus-python}/lib/nautilus/extensions-4/libnautilus-python.so \
          $out/lib/nautilus/extensions-4/libnautilus-python.so
      '';
    }))
    yazi

    ### 图像
    # imv: Wayland 原生图像查看器 (wlroots 系合成器走 xdg-shell/layer-shell,
    # 无 X11 依赖), 键盘驱动 (缩放/平移/翻页), 支持 GIF 与动画帧。
    # 装系统级而非 home.packages: 自带 imv.desktop, Nautilus "打开方式" 与
    # 浏览器的图片打开动作都需要它在 XDG_DATA_DIRS 里能被扫到。
    imv

    ### 终端装饰
    cmatrix

    ### 无线 / 网络诊断
    iw                         # Wi-Fi 接口/链路质量/扫描
    # networkmanagerapplet 已移除: 托盘网络图标由 noctalia network widget 提供
    # (左键 control-center 网络面板 / 右键开关无线), 避免外部图标与 noctalia 观感不一致

    ### 基础网络调试
    dnsutils                   # dig / nslookup
    iputils                    # ping / traceroute
  ];
}
