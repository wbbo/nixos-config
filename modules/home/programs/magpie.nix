# magpie —— 统一模型网关/路由 CLI（官方 install.sh 安装）
#
# 安装脚本、Codex、RTK 与 billion-context 都放在用户级服务中，
# 避免下载阻塞 Home Manager 激活。Magpie 自己管理模型、网关和 Library 动态
# 字段；本模块只补它不负责的稳定字段与 Linux 本机投影。
{ pkgs, lib, ... }:
let
  atlassianMcp = pkgs.writeShellScript "mcp-atlassian-local" ''
    unset PYTHONPATH
    exec ${pkgs.uv}/bin/uvx mcp-atlassian "$@"
  '';

  # 大工具（magpie / codex / pi）的独立后台安装器。
  # 由 systemd.user.services.magpie-install-{magpie,codex,pi} 异步调用，
  # 避免慢速大文件下载阻塞主服务 magpie-install 与彼此；安装成功后回触主服务
  # 重跑一次以收敛配置（S3、hooks、context-mode 等）。
  toolInstall = pkgs.writeShellScript "magpie-install-tool" ''
    set -o pipefail
    TOOL="$1"
    ${toolPath}
    ${proxyProbe}
    ${sdSystemctl}
    export CODEX_NON_INTERACTIVE=true

    rc=0
    case "$TOOL" in
      magpie)
        if [ -x "$HOME/.local/bin/magpie" ] && "$HOME/.local/bin/magpie" --version >/dev/null 2>&1; then
          echo "magpie 已就绪，跳过安装"
        else
          rm -f "$HOME/.local/bin/magpie"
          echo "==> [后台] 安装 magpie（官方 install.sh，无参数默认带 GUI）"
          echo "--- HOME=$HOME"; ls -la "$HOME/.local/bin/" 2>/dev/null | head -5 || true
          if ${pkgs.curl}/bin/curl --connect-timeout 10 --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors -fsSL \
            https://usemagpie.ai/install.sh | ${pkgs.coreutils}/bin/timeout 1800 ${pkgs.bash}/bin/bash -s -- $PROXY_ARGS \
            && [ -x "$HOME/.local/bin/magpie" ] && "$HOME/.local/bin/magpie" --version >/dev/null 2>&1; then
            echo "magpie 安装完成: $("$HOME/.local/bin/magpie" --version 2>/dev/null)"
          else
            echo "警告: magpie 后台安装失败，稍后自动重试（journalctl --user -u magpie-install-magpie）"
            sleep 30
            rc=1
          fi
        fi
        ;;
      codex)
        if [ -x "$HOME/.local/bin/codex" ] && "$HOME/.local/bin/codex" --version >/dev/null 2>&1; then
          echo "Codex CLI 已就绪，跳过安装"
        else
          rm -f "$HOME/.local/bin/codex"
          echo "==> [后台] 由官方 Codex 安装器补装 Codex CLI"
          if ${pkgs.curl}/bin/curl --connect-timeout 5 --max-time 30 --retry 3 --retry-delay 3 --retry-max-time 60 --retry-all-errors -fsSL \
            https://chatgpt.com/codex/install.sh | ${pkgs.coreutils}/bin/timeout 600 ${pkgs.bash}/bin/bash \
            && [ -x "$HOME/.local/bin/codex" ] && "$HOME/.local/bin/codex" --version >/dev/null 2>&1; then
            echo "Codex CLI 安装完成: $("$HOME/.local/bin/codex" --version 2>/dev/null)"
          else
            echo "警告: codex 后台安装失败，稍后自动重试（journalctl --user -u magpie-install-codex）"
            sleep 30
            rc=1
          fi
        fi
        ;;
      pi)
        PI_PREFIX="$HOME/.local/share/pi"
        PI_ENTRY="$PI_PREFIX/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
        if [ -x "$HOME/.local/bin/pi" ] && "$HOME/.local/bin/pi" --version >/dev/null 2>&1; then
          echo "pi 已就绪，跳过安装"
        else
          rm -f "$HOME/.local/bin/pi"
          echo "==> [后台] 安装 pi（@earendil-works/pi-coding-agent，npm）"
          mkdir -p "$PI_PREFIX"
          if (cd /tmp && ${pkgs.coreutils}/bin/timeout 900 ${pkgs.nodejs}/bin/npm install --prefix "$PI_PREFIX" @earendil-works/pi-coding-agent@latest) \
            && [ -f "$PI_ENTRY" ]; then
            chmod +x "$PI_ENTRY"
            ln -sfn "$PI_ENTRY" "$HOME/.local/bin/pi"
            echo "pi 安装完成: $("$HOME/.local/bin/pi" --version 2>/dev/null)"
          else
            echo "警告: pi 后台安装失败，稍后自动重试（journalctl --user -u magpie-install-pi）"
            sleep 30
            rc=1
          fi
        fi
        ;;
      *)
        echo "未知工具: $TOOL"; rc=1 ;;
    esac

    if [ "$rc" = 0 ]; then
      # 等主配置服务上一轮退出（最多 60s），再异步重跑一次，让新装好的工具被配置
      for i in $(seq 1 30); do
        st=$(_sd is-active magpie-install.service 2>/dev/null || true)
        case "$st" in active|activating) sleep 2 ;; *) break ;; esac
      done
      _sd start --no-block magpie-install.service || true
    fi
    exit "$rc"
  '';

  mkToolUnit = tool: timeout: {
    Unit = {
      Description = "异步后台补装 ${tool}";
      X-SwitchMethod = "keep-old";
    };
    Service = {
      Type = "oneshot";
      TimeoutStartSec = timeout;
      ExecStart = "${toolInstall} ${tool}";
    };
    Install.WantedBy = [ ];
  };

  mkTaskUnit = { description, timeout, script, after ? [ ] }: {
    Unit = {
      Description = description;
      X-SwitchMethod = "keep-old";
      After = after;
    };
    Service = {
      Type = "oneshot";
      TimeoutStartSec = timeout;
      ExecStart = script;
    };
    Install.WantedBy = [ ];
  };

  # 配置/依赖类任务脚本（与下载安装解耦，各自幂等，独立后台单元执行）。
  toolPath = ''
    export PATH="$HOME/.local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin:${pkgs.nodejs}/bin:${pkgs.gawk}/bin:${pkgs.gnutar}/bin:${pkgs.gzip}/bin:${pkgs.curl}/bin:${pkgs.jq}/bin:${pkgs.zstd}/bin:${pkgs.openssl}/bin:$PATH"
  '';
  # 下载前探测 mihomo 代理（127.0.0.1:7890 mix-port）；PROXY_ARGS 供 curl 管道传给 install.sh。
  proxyProbe = ''
    PROXY_ARGS=""
    for i in 1 2 3; do
      if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
        export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
        PROXY_ARGS="--proxy http://127.0.0.1:7890"
        break
      fi
      [ "$i" = 3 ] || sleep 2
    done
  '';
  # 后台单元经用户 manager 调 systemctl；XDG_RUNTIME_DIR 兜底以兼容激活环境。
  sdSystemctl = ''
    _sd() { env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" ${pkgs.systemd}/bin/systemctl --user "$@"; }
  '';

  rtkInstall = pkgs.writeShellScript "magpie-install-rtk" ''
    set -o pipefail
    ${toolPath}
    ${proxyProbe}
    [ -x "$HOME/.local/bin/magpie" ] || exit 0
    RTK_BIN="$HOME/.local/bin/rtk"
    RTK_UPDATE_STAMP="$HOME/.local/state/magpie/rtk-update.stamp"
    mkdir -p "$(dirname "$RTK_UPDATE_STAMP")"
    RTK_UPDATE_DUE=1
    if [ -f "$RTK_UPDATE_STAMP" ] \
      && [ -n "$(find "$RTK_UPDATE_STAMP" -mmin -1440 -print -quit 2>/dev/null)" ]; then
      RTK_UPDATE_DUE=0
    fi
    RTK_NEED=1
    if [ -x "$RTK_BIN" ]; then
      RTK_VERSION="$("$RTK_BIN" --version 2>/dev/null | ${pkgs.gawk}/bin/awk '{print $2; exit}')"
      RTK_NEED=$(printf '%s' "$RTK_VERSION" | ${pkgs.gawk}/bin/awk -F. '
        NR == 1 { if ($1+0 > 0 || $2+0 >= 50) print 0; else print 1 }
        END { if (NR == 0) print 1 }
      ')
    fi
    if [ "$RTK_NEED" = 1 ] || [ "$RTK_UPDATE_DUE" = 1 ]; then
      echo "==> 安装/更新支持 Codex hook 的 RTK（≥0.50）"
      if ${pkgs.curl}/bin/curl --connect-timeout 10 --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors -fsSL \
        https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh \
        | ${pkgs.coreutils}/bin/timeout 900 ${pkgs.bash}/bin/bash; then
        printf '%s\n' "$(${pkgs.coreutils}/bin/date +%s)" > "$RTK_UPDATE_STAMP"
      else
        echo "警告: RTK 安装失败，稍后自动重试（journalctl --user -u magpie-install-rtk）"
        exit 1
      fi
    fi
  '';

  biliInstall = pkgs.writeShellScript "magpie-install-bili" ''
    set -o pipefail
    ${toolPath}
    ${proxyProbe}
    ${sdSystemctl}
    [ -x "$HOME/.local/bin/magpie" ] || exit 0
    BILI_ROOT="$HOME/.local/lib/node_modules/billion-context"
    PI_BILI_ROOT="$HOME/.local/share/pi/lib/node_modules/billion-context"
    rc=0
    if [ ! -f "$PI_BILI_ROOT/dist/index.js" ]; then
      if [ -x "$HOME/.local/bin/pi" ]; then
        echo "==> 安装 pi 的 billion-context（npm:billion-context）"
        (cd /tmp && ${pkgs.coreutils}/bin/timeout 900 "$HOME/.local/bin/pi" install npm:billion-context) || rc=1
      else
        echo "pi 尚未就绪，稍后重试"
        rc=1
      fi
    fi
    if [ -f "$PI_BILI_ROOT/dist/index.js" ] && [ "$rc" = 0 ]; then
      chmod +x "$PI_BILI_ROOT/dist/index.js"
      if [ -L "$BILI_ROOT" ]; then
        ln -sfn "$PI_BILI_ROOT" "$BILI_ROOT"
      elif [ -d "$BILI_ROOT" ]; then
        rm -rf "$BILI_ROOT"
        ln -sfn "$PI_BILI_ROOT" "$BILI_ROOT"
      else
        mkdir -p "$(dirname "$BILI_ROOT")"
        ln -sfn "$PI_BILI_ROOT" "$BILI_ROOT"
      fi
      ln -sfn "$BILI_ROOT/dist/index.js" "$HOME/.local/bin/bili"
      ln -sfn "$BILI_ROOT/dist/index.js" "$HOME/.local/bin/bili-proxy"
      # Agent 侧 bili 插件/MCP 是否启用由 Magpie 资源库（billion-context）与 bili 自身管理；
      # 这里只保证代码包与 CLI，不自动写 library MCP，
      # 避免把用户在 Magpie 里关掉的开关在下次 timer/rebuild 时重新打开。
    fi
    if [ "$rc" != 0 ]; then
      echo "警告: pi 的 billion-context 安装失败，稍后自动重试（journalctl --user -u magpie-install-bili）"
      exit 1
    fi
  '';

  contextModeInstall = pkgs.writeShellScript "magpie-install-context-mode" ''
    set -o pipefail
    ${toolPath}
    ${proxyProbe}
    rc=0
    CTX_UPDATE_STAMP="$HOME/.local/state/magpie/context-mode-update.stamp"
    mkdir -p "$(dirname "$CTX_UPDATE_STAMP")"
    CTX_UPDATE_DUE=1
    if [ -f "$CTX_UPDATE_STAMP" ] \
      && [ -n "$(find "$CTX_UPDATE_STAMP" -mmin -1440 -print -quit 2>/dev/null)" ]; then
      CTX_UPDATE_DUE=0
    fi
    CTX_CLI="$HOME/.local/node_modules/context-mode/cli.mjs"
    if [ ! -f "$CTX_CLI" ] || [ "$CTX_UPDATE_DUE" = 1 ]; then
      echo "==> 安装/更新 context-mode（npm，经代理）"
      CTX_TMP="$(mktemp -d)"
      if (cd /tmp && ${pkgs.coreutils}/bin/timeout 600 ${pkgs.nodejs}/bin/npm install --prefix "$CTX_TMP" context-mode@latest) \
        && [ -f "$CTX_TMP/node_modules/context-mode/cli.mjs" ]; then
        mkdir -p "$HOME/.local/node_modules/context-mode"
        cp -a "$CTX_TMP/node_modules/context-mode/." "$HOME/.local/node_modules/context-mode/"
      else
        echo "警告: context-mode 安装失败，稍后自动重试（journalctl --user -u magpie-install-context-mode）"
        [ -f "$CTX_CLI" ] || rc=1
      fi
      rm -rf "$CTX_TMP"
    fi
    if [ -f "$CTX_CLI" ]; then
      chmod +x "$CTX_CLI"
      ln -sfn "$CTX_CLI" "$HOME/.local/bin/context-mode"
      # Codex 的 context-mode 插件是否启用由 Magpie 资源库（context-mode）管理；
      # 这里只保证 CLI 包，不再自动 marketplace add/install/update 或 setup，
      # 避免把用户在 Magpie 里关掉的开关重新打开。
      if [ "$CTX_UPDATE_DUE" = 1 ]; then
        touch "$CTX_UPDATE_STAMP"
      fi
    fi
    exit "$rc"
  '';

  s3Config = pkgs.writeShellScript "magpie-install-s3" ''
    set -o pipefail
    ${toolPath}
    [ -x "$HOME/.local/bin/magpie" ] || exit 0
    SYNC_CONFIG="$HOME/.config/magpie/sync.json"
    if [ -r "$SYNC_CONFIG" ]; then
      echo "==> Magpie sync.json 已存在，保持 Magpie 配置"
      exit 0
    fi
    S3_AK="/run/secrets/magpie-s3-access-key-id"
    S3_SK="/run/secrets/magpie-s3-secret-access-key"
    S3_BUCKET="/run/secrets/magpie-s3-bucket"
    S3_ENDPOINT="/run/secrets/magpie-s3-endpoint"
    S3_PASS="/run/secrets/magpie-sync-passphrase"
    if [ -r "$S3_AK" ] && [ -r "$S3_SK" ] && [ -r "$S3_BUCKET" ] && [ -r "$S3_ENDPOINT" ] && [ -r "$S3_PASS" ]; then
      S3_URL="s3://$(cat "$S3_BUCKET")"
      S3_ENDPOINT_VALUE="$(cat "$S3_ENDPOINT")"
      S3_AK_VALUE="$(cat "$S3_AK")"
      S3_SK_VALUE="$(cat "$S3_SK")"
      S3_PASS_VALUE="$(cat "$S3_PASS")"
      S3_STATE="$(printf '%s\n' "$S3_URL" "$S3_ENDPOINT_VALUE" "$S3_AK_VALUE" "$S3_SK_VALUE" "$S3_PASS_VALUE" | ${pkgs.coreutils}/bin/sha256sum | cut -d' ' -f1)"
      S3_MARKER="$HOME/.local/state/magpie/s3-config.sha256"
      mkdir -p "$(dirname "$S3_MARKER")"
      if [ -r "$HOME/.config/magpie/sync.json" ] \
        && ${pkgs.jq}/bin/jq -e --arg url "$S3_URL" --arg endpoint "$S3_ENDPOINT_VALUE" --arg user "$S3_AK_VALUE" \
          '.url == $url and .endpoint == $endpoint and .user == $user' \
          "$HOME/.config/magpie/sync.json" >/dev/null 2>&1 \
        && [ "$(cat "$S3_MARKER" 2>/dev/null || true)" = "$S3_STATE" ]; then
        echo "==> Magpie S3 同步配置已是最新"
      else
        echo "==> 配置 Magpie S3 同步"
        if printf '%s\n%s\n' "$S3_SK_VALUE" "$S3_PASS_VALUE" | \
          "$HOME/.local/bin/magpie" s3 on "$S3_URL" \
            endpoint="$S3_ENDPOINT_VALUE" \
            access-key-id="$S3_AK_VALUE" \
            region=auto; then
          printf '%s\n' "$S3_STATE" > "$S3_MARKER"
        else
          echo "警告: Magpie S3 同步配置失败（journalctl --user -u magpie-install-s3）"
          exit 1
        fi
      fi
    fi
  '';

  servicesStart = pkgs.writeShellScript "magpie-install-services" ''
    set -o pipefail
    ${sdSystemctl}
    _sd start magpie.service --no-block || true
  '';

in
{
  # Codex 沙箱依赖 bubblewrap；RTK 需要 ≥0.50 才能支持 Codex hook，而 nixpkgs
  # 当前仅 0.41，故由 Magpie 的官方安装器安装到 ~/.local/bin。
  # tmux：scratchpad 的持久浮动终端需要它（niri 会话没有 tmux）。
  home.packages = [ pkgs.bubblewrap pkgs.tmux ];

  # 本机 atlassian MCP 启动器：库里的 shared 命令是 Windows 路径，本机覆盖
  # （magpie library mcp here）需要一个长期稳定的路径；home.file 软链随
  # rebuild 更新而路径不变，且避免单文件脚本直接进 home.packages 无法并入环境。
  home.file.".local/bin/mcp-atlassian-local".source = atlassianMcp;

  # Magpie Web（与网关同进程）的长期登录 key。不把 key 写进 Nix store：
  # 首次激活生成 0600 的 ~/.config/magpie/web.env，之后保持稳定。
  home.activation.magpie-web-key = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    set -e
    KEY_FILE="$HOME/.config/magpie/web.env"
    mkdir -p "$(dirname "$KEY_FILE")"
    if ! grep -qE '^MAGPIE_WEB_KEY=[A-Za-z0-9._~-]{16,}$' "$KEY_FILE" 2>/dev/null; then
      umask 077
      printf 'MAGPIE_WEB_KEY=%s\n' "$(${pkgs.openssl}/bin/openssl rand -hex 16)" > "$KEY_FILE"
    fi
    chmod 600 "$KEY_FILE"
  '';

  # 旧版本曾把 bili 共享守护声明为 bili.service，也用过固定 8787 的
  # bili-proxy.service 与 Codex 专用 8788 代理；Home Manager 只切换新代际
  # 软链，不会删除旧代际遗留的 user unit。这里在激活末尾幂等清理这些遗留单元。
  home.activation.cleanupLegacyBiliUnit = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    ${sdSystemctl}
    for _legacy_unit in bili.service bili-proxy.service bili-proxy-codex.service; do
      _legacy_file="$HOME/.config/systemd/user/$_legacy_unit"
      _legacy_wants="$HOME/.config/systemd/user/default.target.wants/$_legacy_unit"
      if [ -L "$_legacy_file" ] || [ -e "$_legacy_file" ]; then
        _legacy_target="$(readlink "$_legacy_file" 2>/dev/null || true)"
        case "$_legacy_target" in
          /nix/store/*-home-manager-files/.config/systemd/user/$_legacy_unit|/nix/store/*-$_legacy_unit/$_legacy_unit)
            _sd stop "$_legacy_unit" 2>/dev/null || true
            _sd disable "$_legacy_unit" 2>/dev/null || true
            rm -f "$_legacy_file" "$_legacy_wants"
            _sd daemon-reload 2>/dev/null || true
            ;;
        esac
      fi
    done
  '';

  # 每次 HM 激活（新代际）末尾重跑工具补装/自检服务。
  # 为什么放 HM 激活而不是 NixOS activation 的 `systemctl --user --machine`：
  # 1) NixOS 激活先于 switch-to-configuration，HM unit 软链仍指向旧代际，
  #    在那里 start magpie-install 跑的是旧脚本（新加的检测要等下一轮 timer）；
  # 2) switch 窗口内 `--user --machine` 可能整段不可达（实测 30s 轮询超时被静默
  #    跳过（2026-12-25 的工具检测曾因此漏掉）。
  # HM 激活此时已通过 reloadSystemd 连上用户 manager，且单元软链已是新代际；
  # 复用 HM 自身的 XDG_RUNTIME_DIR 兜底调 systemctl --user。nvm-install
  # 轻量重启（已装秒退），magpie-install 下载类只异步 start（不
  # restart，避免打断正在跑的补装；也不阻塞 HM 5 分钟激活上限）。
  home.activation.triggerToolInstallers = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    ${sdSystemctl}
    _tool_sd_status=$(_sd is-system-running 2>/dev/null || true)
    if [ "$_tool_sd_status" = running ] || [ "$_tool_sd_status" = degraded ]; then
      _sd restart --no-block nvm-install.service || true
      _sd start --no-block magpie-install.service || true
    fi
  '';

  systemd.user.services.magpie-install-magpie = mkToolUnit "magpie" "40min";
  systemd.user.services.magpie-install-codex = mkToolUnit "codex" "20min";
  systemd.user.services.magpie-install-pi = mkToolUnit "pi" "30min";

  systemd.user.services.magpie-install-rtk = mkTaskUnit {
    description = "异步安装/更新 RTK 并写入 Codex hook";
    timeout = "30min";
    script = rtkInstall;
  };
  systemd.user.services.magpie-install-bili = mkTaskUnit {
    description = "准备 pi 的 billion-context 副本并维护全局 CLI 链接";
    timeout = "30min";
    script = biliInstall;
  };
  systemd.user.services.magpie-install-context-mode = mkTaskUnit {
    description = "异步安装/更新 context-mode CLI";
    timeout = "30min";
    script = contextModeInstall;
  };
  systemd.user.services.magpie-install-s3 = mkTaskUnit {
    description = "配置 Magpie S3 同步";
    timeout = "10min";
    script = s3Config;
  };
  systemd.user.services.magpie-install-services = mkTaskUnit {
    description = "异步拉起 magpie/bili 相关用户服务";
    timeout = "2min";
    script = servicesStart;
    after = [ "magpie-install-bili.service" ];
  };
  systemd.user.services.magpie-install = {
    Unit = {
      Description = "异步调度 magpie / Codex / pi 补装与配置任务";
      # 主服务只做纯异步调度（缺失检查 + --no-block 触发独立单元，秒级返回），
      # 真正下载/配置都在各自后台单元里，互不阻塞；keep-old 避免 sd-switch 干扰。
      X-SwitchMethod = "keep-old";
    };
    # 由 timer 拉起，不进入 default.target；否则 Home Manager 激活的 sd-switch
    # 会等待该 oneshot，超过 HM 的 5 分钟超时后整次用户配置切换失败。
    Service = {
      Type = "oneshot";
      TimeoutStartSec = "5min";
      ExecStart = pkgs.writeShellScript "install-magpie" ''
        set -o pipefail
        FAIL=0
        ${toolPath}
        ${sdSystemctl}
        _ready() { [ -x "$1" ] && "$1" --version >/dev/null 2>&1; }

        # 1) 大工具缺失时交给各自独立后台单元，等它们完成后会回触本服务重跑
        _MAGPIE_OK=0
        if _ready "$HOME/.local/bin/magpie"; then
          _MAGPIE_OK=1
        elif [ -e "$HOME/.local/bin/magpie" ]; then
          rm -f "$HOME/.local/bin/magpie"
        fi
        if [ "$_MAGPIE_OK" = 0 ]; then
          echo "==> 异步补装 magpie（magpie-install-magpie.service）"
          _sd start --no-block magpie-install-magpie.service || FAIL=1
        fi
        for _tool in codex pi; do
          if ! _ready "$HOME/.local/bin/$_tool"; then
            echo "==> 异步补装 $_tool（magpie-install-$_tool.service）"
            _sd start --no-block "magpie-install-$_tool.service" || FAIL=1
          fi
        done

        # 2) 非下载/配置类任务同样拆成独立后台单元；一次 start 在同一事务中，
        #    由 services 单元的 After= 保证顺序（rtk/bili/context-mode/s3 之后）。
        echo "==> 异步触发配置任务单元"
        _sd start --no-block \
          magpie-install-rtk.service \
          magpie-install-bili.service \
          magpie-install-context-mode.service \
          magpie-install-s3.service \
          magpie-install-services.service || FAIL=1

        if [ "$FAIL" = 1 ]; then
          echo "警告: 部分异步单元触发失败（下次 timer 重试）"
          exit 1
        fi
      '';
    };
    Install.WantedBy = [ ];
  };

  systemd.user.timers.magpie-install = {
    Unit.Description = "定时/开机触发 Magpie 补装与同步配置";
    Timer = {
      OnBootSec = "2min";
      OnUnitInactiveSec = "30min";
      AccuracySec = "1min";
      Unit = "magpie-install.service";
    };
    Install.WantedBy = [ "timers.target" ];
  };

  # S3/Library 每 3 分钟可能把共享 hooks 写回本机；用轻量路径监视服务
  # 把 Codex 投影重新收敛，不改共享 library.json，也不影响其他设备。
  systemd.user.services.magpie = {
    Unit = {
      Description = "magpie model gateway";
      ConditionPathExists = "%h/.local/bin/magpie";
    };
    Service = {
      Type = "simple";
      # --web 在同一进程里提供 Magpie Web（只监听回环）；key 由 magpie-web-key
      # activation 生成到 ~/.config/magpie/web.env，重启/重建后保持不变。
      ExecStart = "%h/.local/bin/magpie serve --web=127.0.0.1:3430";
      EnvironmentFile = "%h/.config/magpie/web.env";
      # 不设 DISABLE_AUTOUPDATER: 该变量会把 magpie 钉在安装时的版本（"magpie keeps
      # it at the newest release while it runs (DISABLE_AUTOUPDATER=1 holds it)"）。
      # 现在允许自更新: settings.json 的 updateEvery=360（6h）决定检查频率，
      # autoRestart=true 让新版本在网关空闲后自动切换。
      # 日常更新由 Magpie 自身内置机制负责，本仓库不做定时兜底更新。
      Restart = "on-failure";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
