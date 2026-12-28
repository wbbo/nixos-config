# magpie —— 统一模型网关/路由 CLI（官方 install.sh 安装）
#
# 避免下载阻塞 Home Manager 激活。Magpie 自己管理模型、网关和 Library 动态
# 字段；本模块只补它不负责的稳定字段与 Linux 本机投影。
{ config, pkgs, lib, ... }:
let
  atlassianMcp = pkgs.writeShellScript "mcp-atlassian-local" ''
    unset PYTHONPATH
    exec ${pkgs.uv}/bin/uvx mcp-atlassian "$@"
  '';

  hookProjector = pkgs.writeShellScript "magpie-hook-projector" ''
    set -euo pipefail

    # S3 Library 里有两个 Windows 专用 bili hook。Magpie 没有 per-machine hook
    # override，又会在每次 S3 同步后原样写回，所以这里只对当前 Linux 用户的
    # agent 配置做幂等投影，不修改共享的 library.json。
    ${(pkgs.python3.withPackages (ps: [ ps.tomlkit ])).interpreter} - <<'PY'
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import tomlkit

HOME = Path.home()
WINDOWS_PATH = re.compile(r"[A-Za-z]:[/\\]")


def write_atomic(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    tmp = Path(name)
    try:
        with os.fdopen(fd, "wb") as stream:
            stream.write(data)
            stream.flush()
            os.fsync(stream.fileno())
        try:
            tmp.chmod(path.stat().st_mode & 0o777)
        except FileNotFoundError:
            tmp.chmod(0o600)
        tmp.replace(path)
    except Exception:
        tmp.unlink(missing_ok=True)
        raise


def hook_commands(entry: dict) -> list[str]:
    commands = []
    if isinstance(entry.get("command"), str):
        commands.append(entry["command"])
    for handler in entry.get("hooks") or []:
        if isinstance(handler, dict) and isinstance(handler.get("command"), str):
            commands.append(handler["command"])
    return commands


def prune_windows_hooks(doc: dict) -> bool:
    hooks = doc.get("hooks")
    if not isinstance(hooks, dict):
        return False
    before = json.dumps(hooks, sort_keys=True, ensure_ascii=False)
    for event, entries in list(hooks.items()):
        if not isinstance(entries, list):
            continue
        kept = []
        seen = set()
        for entry in entries:
            if not isinstance(entry, dict):
                kept.append(entry)
                continue
            commands = hook_commands(entry)
            is_bili = any("billion-context" in command for command in commands)
            is_windows = any(WINDOWS_PATH.search(command) for command in commands)
            if is_bili and is_windows:
                continue
            if is_bili:
                key = json.dumps(entry, sort_keys=True, ensure_ascii=False)
                if key in seen:
                    continue
                seen.add(key)
            kept.append(entry)
        hooks[event] = kept
    return json.dumps(hooks, sort_keys=True, ensure_ascii=False) != before


    hooks = doc.get("hooks")
    if hooks is None:
        hooks = {}
        doc["hooks"] = hooks
    if not isinstance(hooks, dict):
        return False
    before = json.dumps(hooks, sort_keys=True, ensure_ascii=False)
    command = (
        f"{sys.executable} "
    )
    for event in ("SessionStart", "UserPromptSubmit"):
        entries = hooks.get(event)
        if entries is None:
            entries = []
            hooks[event] = entries
        if not isinstance(entries, list):
            continue
        replacement = {"hooks": [{"type": "command", "command": command}]}
        kept = []
        replaced = False
        for entry in entries:
            is_title_hook = isinstance(entry, dict) and any(
                for cmd in hook_commands(entry)
            )
            if not is_title_hook:
                kept.append(entry)
                continue
            # 旧代际可能留下解释器路径已失效的条目：原位替换首条并去掉多余项。
            if not replaced:
                kept.append(replacement)
                replaced = True
        if not replaced:
            kept.append(replacement)
        hooks[event] = kept
    return json.dumps(hooks, sort_keys=True, ensure_ascii=False) != before


def resolve_statusline() -> Path | None:
    skills = HOME / ".config" / "magpie" / "library" / "skills"
    preferred = skills / "agent-setup" / "scripts" / "statusline-both.js"
    if preferred.is_file():
        return preferred
    best = None
    best_key = None
    for candidate in skills.glob("*/scripts/statusline-both.js"):
        try:
            if not candidate.is_file():
                continue
            key = (candidate.stat().st_mtime_ns, str(candidate))
        except OSError:
            # Magpie 自更新可能正在重命名 skill 目录，跳过瞬时消失的文件。
            continue
        if best_key is None or key > best_key:
            best = candidate
            best_key = key
    # 多个重命名残留目录时选最新脚本，避免按字典序回退到旧版本。
    return best


    script = resolve_statusline()
    if script is None:
        return False
    desired = {
        "type": "command",
        "command": f"node {script}",
        "refreshInterval": 5,
    }
    if doc.get("statusLine") == desired:
        return False
    doc["statusLine"] = desired
    return True


    if not path.exists():
        return
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    try:
        doc = json.loads(raw.decode("utf-8-sig"))
    except Exception as exc:
        return
    if not isinstance(doc, dict):
        return
    changed = prune_windows_hooks(doc)
    if not changed:
        return
    encoded = (b"\xef\xbb\xbf" if bom else b"") + (
        json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
    ).encode()
    write_atomic(path, encoded)


    if not path.exists():
        return
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    try:
        doc = json.loads(raw.decode("utf-8-sig"))
    except Exception as exc:
        return
    if not isinstance(doc, dict):
        return
    servers = doc.get("mcpServers")
    if not isinstance(servers, dict):
        return
    atlassian = servers.get("atlassian")
    if not isinstance(atlassian, dict):
        return
    env = atlassian.get("env")
    if not isinstance(env, dict) or "PYTHONPATH" not in env:
        return
    del env["PYTHONPATH"]
    encoded = (b"\xef\xbb\xbf" if bom else b"") + (
        json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
    ).encode()
    write_atomic(path, encoded)


def normalize_codex() -> None:
    path = HOME / ".codex" / "hooks.json"
    if not path.exists():
        return
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    try:
        doc = json.loads(raw.decode("utf-8-sig"))
    except Exception as exc:
        print(f"警告: 跳过 Codex hooks 投影({exc})", file=sys.stderr)
        return
    if not isinstance(doc, dict):
        return
    before = json.dumps(doc, sort_keys=True, ensure_ascii=False)
    hooks = doc.get("hooks")
    if isinstance(hooks, dict):
        for event in list(hooks):
            entries = hooks[event]
            if not isinstance(entries, list):
                continue
            hooks[event] = [
                entry for entry in entries
                if not any("billion-context" in cmd for cmd in hook_commands(entry))
            ]
            if not hooks[event]:
                del hooks[event]
    if not hooks:
        doc.pop("hooks", None)
    if json.dumps(doc, sort_keys=True, ensure_ascii=False) == before:
        return
    encoded = (b"\xef\xbb\xbf" if bom else b"") + (
        json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
    ).encode()
    write_atomic(path, encoded)


def normalize_codex_config() -> None:
    path = HOME / ".codex" / "config.toml"
    if not path.exists():
        return
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    try:
        doc = tomlkit.parse(raw.decode("utf-8-sig"))
    except Exception as exc:
        print(f"警告: 跳过 Codex config.toml 投影({exc})", file=sys.stderr)
        return
    changed = False

    # Codex 走 bili 代理链（对照 wbb@10.65.4.29）：把 Magpie 直连地址
    # （http://127.0.0.1:3425/...）改写为 bili 的 /bili/ 前缀链，让 Codex 流量
    # 同样经过 billion-context 的窗口对齐/上下文压缩。仅当 bili 已安装时改写；
    # `magpie codex` 重写回直连后由 hookWatch 再次收敛（幂等）。
    bili_dist = (
        HOME / ".local" / "lib" / "node_modules" / "billion-context" / "dist" / "index.js"
    )
    bili_prefix = "http://127.0.0.1:8788/bili/"
    magpie_origins = ("http://127.0.0.1:3425", "http://localhost:3425")

    def unwrap_str(value):
        if value is None:
            return None
        if hasattr(value, "unwrap"):
            value = value.unwrap()
        return value if isinstance(value, str) else None

    def bili_wrap_url(value):
        if not isinstance(value, str):
            return None
        if value.startswith(bili_prefix) or value.startswith(
            "http://localhost:8788/bili/"
        ):
            return None
        for origin in magpie_origins:
            if value == origin or value.startswith(origin + "/"):
                return bili_prefix + value
        return None

    if bili_dist.exists():
        wrapped = bili_wrap_url(unwrap_str(doc.get("openai_base_url")))
        if wrapped is not None:
            doc["openai_base_url"] = wrapped
            changed = True
        providers = doc.get("model_providers")
        if isinstance(providers, dict):
            magpie = providers.get("magpie")
            if isinstance(magpie, dict):
                wrapped = bili_wrap_url(unwrap_str(magpie.get("base_url")))
                if wrapped is not None:
                    magpie["base_url"] = wrapped
                    changed = True

    hooks = doc.get("hooks")
    hook_events = set()
    try:
        codex_hooks = json.loads(
            (HOME / ".codex" / "hooks.json").read_text(encoding="utf-8-sig")
        )
        hook_events = set((codex_hooks.get("hooks") or {}).keys())
    except Exception:
        pass
    if isinstance(hooks, dict):
        state = hooks.get("state")
        if isinstance(state, dict):
            user_hooks_prefix = f"{HOME / '.codex' / 'hooks.json'}:"
            for key in list(state):
                if (
                    "billion-context" in key
                    or (
                        key.startswith(user_hooks_prefix)
                        and ":session_start:" in key
                        and "SessionStart" not in hook_events
                    )
                ):
                    # 仅清掉旧的「用户级 hooks.json」孤儿条目；插件级信任键
                    # （如 context-mode@context-mode:.codex-plugin/hooks.json:…）
                    # 必须保留，否则 context-mode 的 SessionStart hook 变成 untrusted。
                    del state[key]
                    changed = True
            if not state:
                del hooks["state"]
    if not hooks:
        doc.pop("hooks", None)
    if not changed:
        return
    encoded = (b"\xef\xbb\xbf" if bom else b"") + tomlkit.dumps(doc).encode()
    write_atomic(path, encoded)


def ensure_pi_settings() -> None:
    path = HOME / ".pi" / "agent" / "settings.json"
    pi_prefix = str(HOME / ".local" / "share" / "pi")
    desired = {
        "npmCommand": ["npm", "--prefix", pi_prefix],
        # pi 默认的自更新会执行 `npm ... install -g`；本机 pi 是 prefix 内非全局安装，
        # 必须改用同一 prefix 的非 -g 安装，避免更新到 lib/node_modules 后 CLI 仍指向旧目录。
        "selfUpdateCommand": ["npm", "--prefix", pi_prefix, "install", "{installSpec}"],
    }
    # Magpie 开启 agents' settings 同步（sync.json 的 agentFiles）时，pi 的
    # compaction 由 Magpie 同步值决定，nix 投影不再覆盖。
    sync_path = HOME / ".config" / "magpie" / "sync.json"
    agent_sync = False
    if sync_path.exists():
        try:
            agent_sync = json.loads(sync_path.read_text(encoding="utf-8")).get("agentFiles") is True
        except Exception:
            agent_sync = False
    if not agent_sync:
        # pi 默认要到窗口减 reserveTokens（1000000-16384≈983616，98%）才自动压缩；
        # 网关给 group/deepseek-flash 的窗口是 1000000，reserve 200000 使其在
        desired["compaction"] = {
            "enabled": True,
            "keepRecentTokens": 20000,
            "modelOverrides": {
                "magpie/group/deepseek-flash": {"reserveTokens": 200000},
            },
        }
    bom = False
    if path.exists():
        raw = path.read_bytes()
        bom = raw.startswith(b"\xef\xbb\xbf")
        try:
            doc = json.loads(raw.decode("utf-8-sig"))
        except Exception as exc:
            print(f"警告: 跳过 pi 设置投影({exc})", file=sys.stderr)
            return
        if not isinstance(doc, dict):
            return
        if all(doc.get(key) == value for key, value in desired.items()):
            return
    else:
        doc = {}
    # NixOS 的 npm 全局 prefix 是只读 /nix/store，pi 的 npm 操作必须指向
    # 可写 prefix（与 magpie-install-pi 的 PI_PREFIX 保持一致）；未开启 agent 同步时
    # 同时固定自动压缩阈值（80%）。只管理这些字段。
    doc.update(desired)
    encoded = (b"\xef\xbb\xbf" if bom else b"") + (
        json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
    ).encode()
    write_atomic(path, encoded)


normalize_codex()
normalize_codex_config()
ensure_pi_settings()
PY
  '';

  # 能力声明等），不改共享的 providers.json / settings.json / library.json。
  # 两分组与模型菜单已手动收敛；共享配置由 Magpie S3 双向同步，其他设备的修改变更
  # 不会再被本机脚本删组或改写可见性。
  # 菜单用内置 Default 行承载 DeepSeek-Flash 主模型，另两行直接选择两个路由组。
    set -euo pipefail
    JQ=${pkgs.jq}/bin/jq

    mkdir -p "$HOME/.cache/magpie"
    ${pkgs.util-linux}/bin/flock 9

    # Magpie 开启 agents' settings 同步（sync.json 的 agentFiles）时，Agent 自身
    # 的配置（压缩阈值等）以 Magpie 同步值为准，nix 投影不覆盖这些字段。
    AGENT_SYNC=0
    if [ -r "$HOME/.config/magpie/sync.json" ] && \
      "$JQ" -e '.agentFiles == true' "$HOME/.config/magpie/sync.json" >/dev/null 2>&1; then
      AGENT_SYNC=1
    fi
    desired_ok() {
      [ -r "$CFG" ] || return 1
      "$JQ" -e '
        ((.model // "") as $m |
          ($m == "" or $m == "group/deepseek-flash" or $m == "group/deepseek-flash[1m]" or
           $m == "group/z.ai" or $m == "group/z.ai[1m]")) and
        .env.ANTHROPIC_DEFAULT_MODEL == "group/deepseek-flash[1m]" and
        .env.ANTHROPIC_DEFAULT_OPUS_MODEL == "group/deepseek-flash[1m]" and
        .env.ANTHROPIC_DEFAULT_SONNET_MODEL == "group/deepseek-flash[1m]" and
        .env.ANTHROPIC_DEFAULT_HAIKU_MODEL == "group/deepseek-flash[1m]" and
        .env.ANTHROPIC_SMALL_FAST_MODEL == "group/deepseek-flash[1m]" and
        .env.ANTHROPIC_DEFAULT_FABLE_MODEL == null and
        (($agent_sync == "1") or .autoCompactWindow == 1000000) and
        .env.ANTHROPIC_AUTH_TOKEN == "magpie" and
        (.env.ANTHROPIC_BASE_URL // "") != "" and
        .modelPicker.replaceBuiltInOptions == true and
        ((.modelPicker.options // []) | map({model,label,description}) == [
          {model:"group/deepseek-flash[1m]",label:"DeepSeek-Flash",description:"routing group · via magpie"},
          {model:"group/z.ai[1m]",label:"z.ai",description:"routing group · via magpie"}
        ])
      ' --arg agent_sync "$AGENT_SYNC" "$CFG" >/dev/null 2>&1
    }

    desired_ok && exit 0

    "$JQ" '
      (if ((.model // "") == "" or .model == "group/deepseek-flash" or .model == "group/deepseek-flash[1m]" or
           .model == "group/z.ai" or .model == "group/z.ai[1m]")
       then .
       else del(.model) end)
      | .env.ANTHROPIC_DEFAULT_MODEL = "group/deepseek-flash[1m]"
      | .env.ANTHROPIC_DEFAULT_OPUS_MODEL = "group/deepseek-flash[1m]"
      | .env.ANTHROPIC_DEFAULT_SONNET_MODEL = "group/deepseek-flash[1m]"
      | .env.ANTHROPIC_DEFAULT_HAIKU_MODEL = "group/deepseek-flash[1m]"
      | .env.ANTHROPIC_SMALL_FAST_MODEL = "group/deepseek-flash[1m]"
      | del(.env.ANTHROPIC_DEFAULT_FABLE_MODEL)
      | (if $agent_sync == "1" then . else
          | .autoCompactWindow = 1000000
        end)
      | .env.ANTHROPIC_AUTH_TOKEN = "magpie"
      | if ((.env.ANTHROPIC_BASE_URL // "") == "") then
          .env.ANTHROPIC_BASE_URL = "http://127.0.0.1:3425"
        else . end
      | .modelPicker = {
          replaceBuiltInOptions: true,
          options: [
            {model:"group/deepseek-flash[1m]",label:"DeepSeek-Flash",description:"routing group · via magpie"},
            {model:"group/z.ai[1m]",label:"z.ai",description:"routing group · via magpie"}
          ]
        }
    ' --arg agent_sync "$AGENT_SYNC" "$CFG" > "$CFG.tmp.$$"
    "$JQ" -e . "$CFG.tmp.$$" >/dev/null 2>&1
    chmod --reference="$CFG" "$CFG.tmp.$$" 2>/dev/null || chmod 600 "$CFG.tmp.$$"
    mv "$CFG.tmp.$$" "$CFG"
  '';

  biliGuards = pkgs.writeShellScript "bili-guards" ''
    set -euo pipefail
    CFG="$HOME/.config/billion-context/billion-context.json"
    ${pkgs.coreutils}/bin/mkdir -p "$(${pkgs.coreutils}/bin/dirname "$CFG")"
    if ! ${pkgs.jq}/bin/jq -e . "$CFG" >/dev/null 2>&1; then
      printf '{"providers":{}}\n' > "$CFG"
    fi
    TMP="$CFG.tmp.$$"
    ${pkgs.jq}/bin/jq '.compress.requireNudge = true | .compress.requireRecommendation = true | .autoUpdate = false' "$CFG" > "$TMP"
    if ${pkgs.diffutils}/bin/cmp -s "$TMP" "$CFG"; then
      ${pkgs.coreutils}/bin/rm -f "$TMP"
    else
      ${pkgs.coreutils}/bin/chmod --reference="$CFG" "$TMP" 2>/dev/null || ${pkgs.coreutils}/bin/chmod 600 "$TMP"
      ${pkgs.coreutils}/bin/mv "$TMP" "$CFG"
    fi
    ${pkgs.coreutils}/bin/chmod 600 "$CFG"
  '';
  # 要到窗口减 16384（约 98%）才压缩，显式 80% 后按窗口比例动态计算（1M 时约 800000）。
    set -o pipefail
    # nix 投影不覆盖。未开启或缺少 sync.json 时继续写本机 80% 阈值。
    if [ -r "$HOME/.config/magpie/sync.json" ] && \
      ${pkgs.jq}/bin/jq -e '.agentFiles == true' "$HOME/.config/magpie/sync.json" >/dev/null 2>&1; then
      exit 0
    fi
  '';
  hookWatch = pkgs.writeShellScript "magpie-hook-watch" ''
    set -o pipefail
    ${hookProjector}
    ${biliGuards}
    ${pkgs.coreutils}/bin/mkdir -p "$HOME/.config/billion-context"
    ${pkgs.inotify-tools}/bin/inotifywait -m \
      -e close_write,move,create --format '%w%f' \
      while IFS= read -r file; do
        case "$file" in
          */billion-context/billion-context.json) ${biliGuards} || true ;;
        esac
        case "$file" in
        esac
      done
  '';

  # billion-context 常驻代理：仅 Codex 保留固定 8788（systemd 常驻）；
  # 会话代理。bili 本体由 magpie-install 非声明式安装到 ~/.local（不在 nix
  # store），故由 ConditionPathExists 等安装后再启动。若目标端口正被会话级代理
  # 占用（本会话启动时 hook 派生的 armed 实例），先等它随会话退出再接管 ——
  # 不能杀它，否则会断掉活跃会话的模型流量；bili start 端口忙会直接失败。
  # 每个常驻服务使用独立 sessions 目录：bili 官方要求每个 index.db 只有一个
  # 长期写入者；与默认目录共用时启动扫描大库会触发 split-brain/verifyDrift
  biliDaemon = port: lane:
    pkgs.writeShellScript "bili-daemon-${port}" ''
      set -o pipefail
      export BILI_SESSIONS_DIR="$HOME/.local/share/billion-context/sessions-${lane}"
      ${pkgs.coreutils}/bin/mkdir -p "$BILI_SESSIONS_DIR"
      BILI_ENTRY="$HOME/.local/lib/node_modules/billion-context/dist/index.js"
      busy=0
      # 用 TCP 连接判断端口是否仍被监听，而不是 /__bili/health：bili 负载高时
      # 健康接口可能超过 1s 才响应（实测 8787 在 2s 超时下失败），误判端口空闲会
      # 直接 exec 出 EADDRINUSE，随后 Restart=always 每 3s 重启一次。
      while ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/${port}' 2>/dev/null; do
        if [ "$busy" = 0 ]; then
          echo "bili: ${port} held by another instance (e.g. session-owned proxy); waiting for it to exit"
          busy=1
        fi
        sleep 5
      done
      exec ${pkgs.nodejs}/bin/node "$BILI_ENTRY" start --host 127.0.0.1 --port ${port}
    '';

  # 避免慢速大文件下载阻塞主服务 magpie-install 与彼此；安装成功后回触主服务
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
        elif ! { [ -x "$HOME/.local/bin/magpie" ] && "$HOME/.local/bin/magpie" --version >/dev/null 2>&1; }; then
        else
          else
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
        else
          if ${pkgs.curl}/bin/curl --connect-timeout 10 --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors -fsSL \
          else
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
    if [ -x "$RTK_BIN" ]; then
      RTK_AFTER="$("$RTK_BIN" --version 2>/dev/null | ${pkgs.gawk}/bin/awk '{print $2; exit}')"
      RTK_NEW=$(printf '%s' "$RTK_AFTER" | ${pkgs.gawk}/bin/awk -F. '
        NR == 1 { if ($1+0 > 0 || $2+0 >= 50) print 1; else print 0 }
      ')
      if [ "$RTK_NEW" = 1 ]; then
        if [ ! -f "$HOME/.codex/hooks.json" ] \
          || ! ${pkgs.jq}/bin/jq -e '
            [(.hooks.PreToolUse // [])[] | .hooks // [] | .[] | .command // ""]
            | any(contains("rtk hook codex"))
          ' "$HOME/.codex/hooks.json" >/dev/null 2>&1; then
          "$HOME/.local/bin/magpie" library rtk on codex >/dev/null 2>&1 || true
        fi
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
      BILI_NODE="${pkgs.nodejs}/bin/node"
      if ! "$HOME/.local/bin/magpie" library mcp show bili 2>/dev/null | ${pkgs.jq}/bin/jq -e \
        --arg cmd "$BILI_NODE" --arg entry "$BILI_ENTRY" '
          .command == $cmd and ((.args // []) == [$entry])
        ' >/dev/null 2>&1; then
        "$HOME/.local/bin/magpie" library mcp here bili "$BILI_NODE" "$BILI_ENTRY" >/dev/null 2>&1 || true
      fi
      # MCP 面缺失时自动重跑官方安装器补齐。Codex 保持固定 8788 方案不变。
        if ! "$HOME/.local/bin/bili" plugin list 2>/dev/null | grep -Fq 'installed (managed settings block + MCP)'; then
        fi
      fi
    fi
    ATL_LOCAL="$HOME/.local/bin/mcp-atlassian-local"
    [ -x "$ATL_LOCAL" ] || ATL_LOCAL="${atlassianMcp}"
    if [ -x "$ATL_LOCAL" ]; then
      if ! "$HOME/.local/bin/magpie" library mcp show atlassian 2>/dev/null | ${pkgs.jq}/bin/jq -e \
        --arg cmd "$ATL_LOCAL" '
          .command == $cmd and ((.args // []) == [])
        ' >/dev/null 2>&1; then
        "$HOME/.local/bin/magpie" library mcp here atlassian "$ATL_LOCAL" >/dev/null 2>&1 || true
      fi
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
        elif [ "$CTX_UPDATE_DUE" = 1 ]; then
        fi
      fi
      if [ -x "$HOME/.local/bin/codex" ]; then
        if ! "$HOME/.local/bin/codex" plugin list 2>/dev/null | grep -q 'context-mode@context-mode.*installed'; then
          ${pkgs.coreutils}/bin/timeout 90 "$HOME/.local/bin/codex" plugin marketplace add mksglu/context-mode >/dev/null 2>&1 || true
          ${pkgs.coreutils}/bin/timeout 90 "$HOME/.local/bin/codex" plugin add context-mode@context-mode >/dev/null 2>&1 || true
        elif [ "$CTX_UPDATE_DUE" = 1 ]; then
          ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/codex" plugin marketplace upgrade context-mode >/dev/null 2>&1 || true
        fi
        if ! "$HOME/.local/bin/context-mode" doctor --agents codex >/dev/null 2>&1; then
          ${pkgs.coreutils}/bin/timeout 90 "$HOME/.local/bin/context-mode" setup --yes --agents codex >/dev/null 2>&1 || true
        fi
      fi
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
    _sd start bili-proxy-codex.service --no-block || true
  '';

  configProjection = pkgs.writeShellScript "magpie-install-config" ''
    set -o pipefail
    ${toolPath}
    fi
    if [ -x "$HOME/.local/bin/magpie" ]; then
    fi
    ${hookProjector} || true
    ${biliGuards} || echo "警告: bili 压缩守卫投影失败（稍后由 watcher 重试）"
  '';

  biliProxyUnit = label: port: lane: {
    Unit = {
      Description = "billion-context proxy for ${label} (user zone ${port})";
      After = [ "network.target" ];
      ConditionPathExists = "%h/.local/lib/node_modules/billion-context/dist/index.js";
    };
    Service = {
      Type = "simple";
      ExecStart = biliDaemon port lane;
      Restart = "always";
      RestartSec = 3;
      KillSignal = "SIGTERM";
      # 活跃会话下 bili 关闭要收尾请求并回刷 WAL；实测 20s 会被 systemd SIGKILL，
      # 给足以避免 rebuild 时强杀导致 index.db/WAL 停在进行中的状态。
      TimeoutStopSec = 60;
    };
    Install.WantedBy = [ "default.target" ];
  };

in
{
  # Codex 沙箱依赖 bubblewrap；RTK 需要 ≥0.50 才能支持 Codex hook，而 nixpkgs
  # 当前仅 0.41，故由 Magpie 的官方安装器安装到 ~/.local/bin。
  # 开独立 pane（niri 会话没有 tmux）。
  home.packages = [ pkgs.bubblewrap pkgs.tmux ];

  # 本机 atlassian MCP 启动器：库里的 shared 命令是 Windows 路径，本机覆盖
  # （magpie library mcp here）需要一个长期稳定的路径；home.file 软链随
  # rebuild 更新而路径不变，且避免单文件脚本直接进 home.packages 无法并入环境。
  home.file.".local/bin/mcp-atlassian-local".source = atlassianMcp;

  # 将标题设为会话名（已有 AI/自定义标题不干预）。

  # hooks/plugins；statusLine 与 base URL 收敛由 hookProjector 统一负责。
    # 激活脚本是平铺的 set -eu；子 shell 隔离 exit，避免异常分支提前结束
    # 整个 HM 激活，导致 current-home gcroot 与后续钩子被跳过。
    # 激活项与 watcher 都会调用），此处不再重复实现。
    (
    set -e
    mkdir -p "$(dirname "$CFG")"
    # Magpie 开启 agents' settings 同步（sync.json 的 agentFiles）时，Agent 自身的
    # 压缩配置（PCT / DISABLE_AUTO_COMPACT）以同步值为准，nix 投影不覆盖。
    AGENT_SYNC=0
    if [ -r "$HOME/.config/magpie/sync.json" ] && \
      ${pkgs.jq}/bin/jq -e '.agentFiles == true' "$HOME/.config/magpie/sync.json" >/dev/null 2>&1; then
      AGENT_SYNC=1
    fi
    if [ -f "$CFG" ]; then
      ${pkgs.jq}/bin/jq -e . "$CFG" >/dev/null 2>&1 || exit 0
    else
      printf '{}\n' > "$CFG"
    fi
    if ! ${pkgs.jq}/bin/jq '
      | .language = "chinese"
      | .attribution = {commit: "", pr: "", sessionUrl: false}
      | .teammateMode = "tmux"
      # deny 规则在 bypassPermissions 下仍生效（社区安全网）：保护明文密钥/常见凭据
      # 并拦截高危命令。已有 deny 条目会合并保留。
      | .permissions = ((if (.permissions | type) == "object" then .permissions else {} end)
          | del(.allow)
          | .deny = (((.deny // []) + [
              "Read(./.env)",
              "Read(./.env.*)",
              "Read(./secrets/**)",
              "Read(~/.ssh/id_rsa)",
              "Read(~/.ssh/id_ed25519)",
              "Read(~/.ssh/id_ecdsa)",
              "Read(~/.ssh/id_dsa)",
              "Read(~/.ssh/*.pem)",
              "Read(~/.aws/credentials)",
              "Read(~/.config/gh/hosts.yml)",
              "Read(//run/secrets/**)",
              "Read(//run/secrets-for-users/**)",
              "Bash(rm -rf /)",
              "Bash(rm -rf ~)",
              "Bash(git push --force*)",
              "Bash(git push -f)",
              "Bash(git push -f *)",
              "Bash(git reset --hard*)"
            ]) | unique))
      | if ((.permissions // {}) | length) == 0 then del(.permissions) else . end
      | .env = ((if (.env | type) == "object" then .env else {} end) + {
          MCP_TIMEOUT: "60000",
          # 自管代理并按需拉起，不再依赖已移除的常驻 8787；上游仍由
        } + (if $agent_sync == "1" then {} else {
          # settings.json 的 agentCompactPcts。开启 agents 配置同步时跳过，
          # 由 Magpie 同步值接管。
          # billion-context 受管块只在字段缺失时写入 DISABLE_AUTO_COMPACT=1；
          DISABLE_AUTO_COMPACT: "0"
        } end))
    ' --arg agent_sync "$AGENT_SYNC" "$CFG" > "$CFG.tmp.$$"; then
      rm -f "$CFG.tmp.$$"
      exit 1
    fi
    ${pkgs.jq}/bin/jq -e . "$CFG.tmp.$$" >/dev/null 2>&1 || { rm -f "$CFG.tmp.$$"; exit 1; }
    chmod --reference="$CFG" "$CFG.tmp.$$" 2>/dev/null || chmod 600 "$CFG.tmp.$$"
    mv "$CFG.tmp.$$" "$CFG"
    )
  '';

  '';

  # 首次安装由 magpie-install 尾部补写。
    if [ -x "$HOME/.local/bin/magpie" ]; then
    fi
  '';

    ${ompCompaction} || true
  '';

  # 统一本机投影：标题兜底 hook、statusLine、Codex 配置与
  # bili MCP env。S3 同步或另一台设备回写后由 magpie-hooks-watch / magpie-install 再次收敛。
    ${hookProjector} || true
  '';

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

  # bili 压缩守卫：requireNudge（20 轮 nudge 信用窗）+ requireRecommendation
  # （只折 bili 推荐集合）。只拦截模型自主发起的可选折叠；溢出兜底不受影响。
  # 幂等合并进 magpie/bili 写的 ~/.config/billion-context/billion-context.json；
  # HM 激活、magpie-install 收尾与 hookWatch 监听变化时都会收敛，避免 S3 回写覆盖。
  home.activation.bili-guards = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${biliGuards}
  '';

  # Codex 的稳定偏好（TUI 展示、项目信任等）按字段合并；model/provider、
  # model_catalog_json、openai_base_url、model_providers、mcp_servers 和
  # hooks.state 等 Magpie/Codex 动态字段保持原样。
  home.activation.codex-settings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    CFG="$HOME/.codex/config.toml"
    mkdir -p "$(dirname "$CFG")"
    ${(pkgs.python3.withPackages (ps: [ ps.tomlkit ])).interpreter} - "$CFG" <<'PY'
import os
import json
import sys
from pathlib import Path
import tempfile
import tomlkit

HOME = Path.home()
# Magpie 开启 agents' settings 同步（sync.json 的 agentFiles）时，Codex 的
# async_compaction 等 Agent 自身配置以 Magpie 同步值为准，不在这里覆盖。
sync_path = HOME / ".config" / "magpie" / "sync.json"
agent_sync = False
if sync_path.exists():
    try:
        agent_sync = json.loads(sync_path.read_text(encoding="utf-8")).get("agentFiles") is True
    except Exception:
        agent_sync = False
path = Path(sys.argv[1])
if path.exists():
    raw = path.read_bytes()
    has_bom = raw.startswith(b"\xef\xbb\xbf")
    text = raw.decode("utf-8-sig")
    try:
        doc = tomlkit.parse(text)
    except Exception as exc:
        print(f"警告: 跳过 Codex config.toml 合并({exc})", file=sys.stderr)
        raise SystemExit(0)
else:
    has_bom = False
    doc = tomlkit.document()

def table(parent, name):
    value = parent.get(name)
    if value is None:
        parent[name] = tomlkit.table()
    elif not isinstance(value, dict):
        raise TypeError(f"{name} 不是 TOML 表")
    return parent[name]

try:
    doc["plan_mode_reasoning_effort"] = "max"
    doc["suppress_unstable_features_warning"] = True
    # 本仓库 AGENTS.md 约 60KB，Codex 默认 32KB 读断后会告警降级；放宽到 64KB。
    doc["project_doc_max_bytes"] = 65536

    features = table(doc, "features")
    features["goals"] = True
    # 上下文自动压缩统一 80%：Codex 前台阈值由 Magpie 写入
    # ~/.codex/magpie-models.json（agentCompactPcts.codex=80），后台异步压缩
    # 阈值写在 features.async_compaction 表里。
    # Magpie 开启 agents' settings 同步时，async_compaction 由 Magpie 管理，不再覆盖。
    if not agent_sync:
        if not isinstance(features.get("async_compaction"), dict):
            features["async_compaction"] = tomlkit.table()
        async_compaction = features["async_compaction"]
        async_compaction["enabled"] = True
        async_compaction["model_async_compact_threshold_percent"] = 80
    # Codex 0.178/0.179 中自定义 status line provider 与内置 [tui].status_line
    # 互斥（选中 provider 后 refresh_provider_footer 直接 return，内置字段整段不渲染），
    # 因此优先显示内置 status_line，不启用 Magpie 的 Codex provider。
    if "tui_extensions_statusline" in features:
        del features["tui_extensions_statusline"]

    tui = table(doc, "tui")
    for key, value in {
        "status_line": [
            "current-dir",
            "git-branch",
            "model-with-reasoning",
            "context-used",
            "used-tokens",
            "estimated-thread-cost",
        ],
        "screen_reader_detection_done": True,
        "status_line_use_colors": True,
        "terminal_title": ["activity", "thread-title"],
        "sidebar_width_percent": 34,
        "agents_overview_grouping": "project",
        "resume_cwd": "session",
        "session_picker_view": "dense",
    }.items():
        tui[key] = value
    if "status_line_provider" in tui:
        del tui["status_line_provider"]

    servers = table(doc, "mcp_servers")
    if "quota_line" in servers:
        del servers["quota_line"]

    projects = table(doc, "projects")
    for project in (str(HOME / "code" / "nixos-config"),):
        entry = table(projects, project)
        entry["trust_level"] = "trusted"

    rendered = tomlkit.dumps(doc)
except Exception as exc:
    print(f"警告: 跳过 Codex config.toml 合并({exc})", file=sys.stderr)
    raise SystemExit(0)

fd, tmp_name = tempfile.mkstemp(prefix=".config.toml.", dir=path.parent)
tmp = Path(tmp_name)
try:
    with os.fdopen(fd, "wb") as stream:
        if has_bom:
            stream.write(b"\xef\xbb\xbf")
        stream.write(rendered.encode("utf-8"))
        stream.flush()
        os.fsync(stream.fileno())
    try:
        tmp.chmod(path.stat().st_mode & 0o777)
    except FileNotFoundError:
        tmp.chmod(0o600)
    tmp.replace(path)
except Exception:
    try:
        os.close(fd)
    except OSError:
        pass
    tmp.unlink(missing_ok=True)
    raise
PY
  '';

  # 同一标记。安装后主动补上该标记，使初始化完成即可直接进入会话。
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
        set -o pipefail
        [ -f "$CFG" ] || { umask 077; printf '{}\n' > "$CFG"; }
        # 仅处理合法 JSON；保留用户已有字段，不覆盖 Magpie 的接线配置。
        ${pkgs.jq}/bin/jq -e . "$CFG" >/dev/null 2>&1 || exit 0
        ${pkgs.jq}/bin/jq -e '.hasCompletedOnboarding == true' "$CFG" >/dev/null 2>&1 && exit 0
        ${pkgs.jq}/bin/jq '. + {hasCompletedOnboarding: true}' "$CFG" > "$CFG.tmp.$$"
        ${pkgs.jq}/bin/jq -e '.hasCompletedOnboarding == true' "$CFG.tmp.$$" >/dev/null 2>&1 || exit 1
        chmod --reference="$CFG" "$CFG.tmp.$$" 2>/dev/null || chmod 600 "$CFG.tmp.$$"
        mv "$CFG.tmp.$$" "$CFG"
      '';
    };
    Install.WantedBy = [ "default.target" ];
  };

  # Home Manager 只切换新代际软链，不会删除旧代际遗留的 user unit。这里在激活
  # 末尾幂等清理这两个遗留单元，只保留 Codex 的 bili-proxy-codex.service（8788）。
  home.activation.cleanupLegacyBiliUnit = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    ${sdSystemctl}
    for _legacy_unit in bili.service bili-proxy.service; do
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
  # HM 激活此时已通过 reloadSystemd 连上用户 manager，且单元软链已是新代际；
  # nvm-install 轻量重启（已装秒退），magpie-install 下载类只异步 start（不
  # restart，避免打断正在跑的补装；也不阻塞 HM 5 分钟激活上限）。
  home.activation.triggerToolInstallers = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    ${sdSystemctl}
    _tool_sd_status=$(_sd is-system-running 2>/dev/null || true)
    if [ "$_tool_sd_status" = running ] || [ "$_tool_sd_status" = degraded ]; then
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
    description = "准备 pi 的 billion-context 副本并维护全局链接与本机 MCP here 覆盖";
    timeout = "30min";
    script = biliInstall;
  };
  systemd.user.services.magpie-install-context-mode = mkTaskUnit {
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
  systemd.user.services.magpie-install-config = mkTaskUnit {
    description = "异步收敛本机 hooks / 模型 / 思考档位投影";
    timeout = "5min";
    script = configProjection;
    after = [
      "magpie-install-bili.service"
      "magpie-install-context-mode.service"
      "magpie-install-s3.service"
    ];
  };

  systemd.user.services.magpie-install = {
    Unit = {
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
        else
          fi
          fi
        fi
          if ! _ready "$HOME/.local/bin/$_tool"; then
            echo "==> 异步补装 $_tool（magpie-install-$_tool.service）"
            _sd start --no-block "magpie-install-$_tool.service" || FAIL=1
          fi
        done

        # 2) 非下载/配置类任务同样拆成独立后台单元；一次 start 在同一事务中，
        #    由 config/services 单元的 After= 保证顺序（rtk/bili/context-mode/s3 之后）。
        echo "==> 异步触发配置任务单元"
        _sd start --no-block \
          magpie-install-rtk.service \
          magpie-install-bili.service \
          magpie-install-context-mode.service \
          magpie-install-s3.service \
          magpie-install-services.service \
          magpie-install-config.service || FAIL=1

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

  # Magpie 没有 per-machine hook override，因此用轻量路径监视服务把本机投影
  # 重新收敛，不改共享 library.json，也不影响其他设备。
  systemd.user.services.magpie-hooks-watch = {
    Service = {
      Type = "simple";
      ExecStart = hookWatch;
      Restart = "on-failure";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.bili-proxy-codex = biliProxyUnit "Codex" "8788" "codex";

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
      Environment = [
      ];
      # 不设 DISABLE_AUTOUPDATER: 该变量会把 magpie 钉在安装时的版本（"magpie keeps
      # it at the newest release while it runs (DISABLE_AUTOUPDATER=1 holds it)"）。
      # 现在允许自更新: settings.json 的 updateEvery=360（6h）决定检查频率，
      # 日常更新由 Magpie 自身内置机制负责，本仓库不做定时兜底更新。
      Restart = "on-failure";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
