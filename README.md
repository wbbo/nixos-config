# nixos-config

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

基于 **NixOS 26.11 Flakes** 的桌面配置（[Niri](https://github.com/YaLTeR/niri) + [Noctalia Shell](https://github.com/noctalia-dev/noctalia-shell)，btrfs 四子卷 + 嵌套 `.snapshots` 快照子卷由 [disko](https://github.com/nix-community/disko) 管理，secrets 用 [sops-nix](https://github.com/Mic92/sops-nix) + SSH host key 加密）。

按**两个场景**组织：安装与日常使用（场景一）/ 重装与更换设备（场景二）。用户名/主机名在未跟踪的 `hosts/default/local.nix` 定制（模板为 `local.nix.example`），secrets 在 `secrets/`。

> **这是完整的可分发 NixOS 桌面方案**：fork 到你的账户、填好 secrets，一条 `install.sh` 即可装出同款桌面。开始前先完成下方「准备工作」（约 10 分钟）。更多细节见 `AGENTS.md` 与 `doc/`。

---

## 准备工作（约 10 分钟）

**准备 1 · Fork 本仓库**

在 GitHub 仓库页面右上角点 **Fork**。后续定制都推送到**你的 fork**：secrets 用你的 host key 加密（只有你的机器能解密），`nix flake update` 改动的 `flake.lock` 也要推回你的 fork。

**准备 2 · 申请 GitHub token**

打开 [GitHub Tokens](https://github.com/settings/tokens)，两种类型二选一：

- **classic（推荐）**：**Generate new token (classic)** → 勾 `public_repo` + `read:org` + `gist`。除 nix 拉取外，`gh` CLI 也吃同一凭据（只勾 `public_repo` 时 gh 私有库 404 / org 403）；给他人仓库提 issue/PR 也只有 classic 能写。
- **fine-grained**：Repository access 选 *Public repositories (read-only)* → Contents: **Read-only**（只够读公开仓库；gh 访问私有库或写操作需显式勾仓库与权限）。

Note 填 `nixos`（随意）；Expiration 建议 `No expiration` 或 90 天（到期按「日常使用」轮换）。点 **Generate token** 后**立即复制**。

token 用在三处（一份凭据、填一次 secrets）：

| 场景 | 说明 |
|------|------|
| **安装时**（全新首装/重装） | 第 3 步填入 secrets 后，`install.sh` 自动解密使用；手动 `GITHUB_TOKEN` 仅作备用 |
| **装好后 · nix** | systemd 生成 netrc 三条目，`nix flake update` 认证（日常 rebuild 不依赖 token） |
| **装好后 · gh CLI** | sops 模板 `gh-hosts.yml` 渲染 `~/.config/gh/hosts.yml`，重装自动恢复，无需 `gh auth login` |

> **token 失效症状**：`nix flake update` 报 401/403，`gh` 命令一并 401（日常 rebuild 不受影响）。轮换：生成新 token → 编辑 `secrets/secrets.yaml` 的 `github-token` → commit + rebuild。

---

## 场景一：安装与日常使用（Live ISO → 装好后的维护）

> **适用**：新机或重装，从空盘安装 NixOS。**要求**：EFI 启动、建议内存 8G+（不足自动创建 zram）；**目标磁盘会被整盘清空**。U 盘启动 NixOS 26.11 Live ISO、联网并打开终端。
>
> **架构限制**：当前 `flake.nix` 的 `system` 固定为 `x86_64-linux`。`hardware-configuration.nix` 中的“ARM 自动适配”是历史说明，实际不会自动生成 aarch64 输出；ARM 需要自行增加 `nixosConfigurations` 和硬件配置，`adapt-hardware.sh` 会拒绝非 x86_64 平台。
>
> 安装脚本自动完成：disko 分区格式化 → 硬件适配（内核模块/hostPlatform/swapfile）→ token 自动解密 → host key 固化 → `nixos-install`。按下面 6 步走即可。
>
> **Docker**：主用户不加入 `docker` 组，避免获得等价 root 的权限；Docker 命令使用 `sudo docker ...`（如 `sudo docker ps`），`docker.socket` 仍会在首次连接时自动唤醒守护进程。

**第 1 步 · 克隆你的 fork**

```bash
git clone https://github.com/<你的GitHub用户名>/nixos-config.git ~/nixos-config
cd ~/nixos-config
```

> ✅ `ls` 能看到 `scripts/`、`hosts/`、`modules/` 等目录。clone 失败先排查网络。

**第 2 步 · 准备 host key（secrets 的解密凭据）**

- **重装/换盘（有备份）**——把备份的 key 写回 Live CD：
  ```bash
  sudo install -m600 <私钥文件路径> /etc/ssh/ssh_host_ed25519_key
  sudo install -m644 <公钥文件路径> /etc/ssh/ssh_host_ed25519_key.pub
  ```
- **全新首装（无备份）**——生成新 key：`sudo ssh-keygen -A`

> ✅ `sudo ls /etc/ssh/ssh_host_ed25519_key*` 能看到两个文件。重装**必须用旧 key**（secrets 用它加密）；全新首装用新 key，第 3 步用它加密 secrets。

**第 3 步 · 初始化 secrets（唯一的"动脑"步骤）**

3.1 公钥转 age 格式（输出一行 `age1...`，复制）：

```bash
nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#ssh-to-age \
  -c ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub
```

3.2 编辑 `.sops.yaml`，把 `age:` 里的**示例公钥替换为**刚才的 `age1...`（多设备用逗号分隔、换行书写，`>-` 折叠块）：

```yaml
creation_rules:
  - path_regex: secrets/secrets\.yaml$
    age: >-
      age12wxr8medgg97ala9r6wnsauast8v7x6l29jcvcgk6hrv7vfzzdsqhtrytf,
      age1xxxxx（新设备的 key）
```

> ⚠️ **格式红线**：`age:` 必须是**逗号分隔的 string**，**不能写成 YAML list**（`- key`）——sops 报 `cannot unmarshal !!seq into string` 拒载 config，**连解密一起失败**。

3.3 从模板创建 secrets 并逐项填值（保存自动加密；host key 私钥属 root 故用 sudo）：

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#vim -c sh -c '
    cp secrets/secrets.template.yaml secrets/secrets.yaml
    export SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key"
    sops --encrypt --in-place secrets/secrets.yaml
    EDITOR=vim sops secrets/secrets.yaml
  '
```

sops 打开 vim，按注释逐项填写后 `:wq` 保存：`main-user-password` 填登录密码**明文**（系统自动派生哈希）；`mihomo-api-secret` 填独立的随机 API 密钥；`github-username` / `github-token` 填准备 2 的凭据；其余按需。

> ✅ `cat secrets/secrets.yaml` 显示 `ENC[AES256_GCM,...]` 密文即成功。

**第 4 步 · 配置用户名 / 主机名 / mihomo WebUI**

```bash
[ -e hosts/default/local.nix ] || cp hosts/default/local.nix.example hosts/default/local.nix
${EDITOR:-vim} hosts/default/local.nix
# 修改 hostName / mainUser / mihomo-ui；local.nix 已被 .gitignore 忽略，不会提交个人配置
cat hosts/default/local.nix
```

**第 5 步 · 安装（约 10–30 分钟）**

```bash
sudo ./scripts/install.sh -d /dev/sda   # -d 换成目标磁盘，如 /dev/sdb；默认 headless
```

安装开始前会显示磁盘型号/序列号，并要求完整输入设备路径或 `YES` 确认；回车不再默认放行，也没有静默跳过开关。第 3 步填的 `github-token` 会自动解密用于安装期拉取，**无需手动传参**；仅当 token 为占位或想换号试网络时：`sudo env GITHUB_TOKEN=ghp_xxx ./scripts/install.sh -d /dev/sda`。硬件适配全自动。

默认安装 headless（无桌面）；需要首次安装即带桌面：

```bash
sudo ./scripts/install.sh -d /dev/sda --desktop
```

> 默认 `INSTALL_ENGINE=auto`：Live 环境内存 <32G、CPU <4 核或可写 store <24G 时自动使用 classic；满足资源时使用 disko-install。当前 16G 机器会自动落到 classic。
>
> 可显式指定：`INSTALL_ENGINE=classic` 或 `INSTALL_ENGINE=disko`。classic 使用 zram/tmpfs 调优、store 搬运和精确 `resume_offset` 注入；disko-install 首启后执行一次 `./build.sh` 修正休眠偏移。
>
> 不要在不了解资源影响时强制 `INSTALL_ENGINE=disko`；它会在 Live tmpfs store 中构建约 20G 系统闭包。

### 两阶段安装：默认无桌面，有桌面加参数

headless 使用 `nixosConfigurations.nixos-headless`（约 11.3G 闭包）；桌面配置 `nixosConfigurations.nixos` 约 20.3G。安装脚本会把 profile 写入目标仓库的 `.install-profile`，重启后 `./build.sh` 默认沿用 headless。

headless 本地 TTY 使用 **kmscon + Maple Mono NF CN** 渲染字体（支持 CJK/Nerd Font）；通过 SSH 使用时字体仍由本地终端决定。

headless 默认也加载 PipeWire/rtkit（pigma 播放需要）；纯服务器可在 `local.nix` 设置 `features.audio.enable = false`。

需要启用桌面时：

```bash
cd ~/code/nixos-config
./build.sh --desktop
```

之后如果想切回 headless：

```bash
./build.sh --headless
```

也可以直接使用 flake 配置：

```bash
sudo nixos-rebuild switch --flake .#nixos-headless
sudo nixos-rebuild switch --flake .#nixos
```

> 安装脚本会在清盘前预检 `mainUser` 和完整 `secrets.yaml`；host key 不匹配或关键字段未填写会直接中止，不会先清盘再失败。

> ✅ 末尾输出 `安装完成!` + `SSH host key 已固化到目标系统` 即成功。

**第 6 步 · 重启与首启验证**

```bash
reboot
```

拔 U 盘，用第 4 步的用户名 + 第 3 步的密码登录后检查：

```bash
systemctl --failed          # 期望无 failed 单元（个别网络类失败重试即可）
ls /run/secrets/            # 期望 github-token 等解密后的 secrets 都在
ls ~/code/nixos-config/     # 期望仓库已自动就位（install.sh 复制），无需 clone
```

---

### 日常使用（装好后）

> **90% 的操作就是一条命令**：改完任何配置后 `./build.sh`（swap/resume 自动适配 + 应用变更；hardware-configuration.nix 使用安装时生成的静态配置）。

**仓库**：install.sh 已自动就位 `~/code/nixos-config`（含 `.git`，可直接 pull/rebuild）；缺失时才 `git clone https://github.com/<你的GitHub用户名>/nixos-config.git ~/code/nixos-config`。

| 想做什么 | 怎么做 |
|------|------|
| 改 `.nix` / `local.nix` | `./build.sh` |
| 升级依赖（noctalia/nixpkgs 等） | `nix flake update` → `./build.sh` |
| 加了内存 / 换了硬件 | 加内存直接 `./build.sh`（swap/resume 自动适配）；换主板/网卡等需重新运行安装阶段生成 `hardware-configuration.nix`，或手工更新 |
| 改密码 / 换 GitHub token | 编辑 secrets（见下）→ `./build.sh` |
| 清理旧系统版本 | `sudo nix-collect-garbage -d/--delete-old` |

> ✅ `./build.sh` 结尾输出 `硬件适配文件已还原` 即成功（swap/resume 适配是构建期临时状态，完成后自动还原，仓库保持干净）。不需要单独 `home-manager switch`。

**编辑 secrets**：

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#ssh-to-age nixpkgs#sops nixpkgs#vim -c \
  sh -c 'export SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key"; EDITOR=vim sops secrets/secrets.yaml'
```

改 `main-user-password`（明文）、`mihomo-api-secret` 或 `github-token` 等字段 → `:wq`（自动加密）→ `./build.sh`。

> **GitHub token 失效**：`nix flake update` 401/403、`gh` 401 → 换新 token（[GitHub tokens](https://github.com/settings/tokens)，勾 `public_repo` + `read:org` + `gist`）→ 改 `github-token` 字段 → rebuild（gh 随激活钩子恢复）。

**出问题？一键回滚**：`sudo nixos-rebuild switch --rollback`（或重启在 GRUB 选旧 generation）。只回退系统配置，数据不受影响。

---

## 场景二：重装与更换设备

> **核心**：host key 是 secrets 的解密凭据——重装/换设备前**第一件事永远是备份它**；丢了它 = 全部 secret 需重新录入。

**第 1 步 · 备份 host key（必做）**

```bash
sudo cp -a /etc/ssh/ssh_host_ed25519_key /etc/ssh/ssh_host_ed25519_key.pub /备份位置/
```

> ✅ `ls /备份位置/` 能看到**私钥 + 公钥**两个文件，妥善保管（U 盘/密码管理器附件）。

### A · 同机重装 / 换盘（key 不变，最简单）

1. 备份 host key（上一步）
2. 启动 Live ISO，克隆你的 fork（场景一第 1 步）
3. 把备份的 key 写回 Live CD（`sudo install -m600/-m644 ... /etc/ssh/ssh_host_ed25519_key{,.pub}`，见场景一第 2 步）
4. 走场景一：第 2 步可跳过 → **第 3 步整体跳过**（`secrets.yaml` 已在仓库且旧 key 可解密）→ 第 4 步确认 `local.nix` → 第 5 步安装

> ✅ 安装日志 `sops-install-secrets: Imported ... age key` 指纹与 `.sops.yaml` 一致且无解密报错；首启后 host key 不变、secrets 可用。

### B · 换新电脑（新 key 接管 secrets）

1. 旧机备份 host key；新机 Live CD 跑 `sudo ssh-keygen -A` 生成新 key
2. 新机把新公钥转 age（场景一 3.1 的命令，复制 `age1...`）
3. 编辑 `.sops.yaml`：`age:` 折叠块**追加**新公钥（逗号分隔；旧的 key **保留**，重加密还需要它）
4. 在**旧设备**重加密 secrets：

   ```bash
   SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key" \
     nix --extra-experimental-features 'nix-command flakes' \
     shell nixpkgs#sops nixpkgs#ssh-to-age -c sops updatekeys secrets/secrets.yaml
   ```

5. 旧设备 `git add secrets/secrets.yaml && git commit && git push`
6. 新设备 `git pull` → 走场景一安装（第 3 步跳过）

> ✅ 新机安装日志 sops 解密成功；首启后 `ls /run/secrets/` 齐全。

### 钥匙丢了？（没备份就重装了）

全部 secrets 需重新录入（密码、mihomo 订阅 URL 等）：按场景一第 3 步重新生成并重加密一遍即可，`.nix` 配置不受影响。

> **建议**：`.sops.yaml` 的 `age:` 里保留一个**备用 recipient**（如另一台设备的 host key），避免单点丢失。

---

## 目录结构

```
nixos-config/
├── flake.nix                       # Flakes 入口（输出名固定 nixos，实际主机名/用户名在 local.nix）
├── scripts/
│   ├── install.sh                  # 全新安装脚本 (disko + nixos-install, 固化 host key)
│   └── adapt-hardware.sh           # 安装时生成硬件配置；日常只适配 swap/resume（构建后还原）
├── build.sh                        # 统一入口：Live CD→install.sh，已装→适配+switch
├── .sops.yaml                      # sops 规则 (host key 派生的 age 公钥)
├── hosts/default/
│   ├── configuration.nix           #   入口: 硬件 + 系统模块 + Home Manager
│   ├── local.nix.example           #   本机定制示例 (复制为 local.nix；local.nix 不入库)
│   ├── disks.nix                   #   disko 声明式分区布局
│   └── hardware-configuration.nix  #   由 adapt-hardware.sh 自动生成
├── modules/
│   ├── nixos/                      # 系统级模块 (main-user/networking/secrets/users/greetd/mihomo/flatpak 等)
│   └── home/                       # Home Manager 用户级模块 (niri + programs)
├── doc/                            # 方案文档 (ai-coding.md / fix-history.md / wework.md)
└── secrets/
    ├── secrets.template.yaml       # 明文模板 (分发用)
    └── secrets.yaml                # sops 加密 secrets (可安全提交)
```

---

## 文件系统设计

由 [disko](https://github.com/nix-community/disko) 声明式管理（`hosts/default/disks.nix`）：

- **EFI**: 1G FAT32
- **btrfs**（label `nixos`）
  - `@root` → `/`（compress=zstd:3, noatime）
  - `@nix` → `/nix`（compress=zstd:3, noatime）
  - `@persist` → `/persist`（Snapper 保护，compress=zstd:3, noatime；`.snapshots` 嵌套子卷作快照存储）
  - `@swap` → `/swap`（swapfile 大小按内存自适应，不压缩）
- 常驻挂载 FS 顶层（`subvolid=5`）至 `/mnt/btrfs-root`，供快照工具枚举子卷树。

`resume_offset` 由 `scripts/adapt-hardware.sh` 构建前探测并注入 `boot.nix`（构建后还原），`hibernate-now` 每次休眠前也会动态探测；换盘/换内存后 rebuild 自动跟随。swapfile 大小同样由适配脚本按内存重写为与内存等大（上取整）。仓库默认值为 16G，直接 `disko` 或绕过 `build.sh` 的 `nixos-rebuild` 不会自动重建 swapfile；`hibernate-now` 会在交换空间小于内存时直接拒绝休眠并提示运行 `./build.sh`。

**额外数据盘**不写进 `disks.nix`（安装时会被一并格式化），由 `modules/nixos/data-disk.nix` 管理：独立 btrfs 盘按 `LABEL=data*` 寻址，启动时自动挂到 `/persist/extra/<LABEL>`（无盘零等待跳过）；新增盘 `mkfs.btrfs -L data2 /dev/sdX1` 即动态接入；`dataDisk.dirs = { "code" = "data"; }` 可把持久化家目录迁到数据盘（不再受 snapper 快照保护）。

---

## 个性化要点

| 项目 | 值 |
|------|-----|
| 主机名 / 用户 | 模板默认 `nixos` / `user`（本机值写在未跟踪的 `local.nix`） |
| Shell | fish + starship |
| 登录管理 | greetd → niri-session |
| 合成器 / 面板 | Niri (scrollable-tiling) + Noctalia v5 |
| 输入法 | fcitx5 + 雾凇拼音 (rime-ice) |
| 终端 / 启动器 | Kitty (Catppuccin) / Fuzzel |
| 应用分发 | Flatpak + GNOME Software (Flathub) |
| 休眠 | btrfs swapfile (与内存等大, 自适应) + zramSwap 50% |
| 快照 | Snapper @persist (12h + 7d + 4w + 6m) |
| 时区 / Nix 镜像 | Asia/Shanghai / 上海交大镜像 + cache.nixos.org |

**自定义用户名/主机名**：把 `hosts/default/local.nix.example` 复制为 `hosts/default/local.nix`，修改 `mainUser` + `hostName`；`local.nix` 已被 `.gitignore` 忽略，不会提交个人配置。无需改 `flake.nix`（输出名固定 `.#nixos`）。改后 `./build.sh` 生效（`build.sh` 用 `path:` 引用，会把未跟踪的 `local.nix` 纳入求值）。

---

## 安全

- secrets 经 **sops-nix + SSH host key** 加密签入 git，部署时自动解密到 `/run/secrets/`（tmpfs）
- `secrets.yaml` 加密后可安全提交（无 host key 私钥无法解密）

---

## 许可

本项目采用 [MIT License](LICENSE)（SPDX：`MIT`）。详见 [`LICENSE`](LICENSE)。
