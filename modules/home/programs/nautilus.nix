# Nautilus 文件管理器增强
{ pkgs, lib, config, ... }:
{
  # "在终端中打开"**顶层**右键菜单项 —— 用社区扩展 nautilus-open-any-terminal
  # (python 扩展, 由 nautilus-python 加载)。
  #
  # 三方协作 (缺一不可):
  # 1. modules/nixos/base/packages.nix: nautilus 被 override, 把 libnautilus-python.so
  #    软链进它自己的 lib/nautilus/extensions-4/ —— Nautilus 只扫该目录,
  #    不搜索 XDG (二进制内硬编码单一路径, 实测), 不注入则加载器不可见。
  # 2. 本文件: 扩展 .py 投放到 XDG 的 nautilus-python/extensions/ (加载器
  #    从这里扫描), 走 xdg.dataFile 而非 home.packages —— HM buildEnv 的
  #    pathsToLink 不含 share/nautilus-python, 装了到不了位。
  # 3. dconf: 告诉扩展用哪个终端 (读 gsettings com.github.stunkymonkey.
  #    nautilus-open-any-terminal 的 terminal 键)。
  #
  # 注: kitty.nix 里的 xdg-terminal-exec 是另一套规范, Nautilus 不使用。
  xdg.dataFile."nautilus-python/extensions/nautilus_open_any_terminal.py".source =
    "${pkgs.nautilus-open-any-terminal}/share/nautilus-python/extensions/nautilus_open_any_terminal.py";

  # 本地化 —— 扩展源码把翻译搜索路径硬编码为
  # [~/.local/share/locale, /usr/share/locale] (第 47 行), NixOS 上既没有
  # /usr/share/locale、包内 store 路径也不在搜索范围, 故菜单回退英文。
  # 把包内自带的中文 .mo 投放到用户级 localedir 解决。
  xdg.dataFile."locale/zh_CN/LC_MESSAGES/nautilus-open-any-terminal.mo".source =
    "${pkgs.nautilus-open-any-terminal}/share/locale/zh_CN/LC_MESSAGES/nautilus-open-any-terminal.mo";
  xdg.dataFile."locale/zh_TW/LC_MESSAGES/nautilus-open-any-terminal.mo".source =
    "${pkgs.nautilus-open-any-terminal}/share/locale/zh_TW/LC_MESSAGES/nautilus-open-any-terminal.mo";

  dconf.settings."com/github/stunkymonkey/nautilus-open-any-terminal" = {
    terminal = "kitty";
  };

  # ⚠ 过期字节码陷阱 —— 每次激活清一次 python 缓存 (2026-09-15 实测定位)。
  #
  # 症状: 右键「在 kitty 中打开」无声消失 (菜单项整个不见, 无任何报错)。
  #
  # 根因: python 把扩展编译成 __pycache__/*.pyc, 缓存有效性按 (源文件 mtime,
  # 源文件 size) 校验。而 nix 这两项都"骗"得过校验:
  #   - store 文件 mtime 被统一归一化为 epoch 1 (所有代际完全相同);
  #   - store 路径 hash 恒为 32 字符, 包重建后 .py 里烘焙的绝对路径 (该扩展
  #     把自身 gschemas 目录写死在源码里) 换成新 hash, **字节数分毫不差**。
  # 于是包一重建, 缓存仍被判有效 → 执行旧字节码 → 里面写死的 store 路径
  # 已被 GC → 模块级 Gio.SettingsSchemaSource.new_from_directory 抛 GError
  # → import 失败。nautilus-python 只把 traceback 打到 stderr, 而 nautilus
  # 经 niri spawn, stderr 不入 journal, 故表现为完全静默 —— 除非手工
  # 复现导入 (见下) 否则看不出所以然。
  #
  # 为什么放激活钩子而不是手工删一次: 触发条件是"包重建", 而包重建只可能
  # 随 rebuild 发生 (flake update / nixpkgs 变更), 激活钩子恰好每次 rebuild
  # 都跑, 覆盖全部触发路径。代价仅是下次启动 nautilus 重新编译一次 (毫秒级)。
  #
  # 手工复现/验证 (需完整 env: GI_TYPELIB_PATH 取自运行中的 nautilus 进程,
  # 加载器自带 pygobject 的 site.addsitedir 补丁, 故 PYTHONPATH 指向它即可):
  #   tr '\0' '\n' < /proc/$(pgrep -x nautilus | head -1)/environ | grep -E '^(GI|XDG|GIO|GST)' > /tmp/env.sh
  #   PYTHONPATH=<pygobject>/lib/python3.13/site-packages python3 -c "
  #     import gi; gi.require_version('Nautilus','4.1'); gi.require_version('Gtk','4.0')
  #     import importlib.util as u; s=u.spec_from_file_location('m','<扩展.py>')
  #     m=u.module_from_spec(s); s.loader.exec_module(m); print('IMPORT OK')"
  # 注意版本号要与加载器一致 (nautilus-python 4.1.0 → Nautilus 4.1; 写 4.0 会
  # 报 "Namespace Nautilus not available")。
  home.activation.nautilus-python-pycache = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run rm -rf $VERBOSE_ARG "${config.home.homeDirectory}/.local/share/nautilus-python/extensions/__pycache__"
  '';

  # 目录默认处理器 —— 数据层补一条, 专治「Steam 里点浏览文件夹却打开了 kitty」。
  #
  # 主机上的修复在 modules/nixos/desktop/desktop.nix (系统级 xdg.mime, 把
  # inode/directory 指向 Nautilus), `xdg-mime query` 确认生效。但 Steam 调文件
  # 管理器是在它自己的 pressure-vessel 沙箱里 —— 实测 `nsenter -t <steamwebhelper>
  # -m` 进去看: **/etc/xdg/mimeapps.list 不存在**, XDG_CONFIG_DIRS 里那些路径
  # 也都指向沙箱内的 root 视角。于是解析回退成"扫全部 .desktop 按字母序取第一个",
  # kitty 自带的 kitty-open.desktop 同样声明了 inode/directory 且字母序靠前, 胜出。
  #
  # 为什么不用 ~/.config/mimeapps.list: 那是用户手工维护的 (Thunderbird 的
  # mailto/message-rfc822 关联在里面), 由 HM 接管会整体覆盖 (同 desktop.nix 注释)。
  # mimeapps 的解析顺序是 config 层在前、data 层在后:
  #   ~/.config/mimeapps.list          无 inode/directory → 跳过
  #   /etc/xdg/mimeapps.list           主机生效, 沙箱内不可见
  #   ~/.local/share/applications/...  ← 本条目, 两层都读得到 (家目录沙箱内共享)
  xdg.dataFile."applications/mimeapps.list" = {
    force = true;
    text = ''
      [Default Applications]
      inode/directory=org.gnome.Nautilus.desktop
    '';
  };

  # 侧边栏补回「文件系统」(root /) 入口。
  # Nautilus 的侧边栏是 GTK 的 GtkPlacesSidebar, 它按 glib 的
  # g_unix_mount_guess_should_display() 决定显示哪些挂载 —— 挂载点为 "/"
  # 的一律判为 system internal 不予显示 (实测 `gio mount -l` 也只列出外接
  # 卷, 没有 /)。GNOME 的设计假设是"根目录不是日常去处", 要经
  # "其他位置 → 计算机"(computer:///) 才到。对比之下 Thunar 侧边栏有
  # 「文件系统」, 是因为它用自家 shortcuts 模型硬编码了该条目。
  # 这里用书签补回, 由 HM 声明式管理。
  # 注意路径是 gtk-3.0: Nautilus 虽已是 GTK4 应用, 书签文件路径仍硬编码为
  # ~/.config/gtk-3.0/bookmarks (见上游 src/nautilus-bookmark-list.c),
  # 写 gtk-4.0 不生效。
  # 代价: 该文件被 HM 接管为只读符号链接, 之后在 GUI 里 Ctrl+D 增删书签
  # 写不进去 (重启即丢) —— 增减书签改为改此处配置后 rebuild。
  xdg.configFile."gtk-3.0/bookmarks" = {
    text = "file:/// 文件系统\n";
    # GTK/Nautilus 首次运行会自建一个空的 bookmarks 文件, 而 HM 默认拒绝覆盖
    # 已存在文件 (激活时报 "Existing file ... would be clobbered" 并整体
    # 失败, 连带 switch 退出码 4), 故强制覆盖。
    force = true;
  };
}
