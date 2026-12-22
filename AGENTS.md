# AGENTS.md

本文件是编码 agent 的工作区指令源。

## 概述

基于 **NixOS 26.05 Flakes** 的个人单主机桌面配置。合成器 **[Niri](https://github.com/YaLTeR/niri)**（可滚动平铺 Wayland compositor）+ **[Noctalia Shell](https://github.com/noctalia-dev/noctalia-shell)**（面板/通知/启动器/锁屏，替代 waybar/mako/awww）。btrfs 四子卷（`@nix`/`@persist`/`@root`/`@swap`）+ `@persist` 下嵌套 `.snapshots`（snapper 快照存储，以 `/.snapshots` 结尾命名以兼容 btrfs-assistant 的目标推断，见 `modules/nixos/btrfs-assistant.nix`），另常驻挂载 FS 顶层 `subvolid=5` 至 `/mnt/btrfs-root`；分区由 disko 声明式管理（`hosts/default/disks.nix`，`install.sh` 调用执行）。

## 核心命令

```bash
./build.sh                                    # 构建并 switch（先 scripts/adapt-hardware.sh 硬件适配再 switch）
nixos-rebuild build --flake .#nixos           # 仅构建验证
nix flake update [nixpkgs]                    # 更新 flake inputs（代理 7890 会截断大 tarball，GitHub 直连更稳）
sudo ./scripts/install.sh --disk /dev/sda     # 全新安装（Live ISO）
```

**不需要单独运行 `home-manager switch`** —— Home Manager 通过 NixOS 模块（`inputs.home-manager.nixosModules.home-manager`）集成，`nixos-rebuild switch` 同时应用用户配置。

## 架构

```
flake.nix                          # 入口: hostName/hostDir → nixosConfigurations.<hostName>
├── hosts/default/
│   ├── configuration.nix           # 主机定义: 导入所有子系统模块
│   ├── disks.nix                   # 声明式分区布局 (disko)
│   └── hardware-configuration.nix  # 硬件扫描结果: initrd/kernel 模块（adapt-hardware.sh 生成）
├── modules/nixos/                  # 系统级模块（default.nix 导入全部）
├── modules/home/                   # Home Manager 用户级模块（default.nix → niri + 各 program）
├── secrets/
│   ├── secrets.template.yaml       # 明文模板（分发用）
│   └── secrets.yaml                # sops 加密密文（可入库）
├── scripts/
│   ├── install.sh                  # 全新安装（disko + nixos-install）
│   └── adapt-hardware.sh           # 硬件适配：检测→重写硬件配置/swapfile/resume_offset（构建后还原）
├── doc/                            # 方案文档（ai-coding.md / fix-history.md / wework.md）
├── build.sh                        # 统一入口：Live→install.sh，已装→适配+switch
└── .sops.yaml                      # SOPS 加密规则（age 公钥）
```

**关键设计决策：**

- **纯 Wayland**：`services.xserver.enable = false`，所有 GUI 程序必须原生支持 Wayland。
- **disko 声明式文件系统**：`nix run github:nix-community/disko -- --mode zap_create_mount` 一步完成分区/格式化/子卷/swapfile/挂载；配置在 `hosts/default/disks.nix`（`inputs.disko.nixosModules.disko` 注入 `fileSystems`/`swapDevices`）。`hardware-configuration.nix` 只含 initrd/kernel 模块；CPU 微码固定双开于 `modules/nixos/hardware.nix`。
- **分区按 LABEL 寻址**：ESP `-n ESP`、btrfs 根 `-L nixos`（`disks.nix` `extraArgs`），跨重装稳定。
- **休眠**：内核只认 cmdline `resume_offset=`（恢复早于 initrd）+ `by-label/nixos`。`hibernate-now`（sudoers 免密）每次休眠前探测 `btrfs inspect-internal map-swapfile` 写 `/sys/power/resume_offset`，再直写 `/sys/power/state`（systemd 260 + 内核 6.18 下 `CanHibernate` 恒 "na"，`systemctl hibernate` 被 logind 拒）。`adapt-hardware.sh` 构建前探测并注入 `boot.nix`，构建后还原；探测失败保留仓库回退值，`hibernate-now` 发现不符会告警（仍休眠）。
- **greetd + tuigreet**：无显示管理器。tuigreet 直接跑 tty（`--remember`、`--cmd niri-session`）；`greeter` 用户需手动创建（NixOS 模块不自动建）；`StartLimitBurst=20` + `KillMode=mixed` 防崩溃重启黑屏。
- **zramSwap 50% + btrfs swapfile**：swapfile 与内存等大（`disks.nix` `swap.swapfile.size` 上取整；低内存安装期放宽至 8G）。rebuild 检测漂移：内存变大 → 自动重建；内存变小 → 磁盘 swap 用量为 0 时收缩，有内容仅提示。重建/收缩在本轮硬件适配前，resume_offset 随适配探测同步。
- **`boot.initrd.systemd.enable = true`**；**Wi-Fi 内核模块在 initrd 预加载**（保证 NetworkManager 启动早期可管无线）；**NetworkManager 统一管理网络**，不用已废弃的 `networking.wireless.*`。
- **Snapper 仅保护 `@persist`**（不含 `@swap`）：12 小时 + 7 天 + 4 周 + 6 月。
- **impermanence**：`modules/home/persist.nix` 用 `home.persistence."/persist".directories`（自动拼 `/persist/home/<mainUser>/<dir>`），boot 期 root bind mount，对应用透明、早于登录生效；`modules/nixos/persist.nix` 保留 `/var/lib/nixos` 持久化与 docker 目录预建，并 mkForce `/` 与 `/persist` 的 `neededForBoot = true`（fstab `x-initrd.mount`）。
- **Winc 配置**：Linux 读 `~/.config/winc/config.json`；`modules/home/programs/vscode.nix` 的 `home.activation.winc-settings` 与现有 JSON 深度合并原子写入（不能用只读软链，Winc 运行时会写回）。
- **`.gitignore` 白名单**：`*` 拒绝一切，`!` 逐条放行 `.nix`/`.kdl`/`.sh`/`.lock`/`.md`/`*.yaml` 等；新增文件类型需显式放行。
- **sops-nix + SSH host key**（见下）。
- **`mainUser` / `hostName` 参数化**：`options.mainUser`（`modules/nixos/main-user.nix`，默认 `user`）是唯一用户名硬编码点（NixOS 层引用 `config.mainUser`，HM 层经 `extraSpecialArgs` 传入）；`flake.nix` 的 `let hostName = "nixos"` 与 `hostDir = "default"` 解耦，用户名/主机名可在 `hosts/<hostDir>/local.nix` 覆盖。install.sh 从 flake.nix 读取主机名/主机目录。

## 实验性功能

| 项目 | 说明 |
|------|------|
| `nix.settings.experimental-features = ["nix-command" "flakes"]` | Flakes 仍标记实验性 |
| `boot.initrd.systemd.enable = true` | systemd initrd 可能与部分硬件/内核模块有兼容问题 |
| Niri compositor | 活跃开发中，配置格式（kdl）可能变化 |
| Noctalia Shell | 第三方项目（v5），迭代快速 |
| `debug.honor-xdg-activation-with-invalid-serial` | config.kdl 调试标志，解决特定窗口激活问题 |
| `sops-nix` | 秘密管理（SSH host key 派生密钥解密） |
| `impermanence`（master） | 无 release tag 跟 master；当前为 2024 重构后 API（HM 模块经 `home-manager.sharedModules` 注入，目录一律 bind mount） |

## 秘密管理 (sops-nix)

**机制**：所有敏感信息经 [sops-nix](https://github.com/Mic92/sops-nix) 管理。加密密钥是 **SSH 主机密钥**：`/etc/ssh/ssh_host_ed25519_key` 经 `ssh-to-age` 转成 age 公钥登记在 `.sops.yaml`（sops 原生支持 SSH ed25519）。部署时 sops-nix 自动用 host key 派生密钥解密到 `/run/secrets/`（tmpfs），无需单独 age 密钥对。`secrets/secrets.template.yaml` 是明文模板；`secrets/secrets.yaml` 为 sops 密文，可安全 commit/push（**绝不**提交明文）。模块 `modules/nixos/secrets.nix` 声明 `sops.secrets.<name>` 的权限与目标路径。

### 初始化 / 编辑 / 添加 secret

```bash
# 1. 登记 host key 公钥 → 加入 .sops.yaml 的 age 列表
nix shell nixpkgs#ssh-to-age -c ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub
# 2. 从模板创建并加密
cp secrets/secrets.template.yaml secrets/secrets.yaml
nix shell nixpkgs#sops -c sops -e -i secrets/secrets.yaml
# 3. 编辑（sops CLI 需派生 age 私钥；部署/启动自动解密不需要）
nix shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#nano -c sh -c '
  export EDITOR=nano
  ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key > /tmp/age-priv.txt
  chmod 600 /tmp/age-priv.txt
  SOPS_AGE_KEY_FILE=/tmp/age-priv.txt sops secrets/secrets.yaml
  rm -f /tmp/age-priv.txt
'
```

添加新 secret 同样用编辑命令；只 commit sops 写回的密文。若 `nix shell nixpkgs#sops` 卡在 flake 解析，先 `nix build nixpkgs#sops` 直接调用 store 里的 sops。

### Live CD 全新安装

- **场景 A（重装同机/换盘，已有旧 host key）**：备份旧 `/etc/ssh/ssh_host_ed25519_key{,.pub}`，恢复到 Live CD `/etc/ssh/`，再 `sudo ./scripts/install.sh --disk /dev/sda`。install.sh 在 `nixos-install` 前把该 key 固化到 `/mnt/etc/ssh/`（首启 sshd 复用），安装期即可解密 secrets。
- **场景 B（全新安装/无 host key）**：直接 `install.sh`，安装期 sops 解密失败属预期；首次启动生成新 host key 后按「初始化」注册公钥、加密 secrets，再 `./build.sh`。

### 换主机 / host key 变化 / 密钥泄露

1. 新主机：`ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub` → 加入 `.sops.yaml`。
2. 旧设备用派生密钥重新加密：`SOPS_AGE_KEY_FILE=... sops updatekeys secrets/secrets.yaml` → commit+push → 新设备 `./build.sh`。
3. 建议 `.sops.yaml` 保留备用 recipient。
4. **`.sops.yaml` 红线**：`age` 必须是逗号分隔 string（多 recipient 用 `>-` 折叠），写 YAML list 报 `cannot unmarshal !!seq into string`，sops CLI 加载失败连解密一起失败。sops-install-secrets 读 manifest 不读 `.sops.yaml`；CLI 从密文目录向上找 config（在无该文件的目录如 `/tmp` 跑可绕开损坏 config）。

### GitHub token 失效（401）

症状：`nix flake update` 报 HTTP 401/403、`gh` 失效（tarball 直链匿名不受影响）。根因：`nix.nix` 的 `netrc-file = /run/secrets/github-netrc`（systemd `github-netrc` 由 `github-username`/`github-token` 生成三条目 api.github.com / github.com / codeload.github.com）；同一 token 经 `sops.templates."gh-hosts.yml"` 渲染成 `~/.config/gh/hosts.yml`。

- 诊断：`curl -H "Authorization: Bearer <token>" https://api.github.com/user` 401 即过期；`NIX_CONFIG='netrc-file = /dev/null' nix flake update noctalia` 验证根因（还原 `git checkout flake.lock`）。
- 轮换：生成 **classic** PAT（前缀 `ghp_`；fine-grained `github_pat_` 对他人仓库无写权限，提 issue/PR 会 403，且 GitHub 页面默认是 fine-grained 入口），勾 `public_repo` + `read:org` + `gist`；`sops set secrets/secrets.yaml "[\"github-token\"]" "\"ghp_XXX\""`（需 `SOPS_AGE_KEY_FILE`，value 为 JSON 字符串）→ commit+push → `./build.sh`。
- 坑：`sops --extract` 无 TTY 会挂起，用整文件 `sops -d`；远程 fish `$?` 是 `$status`；`ssh` 断连不影响已启动的 `nixos-rebuild`。

### 当前管理的 secrets

| Secret 名 | 用途 | 引用位置 |
|-----------|------|---------|
| `github-username` / `github-token` | GitHub 用户名与 PAT（systemd `github-netrc` → nix netrc；另渲染 gh `hosts.yml`） | `modules/nixos/secrets.nix` |
| `git-user-name` / `git-user-email` | git 提交署名与邮箱（激活写入 `~/.config/git/identity`） | `modules/home/programs/git.nix` |
| `ssh-id-ed25519` / `ssh-id-ed25519-pub` | SSH 用户私钥/公钥（激活再生 `~/.ssh/id_ed25519*`，权威源） | `modules/home/programs/ssh.nix` |
| `main-user-password` | 用户密码明文（激活派生 yescrypt 哈希到 `/etc/shadow`；另作 mihomo API secret） | `modules/nixos/users.nix`; `modules/nixos/mihomo.nix` |
| `magpie-s3-access-key-id` / `magpie-s3-secret-access-key` / `magpie-s3-bucket` / `magpie-s3-endpoint` / `magpie-sync-passphrase` | Magpie S3（Cloudflare R2）凭据与同步口令 | `modules/home/programs/magpie.nix` → `magpie-install.service` |
| `mihomo-subscription-url` | mihomo 订阅 URL 列表（YAML 块标量每行一条，生成多个 proxy-provider） | `modules/nixos/mihomo.nix` |

## 安装 / 接管 / 日常改动

### 已有 NixOS 系统接管分发模板

0. 编辑 `hosts/default/local.nix`（非机密，已入库）覆盖默认值，如 `{ lib, ... }: { hostName = "wbb"; mainUser = lib.mkForce "alice"; }`（或直接改 `hosts/default/configuration.nix` 的 `mainUser`）。
1. 主机名（可选）：改 `flake.nix` 的 `let hostName`；`hostDir` 独立，无需改目录名。
2. 硬件配置：`nixos-generate-config --root /` → `cp` 到 `hosts/default/hardware-configuration.nix`。
3. 初始化 secrets：`cp secrets/secrets.template.yaml secrets/secrets.yaml` → 填 `main-user-password`/`github-username`/`github-token` → `sops -e -i`。
4. `sudo nixos-rebuild build --flake .#<hostName>` 验证 → `switch`。

**密码**：`users.nix` 用 `hashedPasswordFile` + `users.mutableUsers = false`；secrets 存**明文**，激活脚本 `main-user-password-hash`（`setupSecretsForUsers` 之后、`users` 段之前）用 `mkpasswd -m yescrypt --stdin` 派生哈希到 `/run/main-user-password-hash`，每次 rebuild 强制应用（手动 `passwd` 会被覆盖）。**不要**改回 `passwordFile`：nixpkgs 26.05 起它是 `hashedPasswordFile` 的废弃别名，喂明文会原样落 `/etc/shadow` 且锁死登录。

### 修改配置 / 添加新主机

- 改对应 `.nix` 模块（用户级程序在 `modules/home/programs/<name>.nix`）→ `./build.sh`。
- 新主机：新建 `hosts/<hostname>/{configuration.nix,disks.nix}`（`hardware-configuration.nix` 由 `adapt-hardware.sh` 生成）→ 改 `flake.nix` 的 `hostName` → 复用 `modules/`。

### install.sh 约束 / hardware-configuration.nix

- 必须 root；必须是 git 仓库（会修 `.git/index` 属主）；内存 < 7.5G (7680M) 时自动建临时 zram swap 防 OOM。
- 构建期硬件适配：`install.sh` 与 `build.sh` 前都跑 `scripts/adapt-hardware.sh`（检测硬件 → 重写 `hardware-configuration.nix` 模块/hostPlatform + `disks.nix` swapfile 大小 + `modules/nixos/boot.nix` 的 `resume_offset`），构建后 `restore_adapt` 还原（适配是构建期临时状态，系统已固化；仓库保持分发模板语义，换硬件/加内存后 rebuild 自动适配）。`hardware-configuration.nix` 即由此生成；CPU 微码固定双开于 `modules/nixos/hardware.nix`。
- 分区/格式化/子卷/swapfile 全由 disko（`hosts/default/disks.nix`）完成，非手写脚本。
- 安装完成后把 Live CD 上的仓库复制到 `/persist/home/<mainUser>/code/nixos-config`（含 `.git`，属主 mainUser）；目标已存在则跳过不覆盖。
- root 无密码（`--no-root-password`），登录凭据仅由 mainUser 管理。
- 可选 `GITHUB_TOKEN`：`sudo env GITHUB_TOKEN=... ./scripts/install.sh` 注入 `NIX_CONFIG access-tokens`；未显式传入且 Live CD 有旧 host key + `secrets/secrets.yaml` 时自动派生 age 私钥解密 `github-token`（整文件 `sops -d` + sed 提取，规避 `--extract` 挂起），失败静默匿名。

## 脚本安装工具（magpie / claude / codex / bili / context-mode）

**不走 Nix 打包**（自带自更新），由用户级服务装到 `~/.local/bin`（fish `fish_add_path ~/.local/bin` 纳入 PATH）。

| 工具 | 安装方式 | 用途 |
|------|---------|------|
| magpie | `curl -fsSL https://usemagpie.ai/install.sh \| sh -s -- --tui` | 统一模型网关/路由（CLI + Web UI `127.0.0.1:3430`） |
| claude | 缺失时 `magpie claude-code install --yes` | Claude Code CLI |
| codex | Magpie 内置的 `https://chatgpt.com/codex/install.sh` | OpenAI Codex CLI（`~/.codex/packages/standalone` + current 软链；无独立 `codex install` 命令） |
| bili (billion-context) | `npm install --prefix "$HOME/.local" billion-context` + 软链 `~/.local/bin/{bili,bili-proxy}` | 上下文压缩 proxy，常驻 `bili.service` |
| context-mode | npm 装到临时 prefix 再 `cp -a` 到 `~/.local/node_modules/context-mode`；Claude 插件 `claude plugin install context-mode@context-mode`，Codex 插件 `codex plugin marketplace add mksglu/context-mode` + `codex plugin add` | 大输出索引/搜索插件 + CLI |

**服务与固化：**

- `magpie-install.timer` → `magpie-install.service`（oneshot，20m 超时，`X-SwitchMethod=keep-old` 防 sd-switch 重启在跑任务导致 post-reload 超时）定时幂等补装（缺什么装什么），并执行 context-mode 日更、MCP `here` 收敛、S3 开关等；`claude-onboard.service` 创建/合并 `~/.claude.json`；`nvm-install.service` 初始化 nvm。linger 的 user manager 开机即拉起，无需登录；HM 激活（`home-manager-restart`）每次 switch 跨实例 restart 触发重跑。新装机/重装后一条 `nixos-rebuild switch` 即可复现。
- `magpie.service` 声明式托管：`ExecStart=%h/.local/bin/magpie serve --web=127.0.0.1:3430` + `EnvironmentFile=%h/.config/magpie/web.env`（`magpie-web-key` activation 生成 0600 长期 key，不入 Nix store）。**不用** `magpie daemon install` / `magpie daemon web on`（实体 unit 会覆盖 HM 管理的文件）。Web 只监听回环；远程访问 `ssh -L 3430:127.0.0.1:3430 wbb@10.65.4.83`，带 key URL 见 `journalctl --user -u magpie.service`。
- **Magpie 自动更新（不钉版本）**：`magpie.service` 不设 `DISABLE_AUTOUPDATER`；按 `~/.config/magpie/settings.json` 的 `updateEvery`（360 分钟）检查/下载并按 `autoRestart` 空闲切换（`magpie update` 默认等 in-flight ≤10 分钟，`--force` 立即重启）。`magpie-install` 每日兜底：`~/.local/state/magpie/self-update.stamp` 24h 节流，`magpie update check` 输出含 `is out` 才 `magpie update`。`claudeCodeNoDownload=true` 只拦 Claude Code 自动下载。
- **持久化**（`modules/home/persist.nix`）：`.local/bin`、`.local/share/claude`、`.config/magpie`、`.cache/magpie`、`.local/state/magpie`、`.local/share/magpie`、`.local/lib/node_modules/billion-context`、`.config/billion-context`、`.local/share/billion-context`、`.cache/billion-context`、`.local/node_modules/context-mode`、`.context-mode`、`.codex`（含登录态）、`.local/share/uv`。
- **超时 / 代理**：外层 curl ~60s；Codex 安装 `timeout 120`；magpie 二进制 ~100MB 用 300s 内层超时 + 20m unit 超时（曾因网络差无限挂起拖垮 rebuild）。服务探测 mihomo `127.0.0.1:7890`（1s 放弃），通则导出 `https_proxy/http_proxy`（Magpie 另传 `--proxy`）；无代理环境零影响。
- **context-mode 升级**：24h 节流（`~/.local/state/magpie/context-mode-update.stamp`）；Claude 插件升级前必须先 `claude plugin marketplace update context-mode`（否则 `plugin update` 看到的仍是旧清单）；npm 包装到临时 prefix 再 `cp -a`（persist bind 下 rename 报 EBUSY）；Codex 侧 `context-mode doctor --agents codex` 失败则 `context-mode setup --yes --agents codex` 重建信任。
- **bili 常驻服务**：`systemd.user.services.bili` 跑 `bili start --host 127.0.0.1 --port 18787`，Claude 与 Codex 共用；`biliDaemon` 包装脚本启动前轮询 `/__bili/health` 等被会话级代理占用的 18787 空出（**不能杀会话代理**，会断活跃会话流量）。Claude 以 `BILI_NATIVE_ATTACH_POLICY=global-fallback` 附着常驻守护（无守护仍自行派生）；Codex 的 `openai_base_url` / `[model_providers.magpie].base_url` 由 `hookProjector` 幂等改写为 `http://127.0.0.1:18787/bili/http://127.0.0.1:3425/...`。细节见 `doc/ai-coding.md` §十。
- **S3 跨平台 hooks**：Magpie Library 的 hooks 随 S3 同步，可能含 Windows `D:/.../billion-context` 路径；`magpie-hooks-project` / `magpie-hooks-watch` 只投影本机 `~/.claude/settings.json` 与 `~/.codex/hooks.json`，过滤 Windows bili hook 并去重，不改共享 `library.json`。Codex 只保留 RTK PreToolUse hook。
- 换机/清 persist 后工具由服务自动补装（全新时先装 Magpie，再按上表）。

## AI Coding 与 Magpie（要点）

完整方案见 **`doc/ai-coding.md`**（组件、调用链、权限、版本边界、团队工作流、验证与限制）。

- **路由组**：只保留两个公共组 `group/deepseek-flash` 与 `group/z.ai`；`/model` 菜单三行（Default + `modelPicker.options` 的 DeepSeek-Flash、z.ai）。`claudeModels` 脚本只投影本机 `~/.claude/settings.json`（`ANTHROPIC_DEFAULT_*`、`CLAUDE_CODE_MODEL_CAPABILITIES`、压缩 80 / 输出 128000、`modelPicker`；`ANTHROPIC_BASE_URL` 非空时保留 bili 链）。**不要**为档位建专用组，也不要把 Qoder 组写进 `modelPicker.options`。
- **S3 同步边界**：S3 双向同步（网关每 3 分钟）；本机脚本不删共享组，不改 `providers.json` / `settings.json` / `library.json` / `billion-context.json`。跨平台 MCP 用 `magpie library mcp here <name> ...`；不要用 `magpie library mcp set <name> env=...`。
- **状态行**：Claude `statusLine.command` 直指 `~/.config/magpie/library/skills/agent-statusbar/scripts/statusline-both.js`（不经 `~/.claude/skills` 的 skill-router，hash 目录会变，旧路径已失效会让状态行空白）；Codex 用内置 `[tui].status_line` 六项，无自定义 provider。改 skill 注意 S3 可覆盖 Library。
- **Agent Teams（claude-anyteam 0.8.4）**：lead 为 Claude Code；`codex-*`/`gemini-*`/`kimi-*` 前缀经 `CLAUDE_CODE_TEAMMATE_COMMAND`（store shim，`nix flake update` 后需重新 `./build.sh`）路由到外部 CLI（Codex 走 `codex app-server`）。Claude Code 2.1.353 起团队为会话隐式单团队（无 `TeamCreate`）。流程：`team-agent` 写 per-agent 模型/effort（0.8.4 缺文件静默用默认模型）→ `Agent(name="codex-…")` → `team-patch --all-external` → 收尾 `shutdown_request` + `team-prune-dead --yes`。`anyteamCompat` 幂等修补上游 issue #88（2.1.x 缺 `model`/`prompt`）。
- **权限**：`claude --dangerously-skip-permissions`（fish 别名），钩子删 `permissions.allow`，写 `permissions.deny` 安全网（`.env*`/`secrets/**`/私钥/`/run/secrets*`/`git push --force*` 等）。

## 敏感信息

所有敏感信息经 sops-nix + age 加密（见「秘密管理」）。GitHub token 由 `github-username`/`github-token` 生成 `/run/secrets/github-netrc` 与 `~/.config/gh/hosts.yml`（实体在 `/run/secrets/rendered/`，家目录是符号链接，明文不落 `/persist`）；用户密码明文存 `main-user-password`，激活时派生 yescrypt 哈希注入 `/etc/shadow`。换机器/密钥变化见「换主机 / host key 变化」。

## 参考

- `doc/ai-coding.md` —— AI Coding 方案（Magpie / Claude Code / Codex / bili / context-mode / 状态行细节）
- `doc/fix-history.md` —— 历史审查与修复记录（2026-08 起）
