# Repository Guidelines

本仓库是个人单主机 **NixOS 26.11 Flakes** 桌面配置：Niri + Noctalia Shell，btrfs 子卷由 disko 声明式管理，secrets 用 sops-nix + SSH host key 加密，并集成 Magpie / Claude Code / Codex / omp 等 AI Coding 工具。

## Project Structure & Module Organization

- `flake.nix` — 入口：`hostName`/`hostDir` 与 `nixosConfigurations.nixos`。
- `hosts/default/` — 主机配置：`configuration.nix`（导入全部模块）、`disks.nix`（disko 布局）、`hardware-configuration.nix`（`adapt-hardware.sh` 生成并还原）、`local.nix`（本机非机密定制）。
- `modules/nixos/` — 系统级模块，由 `default.nix` 统一导入。
- `modules/home/` — Home Manager 模块；程序配置位于 `programs/<name>.nix`。
- `scripts/` — `install.sh`（Live ISO 安装）、`adapt-hardware.sh`（硬件适配）、`common.sh`；`patches/` 存放补丁。
- `secrets/` — `secrets.template.yaml` 明文模板与 `secrets.yaml`（sops 密文）。
- `doc/` — 方案与记录：`ai-coding.md`、`fix-history.md`、`wework.md`。

## Build, Test, and Development Commands

- `./build.sh` — 先做硬件适配（构建后由 `trap` 还原），再 `nixos-rebuild switch`；日常改配置用这个。
- `nixos-rebuild build --flake .#nixos` — 只构建不切换，用于验证。
- `nix flake update [input]` — 更新全部或单个 flake input。
- `sudo ./scripts/install.sh --disk /dev/sda` — Live ISO 全新安装（清空目标盘）。
- 无需单独执行 `home-manager switch`：HM 已通过 NixOS 模块集成。

## Coding Style & Naming Conventions

- Nix 使用 2 空格缩进；文件名与用途一致（`modules/home/programs/git.nix`、`modules/nixos/networking.nix`）。
- 注释与文档使用简体中文；用户名/主机名统一走 `config.mainUser` 与 `hostName`，禁止硬编码。
- Shell 脚本使用 `set -euo pipefail`，依赖命令写成 Nix store 绝对路径。
- 仓库无独立 formatter/lint 配置；改动 `*.sh` 后运行 `bash -n` 校验语法。

## Testing Guidelines

- 项目没有自动化测试套件，以构建验证为主：`nixos-rebuild build --flake .#nixos`；提交前运行 `git diff --check`。
- 涉及系统/服务的行为改动需 `./build.sh` 实机切换，并检查 `systemctl --user --failed` 与 `journalctl --user -u <unit>`。
- 不要手工修改 `hosts/default/hardware-configuration.nix`（由 `scripts/adapt-hardware.sh` 自动生成与还原）。

## Commit & Pull Request Guidelines

- 提交信息用中文，遵循 Conventional Commits：`<type>(<scope>): <subject>`，如 `feat(通用): 启用 Magpie Web UI`、`fix(通用): 收敛同步边界`；纯文档可用 `docs:`。
- 一个提交聚焦一个主题，正文说明动机与行为差异；禁止 force push、`git reset --hard`、提交无关改动。
- PR 需说明背景、改动点、验证命令与结果；关联 issue 时在正文或 footer 标注；界面/配置变更附截图或生效证据。

## Security & Configuration Tips

- 绝不提交明文 secret；`secrets/secrets.yaml` 必须保持 sops 密文，轮换与编辑流程见 `README.md`。
- `.gitignore` 采用白名单模式，新增文件类型需显式用 `!` 放行。
- 修改 `hosts/default/disks.nix` 会影响分区/swapfile 布局；`resume_offset` 等休眠参数由脚本自动注入与还原。
- 额外数据盘不写进 `disks.nix`（安装会把它一起格式化）：独立 btrfs 盘 `LABEL=data*` 由 `modules/nixos/data-disk.nix` 自动挂到 `/persist/extra/<LABEL>`，新盘 `mkfs.btrfs -L data2` 即可动态接入；要迁家目录用 `dataDisk.dirs`（该目录不再受 snapper 快照保护）。
- Magpie / Claude Code / Codex / omp / GitNexus 等非 Nix 打包工具由 `magpie-install.service` 补装，细节见 `doc/ai-coding.md`。
