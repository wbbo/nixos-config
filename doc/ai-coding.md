# AI Coding 方案（Magpie 网关 + Claude Code Agent Teams + claude-anyteam）

本机 AI Coding 的整体形态：**Magpie** 做统一模型网关与配额/路由（lead 和外部 teammate
共用同一组上游账号），**Claude Code** 做 lead（Agent Teams 编排），外部模型
（Codex 等）以**同名 teammate** 的身份加入团队，由 **claude-anyteam** 的 spawn shim
按名字前缀路由。2026-12-18 落地并端到端实测。

> 本文对应仓库提交后的版本状态：`modules/home/programs/magpie.nix` 的 anyteam 接入、
> `modules/home/persist.nix` 的 `.local/share/uv` 持久化、Magpie Library 的
> `claude-anyteam` skill（`~/.claude/skills/claude-anyteam`）。

---

## 一、组件与职责

| 组件 | 角色 | 位置 / 安装方式 |
|---|---|---|
| Magpie | 本地网关 `127.0.0.1:3425`、Web UI `127.0.0.1:3430`、分组模型、额度、Library（skills/MCP/instructions）、状态行 | 官方 install.sh → `~/.local/bin/magpie`；`magpie.service` 用户单元（`--web`，key 在 `~/.config/magpie/web.env`） |
| Claude Code | **lead**：Agent Teams 协调、`TeamCreate`/`Agent`/`SendMessage`、状态行 | Magpie 安装服务补装到 `~/.local/bin/claude` |
| claude-anyteam 0.8.4 | spawn shim + 外部 CLI adapter（Codex App Server / `codex exec`） | `uv tool install` → `~/.local/share/uv/tools/claude-anyteam`，10 个软链在 `~/.local/bin` |
| Codex CLI 0.178.0 | `codex-*` teammate 的真实后端，走 `codex app-server` | `~/.local/bin/codex`（`~/.codex/packages/standalone/current`） |
| tmux | `teammateMode="tmux"` 给 teammate 开独立 pane | `home.packages`（需 `./build.sh` 后才进 PATH） |
| agent-statusbar skill | Claude/Codex 状态行（含 `magpie statusline` 路由模型+额度） | Magpie Library，`~/.claude/skills/agent-statusbar` 软链 |
| claude-anyteam skill | anyteam 操作/诊断手册（本机 0.8.4 能力边界与流程） | Magpie Library，`~/.claude/skills/claude-anyteam` 软链 |

安装/补装链：`magpie-install.service`（幂等，缺失才装）里最后一段用 `uv tool install
--prerelease=allow --python <nixpkgs python3.13> claude-anyteam` 补装 anyteam，经代理
`127.0.0.1:7890`；venv 在 `~/.local/share/uv`（已进 impermanence），重启/重装后不重下。

## 二、调用链

```
用户 → Claude Code (lead, model=group/deepseek-flash-*)
        │  Agent(name="codex-impl", ...)
        ▼
CLAUDE_CODE_TEAMMATE_COMMAND → anyteamShim (nix store 脚本)
        │  名字匹配 codex-*|gemini-*|kimi-*
        │  → PATH 前置 ~/.local/share/uv/tools/claude-anyteam/bin
        ▼
~/.local/bin/claude-anyteam-spawn-shim
        │  读 ~/.claude/teams/<team>/agents/<name>.json（model/effort）
        │  exec claude-anyteam --name <name> --team <team> [--model … --effort …]
        ▼
Codex App Server（默认）→ Magpie 127.0.0.1:3425 → 分组上游
        │
        ├─ 注册：写 team config.json 成员 + manifest + visibility 事件
        ├─ 轮询 inbox，认领任务（claude_teams tasks/inboxes 文件协议）
        └─ 完成：task_complete（summary/files_changed）写进 lead inbox
```

**为什么 shim 要前置 venv bin**：spawn shim 会用 PATH 上的 `python` 做
`from claude_anyteam.wrapper_server import build_server` 探针，也依赖
`claude-anyteam-wrapper` 作为 MCP 入口；uv tool 的 venv bin 不在 Claude 会话 PATH。
只在前缀匹配时前置，原生 `claude-*` teammate 路径不变。

**为什么 tmux**：`teammateMode="tmux"` 需要 tmux 开 pane；niri 会话本身没有 tmux，
所以 `home.packages` 里显式加 `pkgs.tmux`。

## 三、声明式配置（模块落点）

| 文件 | 内容 |
|---|---|
| `modules/home/programs/magpie.nix` | `anyteamShim`；`anyteamCompat`（Claude 2.1.x team 配置兼容补丁）；`atlassianMcp`（经 `home.file` 装到 `~/.local/bin/mcp-atlassian-local`，供 `magpie library mcp here` 本机覆盖）；`home.packages = [ bubblewrap tmux ]`；`claude-settings` 钩子写 `teammateMode`、`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`、`CLAUDE_CODE_TEAMMATE_COMMAND`、`CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000`、`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=80`、`CLAUDE_ANYTEAM_*_BINARY`、`$schema`、`permissions.deny`；`claudeModels` 只投影本机 `~/.claude/settings.json`（含 `CLAUDE_CODE_MODEL_CAPABILITIES`、压缩/输出、`modelPicker`）；`codex-settings` 写 `features.async_compaction.model_async_compact_threshold_percent=80`；`hookProjector` 注入终端标题兜底 hook；`magpie-install` 的 uv 安装段与 MCP `here` 本机覆盖 |
| `modules/home/programs/claude-title-hook.py` | Claude 终端标签兜底：`/goal`、AI 标题失败、恢复无标题旧会话时把标题设为会话名（已有 AI/自定义标题不干预） |
| `modules/home/persist.nix` | `.local/share/uv`（anyteam venv 与依赖；`~/.local/bin` 只是软链） |
| `~/.claude/settings.json` | 由 `claude-settings` 钩子 jq 原子合并生成；`claudeModels` 投影 `ANTHROPIC_DEFAULT_*`、能力声明、压缩/输出、`modelPicker`（`ANTHROPIC_BASE_URL` 非空则保留原值，如 bili 代理链 `http://127.0.0.1:18787/bili/http://127.0.0.1:3425`）；统一 `CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000`、`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=80` |
| `~/.codex/config.toml` | Magpie 写入 `model_provider=magpie`、`model=group/deepseek-flash`、`model_catalog_json`；`codex-settings` 钩子补 `project_doc_max_bytes=65536`、内置 `[tui].status_line` 与 `[features.async_compaction]`（`enabled=true`、`model_async_compact_threshold_percent=80`），并清理自定义状态行 provider 字段；`hookProjector` 把 `openai_base_url` / `[model_providers.magpie].base_url` 的直连 3425 地址幂等改写为 bili 前缀链 `http://127.0.0.1:18787/bili/http://127.0.0.1:3425/...`（Codex 流量走 billion-context 共享代理，常驻于 `bili.service`） |

> 统一压缩/输出上限：Magpie 侧 `agentCompactPcts.claude=80`、`agentCompactPcts.codex=80`、
> `codexAsyncCompactPercent=80`，`modelOutputs` 与两个路由组的 `output` 均为 `128000`；
> Codex 前台自动压缩阈值由 Magpie 生成到 `~/.codex/magpie-models.json`（DeepSeek 838860、z.ai 800000）。

> `CLAUDE_CODE_TEAMMATE_COMMAND` 指向 nix store 里的 shim 路径，**每次
> `nix flake update` 后 hash 会变** → 需再跑一次 `./build.sh`（激活钩子自动重写
> settings.json）。这也是选择「钩子写路径」而非写死 `~/.local/bin` 软链的代价。

## 四、权限处理

本机以 `claude --dangerously-skip-permissions` 启动（fish 别名），无需免确认白名单。
`claude-settings` 钩子会**删除** `~/.claude/settings.json` 里的 `permissions.allow`
（整个 `permissions` 对象为空时一并移除），避免历史白名单残留与 skip-permissions
并存；此前维护的 `Write(~/.claude/teams/**)` / `Bash(claude-anyteam ...)` 等条目
已全部退役，不再在仓库中出现。

按社区最佳实践补上 `permissions.deny` 安全网（Claude Code 2.1.353 实测 deny 规则在
`bypassPermissions` 下仍生效，allow/ask 不生效）：保护 `.env*` / `secrets/**` /
`~/.ssh/id_{rsa,ed25519,ecdsa,dsa}` / `~/.aws/credentials` / `~/.config/gh/hosts.yml` 以及 sops-nix 明文
密钥 `/run/secrets/**`、`/run/secrets-for-users/**`；拦截 `rm -rf /`、`rm -rf ~`、
`git push --force*`、`git push -f*`、`git reset --hard*`。钩子与已有 deny 条目合并
去重（不覆盖其他机器/S3 追加的规则）。deny 只约束对应工具，Bash 读取仍可绕过
（真正隔离需 sandbox）；settings 同时写入 `$schema`
（`https://json.schemastore.org/claude-code-settings.json`）供编辑器校验。

## 五、版本边界与升级

**本机 = PyPI 0.8.4（2026-05-05）**，上游 GitHub master（`34cc421`，2026-05-12）已有而
0.8.4 **没有**的功能：

| master 功能 | 0.8.4 行为 |
|---|---|
| `team-kill --team ... --force [--purge]` | `unrecognized arguments`；用 shutdown_request + `team-prune-dead --yes` + 手工 rm |
| `spawn_shim.bare_prefix_refused`（缺 per-agent 文件 exit 2） | **不拒绝**，静默回落 adapter 默认模型（`group/deepseek-flash`） |
| `auto_pickup_next_task` | 无（team-agent 也不接受该旗标） |
| `wrapper_tool_failure_window_s` | 无 |
| `turn_timeout_s` 默认 1800s / `non_progress_warn_s` 默认 None | 默认 900s / 300s |

即：**缺 per-agent 配置不会报错而是静默用默认模型**，所以 skill 流程必须显式要求
`team-agent` 先写配置（否则「给了 review 角色却跑成默认组」无人察觉）。

升级到 master 的备选：`uv tool install --prerelease=allow --python <py3.13>
git+https://github.com/JonathanRosado/claude-anyteam@34cc421...`。实测本机代理下
`git+https` 的 uv 解析会卡在 `Updating https://github.com/...`（240s 超时），
tarball 下载也不稳，因此暂留在 PyPI 0.8.4。若日后升级，记得：`team-kill` 才真正可
用、可加 `CLAUDE_ANYTEAM_ALLOW_BARE_PREFIX` 说明、`turn_timeout_s` 默认变化。

**Claude Code 2.1.x 配置兼容补丁（上游 issue #88）**：2.1.x 的 team config 不再给
team-lead/teammate 写 `model`、teammate 也不再带 `prompt`，而 0.8.4 的
`claude_teams.models` 把二者设为必填，导致 wrapper MCP 的 `send_message` /
`read_config` 全部 `TeamConfig` 校验失败；缺 `prompt` 还会把 teammate 误判为
LeadMember（丢 capabilities/color）。`anyteamCompat` 在 uv 安装后（以及每次 HM 激活 /
`magpie-install`）幂等打补丁：`LeadMember/TeammateMember.model` 与
`TeammateMember.prompt` 放宽为空串默认值，并按 `name`/`agentType` 的 `team-lead`
区分成员类型；上游修复后此步无操作，可直接删除。

## 六、标准工作流（lead 视角）

1. **TeamCreate** 建 team（无 `config.json` 时 adapter 启动即崩，诊断
   `adapter_startup_crash: team config not found`）。
2. **`claude-anyteam team-agent <codex-name> --team <team> --model <分组> --effort <档>`**
   写 `~/.claude/teams/<team>/agents/<name>.json`。effort 只用 `low|medium|high|xhigh`
   （`team-agent` 还接受 `minimal`，但 adapter CLI 不接受，选了会起不来）。
3. **`Agent(name="codex-…", prompt=…)`**：prompt 自包含（目标/路径/验收/报告格式），
   要求用 `TaskList/TaskUpdate` 认领、完成后把结论写进 `task_complete`。
4. **`claude-anyteam team-patch --team <team> --all-external`**：把 host 记的
   `agentType="general-purpose"` 修成 `claude-anyteam`（0.8.4 registration 也会自愈，
   显式跑更稳）。
5. **观察**：`team-roster` / `team-config <name>` / `status` / `diagnose` /
   `visibility-tail --from-start`。
6. **收尾**：`SendMessage(type="shutdown_request")` → `team-prune-dead --team <team> --yes`；
   彻底清空则停掉 adapter 进程后删 `~/.claude/teams/<team>` 与 `~/.claude/tasks/<team>`。

> Claude Code 2.1.353 起团队是**会话隐式单团队**（工具面无 `TeamCreate`）：会话启动
> 即自动生成 `~/.claude/teams/session-<id>/config.json`，直接 `Agent(name="codex-…",
> subagent_type="general-purpose", prompt=…)` 即可拉起 teammate；上面第 1 步的
> `TeamCreate` 仅适用于更早版本。

### 模型/角色分工（Magpie 分组）

当前 Magpie 只有两个公共路由组：

| 角色 | 分组 | effort | 说明 |
|---|---|---|---|
| `codex-impl-*` | `group/deepseek-flash` | high | 写代码/跑测试/提交（组内 free-cheap 选最便宜可用） |
| `codex-review-*` | `group/z.ai` | high | 异构只读评审（GLM-5.3-Flash / 5.4，抓偏差） |
| `codex-research-*` | `group/deepseek-flash` | medium | 调研/读代码给结论 |
| `claude-*`（原生） | lead 同款（Agent 的 `model` 参数） | — | 需要大量共享上下文的子任务 |

（表中分组名已随 2026-12-18 晚的两分组收敛更新；旧分组名仅存于历史验证记录。）
配额：同分组并发 N 个 teammate 会并行消耗同一上游账号；用 `magpie-quota` 看余额，
high 档重角色别超过 2~3 个并发。

### Claude Code 路由组与 `/model` 菜单（两分组）

Claude Code 只展示两个公共路由组，`/model` 菜单共三行：

| 菜单行 | 模型 id | 说明 |
|---|---|---|
| Default（主模型） | `group/deepseek-flash[1m]` | 内置 Default 行，`ANTHROPIC_DEFAULT_MODEL` 指向它 |
| DeepSeek-Flash | `group/deepseek-flash[1m]` | `modelPicker.options` 第 1 行 |
| z.ai | `group/z.ai[1m]` | `modelPicker.options` 第 2 行 |

`modelPicker.replaceBuiltInOptions = true` 隐藏 Claude 原生档位与 gateway discovery 行；
四个 `ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL` 槽位与 `ANTHROPIC_SMALL_FAST_MODEL`
均指向 `group/deepseek-flash[1m]`，`ANTHROPIC_DEFAULT_FABLE_MODEL` 显式删除。
不再为档位建单模型专用组（`deepseek-flash-qoder/-official/-inone`、`glm-5.3-flash`、
`glm-5.4`）；也不要把 Qoder 组写进 `modelPicker.options`（会重复行 + Custom model 追加行）。

收敛由 `modules/home/programs/magpie.nix` 的 `claudeModels`（`magpie-claude-models` 脚本）
**只对本机 `~/.claude/settings.json`** 做 jq 原子投影（主模型属于两个公共组则保留，否则删
`model` 让 Default 生效；`ANTHROPIC_BASE_URL` 非空保留，为空才补本机网关）。它不再调用
`magpie provider on` / `group rm` / `claude` / `visible claude all`，不改共享的
`providers.json` / `settings.json` / `library.json`；两分组与菜单为手动一次性收敛。
Home Manager 激活、`magpie-install` 末尾、`magpie-hooks-watch` 监听 `~/.claude/settings.json`
时校正。
同一脚本还会把 `CLAUDE_CODE_MODEL_CAPABILITIES` 收敛为当前两组
（`group/deepseek-flash=effort,xhigh_effort,max_effort;group/z.ai=effort,xhigh_effort,max_effort`），
避免旧分组名残留导致 Claude Code 误判当前模型不支持 effort。

**双向同步边界**：`magpie s3` 保持双向同步（`sync.json` 有 `agents: true`、无 `followServer`，
网关每 3 分钟自动同步），共享的 `providers.json` / `settings.json` / `library.json` /
`billion-context.json` 以 S3 两端最新为准；本机后台不再自动删组或改写共享 Library。
跨平台 MCP 命令差异用 `magpie library mcp here <name> ...` 固定在本机（与 `shared` 字段分离，
不会被 S3 覆盖其他设备）；**不要**用 `magpie library mcp set <name> env=...` 改共享 env。
`magpie-install` 仅在 `command/args` 缺失或不匹配时幂等维护本机 `bili` / `atlassian` 的 `here`
值（分别指向 nixpkgs node + `claude-mcp-entry.js` 和 `~/.local/bin/mcp-atlassian-local`；链接
尚未建立时先回退到构建产物路径）。`library rtk on codex` 仅在 Codex 缺 RTK hook 时调用，避免
把共享 Library 的 Windows bili hook 反复写回；S3 配置与 `claudeModels` 之后再次运行
`hookProjector` 收尾。`claude_download_off` 写 `settings.json` 的 `claudeCodeNoDownload`
是本机字段（实测切换后 `magpie s3 preview` 仍显示 `settings: the same on both`），不会把
本机“禁止自动下载”推到其他设备。

## 七、验证结果（2026-12-18 / 12-19 实测）

- **repo → settings 同步**：`nix build --impure --expr '...home.activationPackage'` 构建
  新 HM 代际并直接跑 `activate`（免 root），`teammateMode=tmux`，
  `CLAUDE_CODE_TEAMMATE_COMMAND` 指向 store shim；改用
  `claude --dangerously-skip-permissions` 后钩子删除 `permissions.allow`
  （不再维护白名单）。
- **shim 路由**：`$SHIM --agent-name codex-shimtest --team-name anyteam-smoke` 输出
  `spawn_shim.dispatch route=codex` 并带上 per-agent 配置
  `{"effort":"high","model":"group/deepseek-flash-official"}` → adapter 启动日志
  `model=group/deepseek-flash-official effort=high`（当时分组名，现已合并为
  `group/deepseek-flash`）。
- **端到端**：用 `claude_teams.teams.create_team` + `tasks.create_task` 建临时 team，
  后台起 `claude-anyteam --team anyteam-smoke --name codex-smoke --cwd /tmp/anyteam-smoke
  --model group/deepseek-flash-inone --effort low`（当时分组名，现已合并为
  `group/deepseek-flash`）：
  启动 8 秒内完成 `registration.added` → `task.claimed` → `codex app-server`
  （`codex-cli 0.178.0`）执行命令写出 `/tmp/anyteam-smoke/hello.txt`（17B）→
  `turn_completed structured:true` → `task.completed` → `idle.sent`；lead inbox 收到
  `agent_registered` / `task_complete` / `idle_notification` 三条。
- 2026-12-18 的临时测试 team/进程已全部清理；Claude Code 2.1.353 起每个会话会
  自动创建 `~/.claude/teams/session-<id>`，属正常残留（`leadProcess.pid` 均已退出）。
- `sudo ./build.sh` 已于 2026-12-19 完成系统级 switch，tmux 已在
  `/etc/profiles/per-user/wbb/bin/tmux`，真实 Claude Code 的 tmux teammate pane 可用。
- **2026-12-19 真实 Claude lead 端到端（2.1.353）**：新开 Claude 会话 → `Agent(name="codex-e2e")`
  → `CLAUDE_CODE_TEAMMATE_COMMAND` → tmux pane → anyteam adapter → Codex App Server 写出
  `/tmp/.../out3.txt`（`anyteam-ok`）→ wrapper `send_message` 回 `DONE`（约 16s）。期间
  发现 team-lead 缺 `model` 导致 wrapper MCP 全量校验失败（上游 issue #88），已由
  `anyteamCompat` 固定修复；`permissions.deny` 在 `--dangerously-skip-permissions` 下也
  实测生效。

## 八、已知限制 / 排查

- **Claude Code 插件未装**：`~/.claude/plugins/data` 不存在；`claude plugin marketplace add
  JonathanRosado/claude-anyteam` 本机超时（rc=124）。插件只提供 `/claude-anyteam:help`
  等 skill 入口，核心功能（shim/adapter）已由 settings 钩子与 uv tool 接好，不阻塞。
- **wrapper MCP 工具 13/19**：`diagnostics/wrapper-mcp-tools.jsonl` 记录 `tool_count: 13`、
  `expected_tool_count: 19`，缺 `read_config`、`mcp_anyteam_list_directory/edit_file/search/
  grep/web_fetch`；实测任务执行（读/写/命令）正常，先视为诊断口径差异。
- **prose 对 lead 不可见**：teammate 的结果以 `task_complete` 的 `summary` / `files_changed`
  为准；让 teammate 明确写 summary。
- **team 目录残留**：崩溃的 adapter 可能留下 `config.lock` / `diagnostics/`；无
  `config.json` 时不能复用，删掉重建。
- **调试入口**：`~/.claude/teams/<team>/diagnostics/codex-*/inc-*.json`、
  `visibility.jsonl`、`events/`；`claude-anyteam diagnose --team <team> --json`。
