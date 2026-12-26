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
| Magpie | 本地网关 `127.0.0.1:3425`、Web UI `127.0.0.1:3430`、分组模型、额度、Library（skills/MCP/instructions）、状态行 | 官方 install.sh `--tui`（终端版 CLI/TUI + Web UI，不装 GUI 桌面版）→ `~/.local/bin/magpie`；`magpie.service` 用户单元 = `magpie serve --web=127.0.0.1:3430`（界面走浏览器 Web UI，key 在 `~/.config/magpie/web.env`） |
| Claude Code | **lead**：Agent Teams 协调、`TeamCreate`/`Agent`/`SendMessage`、状态行 | Magpie 安装服务补装到 `~/.local/bin/claude` |
| claude-anyteam 0.8.4 | spawn shim + 外部 CLI adapter（Codex App Server / `codex exec`） | `uv tool install` → `~/.local/share/uv/tools/claude-anyteam`，10 个软链在 `~/.local/bin` |
| Codex CLI 0.180.0 | `codex-*` teammate 的真实后端，走 `codex app-server` | `~/.local/bin/codex`（`~/.codex/packages/standalone/current`） |
| omp（oh-my-pi） | 终端 Coding Agent（Pi 分支），默认即 yolo 审批模式；由 Magpie 原生支持（`magpie omp <model>` 写 `~/.omp/agent/models.yml` + `config.yml` 的 `modelRoles.default`） | `magpie-install.service` 用官方安装器 `https://omp.sh/install` 补装到 `~/.local/bin/omp`（校验发布签名需 `openssl`，~388MB）；`~/.omp` 已进 impermanence |
| tmux | `teammateMode="tmux"` 给 teammate 开独立 pane | `home.packages`（需 `./build.sh` 后才进 PATH） |
| agent-setup skill | Claude/Codex 状态行（含 `magpie statusline` 路由模型+额度） | Magpie Library：`~/.config/magpie/library/skills/agent-setup/scripts/statusline-both.js`（Claude `statusLine` 直指，不经 skill-router） |
| claude-anyteam skill | anyteam 操作/诊断手册（本机 0.8.4 能力边界与流程） | Magpie Library：`~/.config/magpie/library/skills/claude-anyteam`（经 `magpie-skills` 路由 / Codex `~/.codex/skills` 软链） |
| GitNexus 1.6.12 | 代码知识图谱：Tree-sitter 解析 + LadybugDB 存储，经 MCP 给 Claude/Codex 提供调用链、影响面与聚类查询 | pnpm 全局安装到 `~/.local/share/pnpm`，CLI 在 `~/.local/bin/gitnexus`；`magpie-install.service` 幂等安装/更新（24h 节流） |

安装/补装链：`magpie-install.service`（幂等，缺失才装）里最后一段用 `uv tool install
--prerelease=allow --python <nixpkgs python3.13> claude-anyteam` 补装 anyteam，经代理
`127.0.0.1:7890`；venv 在 `~/.local/share/uv`（已进 impermanence），重启/重装后不重下。
同一服务还负责 GitNexus：用 nixpkgs `pnpm_10` 以
`--config.global-bin-dir=$HOME/.local/bin add -g gitnexus@latest` 安装/升级，缺失立即装、
升级 24h 节流；随后把包内 skills 同步到 `~/.claude/skills` 与 `~/.agents/skills`，hooks 同步到
`~/.claude/hooks/gitnexus` 与 `~/.codex/hooks/gitnexus` 并幂等注册到
`~/.claude/settings.json` / `~/.codex/hooks.json`，MCP 以 `magpie library mcp add gitnexus
... --local` 仅本机注册。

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
| `modules/home/programs/magpie.nix` | `anyteamShim`；`anyteamCompat`（Claude 2.1.x team 配置兼容补丁）；`atlassianMcp`（经 `home.file` 装到 `~/.local/bin/mcp-atlassian-local`，供 `magpie library mcp here` 本机覆盖）；`home.packages = [ bubblewrap tmux ]`；`claude-settings` 钩子写 `teammateMode`、`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`、`CLAUDE_CODE_TEAMMATE_COMMAND`、`CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000`、`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=80`、`CLAUDE_ANYTEAM_*_BINARY`、`$schema`、`permissions.deny`；`claudeModels` 只投影本机 `~/.claude/settings.json`（含 `CLAUDE_CODE_MODEL_CAPABILITIES`、压缩/输出、`modelPicker`）；`codex-settings` 写 `features.async_compaction.model_async_compact_threshold_percent=80`；`hookProjector` 注入终端标题兜底 hook；`magpie-install` 的 uv 安装段、MCP `here` 本机覆盖、GitNexus 安装/初始化段与 omp 官方安装器补装段 |
| `modules/home/programs/claude-title-hook.py` | Claude 终端标签兜底：`/goal`、AI 标题失败、恢复无标题旧会话时把标题设为会话名（已有 AI/自定义标题不干预） |
| `modules/home/persist.nix` | `.local/share/uv`（anyteam venv 与依赖；`~/.local/bin` 只是软链）；`.omp`（omp 配置/模型/会话与登录态）；`.gitnexus` / `.lbdb` / `.agents/skills`（GitNexus 注册表、扩展缓存与 Codex 技能目录） |
| `~/.claude/settings.json` | 由 `claude-settings` 钩子 jq 原子合并生成；`claudeModels` 投影 `ANTHROPIC_DEFAULT_*`、能力声明、压缩/输出、`modelPicker`（`ANTHROPIC_BASE_URL` 非空则保留原值，仅把 18787/18788 旧 lane 收敛回 `http://127.0.0.1:8787/bili/http://127.0.0.1:3425`）；统一 `CLAUDE_CODE_MAX_OUTPUT_TOKENS=128000`、`CLAUDE_AUTOCOMPACT_PCT_OVERRIDE=80` |
| `~/.codex/config.toml` | Magpie 写入 `model_provider=magpie`、`model=group/deepseek-flash`、`model_catalog_json`；`codex-settings` 钩子补 `project_doc_max_bytes=65536`、内置 `[tui].status_line` 与 `[features.async_compaction]`（`enabled=true`、`model_async_compact_threshold_percent=80`），并清理自定义状态行 provider 字段；`hookProjector` 把 `openai_base_url` / `[model_providers.magpie].base_url` 的直连 3425 地址幂等改写为 bili 前缀链 `http://127.0.0.1:8788/bili/http://127.0.0.1:3425/...`（Codex 流量走 `bili-proxy-codex.service`，8788 隔离代理） |
| `~/.omp/agent/{config.yml,models.yml}` | 由 `magpie omp <model>` 写入：`models.yml` 注册 keyless `magpie:` provider，`config.yml` 设 `modelRoles.default`；`omp thinking` 由 nixos-config 固定为 `auto`（HM 激活 + `magpie-install` 尾部执行 `magpie omp thinking auto`）；omp 只在启动时读配置，改完需重启 |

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

两组的构成：`group/deepseek-flash` = `inone-qoder-deepseek/qoder-team/dfmodel` →
`inone-deepseek-deepseek/deepseek-flash` → `deepseek/deepseek-flash`（`routing=free-cheap`）；
`group/z.ai` = `zai/glm-5.3-flash`、`zai/glm-5.4`。

`modelPicker.replaceBuiltInOptions = true` 隐藏 Claude 原生档位与 gateway discovery 行；
四个 `ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL` 槽位与 `ANTHROPIC_SMALL_FAST_MODEL`
均指向 `group/deepseek-flash[1m]`，`ANTHROPIC_DEFAULT_FABLE_MODEL` 显式删除。
不再为档位建单模型专用组（`deepseek-flash-qoder/-official/-inone`、`glm-5.3-flash`、
`glm-5.4`）；也不要把 Qoder 组写进 `modelPicker.options`（会重复行 + Custom model 追加行）。

收敛由 `modules/home/programs/magpie.nix` 的 `claudeModels`（`magpie-claude-models` 脚本）
**只对本机 `~/.claude/settings.json`** 做 jq 原子投影（主模型属于两个公共组则保留，否则删
`model` 让 Default 生效；`ANTHROPIC_BASE_URL` 非空保留，为空才补本机网关；`claude-settings` 与
`hookProjector` 另把 18787/18788 旧 lane 收敛回 8787）。它不再调用
`magpie provider on` / `group rm` / `claude` / `visible claude all`，不改共享的
`providers.json` / `settings.json` / `library.json`；两分组与菜单为手动一次性收敛。
Home Manager 激活、`magpie-install` 末尾、`magpie-hooks-watch` 监听 `~/.claude/settings.json`
时校正。
同一脚本还会把 `CLAUDE_CODE_MODEL_CAPABILITIES` 收敛为当前两组
（`group/deepseek-flash=effort,xhigh_effort,max_effort;group/z.ai=effort,xhigh_effort,max_effort`），
避免旧分组名残留导致 Claude Code 误判当前模型不支持 effort。

**双向同步边界**：`magpie s3` 保持双向同步（`sync.json` 有 `agents: true`、无 `followServer`，
网关每 3 分钟自动同步），共享的 `providers.json` / `settings.json` / `library.json` /
`billion-context.json` 以 S3 两端最新为准；本机仅在 `bili-guards`（HM 激活、`magpie-install`
收尾、`magpie-hooks-watch` 监听该文件变化）幂等收敛 `compress.requireNudge` /
`compress.requireRecommendation`，其余内容不改写，也不自动删组或改写共享 Library。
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

## 九、状态行与终端标题

### 状态行（agent-setup skill）
- Claude：`~/.claude/settings.json` 的 `statusLine.command` 为
  `node ~/.config/magpie/library/skills/agent-setup/scripts/statusline-both.js`
  （`refreshInterval: 5`）。本地段（目录 / git 分支 / 模型+等级 / 上下文进度条+窗口 /
  cache 命中率 / 花费+耗时）来自 stdin JSON，`magpie statusline` 的实际路由模型并入模型段
  （`→ team/model`）、账号额度附在行尾；脚本在 Magpie 缺失/超时/网关未运行时静默降级为本地段。
- Codex：`codex-settings` 钩子用内置 `[tui].status_line`（6 项：`current-dir`、`git-branch`、
  `model-with-reasoning`、`context-used`、`used-tokens`、`estimated-thread-cost`）。
  0.178/0.179 中自定义 `tui.status_line_provider` 与内置 `status_line` 互斥（选中 provider 后
  内置字段不渲染），钩子清理 `tui.status_line_provider`、`mcp_servers.quota_line`、
  `features.tui_extensions_statusline`；`status_line` 不含依赖 ChatGPT 登录的
  `five-hour-limit` / `weekly-limit`。
- `statusLine.command` **直指 library 源目录**：新版 skill-router 把 `~/.claude/skills` 收敛为
  单个 `magpie-skills` 路由（`~/.config/magpie/skill-router/<hash>`，hash 随 skill 内容变化），
  旧路径 `~/.claude/skills/agent-setup/...` 已不存在；脚本缺失会让状态行静默空白。
  Magpie 0.1.7712 已将 library skill 从 `agent-statusbar` 重命名为 `agent-setup`；
  `claude-settings` 激活时优先解析 `agent-setup`，兼容其他 skill 目录中的同名脚本，
  多个残留目录时取最新 mtime 的脚本；脚本都不存在时保留已有 `statusLine` 不覆盖。
  `hookProjector`（`magpie-install` 定时任务与 `~/.claude/settings.json` 变更触发）也会
  重新解析脚本路径并修正 `statusLine.command`，因此 Magpie 自更新改名后无需重建即可自愈。
  S3 同步有权覆盖本地 Library（`magpie s3 preview` 可预览）——改 skill 后注意同步方向。
- 验证：喂 stdin JSON 给 `statusline.js` / `statusline-both.js`，空对象与非法 JSON 均须返回一行
  且 `rc=0`（不得以 ` | ` 开头），`used_percentage:150` 钳制 100%，`prompt_cache.warm:false`
  显示 `cache:cold`。

### Claude Code 终端标签标题（Winc）

Winc 标签名优先级：`手动名（state.json names）> 远端标签 > OSC 0/2 标题 > 进程名 > 终端`，
因此手动重命名过的标签不会再跟随程序标题。Claude 正常会话会生成 AI 标题并写入 OSC，但
`/goal` 会话、AI 标题生成失败或恢复仅带 derived 名（如 `aisam-66`）的旧会话只会发
`Claude Code`。`modules/home/programs/claude-title-hook.py`（经
`home.file.".claude/hooks/claude-title-hook.py"` 安装）兜底：在 `SessionStart`（resume/fork
且无标题）、`UserPromptSubmit`（`/goal` 或已有 assistant 但无标题）时输出
`hookSpecificOutput.sessionTitle` = 会话元数据里的 `name`（缺失回退 `cwd` 名），自动写入
`custom-title` 并由 Claude 发到 OSC 标题；普通新会话首轮、已有 AI/自定义标题、`/rename`
均不干预。hook 由 `hookProjector` 幂等注入 `~/.claude/settings.json`（`magpie-hooks-watch` /
`magpie-install` / `claude-title-hook` 激活项收敛）。

## 十、bili 隔离代理（2026-12-26 拆分，Claude 8787 / Codex 8788，对照 wbb@10.65.4.29）

- `systemd.user.services.bili-proxy`（Claude）与 `bili-proxy-codex`（Codex）：
  `modules/home/programs/magpie.nix` 的 `biliDaemon <port> <lane>` 包装脚本分别常驻
  `node ~/.local/lib/node_modules/billion-context/dist/index.js start --host 127.0.0.1
  --port 8787|8788`（`Restart=always`），不再共用 18787；18787+ 让给 omp-native
  extension 与 launcher 会话代理。同时每个常驻服务通过 `BILI_SESSIONS_DIR` 隔离状态目录：
  8787 用 `~/.local/share/billion-context/sessions-claude`，8788 用
  `~/.local/share/billion-context/sessions-codex`，默认 `sessions` 目录留给 omp lane
  会话代理。bili 官方要求每个 `index.db` 只保留一个长期写入者；此前与 18787+/默认目录共写
  时 8787 启动扫描 790 MiB 共享库会触发 split-brain/`verifyDrift`，实测常驻 RSS 约 2.4 GiB。
  检查隔离后的会话需显式设置 `BILI_SESSIONS_DIR=...`。`ConditionPathExists` 等
  `magpie-install` 装好 bili 后才启动，`magpie-install` 末尾与 HM 激活也会
  `systemctl --user start bili-proxy.service bili-proxy-codex.service`；HM 激活末尾的
  `cleanupLegacyBiliUnit` 会停止并删除旧版遗留的 `bili.service` 软链。启动前若目标端口被
  会话级代理（claude native hook 按会话派生的 armed 实例）占用，包装脚本用 TCP 连接探测端口
  是否仍被监听，等待其随会话退出再接管 —— **不能杀**，否则会断活跃会话的模型流量；不用
  `/__bili/health` 是因为负载高时健康接口可能超过 1s 不响应，误判会触发 `EADDRINUSE` 重启循环。
- `claude-settings` 的 env 写 `BILI_CLAUDE_UPSTREAM=http://127.0.0.1:3425` 与
  `BILI_NATIVE_ATTACH_POLICY=global-fallback`，`ANTHROPIC_BASE_URL` 由 `claude-settings` 与
  `hookProjector` 收敛为 `http://127.0.0.1:8787/bili/http://127.0.0.1:3425`（其他非空上游保留）：
  让 SessionStart 的
  `claude-native-bootstrap` hook 附着到常驻 `bili-proxy`（unarmed user-zone 守护在默认
  own-lane 下不被 lane hook 搭车）；没有守护时仍回退自行派生。**不照抄**远端的
  `native.attachExternal`（attach-only，守护缺失时固定 8787 的 `ANTHROPIC_BASE_URL`
  会直接不可用）；`biliDaemon` 本身不改随 S3 同步的 `~/.config/billion-context/billion-context.json`，
  仅由 `bili-guards` 幂等收敛两个压缩守卫字段。
- Codex 也走独立 bili：`hookProjector` 的 `normalize_codex_config()` 在 bili 已安装时把
  `openai_base_url` 与 `[model_providers.magpie].base_url` 的 `http://127.0.0.1:3425/...`
  幂等改写为 `http://127.0.0.1:8788/bili/http://127.0.0.1:3425/...`（`hookWatch` 监听
  `~/.codex/config.toml`，`magpie codex` 重写回直连后自动收敛），使 Codex 流量经
  `bili-proxy-codex`（8788）的窗口对齐/上下文压缩（bili 日志出现
  `[codex-responses-ws]`、`[codex] effective window clamped`）。

## 十一、同步与投影边界（2026-12-19）

- S3 同步保持双向（`sync.json` 有 `agents: true`、无 `followServer`，网关每 3 分钟自动同步）。
- `claudeModels` 仅对 `~/.claude/settings.json` 做 jq 原子投影（不调用 `magpie provider on` /
  `group rm` / `claude` / `visible claude all`），不删共享路由组、不改共享
  `providers.json` / `settings.json` / `library.json`；两分组与 `/model` 菜单为一次性手动收敛。
- 共享的 `providers.json` / `settings.json` / `library.json` /
  `billion-context.json` 以 S3 两端最新为准；`biliSync` 已删除，本机仅在 `bili-guards`
  （HM 激活、`magpie-install` 收尾、`magpie-hooks-watch` 监听该文件变化）幂等收敛
  `compress.requireNudge` / `compress.requireRecommendation`，其余内容不再自动改写。
- `hookWatch` 监听 `~/.claude` / `~/.codex` / `~/.config/billion-context` 下的本机配置。
- MCP 跨平台差异用 `magpie library mcp here <name> <command...>` 固定在本机 `command/args`
  （与 `shared` 分开存储，S3 对比后者，不会覆盖其他设备）；**不要**用
  `magpie library mcp set <name> env=...` 改共享 env。`magpie-install` 仅在 `command/args`
  缺失或不匹配时幂等设置 `bili`（nixpkgs node + `claude-mcp-entry.js`）与 `atlassian`
  （`~/.local/bin/mcp-atlassian-local`，`home.file` 软链到 `atlassianMcp`；链接未建时回退
  构建产物路径）。
- `library rtk on codex` 仅在 Codex 缺 RTK hook 时调用，避免把共享 Library 的 Windows bili
  hook 反复写回；`magpie-install` 在 S3 配置与 `claudeModels` 之后再次 `hookProjector` 收尾。
- `claude_download_off` 写入的 `settings.json` `claudeCodeNoDownload` 属本机字段（切换后
  `magpie s3 preview` 仍显示 `settings: the same on both`）。

## 十二、GitNexus 代码知识图谱（2026-12-23）

- **定位**：GitNexus 把代码仓库解析成图（符号、调用链、依赖、社区聚类、执行流），通过 MCP
  向 Claude Code / Codex 提供 `query`、`context`、`impact`、`detect_changes` 等工具；本机
  由 `magpie-install.service` 安装到 `~/.local/bin/gitnexus`，包本体在已持久化的
  `~/.local/share/pnpm`。升级走 pnpm 全局安装，24h 节流（stamp：
  `~/.local/state/magpie/gitnexus-update.stamp`），缺失时立即补装。
- **MCP 边界**：不运行上游 `gitnexus setup` 直接改 `~/.claude.json` / `~/.codex/config.toml`；
  改为 `magpie library mcp add gitnexus ~/.local/bin/gitnexus mcp agents=claude,codex --local`
  仅在本机 Library 注册，由 Magpie hub 暴露给两个 agent（S3 不会把它同步到未装 GitNexus 的
  设备）。`magpie-install` 用 `mcp show` 检查并幂等修正 command/args 与 agents。
- **Skills**：包内 12 个标准 skills（flat `.md` 转目录 `SKILL.md`）同步到
  `~/.claude/skills/gitnexus-*` 与 `~/.agents/skills/gitnexus-*`（Codex 读取后者）；
  `~/.agents/skills` 已进 `modules/home/persist.nix`（`.gitnexus` / `.lbdb` 一并持久化）。
- **Hooks**：上游 `setup` 的 Claude/Codex hooks 由安装段自行落地到
  `~/.claude/hooks/gitnexus` 与 `~/.codex/hooks/gitnexus`，并把 hook 内 `cliPath` 改为当前
  pnpm 包的绝对 `dist/cli/index.js`；再以 jq 原子合并写入 `~/.claude/settings.json` 与
  `~/.codex/hooks.json` 的 `PreToolUse`（`Grep|Glob|Bash`）和 `PostToolUse`（`Bash`），
  按 `gitnexus-hook` 命令去重。Codex 新增 hook 需在 TUI 中一次性确认信任
  （`~/.codex/config.toml` 的 `[hooks.state]`）。
- **初始化与索引**：安装段只做 CLI、skills、hooks、MCP 初始化，**不自动 `gitnexus analyze`**
  （该命令会改写仓库 `AGENTS.md` / `CLAUDE.md` 并生成 `.claude/skills`）。需要索引某仓库时
  手动执行：仅索引用 `gitnexus analyze --index-only`，或明确接受生成文件后再运行不带参数的
  命令。已知限制：LadybugDB 官方扩展源当前对 `fts` 返回 404，`query` 会退化；`cypher`
  与 `context` 等图查询可用，待上游修复后重跑 `gitnexus doctor` 验证。
