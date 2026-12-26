# magpie —— 统一模型网关/路由 CLI（官方 install.sh 安装）
#
# 安装脚本、Claude Code、Codex、RTK 与 billion-context 都放在用户级服务中，
# 避免下载阻塞 Home Manager 激活。Magpie 自己管理模型、网关和 Library 动态
# 字段；本模块只补它不负责的稳定字段与 Linux 本机投影。
{ pkgs, lib, ... }:
let
  atlassianMcp = pkgs.writeShellScript "mcp-atlassian-local" ''
    unset PYTHONPATH
    exec ${pkgs.uv}/bin/uvx mcp-atlassian "$@"
  '';

  # claude-anyteam 的 spawn shim 在拉起外部 CLI teammate 时，会用 PATH 里的
  # `python` 做 wrapper MCP import 探针、用 `claude-anyteam-wrapper` 做 MCP 入口。
  # uv tool 的 venv bin 不在 Claude 会话 PATH 中，这里仅在路由前缀
  # （codex-*/gemini-*/kimi-*）时把 venv bin 前置到 PATH 再转交 shim：
  # `python` 解析到 venv 内的 python（能 import claude_anyteam），
  # `claude-anyteam-wrapper` 与 `claude-anyteam` 也能被找到；原生 teammate
  # 与普通 `claude-*` 队友保持原 PATH 不变。
  anyteamShim = pkgs.writeShellScript "claude-anyteam-teammate-shim" ''
    agent_name=""
    prev=""
    for arg in "$@"; do
      case "$prev" in
        --agent-name) agent_name="$arg" ;;
      esac
      case "$arg" in
        --agent-name=*) agent_name="''${arg#--agent-name=}" ;;
      esac
      prev="$arg"
    done
    case "$agent_name" in
      codex-*|gemini-*|kimi-*)
        export PATH="$HOME/.local/share/uv/tools/claude-anyteam/bin:$HOME/.local/bin:$PATH"
        ;;
    esac
    exec "$HOME/.local/bin/claude-anyteam-spawn-shim" "$@"
  '';

  # claude-anyteam 0.8.4 与 Claude Code 2.1.x 的兼容补丁（上游 issue #88）：
  # 2.1.x 的 team config 不再给 team-lead/teammate 写 `model` 字段、teammate 也
  # 不再带 `prompt`，而 0.8.4 的 `claude_teams.models` 把二者设成必填，导致
  # wrapper MCP 的 send_message / read_config 全部 TeamConfig 校验失败；缺
  # prompt 还会把 teammate 误判为 LeadMember（丢 capabilities/color）。uv 安装
  # 后幂等打补丁（放宽 model/prompt 默认值 + 按 team-lead 区分成员类型）。
  anyteamCompat = pkgs.writeShellScript "claude-anyteam-compat" ''
    set -euo pipefail
    MODELS=""
    for f in "$HOME"/.local/share/uv/tools/claude-anyteam/lib/python*/site-packages/claude_teams/models.py; do
      if [ -f "$f" ]; then MODELS="$f"; fi
    done
    [ -n "$MODELS" ] || exit 0
    ${pkgs.python3}/bin/python3 - "$MODELS" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
updated = text.replace("    model: str\n", "    model: str = \"\"\n")
updated = updated.replace("    prompt: str\n", "    prompt: str = \"\"\n")
old = """def _discriminate_member(v: Any) -> str:
    if isinstance(v, dict):
        return "teammate" if "prompt" in v else "lead"
    if isinstance(v, TeammateMember):
        return "teammate"
    return "lead"
"""
new = """def _discriminate_member(v: Any) -> str:
    if isinstance(v, dict):
        if "prompt" in v:
            return "teammate"
        if v.get("name") == "team-lead" or v.get("agentType") == "team-lead":
            return "lead"
        if "backendType" in v or "color" in v:
            return "teammate"
        return "lead"
    if isinstance(v, TeammateMember):
        return "teammate"
    return "lead"
"""
if old in updated:
    updated = updated.replace(old, new)
if updated != text:
    path.write_text(updated, encoding="utf-8")
PY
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


def ensure_claude_title_hook(doc: dict) -> bool:
    hooks = doc.get("hooks")
    if hooks is None:
        hooks = {}
        doc["hooks"] = hooks
    if not isinstance(hooks, dict):
        return False
    before = json.dumps(hooks, sort_keys=True, ensure_ascii=False)
    command = (
        f"{sys.executable} "
        f"{HOME / '.claude' / 'hooks' / 'claude-title-hook.py'}"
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
                "claude-title-hook.py" in cmd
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


def ensure_claude_statusline(doc: dict) -> bool:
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


def ensure_claude_bili_url(doc: dict) -> bool:
    env = doc.get("env")
    if not isinstance(env, dict):
        return False
    url = env.get("ANTHROPIC_BASE_URL")
    if not isinstance(url, str):
        return False
    # 隔离架构约定 Claude 模型流量走常驻 bili-proxy（8787）；18787/18788 是
    # omp lane/会话代理。只收敛这两个旧 lane（含尾斜杠变体），
    # 不碰其他上游（直连/远端代理）。
    if not re.fullmatch(
        r"http://127\.0\.0\.1:(18787|18788)/bili/http://127\.0\.0\.1:3425/?", url
    ):
        return False
    desired = "http://127.0.0.1:8787/bili/http://127.0.0.1:3425"
    if url == desired:
        return False
    env["ANTHROPIC_BASE_URL"] = desired
    return True


def normalize_claude() -> None:
    path = HOME / ".claude" / "settings.json"
    if not path.exists():
        return
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    try:
        doc = json.loads(raw.decode("utf-8-sig"))
    except Exception as exc:
        print(f"警告: 跳过 Claude hooks 投影({exc})", file=sys.stderr)
        return
    if not isinstance(doc, dict):
        return
    changed = prune_windows_hooks(doc)
    changed = ensure_claude_bili_url(doc) or changed
    changed = ensure_claude_statusline(doc) or changed
    changed = ensure_claude_title_hook(doc) or changed
    if not changed:
        return
    encoded = (b"\xef\xbb\xbf" if bom else b"") + (
        json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
    ).encode()
    write_atomic(path, encoded)


def normalize_claude_json() -> None:
    path = HOME / ".claude.json"
    if not path.exists():
        return
    raw = path.read_bytes()
    bom = raw.startswith(b"\xef\xbb\xbf")
    try:
        doc = json.loads(raw.decode("utf-8-sig"))
    except Exception as exc:
        print(f"警告: 跳过 Claude .claude.json 投影({exc})", file=sys.stderr)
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
            # Codex 只有 bili MCP lane，不能继承 Claude 的 session hook。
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
                    or "claude-native-bootstrap" in key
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


normalize_claude()
normalize_claude_json()
normalize_codex()
normalize_codex_config()
PY
  '';

  # Claude Code 的本机设置投影：只改本机 ~/.claude/settings.json（env、modelPicker、
  # 能力声明等），不改共享的 providers.json / settings.json / library.json。
  # 两分组与模型菜单已手动收敛；共享配置由 Magpie S3 双向同步，其他设备的修改变更
  # 不会再被本机脚本删组或改写可见性。
  # 菜单用内置 Default 行承载 DeepSeek-Flash 主模型，另两行直接选择两个路由组。
  claudeModels = pkgs.writeShellScript "magpie-claude-models" ''
    set -euo pipefail
    JQ=${pkgs.jq}/bin/jq

    mkdir -p "$HOME/.cache/magpie"
    exec 9>"$HOME/.cache/magpie/claude-models.lock"
    ${pkgs.util-linux}/bin/flock 9

    CFG="$HOME/.claude/settings.json"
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
        .env.CLAUDE_CODE_MODEL_CAPABILITIES == "group/deepseek-flash=effort,xhigh_effort,max_effort;group/z.ai=effort,xhigh_effort,max_effort" and
        .env.CLAUDE_CODE_MAX_OUTPUT_TOKENS == "128000" and
        .env.CLAUDE_AUTOCOMPACT_PCT_OVERRIDE == "80" and
        .env.ANTHROPIC_AUTH_TOKEN == "magpie" and
        (.env.ANTHROPIC_BASE_URL // "") != "" and
        .modelPicker.replaceBuiltInOptions == true and
        ((.modelPicker.options // []) | map({model,label,description}) == [
          {model:"group/deepseek-flash[1m]",label:"DeepSeek-Flash",description:"routing group · via magpie"},
          {model:"group/z.ai[1m]",label:"z.ai",description:"routing group · via magpie"}
        ])
      ' "$CFG" >/dev/null 2>&1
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
      | .env.CLAUDE_CODE_MODEL_CAPABILITIES = "group/deepseek-flash=effort,xhigh_effort,max_effort;group/z.ai=effort,xhigh_effort,max_effort"
      | .env.CLAUDE_CODE_MAX_OUTPUT_TOKENS = "128000"
      | .env.CLAUDE_AUTOCOMPACT_PCT_OVERRIDE = "80"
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
    ' "$CFG" > "$CFG.tmp.$$"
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
    ${pkgs.jq}/bin/jq '.compress.requireNudge = true | .compress.requireRecommendation = true' "$CFG" > "$TMP"
    if ${pkgs.diffutils}/bin/cmp -s "$TMP" "$CFG"; then
      ${pkgs.coreutils}/bin/rm -f "$TMP"
    else
      ${pkgs.coreutils}/bin/chmod --reference="$CFG" "$TMP" 2>/dev/null || ${pkgs.coreutils}/bin/chmod 600 "$TMP"
      ${pkgs.coreutils}/bin/mv "$TMP" "$CFG"
    fi
    ${pkgs.coreutils}/bin/chmod 600 "$CFG"
  '';
  hookWatch = pkgs.writeShellScript "magpie-hook-watch" ''
    set -o pipefail
    ${hookProjector}
    ${claudeModels}
    ${biliGuards}
    ${pkgs.coreutils}/bin/mkdir -p "$HOME/.config/billion-context"
    ${pkgs.inotify-tools}/bin/inotifywait -m \
      -e close_write,move,create --format '%w%f' \
      "$HOME" "$HOME/.claude" "$HOME/.codex" "$HOME/.config/billion-context" |
      while IFS= read -r file; do
        case "$file" in
          */.claude.json|*/.claude/settings.json|*/.claude/hooks.json|*/.codex/hooks.json|*/.codex/config.toml) ${hookProjector} ;;
          */billion-context/billion-context.json) ${biliGuards} || true ;;
        esac
        case "$file" in
          */.claude/settings.json) ${claudeModels} || true ;;
        esac
      done
  '';

  # billion-context 隔离代理（对照 wbb 本机 archlinux）：claude 常驻 8787、
  # codex 常驻 8788，而不是由 claude-native-bootstrap hook 按会话派生会话级
  # 代理。bili 本体由 magpie-install 非声明式安装到 ~/.local（不在 nix store），
  # 故由 ConditionPathExists 等安装后再启动。若目标端口正被会话级代理占用
  # （本会话启动时 hook 派生的 armed 实例），先等它随会话退出再接管 ——
  # 不能杀它，否则会断掉活跃会话的模型流量；bili start 端口忙会直接失败。
  # 隔离逻辑（对照 wbb 本机 archlinux）：claude 走 8787、codex 走 8788，
  # lane 区 18787+ 完全让给 omp-native extension 与 launcher 会话代理。
  # 每个常驻服务使用独立 sessions 目录：bili 官方要求每个 index.db 只有一个
  # 长期写入者；与 omp lane (18787+) 共用默认目录时 8787 启动扫描 790MB 共享库
  # 会触发 split-brain/verifyDrift（实测 RSS 2.4GB）。默认目录保留给 omp lane。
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

in
{
  # Codex 沙箱依赖 bubblewrap；RTK 需要 ≥0.50 才能支持 Codex hook，而 nixpkgs
  # 当前仅 0.41，故由 Magpie 的官方安装器安装到 ~/.local/bin。
  # tmux：Claude Code Agent Teams 的 teammateMode="tmux" 需要它给外部 CLI teammate
  # 开独立 pane（niri 会话没有 tmux，供 claude-anyteam/原生 teammate 使用）。
  home.packages = [ pkgs.bubblewrap pkgs.tmux ];

  # 本机 atlassian MCP 启动器：库里的 shared 命令是 Windows 路径，本机覆盖
  # （magpie library mcp here）需要一个长期稳定的路径；home.file 软链随
  # rebuild 更新而路径不变，且避免单文件脚本直接进 home.packages 无法并入环境。
  home.file.".local/bin/mcp-atlassian-local".source = atlassianMcp;

  # Claude Code 终端标签标题兜底 hook：Winc 标签优先显示 OSC 0/2 标题，而
  # Claude 在 /goal 会话、AI 标题生成失败或恢复仅有 derived 名的旧会话时只发
  # `Claude Code`。hook 通过 SessionStart / UserPromptSubmit 的 sessionTitle
  # 将标题设为会话名（已有 AI/自定义标题不干预）。
  home.file.".claude/hooks/claude-title-hook.py".source = ./claude-title-hook.py;

  # 只合并 Magpie 不管理的 Claude Code 稳定设置；不覆盖 model 或 Library 管理的
  # hooks/plugins，env 路由仅将 18787/18788 旧 lane 的 base URL 收敛回 8787。
  home.activation.claude-settings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    # 激活脚本是平铺的 set -eu；子 shell 隔离 exit，避免异常分支提前结束
    # 整个 HM 激活，导致 current-home gcroot 与后续钩子被跳过。
    (
    set -e
    CFG="$HOME/.claude/settings.json"
    mkdir -p "$(dirname "$CFG")"
    if [ -f "$CFG" ]; then
      ${pkgs.jq}/bin/jq -e . "$CFG" >/dev/null 2>&1 || exit 0
    else
      printf '{}\n' > "$CFG"
    fi
    # Magpie 0.1.7712 将 library skill 从 agent-statusbar 重命名为 agent-setup；
    # 优先取新路径；兼容后续改名，多个残留目录时取最新脚本；都不存在时保留现有 statusLine。
    statusline=""
    preferred="$HOME/.config/magpie/library/skills/agent-setup/scripts/statusline-both.js"
    if [ -f "$preferred" ]; then
      statusline="$preferred"
    else
      for candidate in "$HOME"/.config/magpie/library/skills/*/scripts/statusline-both.js; do
        [ -f "$candidate" ] || continue
        if [ -z "$statusline" ] || [ "$candidate" -nt "$statusline" ]; then
          statusline="$candidate"
        fi
      done
    fi
    if ! ${pkgs.jq}/bin/jq --arg home "$HOME" --arg anyteamShim "${anyteamShim}" --arg statusline "$statusline" '
      ."$schema" = "https://json.schemastore.org/claude-code-settings.json"
      | .language = "chinese"
      | .attribution = {commit: "", pr: "", sessionUrl: false}
      | .teammateMode = "tmux"
      # 始终由 `claude --dangerously-skip-permissions` 启动，不再维护免确认白名单；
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
      # 隔离架构约定 Claude 模型流量走常驻 bili-proxy（8787）；只把 18787/18788
      # 旧 lane（含尾斜杠变体）收敛回 8787，不碰其他上游（直连/远端代理）。
      | if ((.env.ANTHROPIC_BASE_URL // "")
            | test("^http://127\\.0\\.0\\.1:(18787|18788)/bili/http://127\\.0\\.0\\.1:3425/?$"))
        then .env.ANTHROPIC_BASE_URL = "http://127.0.0.1:8787/bili/http://127.0.0.1:3425"
        else . end
      # 直指 Magpie Library 源目录：新版 skill-router 把 ~/.claude/skills 收敛为单个
      # magpie-skills 路由（content-hash 目录名，会变），不再有 ~/.claude/skills/<skill> 软链。
      | if $statusline == "" then . else
          .statusLine = {
            type: "command",
            command: ("node " + $statusline),
            refreshInterval: 5
          }
        end
      | if (.env | type) == "object" then .env |= del(.ANTHROPIC_REASONING_MODEL) else . end
      | .env = ((if (.env | type) == "object" then .env else {} end) + {
          MCP_TIMEOUT: "60000",
          BILI_CLAUDE_UPSTREAM: "http://127.0.0.1:3425",
          # 附着到常驻 bili-proxy.service（8787，claude 专属）：user-zone 手动
          # 守护（unarmed）默认 own-lane 不给 lane hook 搭车，global-fallback 允许
          # 全局附着；没有守护时仍回退自行派生（远端 attachExternal 是 attach-only，
          # 服务缺失时 ANTHROPIC_BASE_URL 指着的 8787 会直接不可用）。
          BILI_NATIVE_ATTACH_POLICY: "global-fallback",
          CLAUDE_CODE_SUBAGENT_EFFORT: "max",
          CLAUDE_CODE_ATTRIBUTION_HEADER: "0",
          CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS: "1",
          CLAUDE_CODE_MAX_OUTPUT_TOKENS: "128000",
          # 统一 Claude/Codex 的上下文自动压缩比例（80%）；Magpie 见
          # settings.json 的 agentCompactPcts，本机显式固定避免被同步覆盖。
          CLAUDE_AUTOCOMPACT_PCT_OVERRIDE: "80",
          # billion-context 受管块只在字段缺失时写入 DISABLE_AUTO_COMPACT=1；
          # 显式 "0" 被视作外部值保留，Claude 原生自动压缩得以开启（阈值见
          # CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=80，原默认由 Magpie 维护）。
          DISABLE_AUTO_COMPACT: "0",
          CLAUDE_CODE_TEAMMATE_COMMAND: $anyteamShim,
          CLAUDE_ANYTEAM_BINARY: ($home + "/.local/bin/claude-anyteam"),
          CLAUDE_ANYTEAM_GEMINI_BINARY: ($home + "/.local/bin/gemini-anyteam"),
          CLAUDE_ANYTEAM_KIMI_BINARY: ($home + "/.local/bin/kimi-anyteam")
        })
    ' "$CFG" > "$CFG.tmp.$$"; then
      rm -f "$CFG.tmp.$$"
      exit 1
    fi
    ${pkgs.jq}/bin/jq -e . "$CFG.tmp.$$" >/dev/null 2>&1 || { rm -f "$CFG.tmp.$$"; exit 1; }
    chmod --reference="$CFG" "$CFG.tmp.$$" 2>/dev/null || chmod 600 "$CFG.tmp.$$"
    mv "$CFG.tmp.$$" "$CFG"
    )
  '';

  # 每次 switch 后也收敛一次；只投影本机 ~/.claude/settings.json。
  home.activation.claude-models = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${claudeModels} || true
  '';

  # omp 主模型思考档位默认 auto（由 omp 自动分类器按任务难度选档）；
  # 不声明时 omp 会回落到内置默认 high。由 Magpie 写入
  # ~/.omp/agent/config.yml，`magpie omp` 在 magpie 未安装时静默跳过，
  # 首次安装由 magpie-install 尾部补写。
  home.activation.omp-thinking = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ -x "$HOME/.local/bin/magpie" ]; then
      "$HOME/.local/bin/magpie" omp thinking auto >/dev/null 2>&1 || true
    fi
  '';

  # 确保 Claude 标题兜底 hook 已注入 settings.json；S3 同步或另一台设备
  # 回写后由 magpie-hooks-watch / magpie-install 再次收敛。
  home.activation.claude-title-hook = lib.hm.dag.entryAfter [ "claude-settings" ] ''
    ${hookProjector} || true
  '';

  # claude-anyteam 0.8.4 兼容补丁（上游 issue #88）：Claude Code 2.1.x 的 team
  # 成员行缺 model/prompt 字段，wrapper MCP 会全部校验失败；uv tool 重装后由
  # magpie-install 再次打补丁。
  home.activation.claude-anyteam-compat = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    ${anyteamCompat} || true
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
import sys
from pathlib import Path
import tempfile
import tomlkit

HOME = Path.home()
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

  # Claude Code 首次运行默认先展示主题选择和登录方式；Magpie 接管时也会写入
  # 同一标记。安装后主动补上该标记，使初始化完成即可直接进入会话。
  systemd.user.services.claude-onboard = {
    Unit.Description = "标记 Claude Code 初次引导已完成";
    Service = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = pkgs.writeShellScript "claude-onboard" ''
        set -o pipefail
        CFG="$HOME/.claude.json"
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

  # 旧版本曾把 bili 共享守护声明为 bili.service；拆分为 8787/8788 后
  # Home Manager 只切换新代际软链，不会删除旧代际遗留的 user unit，导致旧的
  # 18787 共享守护继续启用/等待。这里在激活末尾幂等清理遗留单元。
  home.activation.cleanupLegacyBiliUnit = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    _legacy_bili="$HOME/.config/systemd/user/bili.service"
    _legacy_bili_wants="$HOME/.config/systemd/user/default.target.wants/bili.service"
    if [ -L "$_legacy_bili" ] || [ -e "$_legacy_bili" ]; then
      _legacy_target="$(readlink "$_legacy_bili" 2>/dev/null || true)"
      case "$_legacy_target" in
        /nix/store/*-home-manager-files/.config/systemd/user/bili.service|/nix/store/*-bili.service/bili.service)
          env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
            ${pkgs.systemd}/bin/systemctl --user stop bili.service 2>/dev/null || true
          env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
            ${pkgs.systemd}/bin/systemctl --user disable bili.service 2>/dev/null || true
          rm -f "$_legacy_bili" "$_legacy_bili_wants"
          env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
            ${pkgs.systemd}/bin/systemctl --user daemon-reload 2>/dev/null || true
          ;;
      esac
    fi
  '';

  # 每次 HM 激活（新代际）末尾重跑工具补装/自检服务。
  # 为什么放 HM 激活而不是 NixOS activation 的 `systemctl --user --machine`：
  # 1) NixOS 激活先于 switch-to-configuration，HM unit 软链仍指向旧代际，
  #    在那里 start magpie-install 跑的是旧脚本（新加的检测要等下一轮 timer）；
  # 2) switch 窗口内 `--user --machine` 可能整段不可达（实测 30s 轮询超时被静默
  #    跳过，2026-12-25 omp 未检测到即此因）。
  # HM 激活此时已通过 reloadSystemd 连上用户 manager，且单元软链已是新代际；
  # 复用 HM 自身的 XDG_RUNTIME_DIR 兜底调 systemctl --user。claude-onboard /
  # nvm-install 轻量重启（已装秒退），magpie-install 下载类只异步 start（不
  # restart，避免打断正在跑的补装；也不阻塞 HM 5 分钟激活上限）。
  home.activation.triggerToolInstallers = lib.hm.dag.entryAfter [ "reloadSystemd" ] ''
    _tool_sd_status=$(env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
      ${pkgs.systemd}/bin/systemctl --user is-system-running 2>/dev/null || true)
    if [ "$_tool_sd_status" = running ] || [ "$_tool_sd_status" = degraded ]; then
      env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
        ${pkgs.systemd}/bin/systemctl --user restart --no-block claude-onboard.service nvm-install.service || true
      env XDG_RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}" \
        ${pkgs.systemd}/bin/systemctl --user start --no-block magpie-install.service || true
    fi
  '';

  systemd.user.services.magpie-install = {
    Unit = {
      Description = "后台补装 magpie / Claude / Codex / omp，并配置 S3 同步";
      # 正在运行的补装任务不参与 Home Manager 的 sd-switch 切换：
      # 该 oneshot 最长可跑 20 分钟，sd-switch 默认只等 120 秒，
      # 重启它会让 rebuild 在 post-reload 阶段超时退出码 4。
      X-SwitchMethod = "keep-old";
    };
    # 由 timer 拉起，不进入 default.target；否则 Home Manager 激活的 sd-switch
    # 会等待该 oneshot，超过 HM 的 5 分钟超时后整次用户配置切换失败。
    Service = {
      Type = "oneshot";
      TimeoutStartSec = "20min";
      ExecStart = pkgs.writeShellScript "install-magpie" ''
        # 管道失败可见：writeShellScript 无 set -e/pipefail，curl 失败时管道
        # 经 sh（空 stdin 退 0）会静默成功，必须显式 pipefail。
        set -o pipefail
        NEED=0
        FAIL=0

        claude_download_off() {
          if [ -x "$HOME/.local/bin/claude" ] && [ -x "$HOME/.local/bin/magpie" ]; then
            "$HOME/.local/bin/magpie" claude-code auto off >/dev/null 2>&1 || true
            "$HOME/.local/bin/magpie" claude-code remove >/dev/null 2>&1 || true
          fi
        }
        claude_download_off

        # --version 同时挡住半截/损坏的旧二进制，避免“文件存在但不可执行”永久跳过安装。
        MAGPIE_OK=0
        if [ -x "$HOME/.local/bin/magpie" ] && "$HOME/.local/bin/magpie" --version >/dev/null 2>&1; then
          MAGPIE_OK=1
        elif [ -e "$HOME/.local/bin/magpie" ]; then
          rm -f "$HOME/.local/bin/magpie"
        fi
        [ "$MAGPIE_OK" = 1 ] || NEED=1

        CLAUDE_OK=0
        if [ -x "$HOME/.local/bin/claude" ] && "$HOME/.local/bin/claude" --version >/dev/null 2>&1; then
          CLAUDE_OK=1
        elif [ -n "$(find "$HOME/.cache/magpie/claude-code" -maxdepth 2 -type f -name claude -executable -print -quit 2>/dev/null)" ]; then
          CLAUDE_OK=1
        fi
        [ "$CLAUDE_OK" = 1 ] || NEED=1

        CODEX_OK=0
        if [ -x "$HOME/.local/bin/codex" ] && "$HOME/.local/bin/codex" --version >/dev/null 2>&1; then
          CODEX_OK=1
        fi
        [ "$CODEX_OK" = 1 ] || NEED=1

        OMP_OK=0
        if [ -x "$HOME/.local/bin/omp" ] && "$HOME/.local/bin/omp" --version >/dev/null 2>&1; then
          OMP_OK=1
        fi
        [ "$OMP_OK" = 1 ] || NEED=1

        if [ "$NEED" = 1 ]; then

          export PATH="$HOME/.local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin:${pkgs.gawk}/bin:${pkgs.gnutar}/bin:${pkgs.gzip}/bin:${pkgs.curl}/bin:${pkgs.jq}/bin:${pkgs.zstd}/bin:${pkgs.openssl}/bin:$PATH"
          export CODEX_NON_INTERACTIVE=true
          echo "==> 后台补装 magpie（官方 install.sh）"
          echo "--- HOME=$HOME"; ls -la "$HOME/.local/bin/" 2>/dev/null | head -5 || true

          # mihomo 代理探测（127.0.0.1:7890 mix-port）。直连不可达的环境下
          # 下载 usemagpie.ai / GitHub release；linger 启动早期可能尚未就绪。
          proxy_args=
          for i in 1 2 3; do
            if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
              export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
              proxy_args="--proxy http://127.0.0.1:7890"
              break
            fi
            [ "$i" = 3 ] || sleep 2
          done

          if [ "$MAGPIE_OK" = 0 ]; then
            # --tui 强制终端版（TUI + CLI + Web UI），避免 NixOS 上探测
            # GTK/WebKitGTK 或调用 apt/dnf/pacman/zypper。
            ${pkgs.curl}/bin/curl --connect-timeout 10 --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors -fsSL \
              https://usemagpie.ai/install.sh | ${pkgs.coreutils}/bin/timeout 300 ${pkgs.bash}/bin/bash -s -- --tui $proxy_args \
              || { echo "警告: magpie 安装失败，稍后自动重试（journalctl --user -u magpie-install）"; sleep 30; exit 1; }
          fi

          [ -x "$HOME/.local/bin/magpie" ] && "$HOME/.local/bin/magpie" --version >/dev/null 2>&1 \
            || { echo "警告: magpie 安装完成但二进制不可用，稍后自动重试"; exit 1; }

    # Claude Code：Magpie 的 claude-code 面向 Claude 订阅桥；本机走 Magpie
    # 模型路由时，优先使用本机官方发行版即可。禁止其后台再下载一份 2.1.337。
    if [ "$CLAUDE_OK" = 0 ]; then
      # 没有本机 Claude Code 时才让 Magpie 下载；下载后保持自动更新开关打开。
      rm -f "$HOME/.local/bin/claude"
      echo "==> 由 Magpie 补装 Claude Code"
      "$HOME/.local/bin/magpie" claude-code auto on || true
      if ! "$HOME/.local/bin/magpie" claude-code install --yes; then
        echo "警告: magpie claude-code install 失败，稍后自动重试（journalctl --user -u magpie-install）"
        FAIL=1
      fi
    fi
          if [ "$CLAUDE_OK" = 0 ]; then
            [ -n "$(find "$HOME/.cache/magpie/claude-code" -maxdepth 2 -type f -name claude -executable -print -quit 2>/dev/null)" ] \
              || { echo "警告: Magpie 的 Claude Code 二进制未就绪，稍后自动重试"; FAIL=1; }
          fi

          # Codex：Magpie 目前没有公开的 codex install 子命令，但登录钩子内置的
          # 官方安装器就是下面的脚本。这里沿用同一来源，避免重复维护第二套逻辑。
          if [ "$CODEX_OK" = 0 ]; then
            rm -f "$HOME/.local/bin/codex"
            echo "==> 由 Magpie 的官方 Codex 安装器补装 Codex CLI"
            if ! ${pkgs.curl}/bin/curl --connect-timeout 5 --max-time 30 --retry 3 --retry-delay 3 --retry-max-time 60 --retry-all-errors -fsSL \
              https://chatgpt.com/codex/install.sh | ${pkgs.coreutils}/bin/timeout 600 ${pkgs.bash}/bin/bash; then
              echo "警告: 由 Magpie 安装服务补装 Codex 失败，稍后自动重试（journalctl --user -u magpie-install）"
              FAIL=1
            fi
          fi
          [ -x "$HOME/.local/bin/codex" ] \
            || { echo "警告: Codex CLI 二进制未就绪，稍后自动重试"; FAIL=1; }

          # omp（oh-my-pi）：Magpie 原生支持该 agent（magpie omp <model> 写
          # ~/.omp/agent/models.yml），安装沿用官方安装器。脚本校验发布签名
          # （需要 openssl）与 sha256，二进制约 388MB 且下载易中断，失败重试。
          if [ "$OMP_OK" = 0 ]; then
            rm -f "$HOME/.local/bin/omp"
            echo "==> 补装 omp（oh-my-pi 官方安装器）"
            OMP_INSTALLED=0
            for i in 1 2 3; do
              if ${pkgs.curl}/bin/curl --connect-timeout 10 --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors -fsSL \
                https://omp.sh/install | ${pkgs.coreutils}/bin/timeout 900 ${pkgs.bash}/bin/bash; then
                OMP_INSTALLED=1
                break
              fi
              echo "警告: omp 安装第 $i 次失败，稍后重试"
              sleep 10
            done
            [ "$OMP_INSTALLED" = 1 ] \
              || { echo "警告: 由 Magpie 安装服务补装 omp 失败，稍后自动重试（journalctl --user -u magpie-install）"; FAIL=1; }
          fi
          [ -x "$HOME/.local/bin/omp" ] \
            || { echo "警告: omp 二进制未就绪，稍后自动重试"; FAIL=1; }
        fi

        # RTK：Magpie Library 的 Codex hook 要求 RTK ≥0.50；nixpkgs 的 0.41
        # 既不支持 `hook codex`，也会被 ~/.local/bin 的官方安装覆盖。这里用
        # 官方安装脚本落 ~/.local/bin，并让 Library 写入 Codex hook。
        if [ -x "$HOME/.local/bin/magpie" ]; then
          for i in 1 2 3; do
            if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
              export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
              break
            fi
            [ "$i" = 3 ] || sleep 2
          done
          RTK_BIN="$HOME/.local/bin/rtk"
          RTK_NEED=0
          if [ -x "$RTK_BIN" ]; then
            RTK_VERSION="$("$RTK_BIN" --version 2>/dev/null | ${pkgs.gawk}/bin/awk '{print $2; exit}')"
            RTK_NEED=$(printf '%s' "$RTK_VERSION" | ${pkgs.gawk}/bin/awk -F. '
              NR == 1 { if ($1+0 > 0 || $2+0 >= 50) print 0; else print 1 }
              END { if (NR == 0) print 1 }
            ')
          else
            RTK_NEED=1
          fi
          if [ "$RTK_NEED" = 1 ]; then
            echo "==> 安装支持 Codex hook 的 RTK（≥0.50）"
            if ${pkgs.curl}/bin/curl --connect-timeout 10 --max-time 60 --retry 3 --retry-delay 5 --retry-all-errors -fsSL \
              https://raw.githubusercontent.com/rtk-ai/rtk/refs/heads/master/install.sh \
              | ${pkgs.coreutils}/bin/timeout 300 ${pkgs.bash}/bin/bash; then
              :
            else
              echo "警告: RTK 安装失败，稍后自动重试（journalctl --user -u magpie-install）"
              FAIL=1
            fi
          fi
          if [ -x "$RTK_BIN" ]; then
            RTK_AFTER="$("$RTK_BIN" --version 2>/dev/null | ${pkgs.gawk}/bin/awk '{print $2; exit}')"
            RTK_NEW=$(printf '%s' "$RTK_AFTER" | ${pkgs.gawk}/bin/awk -F. '
              NR == 1 { if ($1+0 > 0 || $2+0 >= 50) print 1; else print 0 }
            ')
            if [ "$RTK_NEW" = 1 ]; then
              # 仅当 Codex 还没有 RTK hook 时才调用：该命令会套用共享 Library 的
              # hooks（含 Windows bili hook），每次无条件调用都会写回再由 projector
              # 清理，造成无意义的本地抖动。
              if [ ! -f "$HOME/.codex/hooks.json" ] \
                || ! ${pkgs.jq}/bin/jq -e '
                  [(.hooks.PreToolUse // [])[] | .hooks // [] | .[] | .command // ""]
                  | any(contains("rtk hook codex"))
                ' "$HOME/.codex/hooks.json" >/dev/null 2>&1; then
                "$HOME/.local/bin/magpie" library rtk on codex >/dev/null 2>&1 || true
              fi
            fi
          fi
        fi

        # claude-anyteam：Claude Code Agent Teams 的外部 CLI teammate 适配器
        # （codex-* → Codex CLI，复用本机 Magpie 分组模型；gemini-*/kimi-* 待对应
        # CLI 安装后可用）。uv tool 安装到 ~/.local/share/uv/tools，可执行软链落
        # ~/.local/bin；用 nixpkgs 的 uv/python3 绝对路径，不依赖调用方 PATH。
        # --prerelease=allow：0.8.4 依赖 fastmcp==3.0.0b1。
        ANYTEAM_OK=0
        if [ -x "$HOME/.local/bin/claude-anyteam" ] && "$HOME/.local/bin/claude-anyteam" --help >/dev/null 2>&1; then
          ANYTEAM_OK=1
        fi
        if [ "$ANYTEAM_OK" = 0 ]; then
          for i in 1 2 3; do
            if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
              export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
              break
            fi
            [ "$i" = 3 ] || sleep 2
          done
          echo "==> 安装 claude-anyteam（uv tool，经代理）"
          if ${pkgs.uv}/bin/uv tool install --prerelease=allow --python ${pkgs.python3}/bin/python3 claude-anyteam; then
            :
          else
            echo "警告: claude-anyteam 安装失败，稍后自动重试（journalctl --user -u magpie-install）"
            FAIL=1
          fi
        fi

        # Claude Code 2.1.x 兼容补丁：放宽 team 成员 model/prompt 必填并修正
        # teammate 类型判定（上游 issue #88）；uv tool 重装/升级后自动重打。
        ${anyteamCompat} || true

        # billion-context 与 Magpie Library 集成：安装到 ~/.local，供本机
        # hooks/MCP 的绝对路径使用；已安装时只确保 PATH 链接存在。
        export PATH="$HOME/.local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin:$PATH"
        if [ -x "$HOME/.local/bin/magpie" ]; then
          export PATH="$HOME/.local/bin:$HOME/.nix-profile/bin:/run/current-system/sw/bin:$PATH"
          BILI_ROOT="$HOME/.local/lib/node_modules/billion-context"
          if [ ! -f "$BILI_ROOT/dist/index.js" ]; then
            mkdir -p "$HOME/.local/lib/node_modules"
            echo "==> 安装 billion-context（供 bili hooks/MCP 使用）"
            (cd /tmp && ${pkgs.nodejs}/bin/npm install --prefix "$HOME/.local" billion-context) || FAIL=1
          fi
          if [ -f "$BILI_ROOT/dist/index.js" ]; then
            chmod +x "$BILI_ROOT/dist/index.js"
            ln -sfn "$BILI_ROOT/dist/index.js" "$HOME/.local/bin/bili"
            ln -sfn "$BILI_ROOT/dist/index.js" "$HOME/.local/bin/bili-proxy"
            # MCP 的本机启动命令覆盖：`magpie library mcp here` 只改本机
            # command/args，不写 shared 字段（S3 双向同步对比 shared），因此不会
            # 覆盖其他设备的命令；仅在发现本机值缺失/变化时收敛，避免每轮都
            # 重写 agent 配置。不要用 `magpie library mcp set ... env=...` 改共享
            # env，那会随 S3 推到其他设备。
            BILI_NODE="${pkgs.nodejs}/bin/node"
            BILI_ENTRY="$BILI_ROOT/dist/claude-mcp-entry.js"
            if ! "$HOME/.local/bin/magpie" library mcp show bili 2>/dev/null | ${pkgs.jq}/bin/jq -e \
              --arg cmd "$BILI_NODE" --arg entry "$BILI_ENTRY" '
                .command == $cmd and ((.args // []) == [$entry])
              ' >/dev/null 2>&1; then
              "$HOME/.local/bin/magpie" library mcp here bili "$BILI_NODE" "$BILI_ENTRY" >/dev/null 2>&1 || true
            fi
          fi
          # atlassian 本机覆盖与 bili 安装解耦；home.file 软链未建立前先回退到构建产物
          # 路径，switch 后自动收敛到稳定的 ~/.local/bin/mcp-atlassian-local。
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
        fi

        # context-mode：npm CLI 装到 ~/.local/node_modules（挂在 persist 上，
        # 不能原地 rename 替换挂载点 —— npm 会报 EBUSY），故装到临时 prefix
        # 再逐文件同步。Claude Code / Codex 插件走各自的 plugin 命令；Codex 侧
        # 还需 `context-mode setup --yes --agents codex` 写 [hooks.state] 信任表
        # （否则 SessionStart hook 为 untrusted 不执行）。全部幂等。
        # npm CLI 与插件升级走网络且可能很慢，改为每天最多检查一次；缺失时仍立即
        # 安装。否则每 30 分钟的补装会把 timer 触发的 oneshot 拖到 2 分钟以上，
        # 在 rebuild 的 sd-switch 阶段造成超时。
        CTX_UPDATE_STAMP="$HOME/.local/state/magpie/context-mode-update.stamp"
        mkdir -p "$(dirname "$CTX_UPDATE_STAMP")"
        CTX_UPDATE_DUE=1
        if [ -f "$CTX_UPDATE_STAMP" ] \
          && [ -n "$(find "$CTX_UPDATE_STAMP" -mmin -1440 -print -quit 2>/dev/null)" ]; then
          CTX_UPDATE_DUE=0
        fi
        CTX_CLI="$HOME/.local/node_modules/context-mode/cli.mjs"
        if [ ! -f "$CTX_CLI" ] || [ "$CTX_UPDATE_DUE" = 1 ]; then
          for i in 1 2 3; do
            if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
              export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
              break
            fi
            [ "$i" = 3 ] || sleep 2
          done
          echo "==> 安装/更新 context-mode（npm，经代理）"
          CTX_TMP="$(mktemp -d)"
          if (cd /tmp && ${pkgs.coreutils}/bin/timeout 300 ${pkgs.nodejs}/bin/npm install --prefix "$CTX_TMP" context-mode@latest) \
            && [ -f "$CTX_TMP/node_modules/context-mode/cli.mjs" ]; then
            mkdir -p "$HOME/.local/node_modules/context-mode"
            cp -a "$CTX_TMP/node_modules/context-mode/." "$HOME/.local/node_modules/context-mode/"
          else
            echo "警告: context-mode 安装失败，稍后自动重试（journalctl --user -u magpie-install）"
            [ -f "$CTX_CLI" ] || FAIL=1
          fi
          rm -rf "$CTX_TMP"
        fi
        if [ -f "$CTX_CLI" ]; then
          chmod +x "$CTX_CLI"
          ln -sfn "$CTX_CLI" "$HOME/.local/bin/context-mode"
          # Claude Code 插件（官方 plugin 命令，scope user；已装则升级）。
          # 必须先 `plugin marketplace update` 刷新 clone，否则 `plugin update`
          # 看到的仍是旧清单（实测停在 2.2.22 不动）。
          if [ -x "$HOME/.local/bin/claude" ]; then
            if ! "$HOME/.local/bin/claude" plugin list 2>/dev/null | grep -q 'context-mode@context-mode'; then
              ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/claude" plugin marketplace add mksglu/context-mode >/dev/null 2>&1 || true
              ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/claude" plugin install context-mode@context-mode >/dev/null 2>&1 || true
            elif [ "$CTX_UPDATE_DUE" = 1 ]; then
              ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/claude" plugin marketplace update context-mode >/dev/null 2>&1 || true
              ${pkgs.coreutils}/bin/timeout 30 "$HOME/.local/bin/claude" plugin update context-mode@context-mode >/dev/null 2>&1 || true
            fi
          fi
          # Codex 插件（官方 plugin 命令；已装则升级 marketplace + 重新信任 hooks）
          if [ -x "$HOME/.local/bin/codex" ]; then
            if ! "$HOME/.local/bin/codex" plugin list 2>/dev/null | grep -q 'context-mode@context-mode.*installed'; then
              ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/codex" plugin marketplace add mksglu/context-mode >/dev/null 2>&1 || true
              ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/codex" plugin add context-mode@context-mode >/dev/null 2>&1 || true
            elif [ "$CTX_UPDATE_DUE" = 1 ]; then
              ${pkgs.coreutils}/bin/timeout 30 "$HOME/.local/bin/codex" plugin marketplace upgrade context-mode >/dev/null 2>&1 || true
            fi
            if ! "$HOME/.local/bin/context-mode" doctor --agents codex >/dev/null 2>&1; then
              ${pkgs.coreutils}/bin/timeout 60 "$HOME/.local/bin/context-mode" setup --yes --agents codex >/dev/null 2>&1 || true
            fi
          fi
          if [ "$CTX_UPDATE_DUE" = 1 ]; then
            touch "$CTX_UPDATE_STAMP"
          fi
        fi

        # GitNexus：代码知识图谱（MCP + skills + hooks）。CLI 用 pnpm 全局装入
        # ~/.local/share/pnpm（已持久化），bin 落到 ~/.local/bin。MCP 经 Magpie
        # Library 仅本机注册（--local），避免 S3 同步到未安装 GitNexus 的设备；
        # skills 写 ~/.claude/skills 与 ~/.agents/skills；hooks 写 Claude
        # settings.json 与 ~/.codex/hooks.json。升级走网络且可能很慢，24h 节流；
        # 缺失时立即安装。全部幂等。
        GNX_BIN="$HOME/.local/bin/gitnexus"
        GNX_UPDATE_STAMP="$HOME/.local/state/magpie/gitnexus-update.stamp"
        GNX_SETUP_MARKER="$HOME/.local/state/magpie/gitnexus-setup.version"
        mkdir -p "$(dirname "$GNX_UPDATE_STAMP")"
        GNX_UPDATE_DUE=1
        if [ -f "$GNX_UPDATE_STAMP" ] \
          && [ -n "$(find "$GNX_UPDATE_STAMP" -mmin -1440 -print -quit 2>/dev/null)" ]; then
          GNX_UPDATE_DUE=0
        fi
        GNX_OK=0
        if [ -x "$GNX_BIN" ] && "$GNX_BIN" --version >/dev/null 2>&1; then
          GNX_OK=1
        fi
        if [ "$GNX_OK" = 0 ] || [ "$GNX_UPDATE_DUE" = 1 ]; then
          for i in 1 2 3; do
            if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
              export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
              break
            fi
            [ "$i" = 3 ] || sleep 2
          done
          echo "==> 安装/更新 gitnexus（pnpm 全局，经代理）"
          GNX_PNPM="${pkgs.pnpm_10}/bin/pnpm"
          if (cd /tmp && PATH="$HOME/.local/bin:$PATH" ${pkgs.coreutils}/bin/timeout 900 "$GNX_PNPM" --config.global-bin-dir="$HOME/.local/bin" add -g gitnexus@latest) \
            && [ -x "$GNX_BIN" ] && "$GNX_BIN" --version >/dev/null 2>&1; then
            GNX_OK=1
          else
            echo "警告: gitnexus 安装/更新失败，稍后自动重试（journalctl --user -u magpie-install）"
            if [ -x "$GNX_BIN" ] && "$GNX_BIN" --version >/dev/null 2>&1; then
              GNX_OK=1
            else
              GNX_OK=0
              FAIL=1
            fi
          fi
          if [ "$GNX_UPDATE_DUE" = 1 ] && [ "$GNX_OK" = 1 ]; then
            touch "$GNX_UPDATE_STAMP"
          fi
        fi
        if [ "$GNX_OK" = 1 ]; then
          GNX_PNPM="${pkgs.pnpm_10}/bin/pnpm"
          GNX_MODULES="$("$GNX_PNPM" --config.global-bin-dir="$HOME/.local/bin" root -g 2>/dev/null | tail -n 1)"
          GNX_PKG="$(${pkgs.coreutils}/bin/readlink -f "$GNX_MODULES/gitnexus" 2>/dev/null || true)"
          GNX_VERSION="$("$GNX_BIN" --version 2>/dev/null | head -n 1)"
          GNX_NEED_SETUP=0
          if [ -n "$GNX_VERSION" ] && [ "$(cat "$GNX_SETUP_MARKER" 2>/dev/null || true)" != "$GNX_VERSION" ]; then
            GNX_NEED_SETUP=1
          fi
          if [ ! -f "$HOME/.claude/skills/gitnexus-exploring/SKILL.md" ] \
            || [ ! -f "$HOME/.agents/skills/gitnexus-exploring/SKILL.md" ] \
            || [ ! -f "$HOME/.claude/hooks/gitnexus/gitnexus-hook.cjs" ] \
            || [ ! -f "$HOME/.codex/hooks/gitnexus/gitnexus-hook.cjs" ]; then
            GNX_NEED_SETUP=1
          fi
          if [ "$GNX_NEED_SETUP" = 1 ] && [ -d "$GNX_PKG/skills" ]; then
            echo "==> 初始化 gitnexus（skills / hooks / MCP）"
            GNX_SETUP_OK=1
            for dest in "$HOME/.claude/skills" "$HOME/.agents/skills"; do
              mkdir -p "$dest"
              for entry in "$GNX_PKG/skills"/*; do
                [ -e "$entry" ] || continue
                base="$(basename "$entry")"
                case "$base" in
                  *.md)
                    name="$(basename "$entry" .md)"
                    mkdir -p "$dest/$name" && cp -f "$entry" "$dest/$name/SKILL.md" || GNX_SETUP_OK=0
                    ;;
                  *)
                    if [ -f "$entry/SKILL.md" ]; then
                      mkdir -p "$dest/$base" && cp -a "$entry/." "$dest/$base/" || GNX_SETUP_OK=0
                    fi
                    ;;
                esac
              done
            done
            GNX_HOOK_OK=1
            for dest in "$HOME/.claude/hooks/gitnexus" "$HOME/.codex/hooks/gitnexus"; do
              mkdir -p "$dest" || GNX_HOOK_OK=0
              cp -f "$GNX_PKG/hooks/claude/gitnexus-hook.cjs" "$dest/gitnexus-hook.cjs" || GNX_HOOK_OK=0
              for helper in hook-lock.cjs hook-db-lock-probe.cjs win-rm-list-json.ps1 resolve-analyze-cmd.cjs registry-query.cjs; do
                cp -f "$GNX_PKG/hooks/claude/$helper" "$dest/$helper" || GNX_HOOK_OK=0
              done
              ${pkgs.python3}/bin/python3 - "$dest/gitnexus-hook.cjs" "$GNX_PKG/dist/cli/index.js" <<'PY' || GNX_HOOK_OK=0
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
cli = sys.argv[2].replace("\\", "/")
old = "let cliPath = path.resolve(__dirname, '..', '..', 'dist', 'cli', 'index.js');"
new = "let cliPath = " + json.dumps(cli) + ";"
text = path.read_text(encoding="utf-8")
if old in text:
    text = text.replace(old, new)
elif new not in text:
    raise SystemExit(f"gitnexus hook cliPath literal not found: {path}")
path.write_text(text, encoding="utf-8")
PY
            done
            if [ "$GNX_HOOK_OK" = 1 ]; then
              merge_gnx_hook() {
                cfg="$1"
                cmd="$2"
                if [ ! -f "$cfg" ]; then
                  mkdir -p "$(dirname "$cfg")"
                  umask 077
                  printf '{}\n' > "$cfg"
                  umask 022
                fi
                if ! ${pkgs.jq}/bin/jq -e . "$cfg" >/dev/null 2>&1; then
                  echo "警告: $cfg 不是合法 JSON，跳过 gitnexus hook 注册"
                  return 0
                fi
                tmp="$cfg.tmp.$$"
                if ${pkgs.jq}/bin/jq --arg cmd "$cmd" '
                  .hooks = (.hooks // {}) |
                  .hooks.PreToolUse = (
                    ((.hooks // {}).PreToolUse // []) as $a |
                    if ([$a[]? | (.hooks // [])[]? | .command // ""] | map(select(contains("gitnexus-hook"))) | length) > 0
                    then $a
                    else $a + [{"matcher":"Grep|Glob|Bash","hooks":[{"type":"command","command":$cmd,"timeout":10,"statusMessage":"Enriching with GitNexus graph context..."}]}]
                    end
                  ) |
                  .hooks.PostToolUse = (
                    ((.hooks // {}).PostToolUse // []) as $a |
                    if ([$a[]? | (.hooks // [])[]? | .command // ""] | map(select(contains("gitnexus-hook"))) | length) > 0
                    then $a
                    else $a + [{"matcher":"Bash","hooks":[{"type":"command","command":$cmd,"timeout":10,"statusMessage":"Checking GitNexus index freshness..."}]}]
                    end
                  )
                ' "$cfg" > "$tmp"; then
                  chmod --reference="$cfg" "$tmp" 2>/dev/null || chmod 600 "$tmp"
                  mv "$tmp" "$cfg"
                else
                  rm -f "$tmp"
                  GNX_HOOK_OK=0
                  echo "警告: 写入 $cfg 的 gitnexus hook 失败"
                fi
              }
              merge_gnx_hook "$HOME/.claude/settings.json" "node '$HOME/.claude/hooks/gitnexus/gitnexus-hook.cjs'"
              merge_gnx_hook "$HOME/.codex/hooks.json" "node '$HOME/.codex/hooks/gitnexus/gitnexus-hook.cjs'"
            else
              echo "警告: gitnexus hook 安装失败，跳过注册（下次重试）"
            fi
            if [ "$GNX_SETUP_OK" = 1 ] && [ "$GNX_HOOK_OK" = 1 ]; then
              printf '%s\n' "$GNX_VERSION" > "$GNX_SETUP_MARKER"
            fi
          fi
          # MCP：经 Magpie Library 仅本机注册，hub 对 Claude/Codex 暴露；
          # 不写 ~/.claude.json / ~/.codex/config.toml 的直接 MCP 条目。
          if [ -x "$HOME/.local/bin/magpie" ]; then
            GNX_MCP_JSON="$("$HOME/.local/bin/magpie" library mcp show gitnexus 2>/dev/null || true)"
            if ! printf '%s' "$GNX_MCP_JSON" | ${pkgs.jq}/bin/jq -e '.name == "gitnexus"' >/dev/null 2>&1; then
              "$HOME/.local/bin/magpie" library mcp add gitnexus "$GNX_BIN" mcp agents=claude,codex --local >/dev/null 2>&1 \
                || echo "警告: 注册 gitnexus MCP 失败（稍后重试）"
            else
              if ! printf '%s' "$GNX_MCP_JSON" | ${pkgs.jq}/bin/jq -e --arg cmd "$GNX_BIN" '.command == $cmd and ((.args // []) == ["mcp"])' >/dev/null 2>&1; then
                "$HOME/.local/bin/magpie" library mcp rm gitnexus >/dev/null 2>&1 || true
                "$HOME/.local/bin/magpie" library mcp add gitnexus "$GNX_BIN" mcp agents=claude,codex --local >/dev/null 2>&1 \
                  || echo "警告: 更新 gitnexus MCP 失败（稍后重试）"
              else
                if ! printf '%s' "$GNX_MCP_JSON" | ${pkgs.jq}/bin/jq -e '.local == true' >/dev/null 2>&1; then
                  "$HOME/.local/bin/magpie" library mcp local gitnexus on >/dev/null 2>&1 || true
                fi
                if ! printf '%s' "$GNX_MCP_JSON" | ${pkgs.jq}/bin/jq -e '(.agents // []) as $a | ($a | index("claude")) != null and ($a | index("codex")) != null' >/dev/null 2>&1; then
                  "$HOME/.local/bin/magpie" library mcp agents gitnexus claude,codex >/dev/null 2>&1 || true
                fi
              fi
            fi
          fi
        fi

        claude_download_off

        # 本机 hooks 投影：在 S3/Library 回写后再次清理 Windows bili hook。
        PATH="$HOME/.local/bin:/run/current-system/sw/bin:$PATH"
        ${hookProjector}

        # S3 同步配置：凭据来自 sops 解密的 /run/secrets（owner=mainUser）。
        # magpie s3 on 拒绝在 argv 接收 secret/passphrase；stdin 第一行是
        # secret-access-key，第二行是同步加密 passphrase。
        S3_AK="/run/secrets/magpie-s3-access-key-id"
        S3_SK="/run/secrets/magpie-s3-secret-access-key"
        S3_BUCKET="/run/secrets/magpie-s3-bucket"
        S3_ENDPOINT="/run/secrets/magpie-s3-endpoint"
        S3_PASS="/run/secrets/magpie-sync-passphrase"
        if [ -x "$HOME/.local/bin/magpie" ] && [ -r "$S3_AK" ] && [ -r "$S3_SK" ] && [ -r "$S3_BUCKET" ] && [ -r "$S3_ENDPOINT" ] && [ -r "$S3_PASS" ]; then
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
              echo "警告: Magpie S3 同步配置失败（journalctl --user -u magpie-install）"
              FAIL=1
            fi
          fi
        fi

        # magpie 自更新兜底: 服务单元不再用 DISABLE_AUTOUPDATER 钉版本，网关自身会
        # 轮询新版；这里每天最多主动确认一次（timer 每 30 分钟触发，用戳文件节流）。
        # `magpie update` 把新版装到 ~/.local/bin 并让网关在 in-flight 请求结束后重启，
        # 不会 --force 打断进行中的会话。
        UPD_STAMP="$HOME/.local/state/magpie/self-update.stamp"
        mkdir -p "$(dirname "$UPD_STAMP")"
        UPD_LAST="$(${pkgs.coreutils}/bin/cat "$UPD_STAMP" 2>/dev/null || true)"
        case "$UPD_LAST" in "" | *[!0-9]*) UPD_LAST=0 ;; esac
        UPD_NOW="$(${pkgs.coreutils}/bin/date +%s)"
        if [ -x "$HOME/.local/bin/magpie" ] && [ "$((UPD_NOW - UPD_LAST))" -gt 86400 ]; then
          if ${pkgs.coreutils}/bin/timeout 1 ${pkgs.bash}/bin/bash -c 'exec 3<>/dev/tcp/127.0.0.1/7890' 2>/dev/null; then
            export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
          fi
          echo "==> 检查 magpie 自更新"
          UPD_OUT="$("$HOME/.local/bin/magpie" update check 2>&1 || true)"
          case "$UPD_OUT" in
            *" is out"*)
              echo "==> $UPD_OUT"
              "$HOME/.local/bin/magpie" update \
                || echo "警告: magpie 自更新失败（下次 timer 重试）" ;;
            *)
              echo "==> magpie 已是最新" ;;
          esac
          printf '%s\n' "$UPD_NOW" > "$UPD_STAMP"
        fi

        # 首次启动时 magpie.service / bili-proxy*.service 因二进制尚不存在而被
        # ConditionPathExists 跳过；二进制就绪后在此补拉起。--no-block 避免依赖等待。
        systemctl --user start magpie.service --no-block || true
        systemctl --user start bili-proxy.service bili-proxy-codex.service --no-block || true
        # 只投影本机 Claude 设置；共享 providers/settings/library 由 S3 双向同步，
        # 不再由 timer 自动覆盖。
        if [ -x "$HOME/.local/bin/magpie" ]; then
          ${claudeModels} || echo "警告: Claude 本机设置投影失败（稍后由 watcher 重试）"
          # omp 思考档位固定 auto（自动分类器选档），放在 S3 同步之后收敛，
          # 避免同步回写把本机档位改回其他值。
          "$HOME/.local/bin/magpie" omp thinking auto >/dev/null 2>&1 \
            || echo "警告: omp thinking 投影失败（稍后重试）"
        fi
        # S3 首次同步或 Library 回写可能把 Windows bili hooks 再写进本机
        # agent 配置；claudeModels 也会整文件重写 settings.json，因此收尾再收敛一次。
        ${hookProjector} || true
        # S3 同步可能回写 billion-context.json；hookWatch 也会监听该文件变化收敛。
        ${biliGuards} || echo "警告: bili 压缩守卫投影失败（稍后由 watcher 重试）"
        systemctl --user start claude-onboard.service --no-block || true
        if [ "$FAIL" = 1 ]; then
          sleep 30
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

  # S3/Library 每 3 分钟可能把共享 hooks 写回 ~/.claude/settings.json。
  # Magpie 没有 per-machine hook override，因此用轻量路径监视服务把本机投影
  # 重新收敛，不改共享 library.json，也不影响其他设备。
  systemd.user.services.magpie-hooks-project = {
    Unit.Description = "清理 S3 Library 回写的 Windows bili hooks";
    Service = {
      Type = "oneshot";
      ExecStart = hookProjector;
    };
    Install.WantedBy = [ ];
  };

  systemd.user.services.magpie-hooks-watch = {
    Unit.Description = "监视 Claude/Codex 配置并维护本机 hook 投影";
    Service = {
      Type = "simple";
      ExecStart = hookWatch;
      Restart = "on-failure";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.bili-proxy = {
    Unit = {
      Description = "billion-context proxy for Claude Code (user zone 8787)";
      After = [ "network.target" ];
      ConditionPathExists = "%h/.local/lib/node_modules/billion-context/dist/index.js";
    };
    Service = {
      Type = "simple";
      ExecStart = biliDaemon "8787" "claude";
      Restart = "always";
      RestartSec = 3;
      KillSignal = "SIGTERM";
      # 活跃会话下 bili 关闭要收尾请求并回刷 WAL；实测 20s 会被 systemd SIGKILL，
      # 给足以避免 rebuild 时强杀导致 index.db/WAL 停在进行中的状态。
      TimeoutStopSec = 60;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.bili-proxy-codex = {
    Unit = {
      Description = "billion-context proxy for Codex (user zone 8788)";
      After = [ "network.target" ];
      ConditionPathExists = "%h/.local/lib/node_modules/billion-context/dist/index.js";
    };
    Service = {
      Type = "simple";
      ExecStart = biliDaemon "8788" "codex";
      Restart = "always";
      RestartSec = 3;
      KillSignal = "SIGTERM";
      # 活跃会话下 bili 关闭要收尾请求并回刷 WAL；实测 20s 会被 systemd SIGKILL，
      # 给足以避免 rebuild 时强杀导致 index.db/WAL 停在进行中的状态。
      TimeoutStopSec = 60;
    };
    Install.WantedBy = [ "default.target" ];
  };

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
      # autoRestart=true 让新版本在网关空闲后自动切换；Claude Code 的下载另有
      # settings.json 的 claudeCodeNoDownload=true 拦住，不依赖本变量。
      # 兜底: magpie-install 每天最多主动 `magpie update` 一次（见下方脚本）。
      Restart = "on-failure";
      RestartSec = "5s";
    };
    Install.WantedBy = [ "default.target" ];
  };
}
