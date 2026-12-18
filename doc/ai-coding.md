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
| Magpie | 本地网关 `127.0.0.1:3425`、分组模型、额度、Library（skills/MCP/instructions）、状态行 | 官方 install.sh → `~/.local/bin/magpie`；`magpie.service` 用户单元 |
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
| `modules/home/programs/magpie.nix` | `anyteamShim`；`home.packages = [ bubblewrap tmux ]`；`claude-settings` 钩子写 `teammateMode`、14 条权限白名单、`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`、`CLAUDE_CODE_TEAMMATE_COMMAND`、`CLAUDE_ANYTEAM_*_BINARY`；`magpie-install` 的 uv 安装段 |
| `modules/home/persist.nix` | `.local/share/uv`（anyteam venv 与依赖；`~/.local/bin` 只是软链） |
| `~/.claude/settings.json` | 由 `claude-settings` 钩子 jq 原子合并生成（不写 `model`/`ANTHROPIC_BASE_URL`，那两个归 Magpie 自管） |
| `~/.codex/config.toml` | Magpie 写入 `model_provider=magpie`、`model=group/deepseek-flash`、`model_catalog_json`；`codex-settings` 钩子补 `project_doc_max_bytes=65536` 与内置 `[tui].status_line`，并清理自定义状态行 provider 字段 |

> `CLAUDE_CODE_TEAMMATE_COMMAND` 指向 nix store 里的 shim 路径，**每次
> `nix flake update` 后 hash 会变** → 需再跑一次 `./build.sh`（激活钩子自动重写
> settings.json）。这也是选择「钩子写路径」而非写死 `~/.local/bin` 软链的代价。

## 四、权限白名单

`claude-settings` 钩子追加并去重（只增不删）：

- `Write(~/.claude/teams/**/config.json)`、`Edit(~/.claude/teams/**/config.json)`、
  `Write(~/.claude/teams/**/agents/**.json)`、`Write(~/.claude/tasks/**)`、
  `Bash(mkdir -p ~/.claude/teams/**)`
- `Bash(claude-anyteam team-agent|team-patch|team-roster|team-kill|team-prune-dead|team-config|status|diagnose|visibility-tail *)`

lead 侧 `team-agent` / `team-patch` / 观察类命令因此不再弹确认。`team-kill` 在 0.8.4
不存在但无害（留给以后升级）。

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

收敛由 `modules/home/programs/magpie.nix` 的 `claudeModels`（`magpie-claude-models` 脚本）执行：
`providers.json` 若残留那五个专用组则 `magpie provider on` + `magpie group rm` 清掉；
`ANTHROPIC_BASE_URL` 被断开时 `magpie claude group/deepseek-flash` 重连；
`magpie visible claude all` 保持全量可见；最后 jq 原子投影 `~/.claude/settings.json`
（主模型若属于两个公共组则保留，否则删 `model`）。Home Manager 激活、`magpie-install`
末尾、`magpie-hooks-watch` 监听 `~/.claude/settings.json` 与
`~/.config/magpie/{settings,providers}.json` 时都会校正，避免被 S3 同步或另一台电脑覆盖。

## 七、验证结果（2026-12-18 实测）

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
- 测试 team/进程已全部清理（`~/.claude/teams`、`~/.claude/tasks` 为空）。
- 仍待用户执行：`sudo ./build.sh` 做系统级 switch（tmux 才进 `/etc/profiles/per-user/wbb/bin`；
  在那之前 `command -v tmux` 为空，真实 Claude Code 的 tmux teammate pane 需要它）。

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
