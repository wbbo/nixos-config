# Repository Guidelines

## Project Overview

本仓库是个人单主机 **NixOS 26.11 Flakes** 桌面配置：Niri + Noctalia Shell，btrfs 子卷由 disko 声明式管理，家目录用 impermanence 持久化，secrets 用 sops-nix + SSH host key 加密，并集成 Magpie / Codex / pi 等非 Nix 打包的 AI Coding 工具。当前仓库为分发模板：`hostName` / `hostDir` 在 `flake.nix` 定义，本机实际用户与覆盖项在未跟踪的 `hosts/default/local.nix`（模板为 `local.nix.example`）。

## Architecture & Data Flow

- 入口链：`flake.nix` → `nixosConfigurations.nixos`（桌面）/`nixosConfigurations.nixos-headless`（默认无桌面）/`nixosConfigurations.nixos-minimal`（最小层）→ `hosts/default/configuration.nix`（导入 base + 可选桌面模块）→ `modules/nixos/default.nix`（`desktop` specialArg 裁剪桌面模块）+ Home Manager（`modules/home/default.nix` 按 `desktop` 裁剪 Niri/Noctalia 等, 三层 profile 为 minimal < headless < desktop）。
- `flake.nix` 通过 `specialArgs = { inherit inputs; hostName; }` 传参；HM 通过 `extraSpecialArgs = { inherit (inputs) noctalia; mainUser = config.mainUser; }` 获取用户与 `noctaliaPkg`（`_module.args`）。用户/主机名统一走 `config.mainUser` 与 `hostName`，禁止硬编码。
- `hosts/default/local.nix.example` 可选：复制为 `hosts/default/local.nix`（已 gitignore）后填本机 `mainUser`、`hostName`、`dataDisk.dirs`、可选 NVIDIA、机器专属激活钩子。
- 模块导入顺序敏感：impermanence **必须在 home-manager NixOS 模块之后**；HM 激活钩子（`lib.hm.dag.entryAfter`）决定配置投影时机。
- 持久化：disko（`hosts/default/disks.nix`）建 `@root` / `@nix` / `@persist` / `@swap` 与嵌套 `@persist/.snapshots`；系统级 `modules/nixos/boot/persist.nix` + 用户级 `modules/home/persist.nix` 显式列出持久化目录（`hideMounts = true`）。额外数据盘不写入 `disks.nix`（安装会把它一起格式化）：`modules/nixos/boot/data-disk.nix` 自动挂载 `LABEL=data*` 到 `/persist/extra/<LABEL>`；`dataDisk.dirs` 将家目录 bind 到数据盘（该目录不再受 snapper 快照保护）。
- Secrets：`modules/nixos/security/secrets.nix` 用 SSH host key 解密 `secrets/secrets.yaml` 到 `/run/secrets/*`；消费方包括 `github-netrc`、作者化执行部署、mihomo、magpie S3 等。`secrets/secrets.template.yaml` 是明文模板，`secrets.yaml` 必须保持 sops 密文。
- 工具安装链：`build.sh` / `magpie-install.service` 只做异步调度（缺失检查 + `--no-block`），`magpie-install-{magpie,codex,pi,...}.service` 将官方安装器或 npm 包装到 `~/.local/bin`（或 `~/.local/share/*`）；HM 激活钩子 `triggerToolInstallers` 在 `reloadSystemd` 之后触发，timer 定期重试。相关工具数据已列入持久化清单。

## Key Directories

- `flake.nix` — 入口：`hostName`/`hostDir`、desktop/headless/minimal 三个配置（`profile` specialArg 分层）。
- `hosts/default/` — 主机配置：`configuration.nix`（导入全部模块）、`disks.nix`（disko 布局）、`hardware-configuration.nix`（安装时由 `adapt-hardware.sh` 生成，之后静态使用）、`local.nix.example`（本机定制模板；`local.nix` 未跟踪）、`vmware.nix`/`qemu.nix`（可选 VM guest 模块，由 local.nix 按需 import）、`mihomo-local-patch.sh`（local.nix 可选引用的本机 mihomo 规则补丁）。
- `modules/nixos/` — 系统级模块，由 `default.nix` 统一导入，按域分七个子目录：`base/`（基础系统）、`boot/`（引导/快照/持久化/数据盘）、`hardware/`（硬件与外设）、`net/`（网络与代理）、`desktop/`（桌面 profile 专属）、`security/`（secrets）、`vm/`（容器与虚拟化）（如 `modules/nixos/net/networking.nix`）。
- `modules/home/` — Home Manager 模块；桌面/应用配置位于 `programs/<name>.nix`（如 `modules/home/programs/git.nix`），`persist.nix` 是用户级持久化清单。
- `scripts/` — `install.sh`（Live ISO 全新安装；默认 headless，`--desktop` 首装桌面，`--minimal` 最小层；由 build.sh 在 Live 环境自动调用）、`restore-install.sh`（同身份恢复安装，由 build.sh 带 `--backup-key` 时调用）、`adapt-hardware.sh`（安装生成硬件配置；构建期只适配 swap/resume）、`common.sh`（共享函数）、`vt-cjk.sh`（VT 控制台 CJK 字体终端 fbterm，配合安装输出的双语机制）。
- `patches/` — 上游补丁（如 `spice-gtk-wayland-mouse.patch`），经 overlay/`overrideAttrs` 应用。
- `secrets/` — `secrets.template.yaml` 明文模板与 `secrets.yaml`（sops 密文）。
- `doc/` — 方案与记录：`ai-coding.md`（Magpie/AI 工具链）、`fix-history.md`（根因与修复记录）、`wework.md`（微信/Wine 适配）。
- `mihomo/` — 代理配置与规则集（部分为上游产物，不要随手改）。

## Development Commands

```bash
./build.sh                              # 日常改配置用这个（默认 headless, 桌面加 --desktop）：先做 swap/resume 适配（构建后由 trap 还原），再 nixos-rebuild switch
./build.sh -d /dev/sda [--desktop|--minimal]  # Live ISO 全新安装（唯一安装入口；默认 headless, --desktop/--minimal 显式指定, 清空目标盘；已装系统传参给 nixos-rebuild）
./build.sh -d /dev/sda --backup-key <文件> [--desktop]  # Live ISO 同身份恢复安装（继承旧 host key/local.nix，转 restore-install.sh）
nixos-rebuild build --flake .#nixos     # 只构建不切换，用于验证
nix flake update [input]                # 更新全部或单个 flake input
# 首启后切桌面: cd ~/code/nixos-config && ./build.sh --desktop
bash -n scripts/*.sh                    # 修改 shell 脚本后的语法校验
git diff --check                        # 提交前空白/冲突检查
systemctl --user --failed && journalctl --user -u <unit>  # 切换后检查用户单元
```

无需单独执行 `home-manager switch`：HM 已通过 NixOS 模块集成；`build.sh` 负责构建期 swap/resume 适配的备份与还原，`hardware-configuration.nix` 保持安装时生成的静态内容。

注意：`hosts/default/local.nix` 未跟踪（gitignore）。`build.sh` / `install.sh` 用 `path:` 引用仓库，会纳入它；裸 `nixos-rebuild --flake .#…` 与 `nix eval .#…` 走 Git 树快照会**忽略**未跟踪的 `local.nix`（`mainUser` 回落 `user` 等默认值）。手工求值排查请用 `nix eval "path:$PWD#…"` 对齐构建语义。

## Code Conventions & Common Patterns

- **Nix**：2 空格缩进；注释与文档用简体中文，复杂逻辑写清「为什么」（含日期与实测证据）。文件名与用途一致（`modules/home/programs/git.nix`、`modules/nixos/net/networking.nix`）；文件/单元用 kebab-case（`magpie-install-codex.service`），选项用 camelCase（`mainUser`、`dataDisk`、`mihomo-ui`），程序模块为 `modules/home/programs/<tool>.nix`。
- **参数与选项**：模块参数常写 `{ config, lib, pkgs, ... }`；自定义选项放 `options`，配置放 `config = { ... }`。覆盖优先级：普通字面量 > `lib.mkDefault`；本机覆盖集中在 `local.nix` 用 `lib.mkForce`。
- **服务/脚本**：`pkgs.writeShellApplication` 优先（配 `runtimeInputs`）；嵌入 Nix 的 `writeShellScript` 无自动 PATH，依赖命令必须写成 Nix store 绝对路径（`${pkgs.*}/bin/...`），注意 `''${VAR}` 转义。脚本遵循 `set -euo pipefail`，可复用 `scripts/common.sh` 的 `info/warn/die`。
- **激活钩子**：`lib.hm.dag.entryAfter [ "writeBoundary" | "linkGeneration" | "reloadSystemd" ]`；涉及运行时生成文件用幂等 seed + 自愈/原子写（mktemp + rename），不要无条件覆盖或用 `cp` 把 store 文件复制进 `$HOME`（实体文件 clobber 雷区，`build.sh` 有 `preflight_hm_clobber` 预检）。
- **文件管理**：`xdg.configFile.<path>.source` 管理声明式文件；应用会重写且 HM 易冲突的文件用激活钩子或 `force = true`（`niri/config.kdl`、`fcitx5/*`、`firefox` 搜索等）。
- **持久化/数据盘**：新增家目录持久化写入 `modules/home/persist.nix`；用 `dataDisk.dirs` 迁移时必须同时保留 `persist.nix` 条目；`hideMounts = true` 的 gvfs 隐藏仅对新挂载生效，改动需重启。
- **不可变约定**：不要改 `system.stateVersion = "26.05"` 与 HM `home.stateVersion = "26.05"`；不要手改 `hosts/default/hardware-configuration.nix`（安装时由 `scripts/adapt-hardware.sh` 生成，日常 build 不再重写）；不要把额外数据盘写进 `disks.nix`；NVIDIA 的 `hardware.nvidia.package` 与 `open` 成对覆盖。
- **隐藏约束**：sops 禁止提交明文 secret；`systemd` 异步安装单元用 `X-SwitchMethod = "keep-old"` 且不挂 `default.target`，避免触发 `sd-switch` 超时；`session-lang` 刻意不加 `RemainAfterExit`；`mihomo/` 与上游规则集改动前先确认是否生成物。
- **Shell**：Shell 脚本使用 `set -euo pipefail`，依赖命令写成 Nix store 绝对路径；改动 `*.sh` 后运行 `bash -n` 校验语法。

## Important Files

- `flake.nix` — inputs/outputs、hostName/hostDir/system、disko 包导出。
- `hosts/default/configuration.nix` — 系统入口，disko/sops-nix/HM/impermanence 接线。
- `hosts/default/disks.nix` — GPT + btrfs 子卷布局，swapfile 模板（`DISK_DEVICE_PLACEHOLDER` 由安装器替换）。
- `hosts/default/hardware-configuration.nix` — 安装时生成、之后静态使用的硬件配置。
- `hosts/default/local.nix.example` — 本机定制模板；复制为未跟踪的 `hosts/default/local.nix` 后填 `dataDisk.dirs`、可选 NVIDIA、本地激活钩子。
- `modules/nixos/base/features.nix` — `features.audio.enable` 开关；桌面裁剪由 flake specialArg / `build.sh` profile 决定。
- `modules/nixos/desktop/desktop-packages.nix` — 桌面 profile 的图形/办公软件包。
- `modules/nixos/hardware/kmscon.nix` — headless 本地 TTY 的 kmscon + fontconfig 字体（desktop/minimal 不启用）。
- `modules/nixos/default.nix` / `modules/home/default.nix` — base 与桌面模块聚合入口（nixos 侧按域分子目录导入，`desktop/` 经 `lib.optionals desktop` 门控）。
- `modules/nixos/security/secrets.nix`、`modules/nixos/boot/persist.nix`、`modules/nixos/boot/data-disk.nix`、`modules/nixos/boot/snapper.nix` — 核心基础设施。
- `modules/home/persist.nix` — 用户级持久化唯一清单。
- `modules/nixos/net/mihomo-ruleset.nix` — mihomo 本地规则集（固定 upstream rev，activation 从 Nix store 复制）。
- `modules/home/programs/magpie.nix` — AI 工具异步安装/服务/S3 同步；不安装或写 Pi/Magpie 插件清单。
- `build.sh`、`scripts/install.sh`、`scripts/restore-install.sh`、`scripts/adapt-hardware.sh`、`scripts/common.sh` — 构建与安装链路；唯一用户入口是 `build.sh`，按环境分流到安装脚本。
- `README.md`、`doc/ai-coding.md`、`doc/fix-history.md`、`doc/wework.md` — 安装流程、工具链与历史踩坑；改相关模块前先读对应文档。

## Runtime/Tooling Preferences

- **运行时**：NixOS 26.11 + flakes（`nix-command`/`flakes` 已启用），系统 `x86_64-linux`；`nixpkgs`/`home-manager` 锁定 26.11；`noctalia` 刻意不跟随 nixpkgs（独立 pin，避免 quickshell/luau API 不兼容）；`impermanence` 使用自身 nixpkgs/HM 输入。
- **工具链**：无 nixfmt/lint/formatter 配置（仓库无独立 formatter/lint 配置）；shell 语法用 `bash -n`；补丁放 `patches/` 并经 `overrideAttrs`/overlay 应用。
- **非 Nix 工具**：Magpie / pi / rtk 由 `magpie-install.service` 补装（异步单元，详见 `doc/ai-coding.md`）到 `~/.local/bin` 等路径；bili/billion-context 与 context-mode 不由 NixOS/Home-Manager 安装或写清单，由 Pi 与 Magpie 各自按需安装；NixOS 只持久化 `~/.config/magpie`、`~/.pi` 等数据目录。`modules/nixos/base/services.nix` 提供 nix-ld + GTK3/WebKitGTK 库闭包供 Magpie 预编译二进制运行；Flatpak 管理 WeChat/OBS/Typora/Obsidian。
- **Magpie 端口**：网关 `127.0.0.1:3425`、Web UI `127.0.0.1:3430`（key 在 `~/.config/magpie/web.env`）；S3 同步是共享配置权威源，本机只做本地投影收敛。
- **Git**：`.gitignore` 采用白名单模式（`*` + `!*/` + 扩展名放行），新增文件类型必须显式用 `!` 放行；提交遵循下方 Commit & Pull Request 约定。

## Commit & Pull Request Guidelines

- 提交信息用中文，遵循 Conventional Commits：`<type>(<scope>): <subject>`，如 `feat(通用): 启用 Magpie Web UI`、`fix(通用): 收敛同步边界`；纯文档可用 `docs:`。
- 一个提交聚焦一个主题，正文说明动机与行为差异；禁止 force push、`git reset --hard`、提交无关改动。
- PR 需说明背景、改动点、验证命令与结果；关联 issue 时在正文或 footer 标注；界面/配置变更附截图或生效证据。

## Security & Configuration Tips

- 绝不提交明文 secret；`secrets/secrets.yaml` 必须保持 sops 密文，轮换与编辑流程见 `README.md`。
- `.gitignore` 采用白名单模式，新增文件类型需显式用 `!` 放行。
- 修改 `hosts/default/disks.nix` 会影响分区/swapfile 布局；`resume_offset` 等休眠参数由脚本自动注入与还原。
- 额外数据盘不写进 `disks.nix`（安装会把它一起格式化）：独立 btrfs 盘 `LABEL=data*` 由 `modules/nixos/boot/data-disk.nix` 自动挂到 `/persist/extra/<LABEL>`，新盘 `mkfs.btrfs -L data2` 即可动态接入；要迁家目录用 `dataDisk.dirs`（该目录不再受 snapper 快照保护）。
- Magpie / Codex 等非 Nix 打包工具由 `magpie-install.service` 补装，细节见 `doc/ai-coding.md`。

## Testing & QA

- **无自动化测试套件，但有 CI 评估**：项目没有单元测试/nixosTest；`.github/workflows/check.yaml` 在 push/PR 时跑 `nix flake check --no-build`（flake 求值）+ `bash -n scripts/*.sh`。本地验证以构建为主：
  1. 修改后跑 `nixos-rebuild build --flake .#nixos`（或 `./build.sh` 实机切换）；
  2. 改动 `*.sh` 跑 `bash -n`；
  3. 提交前跑 `git diff --check`；
  4. 系统/服务行为改动用 `./build.sh` 切换后检查 `systemctl --user --failed` 与 `journalctl --user -u <unit>`（必要时看 `systemctl --failed`、`/run/secrets/`）。
- **边界情况**：任何涉及 swap/resume 的改动要验证 `build.sh` 退出后 `hosts/default/disks.nix`、`modules/nixos/boot/boot.nix` 已还原（输出「硬件适配文件已还原」）；`hardware-configuration.nix` 不应在 build 中被修改。
- **快照/回滚**：Snapper 只保护 `/persist`；系统回滚用 NixOS generations（`sudo nixos-rebuild switch --rollback` 或 GRUB）；`dataDisk.dirs` 迁移的目录不受 snapper 保护。
- **实测优先**：没有确定性测试覆盖的 UI/服务改动，应在真实系统验证并记录证据（journal 日志、命令输出）；不要只靠静态推断。
- **禁手改**：不要手工修改 `hosts/default/hardware-configuration.nix`（安装时由 `scripts/adapt-hardware.sh` 生成；硬件变化时重新运行安装阶段或手工更新）。
