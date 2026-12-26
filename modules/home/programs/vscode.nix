# Winc —— Rust 原生桌面编辑器（替代 VS Code；官方 AppImage 拆包安装）
# Linux 实际配置路径是 ~/.config/winc/config.json；参考 Windows 的
# winc-settings.json，由激活钩子深度合并，保留 Winc 运行时写入的未知字段。
{ pkgs, lib, config, ... }:
let
  # 首次声明持久化目录时，Home Manager 激活钩子可能先于 bind mount 执行；
  # 直接写持久化卷中的路径，挂载完成后即可在 ~/.config/winc 看到。
  persistRoots = builtins.attrNames config.home.persistence;
  persistDir =
    if persistRoots == [ ]
    then null
    else "${builtins.head persistRoots}/home/${config.home.username}/.config/winc";

  wincSettings = {
    editor = {
      font = "Maple Mono NF CN";
      size = 14;
      fontLigatures = false;
      autoSave = "afterDelay";
      minimap = true;
      renderLineEndings = false;
      bracketPairGuides = "active";
      diffInline = false;
    };
    ui = {
      font = "Maple Mono NF CN";
      size = 14;
      backgroundOpacity = 0;
      backgroundFit = "fill";
      titleBarStyle = "custom";
    };
    markdown.size = 15;
    terminal = {
      enabled = true;
      size = 14;
      shellIntegration = false;
      copyOnSelect = true;
      applicationPriority = false;
    };
    vim.findBar = true;
    git = {
      enabled = true;
      commitHistory = true;
      stagingArea = true;
      combinedDiff = true;
    };
    remote = {
      enabled = true;
      rememberPasswords = true;
      gitIdentity = true;
    };
    keyboard = {
      keymap = "vscode";
      shortcuts.maximizeTerminal = [ "shift+escape" ];
    };
    files.trimTrailingWhitespace = false;
    lsp.enabled = false;
    plugins.enabled = true;
    theme = "dark";
    lightTheme = "winc-paper";
    darkTheme = "winc-night";
  };

  winc = pkgs.stdenv.mkDerivation rec {
    pname = "winc";
    version = "0.3.798";

    src = pkgs.fetchurl {
      url = "https://github.com/DEEIX-AI/Winc/releases/download/v${version}/Winc-${version}-linux-x64.AppImage";
      hash = "sha256-jL9Gv5ZmH/vFiW/mGqX1Ii17WcmUTZALWCQen00tuhs=";
    };

    nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.makeWrapper ];
    buildInputs = with pkgs; [
      stdenv.cc.cc.lib
      libGL
      libxkbcommon
      wayland
      # 渲染层在运行时 dlopen("libfontconfig.so.1")；缺失时回退硬编码的
      # /usr/share/fonts 路径（NixOS 不存在）→ "no usable font found" 启动失败。
      # autoPatchelfHook 不处理 dlopen 的库，必须显式进 wrapper 的 LD_LIBRARY_PATH。
      fontconfig
    ];

    dontUnpack = true;
    installPhase = ''
      runHook preInstall
      mkdir -p "$out/bin" "$out/libexec/winc"
      cp "$src" "$TMPDIR/Winc.AppImage"
      chmod +x "$TMPDIR/Winc.AppImage"
      "$TMPDIR/Winc.AppImage" --appimage-extract >/dev/null
      cp -a squashfs-root/usr/bin/winc squashfs-root/usr/bin/winc-pty "$out/libexec/winc/"
      cp -a squashfs-root/usr/share "$out/"
      makeWrapper "$out/libexec/winc/winc" "$out/bin/winc" \
        --prefix LD_LIBRARY_PATH : "$out/libexec/winc:${pkgs.lib.makeLibraryPath [ pkgs.stdenv.cc.cc.lib pkgs.libGL pkgs.libxkbcommon pkgs.wayland pkgs.fontconfig ]}"
      makeWrapper "$out/libexec/winc/winc-pty" "$out/bin/winc-pty" \
        --prefix LD_LIBRARY_PATH : "$out/libexec/winc"
      runHook postInstall
    '';

    meta = with pkgs.lib; {
      description = "A lighter, faster desktop code editor";
      homepage = "https://winc.si";
      license = licenses.gpl3Plus;
      platforms = [ "x86_64-linux" ];
      mainProgram = "winc";
    };
  };
in {
  home.packages = [ winc ];

  home.activation.winc-settings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    # HM 激活脚本是平铺的 set -eu；用子 shell 隔离 exit/trap，避免命中
    # “无需改动”分支时 exit 0 终止整个激活并跳过 current-home gcroot 更新。
    (
    set -e
    ${lib.optionalString (persistDir != null) ''
      CFG=${lib.escapeShellArg "${persistDir}/config.json"}
      mkdir -p ${lib.escapeShellArg persistDir}
    ''}${lib.optionalString (persistDir == null) ''
      CFG="$HOME/.config/winc/config.json"
    ''}
    desired=${lib.escapeShellArg (builtins.toJSON wincSettings)}
    mkdir -p "$(dirname "$CFG")"

    if [ -e "$CFG" ]; then
      if ! ${pkgs.jq}/bin/jq -e 'type == "object"' "$CFG" >/dev/null 2>&1; then
        echo "警告: 跳过 Winc 配置合并（现有文件不是有效 JSON 对象）" >&2
        exit 0
      fi
    else
      (umask 077; printf '{}\n' > "$CFG")
    fi

    if ${pkgs.jq}/bin/jq -e --argjson desired "$desired" \
      '(. * $desired) == .' "$CFG" >/dev/null 2>&1; then
      exit 0
    fi

    TMP="$CFG.tmp.$$"
    trap 'rm -f "$TMP"' EXIT
    ${pkgs.jq}/bin/jq --argjson desired "$desired" '. * $desired' "$CFG" > "$TMP"
    ${pkgs.jq}/bin/jq -e 'type == "object"' "$TMP" >/dev/null 2>&1
    chmod --reference="$CFG" "$TMP" 2>/dev/null || chmod 600 "$TMP"
    mv "$TMP" "$CFG"
    trap - EXIT
    )
  '';
}
