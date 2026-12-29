
>
> **2026-12-29：Codex 已改为直连 Magpie（127.0.0.1:3425），不再经过 billion-context 的 8788 代理；下文涉及 Codex bili 代理的段落为历史记录。**

主 agent（原生 Agent Teams/子任务），**Codex CLI** 接入 Magpie 并经 bili-context /
context-mode 代理与工具链。

> `.codex` 持久化（`modules/home/persist.nix`）与 Magpie Library 同步。

---

## 一、组件与职责

| 组件 | 角色 | 位置 / 安装方式 |
|---|---|---|
| Magpie | 本地网关 `127.0.0.1:3425`、Web UI `127.0.0.1:3430`、GUI 窗口、分组模型、额度、Library（skills/MCP/instructions）、状态行 | 官方 install.sh 无参数安装，默认桌面版（GUI 窗口 + CLI/TUI/Web UI）→ `~/.local/bin/magpie`，并生成菜单项 `~/.local/share/applications/magpie.desktop`；GTK3/WebKitGTK 4.1 运行库闭包经 nix-ld 提供，`/usr/lib` 探测点使安装器在 NixOS 上默认选带 GUI 版本（`modules/nixos/services.nix`）；`magpie.service` 用户单元 = `magpie serve --web=127.0.0.1:3430`（key 在 `~/.config/magpie/web.env`） |
| Codex CLI 0.180.0 | 独立终端 Coding Agent：走 Magpie 网关 + bili 8788 代理 + context-mode 工具链 | `~/.local/bin/codex`（`~/.codex/packages/standalone/current`）；日常更新由 Codex CLI 自身 `codex update` 负责 |
| tmux | `teammateMode="tmux"` 给原生 teammate 开独立 pane | `home.packages`（需 `./build.sh` 后才进 PATH） |

安装/补装链：`magpie-install.service` 是**纯异步调度服务**（缺失检查 + `--no-block` 触发、秒级返回，5min 超时），本身不做下载和配置：

## 二、调用链

```
        │  Agent(...) / 原生 teammate（teammateMode="tmux" → tmux pane）
        ▼

Codex CLI（独立终端 agent）
        ▼
Magpie 127.0.0.1:3425 → 分组上游
        │  openai_base_url 经 hookProjector 改写为
        │  http://127.0.0.1:8788/bili/http://127.0.0.1:3425/...
        ▼
bili-proxy-codex (8788) → billion-context 窗口对齐/压缩
        │
        └─ context-mode 插件 hooks（hooks.state 已信任）
```

**为什么 tmux**：`teammateMode="tmux"` 需要 tmux 给原生 teammate 开独立 pane；niri 会话
本身没有 tmux，所以 `home.packages` 里显式加 `pkgs.tmux`。


## 三、声明式配置（模块落点）

| 文件 | 内容 |
|---|---|
| `~/.codex/config.toml` | Magpie 写入 `model_provider=magpie`、`model=group/deepseek-flash`、`model_catalog_json`；`codex-settings` 钩子补 `project_doc_max_bytes=65536`、内置 `[tui].status_line` 与 `[features.async_compaction]`（`enabled=true`、`model_async_compact_threshold_percent=80`），并清理自定义状态行 provider 字段；`hookProjector` 把 `openai_base_url` / `[model_providers.magpie].base_url` 的直连 3425 地址幂等改写为 bili 前缀链 `http://127.0.0.1:8788/bili/http://127.0.0.1:3425/...`（Codex 流量走 `bili-proxy-codex.service`，8788 隔离代理） |
| `~/.pi/agent/settings.json` | `hookProjector` 的 `ensure_pi_settings` 投影 `npmCommand`、`selfUpdateCommand` 与 `compaction`（`enabled=true`、`keepRecentTokens=20000`、`magpie/group/deepseek-flash` 的 `reserveTokens=200000`，即 1000000 窗口的 80% 约 800000 触发） |

> `codexAsyncCompactPercent=80`，`modelOutputs` 与两个路由组的 `output` 均为 `128000`；
> Codex 前台自动压缩阈值由 Magpie 生成到 `~/.codex/magpie-models.json`（DeepSeek 838860、z.ai 800000）。
> **条件投影**：若 `~/.config/magpie/sync.json` 的 `agentFiles=true`（Magpie 已开启 agents 配置同步），
> `codex-settings` / `ompCompaction` / `ensure_pi_settings` 均跳过对应字段，nixos rebuild 不再覆盖；
> Magpie 未开启该同步或 `sync.json` 不存在时，继续使用本仓库的 80% 配置。

## 四、权限处理

（整个 `permissions` 对象为空时一并移除），避免历史白名单残留与 skip-permissions

`bypassPermissions` 下仍生效，allow/ask 不生效）：保护 `.env*` / `secrets/**` /
`~/.ssh/id_{rsa,ed25519,ecdsa,dsa}` / `~/.aws/credentials` / `~/.config/gh/hosts.yml` 以及 sops-nix 明文
密钥 `/run/secrets/**`、`/run/secrets-for-users/**`；拦截 `rm -rf /`、`rm -rf ~`、
`git push --force*`、`git push -f*`、`git reset --hard*`。钩子与已有 deny 条目合并
去重（不覆盖其他机器/S3 追加的规则）。deny 只约束对应工具，Bash 读取仍可绕过
（真正隔离需 sandbox）；settings 同时写入 `$schema`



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

## 六、状态行与终端标题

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
  触发）统一解析路径：优先 `agent-setup`，兼容其他 skill 目录中的同名脚本，多个残留目录
  时取最新 mtime 的脚本；脚本都不存在时保留已有 `statusLine` 不覆盖。因此 Magpie 自更新
  S3 同步有权覆盖本地 Library（`magpie s3 preview` 可预览）——改 skill 后注意同步方向。
- 验证：喂 stdin JSON 给 `statusline.js` / `statusline-both.js`，空对象与非法 JSON 均须返回一行
  且 `rc=0`（不得以 ` | ` 开头），`used_percentage:150` 钳制 100%，`prompt_cache.warm:false`
  显示 `cache:cold`。


Winc 标签名优先级：`手动名（state.json names）> 远端标签 > OSC 0/2 标题 > 进程名 > 终端`，
`/goal` 会话、AI 标题生成失败或恢复仅带 derived 名（如 `aisam-66`）的旧会话只会发
且无标题）、`UserPromptSubmit`（`/goal` 或已有 assistant 但无标题）时输出
`hookSpecificOutput.sessionTitle` = 会话元数据里的 `name`（缺失回退 `cwd` 名），自动写入


  在 lane 区 18787 起停，不再有常驻 8787；`bili-proxy.service` 已从 systemd 单元移除。
  数据），不再写 `BILI_NATIVE_ATTACH_POLICY`；`magpie.service` 也注入同一
  默认 sessions 目录。`hookProjector` 不再改写 `ANTHROPIC_BASE_URL`
  （否则会把 hook 每次 re-pin 的 18787 地址改回旧的 8787）；managed block 由 bili 自身维护，
  `magpie-install-bili` 只提供代码包与 CLI 软链，不再自动安装/修复插件或写 library MCP，
  避免把用户在 Magpie 里关掉的开关重新打开。
  bili 代码包唯一来源是 pi 的 `npm:billion-context` 副本（`~/.local/share/pi/lib/node_modules/billion-context`）：
  `magpie-install-bili` 在副本缺失时用 `pi install npm:billion-context` 修复，并把全局路径
  更新由 pi 的包更新能力负责。`bili-guards` 同时幂等写入 `autoUpdate=false`，禁止 bili 自身后台
  更新与 pi 的包管理冲突。`biliDaemon` 本身不改随 S3 同步的
  `~/.config/billion-context/billion-context.json`，仅由 `bili-guards` 收敛压缩守卫字段与 `autoUpdate`。
- Codex 保留固定隔离代理：`systemd.user.services.bili-proxy-codex` 由
  `modules/home/programs/magpie.nix` 的 `biliDaemon 8788 codex` 包装脚本常驻
  `node ~/.local/lib/node_modules/billion-context/dist/index.js start --host 127.0.0.1
  --port 8788`（`Restart=always`），使用独立
  `BILI_SESSIONS_DIR=~/.local/share/billion-context/sessions-codex`。bili 官方要求每个
  `index.db` 只保留一个长期写入者；此前与默认目录共用时启动扫描大库会触发
  split-brain/`verifyDrift`（实测 RSS 约 2.4 GiB）。`ConditionPathExists` 等
  `magpie-install` 装好 bili 后才启动，`magpie-install` 末尾与 HM 激活也会
  `systemctl --user start bili-proxy-codex.service`；HM 激活末尾的
  `bili-proxy.service` 软链。启动前若目标端口被会话级代理占用，包装脚本用 TCP 连接探测端口
  是否仍被监听，等待其随会话退出再接管 —— **不能杀**，否则会断活跃会话的模型流量；不用
  `/__bili/health` 是因为负载高时健康接口可能超过 1s 不响应，误判会触发 `EADDRINUSE` 重启循环。
- Codex 也走独立 bili：`hookProjector` 的 `normalize_codex_config()` 在 bili 已安装时把
  `openai_base_url` 与 `[model_providers.magpie].base_url` 的 `http://127.0.0.1:3425/...`
  幂等改写为 `http://127.0.0.1:8788/bili/http://127.0.0.1:3425/...`（`hookWatch` 监听
  `~/.codex/config.toml`，`magpie codex` 重写回直连后自动收敛），使 Codex 流量经
  `bili-proxy-codex`（8788）的窗口对齐/上下文压缩（bili 日志出现
  `[codex-responses-ws]`、`[codex] effective window clamped`）。

## 八、同步与投影边界（2026-12-19）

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
之后统一 `hookProjector` 收尾。
  `magpie s3 preview` 仍显示 `settings: the same on both`）。

