
本机 AI Coding 的整体形态：**Magpie** 做统一模型网关与配额/路由（lead 和外部 teammate
按名字前缀路由。2026-12-18 落地并端到端实测。

> 本文对应仓库提交后的版本状态：`modules/home/programs/magpie.nix` 的 anyteam 接入、
> `modules/home/persist.nix` 的 `.local/share/uv` 持久化、Magpie Library 的

---

## 一、组件与职责

| 组件 | 角色 | 位置 / 安装方式 |
|---|---|---|
| Magpie | 本地网关 `127.0.0.1:3425`、Web UI `127.0.0.1:3430`、分组模型、额度、Library（skills/MCP/instructions）、状态行 | 官方 install.sh `--tui`（终端版 CLI/TUI + Web UI，不装 GUI 桌面版）→ `~/.local/bin/magpie`；`magpie.service` 用户单元 = `magpie serve --web=127.0.0.1:3430`（界面走浏览器 Web UI，key 在 `~/.config/magpie/web.env`） |
| Codex CLI 0.180.0 | `codex-*` teammate 的真实后端，走 `codex app-server` | `~/.local/bin/codex`（`~/.codex/packages/standalone/current`） |
| tmux | `teammateMode="tmux"` 给 teammate 开独立 pane | `home.packages`（需 `./build.sh` 后才进 PATH） |

安装/补装链：`magpie-install.service`（幂等，缺失才装）里最后一段用 `uv tool install
`127.0.0.1:7890`；venv 在 `~/.local/share/uv`（已进 impermanence），重启/重装后不重下。
同一服务还负责 GitNexus：用 nixpkgs `pnpm_10` 以
`--config.global-bin-dir=$HOME/.local/bin add -g gitnexus@latest` 安装/升级，缺失立即装、
... --local` 仅本机注册。

## 二、调用链

```
        │  Agent(name="codex-impl", ...)
        ▼
        │  名字匹配 codex-*|gemini-*|kimi-*
        ▼
        ▼
Codex App Server（默认）→ Magpie 127.0.0.1:3425 → 分组上游
        │
        ├─ 注册：写 team config.json 成员 + manifest + visibility 事件
        └─ 完成：task_complete（summary/files_changed）写进 lead inbox
```

**为什么 shim 要前置 venv bin**：spawn shim 会用 PATH 上的 `python` 做

**为什么 tmux**：`teammateMode="tmux"` 需要 tmux 开 pane；niri 会话本身没有 tmux，
所以 `home.packages` 里显式加 `pkgs.tmux`。

## 三、声明式配置（模块落点）

| 文件 | 内容 |
|---|---|
| `~/.codex/config.toml` | Magpie 写入 `model_provider=magpie`、`model=group/deepseek-flash`、`model_catalog_json`；`codex-settings` 钩子补 `project_doc_max_bytes=65536`、内置 `[tui].status_line` 与 `[features.async_compaction]`（`enabled=true`、`model_async_compact_threshold_percent=80`），并清理自定义状态行 provider 字段；`hookProjector` 把 `openai_base_url` / `[model_providers.magpie].base_url` 的直连 3425 地址幂等改写为 bili 前缀链 `http://127.0.0.1:8788/bili/http://127.0.0.1:3425/...`（Codex 流量走 `bili-proxy-codex.service`，8788 隔离代理） |

> `codexAsyncCompactPercent=80`，`modelOutputs` 与两个路由组的 `output` 均为 `128000`；
> Codex 前台自动压缩阈值由 Magpie 生成到 `~/.codex/magpie-models.json`（DeepSeek 838860、z.ai 800000）。

> `nix flake update` 后 hash 会变** → 需再跑一次 `./build.sh`（激活钩子自动重写
> settings.json）。这也是选择「钩子写路径」而非写死 `~/.local/bin` 软链的代价。

## 四、权限处理

（整个 `permissions` 对象为空时一并移除），避免历史白名单残留与 skip-permissions
已全部退役，不再在仓库中出现。

`bypassPermissions` 下仍生效，allow/ask 不生效）：保护 `.env*` / `secrets/**` /
`~/.ssh/id_{rsa,ed25519,ecdsa,dsa}` / `~/.aws/credentials` / `~/.config/gh/hosts.yml` 以及 sops-nix 明文
密钥 `/run/secrets/**`、`/run/secrets-for-users/**`；拦截 `rm -rf /`、`rm -rf ~`、
`git push --force*`、`git push -f*`、`git reset --hard*`。钩子与已有 deny 条目合并
去重（不覆盖其他机器/S3 追加的规则）。deny 只约束对应工具，Bash 读取仍可绕过
（真正隔离需 sandbox）；settings 同时写入 `$schema`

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
`git+https` 的 uv 解析会卡在 `Updating https://github.com/...`（240s 超时），
tarball 下载也不稳，因此暂留在 PyPI 0.8.4。若日后升级，记得：`team-kill` 才真正可

team-lead/teammate 写 `model`、teammate 也不再带 `prompt`，而 0.8.4 的
`read_config` 全部 `TeamConfig` 校验失败；缺 `prompt` 还会把 teammate 误判为
LeadMember（丢 capabilities/color）。`anyteamCompat` 在 uv 安装后（以及每次 HM 激活 /
`magpie-install`）幂等打补丁：`LeadMember/TeammateMember.model` 与
`TeammateMember.prompt` 放宽为空串默认值，并按 `name`/`agentType` 的 `team-lead`
区分成员类型；上游修复后此步无操作，可直接删除。

## 六、标准工作流（lead 视角）

1. **TeamCreate** 建 team（无 `config.json` 时 adapter 启动即崩，诊断
   `adapter_startup_crash: team config not found`）。
   （`team-agent` 还接受 `minimal`，但 adapter CLI 不接受，选了会起不来）。
3. **`Agent(name="codex-…", prompt=…)`**：prompt 自包含（目标/路径/验收/报告格式），
   要求用 `TaskList/TaskUpdate` 认领、完成后把结论写进 `task_complete`。
   显式跑更稳）。
5. **观察**：`team-roster` / `team-config <name>` / `status` / `diagnose` /
   `visibility-tail --from-start`。
6. **收尾**：`SendMessage(type="shutdown_request")` → `team-prune-dead --team <team> --yes`；

> subagent_type="general-purpose", prompt=…)` 即可拉起 teammate；上面第 1 步的
> `TeamCreate` 仅适用于更早版本。

### 模型/角色分工（Magpie 分组）

当前 Magpie 只有两个公共路由组：

| 角色 | 分组 | effort | 说明 |
|---|---|---|---|
| `codex-impl-*` | `group/deepseek-flash` | high | 写代码/跑测试/提交（组内 free-cheap 选最便宜可用） |
| `codex-review-*` | `group/z.ai` | high | 异构只读评审（GLM-5.3-Flash / 5.4，抓偏差） |
| `codex-research-*` | `group/deepseek-flash` | medium | 调研/读代码给结论 |

（表中分组名已随 2026-12-18 晚的两分组收敛更新；旧分组名仅存于历史验证记录。）
配额：同分组并发 N 个 teammate 会并行消耗同一上游账号；用 `magpie-quota` 看余额，
high 档重角色别超过 2~3 个并发。



| 菜单行 | 模型 id | 说明 |
|---|---|---|
| Default（主模型） | `group/deepseek-flash[1m]` | 内置 Default 行，`ANTHROPIC_DEFAULT_MODEL` 指向它 |
| DeepSeek-Flash | `group/deepseek-flash[1m]` | `modelPicker.options` 第 1 行 |
| z.ai | `group/z.ai[1m]` | `modelPicker.options` 第 2 行 |

两组的构成：`group/deepseek-flash` = `inone-qoder-deepseek/qoder-team/dfmodel` →
`inone-deepseek-deepseek/deepseek-flash` → `deepseek/deepseek-flash`（`routing=free-cheap`）；
`group/z.ai` = `zai/glm-5.3-flash`、`zai/glm-5.4`。

四个 `ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL` 槽位与 `ANTHROPIC_SMALL_FAST_MODEL`
均指向 `group/deepseek-flash[1m]`，`ANTHROPIC_DEFAULT_FABLE_MODEL` 显式删除。
不再为档位建单模型专用组（`deepseek-flash-qoder/-official/-inone`、`glm-5.3-flash`、
`glm-5.4`）；也不要把 Qoder 组写进 `modelPicker.options`（会重复行 + Custom model 追加行）。

`model` 让 Default 生效；`ANTHROPIC_BASE_URL` 非空保留，为空才补本机网关）。它不再调用
`providers.json` / `settings.json` / `library.json`；两分组与菜单为手动一次性收敛。
时校正。
（`group/deepseek-flash=effort,xhigh_effort,max_effort;group/z.ai=effort,xhigh_effort,max_effort`），

**双向同步边界**：`magpie s3` 保持双向同步（`sync.json` 有 `agents: true`、无 `followServer`，
网关每 3 分钟自动同步），共享的 `providers.json` / `settings.json` / `library.json` /
`billion-context.json` 以 S3 两端最新为准；本机仅在 `bili-guards`（HM 激活、`magpie-install`
收尾、`magpie-hooks-watch` 监听该文件变化）幂等收敛 `compress.requireNudge` /
`compress.requireRecommendation`，其余内容不改写，也不自动删组或改写共享 Library。
跨平台 MCP 命令差异用 `magpie library mcp here <name> ...` 固定在本机（与 `shared` 字段分离，
不会被 S3 覆盖其他设备）；**不要**用 `magpie library mcp set <name> env=...` 改共享 env。
`magpie-install` 仅在 `command/args` 缺失或不匹配时幂等维护本机 `bili` / `atlassian` 的 `here`
尚未建立时先回退到构建产物路径）。`library rtk on codex` 仅在 Codex 缺 RTK hook 时调用，避免
是本机字段（实测切换后 `magpie s3 preview` 仍显示 `settings: the same on both`），不会把
本机“禁止自动下载”推到其他设备。

## 七、验证结果（2026-12-18 / 12-19 实测）

- **repo → settings 同步**：`nix build --impure --expr '...home.activationPackage'` 构建
  新 HM 代际并直接跑 `activate`（免 root），`teammateMode=tmux`，
  （不再维护白名单）。
- **shim 路由**：`$SHIM --agent-name codex-shimtest --team-name anyteam-smoke` 输出
  `spawn_shim.dispatch route=codex` 并带上 per-agent 配置
  `{"effort":"high","model":"group/deepseek-flash-official"}` → adapter 启动日志
  `model=group/deepseek-flash-official effort=high`（当时分组名，现已合并为
  `group/deepseek-flash`）。
  --model group/deepseek-flash-inone --effort low`（当时分组名，现已合并为
  `group/deepseek-flash`）：
  启动 8 秒内完成 `registration.added` → `task.claimed` → `codex app-server`
  （`codex-cli 0.178.0`）执行命令写出 `/tmp/anyteam-smoke/hello.txt`（17B）→
  `turn_completed structured:true` → `task.completed` → `idle.sent`；lead inbox 收到
  `agent_registered` / `task_complete` / `idle_notification` 三条。
- `sudo ./build.sh` 已于 2026-12-19 完成系统级 switch，tmux 已在
  `/tmp/.../out3.txt`（`anyteam-ok`）→ wrapper `send_message` 回 `DONE`（约 16s）。期间
  发现 team-lead 缺 `model` 导致 wrapper MCP 全量校验失败（上游 issue #88），已由
  `anyteamCompat` 固定修复；`permissions.deny` 在 `--dangerously-skip-permissions` 下也
  实测生效。

## 八、已知限制 / 排查

  等 skill 入口，核心功能（shim/adapter）已由 settings 钩子与 uv tool 接好，不阻塞。
- **wrapper MCP 工具 13/19**：`diagnostics/wrapper-mcp-tools.jsonl` 记录 `tool_count: 13`、
  `expected_tool_count: 19`，缺 `read_config`、`mcp_anyteam_list_directory/edit_file/search/
  grep/web_fetch`；实测任务执行（读/写/命令）正常，先视为诊断口径差异。
- **prose 对 lead 不可见**：teammate 的结果以 `task_complete` 的 `summary` / `files_changed`
  为准；让 teammate 明确写 summary。
- **team 目录残留**：崩溃的 adapter 可能留下 `config.lock` / `diagnostics/`；无
  `config.json` 时不能复用，删掉重建。

## 九、状态行与终端标题

### 状态行（agent-setup skill）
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
  单个 `magpie-skills` 路由（`~/.config/magpie/skill-router/<hash>`，hash 随 skill 内容变化），
  Magpie 0.1.7712 已将 library skill 从 `agent-statusbar` 重命名为 `agent-setup`；
  多个残留目录时取最新 mtime 的脚本；脚本都不存在时保留已有 `statusLine` 不覆盖。
  重新解析脚本路径并修正 `statusLine.command`，因此 Magpie 自更新改名后无需重建即可自愈。
  S3 同步有权覆盖本地 Library（`magpie s3 preview` 可预览）——改 skill 后注意同步方向。
- 验证：喂 stdin JSON 给 `statusline.js` / `statusline-both.js`，空对象与非法 JSON 均须返回一行
  且 `rc=0`（不得以 ` | ` 开头），`used_percentage:150` 钳制 100%，`prompt_cache.warm:false`
  显示 `cache:cold`。


Winc 标签名优先级：`手动名（state.json names）> 远端标签 > OSC 0/2 标题 > 进程名 > 终端`，
`/goal` 会话、AI 标题生成失败或恢复仅带 derived 名（如 `aisam-66`）的旧会话只会发
且无标题）、`UserPromptSubmit`（`/goal` 或已有 assistant 但无标题）时输出
`hookSpecificOutput.sessionTitle` = 会话元数据里的 `name`（缺失回退 `cwd` 名），自动写入


  `modules/home/programs/magpie.nix` 的 `biliDaemon <port> <lane>` 包装脚本分别常驻
  `node ~/.local/lib/node_modules/billion-context/dist/index.js start --host 127.0.0.1
  extension 与 launcher 会话代理。同时每个常驻服务通过 `BILI_SESSIONS_DIR` 隔离状态目录：
  会话代理。bili 官方要求每个 `index.db` 只保留一个长期写入者；此前与 18787+/默认目录共写
  时 8787 启动扫描 790 MiB 共享库会触发 split-brain/`verifyDrift`，实测常驻 RSS 约 2.4 GiB。
  检查隔离后的会话需显式设置 `BILI_SESSIONS_DIR=...`。`ConditionPathExists` 等
  `magpie-install` 装好 bili 后才启动，`magpie-install` 末尾与 HM 激活也会
  `systemctl --user start bili-proxy.service bili-proxy-codex.service`；HM 激活末尾的
  `cleanupLegacyBiliUnit` 会停止并删除旧版遗留的 `bili.service` 软链。启动前若目标端口被
  是否仍被监听，等待其随会话退出再接管 —— **不能杀**，否则会断活跃会话的模型流量；不用
  `/__bili/health` 是因为负载高时健康接口可能超过 1s 不响应，误判会触发 `EADDRINUSE` 重启循环。
  `BILI_NATIVE_ATTACH_POLICY=global-fallback`，`ANTHROPIC_BASE_URL` 保持为
  `http://127.0.0.1:8787/bili/http://127.0.0.1:3425`：让 SessionStart 的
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
  `providers.json` / `settings.json` / `library.json`；两分组与 `/model` 菜单为一次性手动收敛。
- 共享的 `providers.json` / `settings.json` / `library.json` /
  `billion-context.json` 以 S3 两端最新为准；`biliSync` 已删除，本机仅在 `bili-guards`
  （HM 激活、`magpie-install` 收尾、`magpie-hooks-watch` 监听该文件变化）幂等收敛
  `compress.requireNudge` / `compress.requireRecommendation`，其余内容不再自动改写。
- MCP 跨平台差异用 `magpie library mcp here <name> <command...>` 固定在本机 `command/args`
  （与 `shared` 分开存储，S3 对比后者，不会覆盖其他设备）；**不要**用
  `magpie library mcp set <name> env=...` 改共享 env。`magpie-install` 仅在 `command/args`
  （`~/.local/bin/mcp-atlassian-local`，`home.file` 软链到 `atlassianMcp`；链接未建时回退
  构建产物路径）。
- `library rtk on codex` 仅在 Codex 缺 RTK hook 时调用，避免把共享 Library 的 Windows bili
  `magpie s3 preview` 仍显示 `settings: the same on both`）。

## 十二、GitNexus 代码知识图谱（2026-12-23）

- **定位**：GitNexus 把代码仓库解析成图（符号、调用链、依赖、社区聚类、执行流），通过 MCP
  由 `magpie-install.service` 安装到 `~/.local/bin/gitnexus`，包本体在已持久化的
  `~/.local/share/pnpm`。升级走 pnpm 全局安装，24h 节流（stamp：
  `~/.local/state/magpie/gitnexus-update.stamp`），缺失时立即补装。
  仅在本机 Library 注册，由 Magpie hub 暴露给两个 agent（S3 不会把它同步到未装 GitNexus 的
  设备）。`magpie-install` 用 `mcp show` 检查并幂等修正 command/args 与 agents。
- **Skills**：包内 12 个标准 skills（flat `.md` 转目录 `SKILL.md`）同步到
  `~/.agents/skills` 已进 `modules/home/persist.nix`（`.gitnexus` / `.lbdb` 一并持久化）。
  `~/.codex/hooks.json` 的 `PreToolUse`（`Grep|Glob|Bash`）和 `PostToolUse`（`Bash`），
  按 `gitnexus-hook` 命令去重。Codex 新增 hook 需在 TUI 中一次性确认信任
  （`~/.codex/config.toml` 的 `[hooks.state]`）。
- **初始化与索引**：安装段只做 CLI、skills、hooks、MCP 初始化，**不自动 `gitnexus analyze`**
  手动执行：仅索引用 `gitnexus analyze --index-only`，或明确接受生成文件后再运行不带参数的
  命令。已知限制：LadybugDB 官方扩展源当前对 `fts` 返回 404，`query` 会退化；`cypher`
  与 `context` 等图查询可用，待上游修复后重跑 `gitnexus doctor` 验证。
