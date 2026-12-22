# AGENTS.md

本文件是编码 agent 的工作区指令源。

## 概述

这是基于 **NixOS 26.05 Flakes** 的个人单主机桌面配置。合成器 **[Niri](https://github.com/YaLTeR/niri)** (scrollable-tiling Wayland compositor) + **[Noctalia Shell](https://github.com/noctalia-dev/noctalia-shell)** (面板/通知/启动器/锁屏,替代 waybar+mako+swaybg)。文件系统 btrfs 四子卷 (`@nix`/`@persist`/`@root`/`@swap`) + `@persist` 下嵌套子卷 `.snapshots` (snapper 快照存储, 以 `/.snapshots` 结尾命名以兼容 btrfs-assistant 的目标推断, 见 `modules/nixos/btrfs-assistant.nix` 头注释), 另常驻挂载 FS 顶层 `subvolid=5` 至 `/mnt/btrfs-root` (供快照工具枚举子卷树), 由 disko 声明式管理 (`install.sh` 调用执行)。

## 核心命令

```bash
# 构建并切换到当前配置(同时应用系统+Home Manager)
# 每次 switch 前自动硬件适配 (模块/hostPlatform/swapfile 大小/resume_offset, 见 scripts/adapt-hardware.sh)
./build.sh

# 仅构建、不切换(CI/验证; 硬件配置如需更新先跑 scripts/adapt-hardware.sh)
nixos-rebuild build --flake .#nixos

# 更新 flake inputs
nix flake update              # 更新所有
nix flake update nixpkgs      # 只更新 nixpkgs

# 全新安装(从 NixOS Live ISO)
sudo ./scripts/install.sh --disk /dev/sda    # 自动分区 + 硬件检测 + 安装
```

**不需要单独运行 `home-manager switch`** —— Home Manager 已通过 NixOS 模块 (`inputs.home-manager.nixosModules.home-manager`) 集成,`nixos-rebuild switch` 会同时应用用户配置。

## 架构

```
flake.nix                          # 入口: hostName/hostDir 定义 → nixosConfigurations.<hostName>
├── hosts/default/
│   ├── configuration.nix           # 主机定义: 导入所有子系统模块
│   ├── disks.nix                   # 声明式分区布局 (disko)
│   └── hardware-configuration.nix  # 硬件扫描结果: initrd/kernel 模块
├── modules/nixos/                  # 系统级模块(<nixpkgs/nixos/modules> 风格)
│   └── default.nix                 #   导入所有子系统模块(imports 列表)
├── modules/home/                   # Home Manager 用户级模块
│   └── default.nix                 #   入口, 导入 niri 配置 + 各 program
├── secrets/
│   ├── secrets.template.yaml      # 明文模板 (分发用)
│   └── secrets.yaml               # 本地初始化, 不入库 (gitignore)
├── scripts/
│   ├── install.sh                  # 全新安装流程 (disko + nixos-install; 统一入口在 Live 下转到此)
│   └── adapt-hardware.sh          # 硬件适配: 检测→重写硬件配置+swapfile (构建后还原)
├── build.sh                        # 统一入口: Live CD→install.sh, 已装→适配+switch
└── .sops.yaml                     # SOPS 加密规则 (声明用哪些 age 公钥)
```

**关键设计决策:**

- **纯 Wayland 环境** —— `services.xserver.enable = false`, 完全无 X11 支持。所有 GUI 程序必须原生支持 Wayland。
- **文件系统挂载由 [disko](https://github.com/nix-community/disko) 声明式管理** —— `nix run github:nix-community/disko -- --mode zap_create_mount` 在安装时一步完成分区/格式化/子卷/swapfile/挂载。配置入口 `hosts/default/disks.nix`, 生成的 `fileSystems`/`swapDevices` 由 `inputs.disko.nixosModules.disko` 模块注入。`hardware-configuration.nix` 只含 initrd/kernel 模块 (`nixos-generate-config` 生成部分), 文件系统不再手写, CPU 微码固定双开于 `modules/nixos/hardware.nix`。
- **分区通过 LABEL 寻址** —— ESP 分区 `-n ESP`, btrfs 根分区 `-L nixos`, 在 `disks.nix` 的 `extraArgs` 中设定, 跨重装稳定。
- **休眠 resume 使用 `by-label/nixos` + cmdline `resume_offset=`** —— 格式化时设 `-L nixos`,跨重装稳定; 内核恢复休眠镜像早于 initrd, 只认 cmdline。**休眠执行由 `hibernate-now` (sudoers 放行免密) 直写内核 `/sys/power/state` 走 S4, 每次休眠前动态探测偏移 (`btrfs inspect-internal map-swapfile`) 写入 `/sys/power/resume_offset`, 绕过 systemd 260 休眠栈** (260 + 内核 6.18 新挂载 API 下 btrfs swap 的 `CanHibernate` 恒为 "na", `systemctl hibernate` 被 logind 拒绝)。cmdline `resume_offset=` (boot.nix `boot.kernelParams`) 仓库常驻已知值 (最近一次探测或安装时固化, 探测失败时作为回退), **构建前由 `scripts/adapt-hardware.sh` 探测当前 swapfile 偏移注入 (build.sh 自动调用, 构建后 restore 还原), 与 swapfile 大小同机制** —— btrfs balance 移动 swapfile / 换盘重装后 rebuild 一次即自动同步, 无需手工查数。探测失败 (非 root 且 sudo 无缓存) 保留仓库回退值: `hibernate-now` 休眠前检测 cmdline 与实测不符时打印警告 (照常休眠), 提示 rebuild 同步。
- **登录用 greetd + tuigreet** —— 无显示管理器 (GDM/SDDM)。tuigreet 直接跑在 tty, 零 GUI 依赖 (nixpkgs 稳定包, 无额外 flake input), `greetd.nix` 用 `--remember` 记住上次用户、`--cmd niri-session` 固定会话; `greeter` 运行用户需在 `greetd.nix` 手动创建 (NixOS greetd 模块不自动建)。`greetd.nix` 设 `StartLimitBurst=20` + `KillMode=mixed` 防 greeter 崩溃重启触发 rate-limit 黑屏。
- **zramSwap 50%** + btrfs swapfile 双交换,满足休眠需求。swapfile 大小与内存等大 (`disks.nix` 的 `swap.swapfile.size`, 上取整; 休眠要求 swap ≥ 内存; **低内存安装期放宽至 8G** 留虚拟余量, 模板语义不受影响)。rebuild 时检测漂移并按方向分级处理: **内存变大 → 自动重建** (swap < RAM 休眠失效, 危险方向; swapoff 小内容回灌大内存安全), **内存变小 → 磁盘 swap 用量为 0 时自动收缩, 有内容仅提示** (swapoff 有内容回灌小内存有 OOM 风险; 用量按本文件单独统计, 压在 zram 里不阻塞收缩); 重建/收缩在本轮硬件适配之前, resume_offset 随适配探测同步修正。
- **`boot.initrd.systemd.enable = true`** —— systemd initrd 提供更干净的启动流程。
- **Wi-Fi 内核模块在 initrd 预加载** (install.sh 生成的 `hardware-configuration.nix` 或 fallback 模板),确保 NetworkManager 在启动早期就能管理无线。
- **NetworkManager 统一管理网络**, 不使用已废弃的 `networking.wireless.*`。
- **Snapper 仅保护 `@persist`** (不包括 `@swap`), 保留策略: 12 小时 + 7 天 + 4 周 + 6 月。
- **家目录持久化使用 [impermanence](https://github.com/nix-community/impermanence)** —— `modules/home/persist.nix` 用 `home.persistence."/persist".directories` 声明 (attr 名为持久化根路径, 不含家目录, 自动拼成 `/persist/home/<mainUser>/<dir>`), boot 期以 root bind mount `~/<dir>` <-> `/persist/home/<mainUser>/<dir>`, 对应用透明、早于登录生效。Magpie 配置/状态/库目录已并入统一声明; `modules/nixos/persist.nix` 只保留 `/var/lib/nixos` 持久化、docker 目录预建, 并 mkForce `/` 与 `/persist` 的 `neededForBoot = true` (impermanence 断言要求, fstab 表现为 `x-initrd.mount`)。已有设备从旧 symlink 方案升级为一次性操作, 历史迁移脚本 `migrate-impermanence.sh` 已移除 (使命完成, 全新 install.sh 安装无此问题)。
- **Winc 编辑器配置** —— Windows 导出文件是 `winc-settings.json`, Linux 实际读取 `~/.config/winc/config.json`; 配置声明在 `modules/home/programs/vscode.nix`, 由 `home.activation.winc-settings` 与现有 JSON 深度合并后原子写入 (不能用只读软链, Winc 运行时会写回配置)。
- **`.gitignore` 使用白名单模式** —— `*` 拒绝一切, `!` 逐条放行 `.nix`/`.kdl`/`.sh`/`.lock`/`.md` 等。新增文件类型需在 `.gitignore` 中显式放行。
- **秘密管理使用 sops-nix + SSH host key** —— 敏感信息 (GitHub token、用户密码) 加密管理, 加密密钥为 SSH 主机密钥 (`.sops.yaml` 登记 `ssh-to-age` 转换的 host key 公钥)。部署时 sops-nix 自动用 host key 派生密钥解密到 `/run/secrets/` (tmpfs), 无需单独 age 密钥对。换主机时把新 host key 公钥加入 `.sops.yaml` 并 `sops updatekeys` 重新加密。
- **主用户名与主机名参数化** —— `options.mainUser` (`modules/nixos/main-user.nix`, 默认 `user`) 是唯一用户名硬编码点, NixOS 层引用 `config.mainUser` (users/greetd/home-manager key), Home Manager 层经 `extraSpecialArgs` 以 `mainUser` 参数传入 (`modules/home/*`)。主机名在 `flake.nix` 的 `let hostName = "nixos"` 定义 (`networking.hostName`、flake 输出 `nixosConfigurations.${hostName}`), 物理目录 `let hostDir = "default"` (`hosts/${hostDir}/`), 二者解耦。install.sh 自动从 flake.nix 读取主机名/主机目录, 用户名/主机名可在 `hosts/<hostDir>/local.nix` 覆盖。分发模板默认值均为中性占位, 接收者自行定制。

## 实验性功能

以下配置依赖实验性或快速迭代的特性, 升级 nixpkgs/niri/noctalia 时需留意兼容性:

| 项目 | 说明 |
|------|------|
| `nix.settings.experimental-features = ["nix-command" "flakes"]` | Flakes 在文档上仍标记为实验性 |
| `boot.initrd.systemd.enable = true` | systemd initrd 可能与部分硬件/内核模块有兼容问题 |
| Niri compositor | 活跃开发中, 配置格式 (kdl) 可能随版本变化 |
| Noctalia Shell | 外部第三方项目 (v5), 迭代快速 |
| `debug.honor-xdg-activation-with-invalid-serial` | config.kdl 中的调试标志, 解决特定窗口激活问题 |
| `sops-nix` | 秘密管理, secrets 加密签入 git, 部署时 SSH host key 派生密钥解密 |
| `impermanence` (master) | 声明式持久化, 无 release tag 跟 master; 当前为 2024 重构后 API (HM 模块由 NixOS 模块经 `home-manager.sharedModules` 自动注入, `homeManagerModules` 输出已废弃; 目录一律 bind mount), 升级需留意 API 变化 |

## 秘密管理 (sops-nix)

**所有敏感信息通过 [sops-nix](https://github.com/Mic92/sops-nix) 管理:** 加密密钥使用 **SSH 主机密钥 (host key)** —— sops 原生兼容 SSH ed25519 (age 格式), `/etc/ssh/ssh_host_ed25519_key` 经 `ssh-to-age` 转换的 age 公钥登记在 `.sops.yaml`。部署时 sops-nix 自动用 host key 派生密钥解密到 `/run/secrets/` (tmpfs), **无需单独的 age 密钥对**。明文模板在 `secrets/secrets.template.yaml`, 真实 `secrets/secrets.yaml` 为 sops 加密密文, 可安全签入 git (commit/push 均可, `.gitignore` 白名单已放行 `*.yaml`; 修改后正常 commit, **绝不**提交未加密的明文)。

### host key 与 sops 的关系

- **公钥**: `/etc/ssh/ssh_host_ed25519_key.pub` → `ssh-to-age -i` 转换 → age 公钥 (`age1...`) → 填入 `.sops.yaml`
- **私钥**: `/etc/ssh/ssh_host_ed25519_key` → `ssh-to-age -private-key -i` 派生 age 私钥 → 解密 secrets
- sops-nix 部署时自动扫描 host key 派生密钥, 无需额外配置

### 首次设置 (已安装的系统) / 分发接收者初始化

```bash
# 1. 登记 host key 公钥到 .sops.yaml
nix shell nixpkgs#ssh-to-age -c ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub
# → age1xxx (加入 .sops.yaml 的 age 列表)

# 2. 从模板创建并加密 (用 .sops.yaml 的 host key 公钥)
cp secrets/secrets.template.yaml secrets/secrets.yaml
nix shell nixpkgs#sops -c sops -e -i secrets/secrets.yaml

# 3. 加密后的 secrets.yaml 正常 commit 签入 (密文可安全入库), 直接应用
./build.sh
```

### 编辑 secrets (sops CLI 需 host key 派生密钥)

sops CLI 不会自动找 host key, 需派生 age 私钥 + `SOPS_AGE_KEY_FILE`:

```bash
nix shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#nano -c sh -c '
  export EDITOR=nano
  ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key > /tmp/age-priv.txt
  chmod 600 /tmp/age-priv.txt
  SOPS_AGE_KEY_FILE=/tmp/age-priv.txt sops secrets/secrets.yaml
  rm -f /tmp/age-priv.txt
'
```

> sops-nix 部署时自动用 host key 解密 (无需环境变量); 仅 sops CLI 编辑/解密需要派生步骤。

### 已有主机添加新 secret

用上面的编辑命令 (ssh-to-age 派生 + SOPS_AGE_KEY_FILE) 打开 sops 编辑。secrets.yaml 为加密密文, 编辑后正常 commit; 注意只有 sops 编辑器写回的才是密文, **绝不**把解密后的明文内容提交进 git。

### Live CD 全新安装

`nixos-install` 阶段, sops-nix 从 host key 解密 secrets (`.sops.yaml` 需含该主机的 host key 公钥)。
install.sh 会在 `nixos-install` **前**把 Live CD 上 `/etc/ssh/ssh_host_ed25519_key` 自动固化到
目标系统 (`/mnt/etc/ssh/`, 首启时被 sshd 复用), 保证安装期与首启后的密钥一致。按是否有旧
host key 分两种场景:

**场景 A: 重装同机 / 换盘 (已有旧 host key, secrets 用它加密)**

先恢复旧 host key 到 Live CD 的 `/etc/ssh/`, 再安装 (install.sh 检测到后自动固化):

```bash
# 旧主机上备份 (含私钥与公钥, secrets 解密凭据)
sudo cat /etc/ssh/ssh_host_ed25519_key        # 保存私钥内容
sudo cat /etc/ssh/ssh_host_ed25519_key.pub    # 保存公钥内容
# Live CD 上写回 /etc/ssh/ (install.sh 从该路径读取固化)
sudo install -m600 -o root -g root <私钥>  /etc/ssh/ssh_host_ed25519_key
sudo install -m644 -o root -g root <公钥>  /etc/ssh/ssh_host_ed25519_key.pub
sudo ./scripts/install.sh --disk /dev/sda
```

安装期 sops 解密即成功 (无密钥警告), 重启后 `/run/secrets` 已就绪。

**场景 B: 首次全新安装 / 无 host key (分发接收者)**

install.sh 检测不到 host key 会跳过固化并警告, 安装期 sops 解密失败属预期:

```bash
sudo ./scripts/install.sh --disk /dev/sda
```

**安装后 (首次启动)**: 系统自动生成新 SSH host key, 按「首次设置」初始化 secrets (host key 公钥登记 `.sops.yaml` + 从模板加密 `secrets.yaml`), 再 `./build.sh` 应用。

### 换主机或密钥泄露

1. 新主机 `.sops.yaml` 登记自己的 host key 公钥: `ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub`
2. 旧 host key 派生密钥重新加密: `sops updatekeys secrets/secrets.yaml` (配合 `SOPS_AGE_KEY_FILE`)
3. `git commit` + `./build.sh`

### host key 变化处理 (重装 / 换设备)

host key 是解密 secrets 的凭据, 重装/换设备后 host key 变化会导致旧 secrets 无法解密。sops 支持**多 recipient**:

- **同设备重装**: 重装前备份 `/etc/ssh/ssh_host_ed25519_key*`, 恢复到 Live CD 的 `/etc/ssh/` 后跑 install.sh —— 脚本会在 `nixos-install` 前自动固化该 key (见上方「场景 A」), 首启后密钥不变且安装期即可解密 secrets。
- **更换设备**: 新设备 host key 公钥 (`ssh-to-age`) 加入 `.sops.yaml`, 旧设备用派生密钥 (`SOPS_AGE_KEY_FILE`) `sops updatekeys` 重新加密, commit+push 后新设备可解密。
- **建议**: `.sops.yaml` 保留备用 recipient, 避免单点丢失。
- **`.sops.yaml` 的 `age` 字段格式红线**: 值必须是「逗号分隔的 string」, 多 recipient 用 `>-` 折叠标量换行书写 (解析时换行折叠为空格)。写 YAML list 会报 `cannot unmarshal !!seq into string` 拒载 config —— 且 sops CLI 从密文件所在目录向上查找加载它, **加载失败连解密一起失败** (解密本身不使用 creation_rules, 但 config 解析优先; v3.8.1/v3.9.4 实测均拒绝)。详细操作注释见 `.sops.yaml` 文件头。
- **注意 sops 两套解密通道的差异**: sops-install-secrets (NixOS 安装/启动自动解密到 `/run/secrets`) 读 manifest 不读 `.sops.yaml`; sops CLI (`sops -d`/`-e`) 读 `.sops.yaml` —— "自动解密正常但 CLI 报 config 错误" 即此因。另: CLI 从密文件所在目录向上查找 config, 在无 `.sops.yaml` 的目录 (如 /tmp) 跑可绕开损坏的 config。

### GitHub token 失效 (401) 排查与轮换

**症状**: `nix flake update` (分支解析走 api.github.com) 报 HTTP error 401/403; `gh` 也一并失效 (凭据同源, 见下)。日常 rebuild 的 tarball 直链匿名下载不受影响。

**根因**: `nix.nix` 配置 `netrc-file = /run/secrets/github-netrc` (由 systemd `github-netrc` 服务从 `github-username`/`github-token` 生成**三条目**: api.github.com + github.com + codeload.github.com), nix 的分支解析请求携带该凭据, PAT 过期/被撤销后 401。tarball 直链不带凭据, 故 rebuild 无感。同一 token 另经 sops 模板 (`modules/nixos/secrets.nix` 的 `sops.templates."gh-hosts.yml"`) 渲染成 `~/.config/gh/hosts.yml` 供 gh CLI 用 —— 轮换后 gh 随下次 rebuild 一并恢复, 无需 `gh auth login`。

**诊断** (在目标主机):
```bash
sudo cat /run/secrets/github-netrc    # 查看当前凭据 (三条目: api.github.com / github.com / codeload.github.com, 由 systemd 服务生成)
curl -s -o /dev/null -w "%{http_code}\n" -H "Authorization: Bearer <token>" \
  https://api.github.com/user                        # 401 = token 失效
curl -s -o /dev/null -w "%{http_code}\n" -L \
  https://github.com/nix-community/disko/archive/<rev>.tar.gz   # 200/302 = 网络正常
NIX_CONFIG='netrc-file = /dev/null' nix flake update noctalia   # 临时匿名, 验证根因; 还原: git checkout flake.lock
```

**轮换步骤**:
1. GitHub 生成新 PAT: **必须是 classic** (页面 https://github.com/settings/tokens 上选
   "Generate new token (classic)", 不是默认那个 fine-grained 入口), 勾选
   `public_repo` + `read:org` + `gist` —— 除 nix 拉取外 gh CLI 也吃同一凭据
   (只勾 `public_repo` 时 gh 表现是 status 显示已登录但私有库 404 / org 403)。
   **为什么不能用 fine-grained**: 细粒度 token 对"你不拥有的公开仓库"最多只能给到只读
   (Repository access 里那个 `Public repositories (read-only)` 档, 且别人的仓库根本
   勾不进 `Only select repositories`) —— 读 issue 没问题, **给别人的仓库提 issue/PR
   会 403 `Resource not accessible by personal access token`**。2026-09-18 实测:
   两次轮换都建成细粒度 (GitHub 页面现在默认就是细粒度入口), 直到换成 classic 才发得出去。
   验证: 前缀 **`ghp_`** = classic ✓; **`github_pat_`** = 细粒度 ✗。
2. 更新 `secrets/secrets.yaml` —— `sops set` 需 host key 派生密钥 (`SOPS_AGE_KEY_FILE`), value 必须是 **JSON 字符串** (外层带引号):
   ```bash
   cd ~/code/nixos-config
   nix shell nixpkgs#sops nixpkgs#ssh-to-age -c sh -c '
     ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key > /tmp/age-priv.txt
     chmod 600 /tmp/age-priv.txt
     SOPS_AGE_KEY_FILE=/tmp/age-priv.txt sops set secrets/secrets.yaml \
       "[\"github-token\"]" "\"ghp_XXX\""
     rm -f /tmp/age-priv.txt
   '
   ```
   若 `nix shell` 卡在 flake 解析, 先 `nix build nixpkgs#sops` 拿到 `/nix/store/<hash>-sops/bin/sops` 直接调用。
3. `git add secrets/secrets.yaml` && commit `secrets: 轮换 github-pat` && `git push origin main`。
4. `./build.sh` 验证 (无 401 即成功)。

**已知坑**:
- 远程默认 shell 是 fish, `$?` 要用 `$status`; 复杂命令用 `bash -c` 或 `ssh ... 'bash -s'`。
- `sops --extract` 在无 TTY 环境可能报 `User canceled operation` (sops 3.13 的 TTY 交互怪癖), 不影响 `sops set`; 用第 4 步 rebuild 端到端验证即可。
- `ssh` 断连不会中断已启动的 `nixos-rebuild`, 远程进程会独立完成 switch。

### 当前管理的 secrets

| Secret 名 | 用途 | 引用位置 |
|-----------|------|---------|
| `github-username` | GitHub 用户名 (systemd 生成 netrc 用; 另渲染进 gh 的 hosts.yml) | `modules/nixos/secrets.nix`; `sops.templates."gh-hosts.yml"` |
| `github-token` | GitHub PAT (systemd `github-netrc` 服务据此生成三条目 netrc; 另作 gh CLI 凭据) | `modules/nixos/secrets.nix` → `systemd.services.github-netrc` → `nix.nix` `netrc-file`; `sops.templates."gh-hosts.yml"` |
| `git-user-name` | git 提交署名 (激活钩子生成 `~/.config/git/identity`, `programs.git.includes` 引用) | `modules/home/programs/git.nix` → `home.activation.git-identity` |
| `git-user-email` | git 提交邮箱 (同上; 建议 GitHub noreply 地址) | `modules/home/programs/git.nix` → `home.activation.git-identity` |
| `ssh-id-ed25519` | SSH 用户私钥 (YAML 块标量多行; 激活钩子再生 `~/.ssh/id_ed25519`, 重装/换机一份 secrets 恢复全部身份; 权威源语义, 手动换密钥需更新此字段) | `modules/home/programs/ssh.nix` → `home.activation.ssh-identity` |
| `ssh-id-ed25519-pub` | SSH 用户公钥 (同上, 再生 `~/.ssh/id_ed25519.pub`) | `modules/home/programs/ssh.nix` → `home.activation.ssh-identity` |
| `main-user-password` | 用户密码(明文, sops 加密; 激活时 `mkpasswd -m yescrypt` 派生哈希注入 `/etc/shadow`); 另作为 mihomo API secret 复用 | `modules/nixos/users.nix` → `hashedPasswordFile` (派生脚本 `main-user-password-hash`); `modules/nixos/mihomo.nix` → `activationScripts.mihomo-config` |
| `magpie-s3-access-key-id` | Magpie S3 (Cloudflare R2) 凭据 | `modules/home/programs/magpie.nix` → `magpie-install.service` |
| `magpie-s3-secret-access-key` | Magpie S3 (Cloudflare R2) 凭据 | `modules/home/programs/magpie.nix` → `magpie-install.service` |
| `magpie-s3-bucket` | Magpie S3 (Cloudflare R2) 桶名 | `modules/home/programs/magpie.nix` → `magpie-install.service` |
| `magpie-s3-endpoint` | Magpie S3 (Cloudflare R2) endpoint | `modules/home/programs/magpie.nix` → `magpie-install.service` |
| `magpie-sync-passphrase` | Magpie 同步加密口令 | `modules/home/programs/magpie.nix` → `magpie-install.service` |
| `mihomo-subscription-url` | mihomo 订阅 URL 列表 (YAML 块标量每行一条, 生成多个 proxy-provider) | `modules/nixos/mihomo.nix` → `activationScripts.mihomo-config` |

**sops-nix 模块:** `modules/nixos/secrets.nix` —— 声明 `sops.secrets.<name>`, 定义每个 secret 的权限和目标路径。

## 已有 NixOS 系统使用 (非 install.sh)

已有系统接管分发模板的步骤:

0. **本机定制**: 编辑 `hosts/default/local.nix` (非机密, 已纳入版本控制; 分发模板含默认值, 接收者改为自己的 hostName/mainUser):
   ```nix
   { lib, ... }: { hostName = "wbb"; mainUser = lib.mkForce "alice"; }
   ```
1. 自定义用户名: 也可直接在 `hosts/default/configuration.nix` 中 `mainUser = lib.mkForce "<已有用户名>"` (覆盖默认 `user`)。
2. 自定义主机名 (可选): 改 `flake.nix` 的 `let hostName`; `hostDir` 独立, 无需改目录名。
3. 替换硬件配置: `nixos-generate-config --root /` 生成后 `cp` 到 `hosts/default/hardware-configuration.nix` (模板内为通用示例)。
4. 初始化 secrets: `cp secrets/secrets.template.yaml secrets/secrets.yaml` → 填 `main-user-password`/`github-username`/`github-token` → `sops -e -i`。
5. `sudo nixos-rebuild build --flake .#<hostName>` 验证 → `switch` 应用。

**注意**: `users.nix` 用 `hashedPasswordFile` + `users.mutableUsers = false` 声明式设置 mainUser/root 密码 —— secrets 存**明文**, 激活脚本 `main-user-password-hash` (`users.nix`) 在 `setupSecretsForUsers` 之后、`users` 段之前用 `mkpasswd -m yescrypt --stdin` 派生哈希到 `/run/main-user-password-hash`, 每次 rebuild 强制应用 (手动 `passwd` 改的会被覆盖)。**不要**改回 `passwordFile`: nixpkgs 26.05 起它是 `hashedPasswordFile` 的废弃别名, 喂明文会原样落 `/etc/shadow` 且锁死登录。家目录数据保留。用户名需与已有用户一致 (否则新建)。

## 修改配置的典型流程

1. 编辑对应的 `.nix` 模块文件
2. `./build.sh` (在仓库根目录; 先自动硬件适配再 switch)
3. 如果是新增用户级程序(如 fish/kitty/neovim 配置),编辑 `modules/home/programs/<name>.nix`,同样 rebuild

## 添加新主机

1. 新建 `hosts/<hostname>/` 目录,添加 `configuration.nix` 和 `disks.nix` (`hardware-configuration.nix` 由 scripts/adapt-hardware.sh 首次运行自动生成)

2. 在 `flake.nix` 顶部将 `let hostName = "<新主机名>"` 改为新主机名 (目录名需与之一致)

3. 可以复用 `modules/` 下的系统模块

## install.sh 约束

- **必须 root** (`[ "$(id -u)" = 0 ]`): 需要分区、格式化、挂载、`nixos-install`
- **必须 git 仓库** 且会修复 `.git/index` 属主不一致 (libgit2 安全检查)
- **内存 < 7.5G (7680M, 保守阈值) 时自动创建临时 zram swap** 防止编译 OOM
- **构建期硬件适配** —— install.sh 与 build.sh 前都会运行 `scripts/adapt-hardware.sh` (检测当前硬件 → 重写 `hardware-configuration.nix` 模块/hostPlatform + `disks.nix` swapfile 大小 + `modules/nixos/boot.nix` 的 resume_offset), 构建完成后 `restore_adapt` 还原这三个文件 (适配是构建期临时状态, 系统已固化; 仓库保持分发模板语义, 换硬件/加内存后 rebuild 自动适配)
- **分区由 disko 管理** —— install.sh 用 `nix run github:nix-community/disko -- --mode zap_create_mount` (master 最新版) 替代手工 parted/mkfs/btrfs
- **仓库自动就位** —— install.sh 完成后把 Live CD 上的仓库复制到 `/persist/home/<mainUser>/code/nixos-config` (含 .git, 属主给 mainUser, 日常使用无需再 clone); 目标已存在仓库时跳过不覆盖 (保护用户未 push 改动)
- **root 无密码** (`--no-root-password`), 登录凭据仅通过主用户 (`mainUser`) 管理
- **可选 `GITHUB_TOKEN` 环境变量** —— 安装期给 Live CD 的 nix 提供 GitHub 凭据: 脚本把 `access-tokens` 注入 `NIX_CONFIG` (分支解析与 tarball 均带 token), 作用于 disko 与 nixos-install 的全部拉取; 用 `sudo env GITHUB_TOKEN=... ./scripts/install.sh` 传入 (sudo 默认清空环境变量)。未显式传入时, 若 Live CD 已恢复旧 host key (`/etc/ssh/ssh_host_ed25519_key`) 且存在 secrets/secrets.yaml, 脚本自动派生 age 私钥解密 github-token (整文件 `sops -d` + sed 提取, 规避 `--extract` 无 TTY 挂起); 解密失败 (全新安装/网络差) 静默回退匿名

## hardware-configuration.nix

此文件由 `scripts/adapt-hardware.sh` 自动生成 (install.sh 安装时与 build.sh 每次 switch 前均调用): 检测当前硬件 (模块/hostPlatform/swapfile) 重写本文件与 disks.nix (另注入 modules/nixos/boot.nix 的 resume_offset), 构建完成后由 `restore_adapt` 还原 (配置已固化进系统, 仓库保持干净)。CPU 微码固定双开于 `modules/nixos/hardware.nix`, 不再生成。迁移到不同硬件时直接 rebuild 即自动适配 (无需手动合并)。

## 与安装方案的关系

`install.sh` 自动化安装流程:分区/格式化/子卷/swapfile 由 **disko 声明式**(`hosts/default/disks.nix`)完成,非手写脚本。

## 脚本安装工具(magpie / claude / codex)

这三个工具**不走 Nix 打包**(自带自更新机制),由 Magpie 安装服务统一装到 `~/.local/bin`,
由 `modules/home/programs/fish.nix` 的 `fish_add_path ~/.local/bin` 纳入 PATH。

| 工具 | 安装命令 | 用途 |
|------|---------|------|
| magpie | `curl -fsSL https://usemagpie.ai/install.sh \| sh -s -- --tui` | 统一模型网关/路由（TUI、Web UI、CLI） |
| claude | 本机已有官方 CLI 时直接使用；缺失时由 Magpie 安装服务调用 `magpie claude-code install --yes` | Claude Code CLI（由 Magpie 官方入口安装） |
| codex | Magpie 内置的 `https://chatgpt.com/codex/install.sh` | OpenAI Codex CLI（布局同 claude: `~/.codex/packages/standalone` 版本目录 + current 软链；公开 CLI 暂无独立 `codex install` 命令） |

**固化方式**:用户级 systemd 定时补装 (`magpie-install.timer` 触发
`magpie-install.service`，下载不阻塞 Home Manager 激活；服务安装 TUI 版并串联
补装 Claude/Codex，后者沿用 Magpie 内部登录集成调用的官方安装脚本) /
`claude-onboard.service`（创建或合并 `~/.claude.json`，补上初次引导完成标记）/
`nvm-install.service` 分别负责补装与初始化。Magpie 网关由
`magpie.service` (`ExecStart=%h/.local/bin/magpie serve --web=127.0.0.1:3430`,
`EnvironmentFile=%h/.config/magpie/web.env`) 声明式托管；不使用
`magpie daemon install` / `magpie daemon web on`，避免它写入的实体 unit
覆盖 Home Manager 管理的文件。Magpie Web 与网关同进程，只监听回环
`127.0.0.1:3430`；长期登录 key 首次由 `magpie-web-key` activation 生成到
`~/.config/magpie/web.env`（0600，不入 Nix store，重建/重启不变）。从其他电脑访问
用 SSH 隧道：`ssh -L 3430:127.0.0.1:3430 wbb@10.65.4.83`，再打开启动日志中的
`http://127.0.0.1:3430/?k=...`（`journalctl --user -u magpie.service`；若
`magpie daemon web` 不识别 HM unit，就以日志为准）。
linger 常驻的
user manager 开机即拉起, **无需登录**; NixOS 激活 (home-manager.nix 的
home-manager-restart) 每次 switch 跨实例 restart 触发重跑,
**每个工具缺失才补装**（已装跳过，幂等）。新装机/重装后一条 `nixos-rebuild switch`
即可复现。

**持久化**:工具目录(`.local/bin`、`.local/share/claude`、`.config/magpie`、
`.cache/magpie`、`.local/state/magpie`、`.local/share/magpie`、`.local/lib/node_modules/billion-context`、
`.config/billion-context`、`.local/share/billion-context`、`.cache/billion-context`、`.codex`,含 codex 登录态)
已在 `modules/home/persist.nix` 声明,本机重装(@root 重建)后保留,服务不再触发下载;
换机/清 persist 后仍由服务自动补装。

> 下载超时兜底:外层 curl 限 ~60s,但 install.sh 内部资产下载无超时——网络差曾致
> 激活无限挂起、HM 单元 5m 超时、**整个 rebuild 失败**。Codex 安装管道用
> `timeout 120` 包裹,单工具最坏 2 分钟内放弃(不拖垮激活); magpie 二进制约
> 100MB，使用更长的 300s 内层超时与 20m unit 超时。
> **切换保护**: `magpie-install.service` 带 `X-SwitchMethod=keep-old`，Home Manager
> 的 sd-switch 切代际时不重启正在运行的 oneshot，避免长任务把 post-reload 拖过 120s
> 超时（曾导致 `build.sh` 退出码 4）。`context-mode` 的 npm CLI 与插件升级另设 24h
> 节流标记（`~/.local/state/magpie/context-mode-update.stamp`），单次命令超时 30/60s；
> Claude 插件升级前须先 `claude plugin marketplace update context-mode` 刷新 clone
> （否则 `plugin update` 看到的仍是旧清单，停在旧版本不动）。
> 代理:服务先探测本机 mihomo mix-port (`127.0.0.1:7890`, 1s 内放弃),通则导出
> `https_proxy/http_proxy`（Magpie 同时传 `--proxy`）再下载——直连不可达的环境
> (claude.ai/chatgpt.com/usemagpie.ai 被墙)也能装成功;无代理环境零影响。

> 注意:这些是脚本装的非声明式工具(自带自更新),换机重装时由用户级服务自动补装;
> 若需手动补装，先装 Magpie，再执行上表对应命令。
>
> **Magpie 自更新（不钉版本）**：仓库不写死 magpie 版本号（`magpie-install` 只在缺失时
> 安装）。`magpie.service` **不设** `DISABLE_AUTOUPDATER`（该变量会让 magpie 停在安装时的
> 版本）；网关自身按 `~/.config/magpie/settings.json` 的 `updateEvery`（360 分钟）检查、
> 下载并按 `autoRestart` 等空闲后切到新版（`magpie update` 默认等 in-flight 最多 10 分钟，
> `--force` 才立即重启）。`magpie-install` 另加每天一次兜底（`self-update.stamp` 24h 节流）：
> `magpie update check` 发现 `is out` 才执行 `magpie update`。Claude Code 的自动下载另由
> `settings.json` 的 `claudeCodeNoDownload=true` 拦住，与 `DISABLE_AUTOUPDATER` 无关。

**S3 Library 的跨平台 hooks**：Magpie Library 的 hooks 会随 S3 同步，
其中可能带有 Windows `D:/.../billion-context` 路径；Magpie 没有 per-machine
hook override。`magpie-hooks-project` / `magpie-hooks-watch` 只投影本机
`~/.claude/settings.json` 与 `~/.codex/hooks.json`，过滤 Windows bili hook
并去重，不修改共享的 `library.json`，因此不会影响其他设备。Codex 只保留
RTK 的 PreToolUse hook；bili 在 Codex 侧通过 MCP 接入（模型流量另经 `openai_base_url`
的 `/bili/` 前缀链，见下段）。

**bili 共享代理（2026-12-22，对照 wbb@10.65.4.29）**：
- `systemd.user.services.bili`（`modules/home/programs/magpie.nix` 的 `biliDaemon` 包装脚本）
  常驻运行 `node ~/.local/lib/node_modules/billion-context/dist/index.js start --host 127.0.0.1
  --port 18787`（`Restart=always`），Claude Code 与 Codex 共用；`ConditionPathExists` 等
  magpie-install 装好 bili 后才启动，`magpie-install` 末尾也会 `systemctl --user start bili.service`。
  启动前若 18787 被会话级代理（claude native hook 按会话派生的 armed 实例）占用，包装脚本
  先轮询 `/__bili/health` 等其随会话退出再接管 —— **不能杀**，否则会断活跃会话的模型流量。
- `claude-settings` 的 env 写 `BILI_NATIVE_ATTACH_POLICY=global-fallback`：让 SessionStart
  的 `claude-native-bootstrap` hook 附着到常驻守护（unarmed user-zone 守护在默认 own-lane 下
  不被 lane hook 搭车）；没有守护时仍回退自行派生。**不照抄**远端的 `native.attachExternal`
  （attach-only，守护缺失时 `ANTHROPIC_BASE_URL` 指着的 18787 会直接不可用），也不改随 S3
  同步的 `~/.config/billion-context/billion-context.json`。
- Codex 也走 bili：`hookProjector` 的 `normalize_codex_config()` 在 bili 已安装时把
  `openai_base_url` 与 `[model_providers.magpie].base_url` 的 `http://127.0.0.1:3425/...`
  幂等改写为 `http://127.0.0.1:18787/bili/http://127.0.0.1:3425/...`（`hookWatch` 监听
  `~/.codex/config.toml`，`magpie codex` 重写回直连后自动收敛），使 Codex 流量也经过
  billion-context 的窗口对齐/上下文压缩。

**Magpie 双向同步边界（2026-12-19）**：S3 同步保持双向（`sync.json` 有 `agents: true`，
无 `followServer`，网关每 3 分钟自动同步）。本机后台脚本只读写**本机**文件：
- `claudeModels` 仅对 `~/.claude/settings.json` 做 jq 原子投影（见下文），不再调用
  `magpie provider on` / `group rm` / `claude` / `visible claude all`，不删共享路由组、
  不改 `providers.json` / `settings.json` / `library.json`；两分组与 `/model` 菜单为一次性
  手动收敛，共享配置由 S3 同步。
- `biliSync` 已删除：`~/.config/billion-context/billion-context.json` 属于 Magpie Library，
  随 S3 双向同步，本机不再自动改写。`hookWatch` 也只监听 `~/.claude` / `~/.codex` 下的
  本机 agent 配置（不再监听 `~/.config/magpie`、`~/.config/billion-context`）。
- MCP 跨平台差异用 `magpie library mcp here <name> <command...>` 固定在本机
  `command/args`（同 `shared` 分开存储，S3 对比后者，不会覆盖其他设备）；**不要**用
  `magpie library mcp set <name> env=...` 改共享 env（会随 S3 推到其他设备）。
  `magpie-install` 仅在 `command/args` 缺失或不匹配时幂等设置 `bili`（nixpkgs node +
  `claude-mcp-entry.js`）与 `atlassian`（`~/.local/bin/mcp-atlassian-local`，由
  `home.file` 软链到 `atlassianMcp`；链接尚未建立时先回退到构建产物路径）的 `here` 值。
  `library rtk on codex` 仅在 Codex 缺少 RTK hook 时调用，避免把共享 Library 的
  Windows bili hook 反复写回本机；`magpie-install` 在 S3 配置与 `claudeModels` 之后
  再跑一次 `hookProjector` 收尾。`claude_download_off` 写入的 `settings.json`
  `claudeCodeNoDownload` 属于本机字段（实测切换后 `magpie s3 preview` 仍为
  `settings: the same on both`），不会把本机“禁止自动下载”推给其他设备。

**状态行（agent-statusbar skill）**：Claude 状态行脚本 `statusline-both.js` 的本地段
（目录 / git 分支 / 模型+等级 / 上下文进度条+窗口 / cache 命中率 / 花费+耗时）来自
stdin JSON，`magpie statusline` 的实际路由模型并入模型段（`→ team/model`）、账号额度
附在行尾；脚本在 Magpie 缺失/超时/网关未运行时静默降级为本地段。Codex 侧
`codex-settings` 激活钩子优先使用内置 `[tui].status_line`（0.178/0.179 中自定义 provider
与内置 status_line 互斥，选中 provider 后内置字段不渲染），并清理
`tui.status_line_provider` / `mcp_servers.quota_line` / `features.tui_extensions_statusline`，
因此 `status_line` 不再含依赖 ChatGPT 登录的 `five-hour-limit` / `weekly-limit`。
状态行属于 Magpie Library 内容
（`~/.claude/skills/agent-statusbar` 软链到 library 源目录），S3 同步有权覆盖本地
Library（`magpie s3 preview` 可预览）——改 skill 后如需留住改动，注意同步方向并核对。

**Claude Code 终端标签标题（Winc）**：Winc 标签名优先级为
`手动名（state.json names）> 远端标签 > OSC 0/2 标题 > 进程名 > 终端`，
因此手动重命名过的标签不会再跟随程序标题。Claude 正常会话会生成 AI 标题并写入
OSC，但 `/goal` 会话、AI 标题生成失败或恢复仅带 derived 名（如 `aisam-66`）的旧会话
只会发 `Claude Code`。`modules/home/programs/claude-title-hook.py`（经
`home.file.".claude/hooks/claude-title-hook.py"` 安装）作为兜底：在 `SessionStart`
（resume/fork 且无标题）、`UserPromptSubmit`（`/goal` 或已有 assistant 但无标题）
时输出 `hookSpecificOutput.sessionTitle` = 会话元数据里的 `name`（缺失回退 `cwd` 名），
自动写入 `custom-title` 并由 Claude 发到 OSC 标题；普通新会话首轮、已有 AI/自定义
标题、`/rename` 均不干预。hook 由 `hookProjector` 幂等注入 `~/.claude/settings.json`
（由 `magpie-hooks-watch` / `magpie-install` / `claude-title-hook` 激活项收敛）。

**Claude Code 路由组与 `/model` 菜单（两分组）**：本机 Magpie 只保留两个公共路由组：
`group/deepseek-flash`（`inone-qoder-deepseek/qoder-team/dfmodel` →
`inone-deepseek-deepseek/deepseek-flash` → `deepseek/deepseek-flash`，`routing=free-cheap`）
与 `group/z.ai`（`zai/glm-5.3-flash`、`zai/glm-5.4`）。`/model` 菜单只有三行：内置 Default
（`ANTHROPIC_DEFAULT_MODEL=group/deepseek-flash[1m]`）加上 `modelPicker.options` 的两行
`DeepSeek-Flash`（`group/deepseek-flash[1m]`）与 `z.ai`（`group/z.ai[1m]`），
`replaceBuiltInOptions: true` 隐藏 Claude 原生档位与 gateway discovery 行；四个
`ANTHROPIC_DEFAULT_{OPUS,SONNET,HAIKU}_MODEL` 槽位均指向 `group/deepseek-flash[1m]`
（`ANTHROPIC_DEFAULT_FABLE_MODEL` 显式删除），`ANTHROPIC_SMALL_FAST_MODEL` 同主模型。
不再为档位建单模型专用组，也不要把 Qoder 路由组写进 `modelPicker.options`（会产生重复行
+ Custom model 追加行）。收敛由 `modules/home/programs/magpie.nix` 的 `claudeModels`
（`magpie-claude-models` 脚本）**只对本机 `~/.claude/settings.json`** 幂等执行 jq 原子投影
（各 `ANTHROPIC_DEFAULT_*_MODEL`、`ANTHROPIC_SMALL_FAST_MODEL`、`ANTHROPIC_AUTH_TOKEN=magpie`、
压缩 80 / 输出 128000、`CLAUDE_CODE_MODEL_CAPABILITIES`、`modelPicker`、能力声明；
当前主模型若属于两个公共组则保留，否则删 `model` 让 Default 生效；`ANTHROPIC_BASE_URL`
非空时保留原值——例如 bili 代理链 `http://127.0.0.1:18787/bili/http://127.0.0.1:3425`——
为空时才补 `http://127.0.0.1:3425`）。它不再调用 Magpie CLI 改共享配置；Home Manager 激活、
`magpie-install` 末尾、`magpie-hooks-watch` 监听 `~/.claude/settings.json` 时校正。
`CLAUDE_CODE_MODEL_CAPABILITIES` 收敛为当前两组
（`group/deepseek-flash=effort,xhigh_effort,max_effort;group/z.ai=effort,xhigh_effort,max_effort`），
避免旧分组名残留导致 effort 能力误判。

**AI Coding / Agent Teams（claude-anyteam）**：lead 是 Claude Code（Magpie 分组模型），
`codex-*` / `gemini-*` / `kimi-*` 前缀的 teammate 经 `CLAUDE_CODE_TEAMMATE_COMMAND`
指向的 `anyteamShim` 路由到外部 CLI（Codex 默认走 `codex app-server`；gemini/kimi CLI
未装），`claude-*` 与无前缀走原生 Claude。要点（详见 `doc/ai-coding.md` 与 Magpie
Library 的 `claude-anyteam` skill）：
- `claude-settings` 钩子写 `teammateMode="tmux"`、`CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1`、
  `CLAUDE_CODE_TEAMMATE_COMMAND=$anyteamShim`、`CLAUDE_ANYTEAM_{,GEMINI_,KIMI_}BINARY`；
  启动方式为 `claude --dangerously-skip-permissions`（fish 别名），因此钩子删除
  `permissions.allow`、不再维护免确认白名单；同时写入 `$schema` 与 `permissions.deny`
  安全网（`.env*`/`secrets/**`/`~/.ssh/id_ed25519` 等私钥/`~/.config/gh/hosts.yml`/`/run/secrets*`
  及 `rm -rf /`、`git push --force*`、`git reset --hard*`；2.1.353 实测 deny 在
  bypassPermissions 下仍生效）。shim 仅在路由前缀时把 uv
  tool venv bin 前置进 PATH（spawn shim 的 wrapper MCP 探针需要 venv 里的 `python`）。
  `CLAUDE_CODE_TEAMMATE_COMMAND` 指向 store 路径，`nix flake update` 后 hash 变，
  需再 `./build.sh` 由钩子重写。
- tmux 由 `home.packages` 提供（`teammateMode="tmux"` 硬依赖），**未 switch 前
  `command -v tmux` 为空**；`.local/share/uv` 已进 impermanence（uv tool venv 重装保留）。
- claude-anyteam 由 `magpie-install` 用 `uv tool install --prerelease=allow --python
  <nixpkgs python3.13> claude-anyteam` 补装（PyPI **0.8.4**，不是 GitHub master：
  master 才有 `team-kill`、bare-prefix 拒绝、`auto_pickup_next_task`，0.8.4 无）。
- **Claude Code 2.1.x 兼容补丁（上游 issue #88）**：2.1.x 的 team 成员行缺 `model`/
  `prompt`，0.8.4 的 `claude_teams.models` 必填导致 wrapper MCP 校验全失败、teammate 被
  误判为 LeadMember；`anyteamCompat` 在 uv 安装后及每次 HM 激活 / `magpie-install`
  幂等放宽默认值并按 `team-lead` 区分成员类型（上游修复后可撤）。
- 流程硬契约：旧版先 `TeamCreate`；Claude Code 2.1.353 起团队为**会话隐式单团队**
  （工具面无 `TeamCreate`，启动即自动建 `teams/session-<id>/config.json`，直接
  `Agent(name="codex-…", …)` 即可拉起 teammate）；adapter 启动时仍需 `config.json`
  （缺失即 `adapter_startup_crash`）。
  spawn 前用 `claude-anyteam team-agent <name> --team <team> --model <分组> --effort
  <low|medium|high|xhigh>` 写 `~/.claude/teams/<team>/agents/<name>.json`（0.8.4 缺文件
  不报错而静默用 `~/.codex/config.toml` 的 `group/deepseek-flash`），spawn 后
  `team-patch --all-external`，收尾 `shutdown_request` + `team-prune-dead --yes`。
  模型分组见 `magpie models codex`（两个公共组：`group/deepseek-flash` 与 `group/z.ai`）；
  推荐 codex 实现/评审都写 `--model group/deepseek-flash` 或 `group/z.ai`，按角色用 `--effort` 区分。
- 已实测：HM activate 同步设置；shim 路由带 per-agent 配置；后台 adapter 端到端完成任务
  （注册→claim→App Server 写文件→`task_complete`→idle）；2026-12-19 在 Claude Code
  2.1.353 上真实 `Agent(name="codex-*")` 端到端通过（约 16s 写文件并用 `send_message`
  回 `DONE`，修复 `anyteamCompat` 前该回传被校验拒绝）；测试 team 已清理。Claude Code
  插件（marketplace）未装（安装超时 rc=124），不阻塞；wrapper MCP 诊断报 13/19 工具但实测可用。

## 敏感信息

**所有敏感信息已通过 sops-nix + age 加密管理 (见上方"秘密管理"章节)。** 以下信息不再以明文签入 git:

- GitHub token → `secrets/secrets.yaml` → `github-username`/`github-token` → systemd 生成 `/run/secrets/github-netrc`(三条目); 同一凭据经 sops 模板 (`secrets.nix` 的 `sops.templates."gh-hosts.yml"`) 渲染为 `~/.config/gh/hosts.yml`(gh CLI 认证; 实体文件在 `/run/secrets/rendered/` (tmpfs), 家目录侧是符号链接 —— 明文 token 不落 `/persist`, 不进 snapper 快照)
- 用户密码(明文) → `secrets/secrets.yaml` → `main-user-password` → 解密到 `/run/secrets-for-users/main-user-password` (激活时派生 yescrypt 哈希注入 `/etc/shadow`)

**换机器/密钥变化时:** 流程见上方「换主机或密钥泄露」与「host key 变化处理」。

## 代码审查与修复记录

2026-08-31 全仓 max 级审查 (10 角度 + 本机实测验证), 6 项 findings 全部修复:

| # | 问题 | 修复 | commit |
|---|------|------|--------|
| 1 | mihomo 控制 API 绑 0.0.0.0 (secret 复用登录密码, LAN 可访问 WebUI) | `external-controller` 写死 `127.0.0.1:9090`, `ss -tlnp` 实测确认 | `69e3572` |
| 2 | `_fzf_git_status` 对未暂存行 " M path" 提取出 "M path" → git fatal | 状态列后取子串 + 剥 git C 引用 (含空格路径) 引号 + 统一 `git diff HEAD` (未跟踪走 `--no-index /dev/null`); if 块内 `set -l` 是块级作用域, 修改变量须无 `-l` | `a0037b6` |
| 3 | `_fzf_files`/`_fzf_history` 插入未转义, 含空格/引号条目被重新分词破坏 | `string escape` / `--print0` + `string split0` 单参数回填 | `a0037b6` |
| 4 | 安装钩子 `-x` 判据遇超时打断留下的半截可执行文件 → 自愈永久失效 | `--version` 鸭子判据, 损坏先 `rm` 再全量重装 | `4be29ae` |
| 5 | 静态 `resume_offset` 在 btrfs balance / 重装后过期, 唤醒静默丢会话 | 构建期探测注入 boot.nix (根 sudo 或 `sudo -n`), 探测失败保留仓库回退值 + `hibernate-now` 休眠前告警 | `265ff95` |
| 6 | 规则集单 CDN (jsdelivr), 缓存空 + CDN 不可达时规则静默落空直落 MATCH,PROXY | 三 CDN (cdn/fastly/gcore) 激活期预拉 /persist 缓存, marker 24h 防重试轰炸 | `69e3572` |

同时落地的相关修复: rime 词库持久化中途迁移竞态 (fcitx5 运行时再生 yaml 挡住 bind,
activation 失败 exit 4) —— `persistMigrate` 激活钩子自动迁移 + 一次性手工收尾。
2026-09-05 起钩子退役: rime 持久化已从「2 目录 + 2 文件 bind」整并为一个目录级
bind (`.local/share/fcitx5/rime`), 文件级 bind 竞态不复存在, 详见 modules/home/persist.nix。

2026-09-14 HM 激活失败的根因定位 (journal 逐条回溯 + 本机实测) —— 实体文件定时炸弹:

**现象**: `./build.sh` **半激活失败** —— NixOS 侧切换成功, 只有
`home-manager-wbb.service` 报 `Existing file '~/.config/systemd/user/
cc-switch-install.service' would be clobbered`, `switch-to-configuration` 退出码 4,
**用户态配置全部未生效, 而系统看起来"没报大错"**。

**根因**: journal 显示 2026-09-09 18:24:28 排查**当时另一次** HM 激活失败
(`Failed to perform post-reload tasks` → `timed out waiting on channel`) 时,
从仓库目录用 sudo 执行了一条把单元文件从 nix store `cp` 到 `~/.config/systemd/user/`
的命令以便对照检查 —— 该路径 HM 用**符号链接**管理, `cp` 落地的是**实体文件**,
HM 拒绝覆盖 (这是保护手写单元不被误删的机制)。

**为什么潜伏 5 天才引爆** (最反直觉的一环): HM 的链接检查是**增量**的 —— 只对
「跨代际内容有变化」的路径执行。该单元内容直到 09-14 才变动:
`bb33b54` 更新 flake inputs → nixpkgs rev 变更 → `install-cc-switch`（当时版本）的
`writeShellScript` 所引用依赖 (curl/tar/gzip/zstd/jq) 的 store 路径全变 → 新 hash →
单元内容变化 → 12:12 首次构建尝试重链, 撞上实体文件。**触发条件是「内容变化」而非
「文件存在」**, 所以它本质是定时炸弹: 埋下后静默, 直到某次 `nix flake update` 后的
第一次构建才炸。旁证: 09-10 / 09-11 各有 8 / 12 次 HM 激活**全部成功**,
09-10~09-13 零失败。

**同类问题第 4 次**: `fonts.nix`(对照实验留下的同名普通文件, 该文件已随 WPS
兼容项清理于 2026-09-26 删除) /
`fish.nix:20`(fish 首启自动生成的 config.fish) / `fcitx5.nix:132`(GUI 手动生成的
profile) 各有一条 `force = true` 记录同一模式。区别在于 **`systemd.user.services`
没有 `force` 选项**, 这次只能手工清掉。

**防护**:
- `build.sh` 增 `preflight_hm_clobber` —— 用当前代际的 `home-files` 树做期望清单,
  在 switch 前报出 HM 管理路径下的实体文件 (实测 12ms / 87 条目)。**只告警不中止**:
  内容未变时本次构建本可成功, 不该被预检拦下。局限: 只覆盖当前代际已在管的路径,
  新代际新增路径撞上实体文件仍由 HM 自行报错。
- (2026-09-18) 预检按 **HM 自己的 force 清单**过滤, 消除误报: 从代际目录 `activate`
  引用的 `check-link-targets.sh` 提取 `forcedPaths=(...)` (HM 依各文件的 force = true
  生成) —— 这些路径 HM 跳过冲突检查、`ln -Tsf` 强制替换, 实体文件无害。此前
  firefox 的 `search.json.mozlz4` (运行时必被改写) 每次 rebuild 都误报, 噪声淹没真信号。
  清单从 HM 产物实时提取, 不维护第二份。两个坑: ① gcroots 的 `home-files` 是符号
  链接, 对它 `readlink -f` 后 `dirname` 只得到 `/nix/store`, 定位 activate 必须用
  未解析路径; ② `grep -oE '"\$HOME"/[^"]+'` 会把数组字面量末尾的 `)` 一起吞掉,
  字符类须排除 `)`, 否则最后一条永不匹配。
- **排查纪律**: 查看 store 里的文件内容用 `cat` 直接读, 或落到 `/tmp`;
  **绝不要 `cp` 到 `$HOME` 下的 HM 管理路径** —— 这次的 `cp` 就是为了"方便反复看"。
- 同批修掉的相邻隐患: `build.sh` 的 adapt/restore 改为 `trap ... EXIT` 兜底 ——
  原先 `restore_adapt` 是 switch 之后的显式调用, 而脚本是 `set -euo pipefail`,
  中间任何失败都会跳过还原, 把本机硬件值 (hostPlatform / swapfile / resume_offset)
  留在工作区, 一旦顺手 commit 就进了分发模板 (这次失败即实例)。

2026-09-28 SPICE 控制台"鼠标点不动"的根因定位与修复 (源码级, 三层叠加) ——

**现象**: virt-manager 的 SPICE 控制台里指针可见可移动, 但**点击完全无效**;
键盘正常, guest 侧完全正常 (用 QEMU `input-send-event` 注入实测可点击、可开开始菜单)。

**根因 (三层, 每层都有日志或源码证据)**:
1. **spice-gtk 0.42 把 `GdkEventButton.state` 原样当按键掩码发给服务端**, 而
   GDK-Wayland 按下事件的 state **不含刚按下的键** (SPICE_DEBUG 实测 `press: state 0x0`
   与 `release: state 0x100`) → 服务端永远认为"没有键被按下"。
2. **spice-gtk 客户端默认主动请求 client mouse mode** (`channel-main.c:267`
   `requested_mouse_mode = SPICE_MOUSE_MODE_CLIENT`, 1692 行还会持续重试) ——
   删掉 VM 的 USB tablet 也没用, 客户端一连上就把模式拉回 client。
3. **spice-server 0.16 (`inputs-channel.cpp`) 在 client mode 下普通按键只有 vdagent
   一条通路** (press 分支: 有 agent → `reds_handle_agent_mouse_event()`, 否则只调
   tablet 的 `wheel()`, 普通按键直接丢弃); 而本机 guest 的 vdagent 注入进不了 Windows
   (公司终端安全软件拦合成输入的嫌疑最大) → 按键全部丢失。
   再叠加 Windows「键入时隐藏指针」: 收不到鼠标移动就一直不显示光标 —— 于是表现为
   "看不到指针也点不动" (实测: 客户端侧光标一直停在 `set_cursor: flags 1, size 0`)。

**修复** (`patches/spice-gtk-wayland-mouse.patch`, 5 处 hunk; overlay 见 libvirt.nix):
按下 `| button_mask` / 抬起 `& ~button_mask` (**X11 下按位或幂等, 不影响 X11**) +
客户端改请求 **server mode** (按键经 `sif->motion/buttons` 直接写入 QEMU 设备状态,
彻底绕开 vdagent) + `try_mouse_ungrab` 无条件解开 Wayland 指针锁定、释放序列一律走
释放路径 (修 `grab_broken` 被有意忽略 —— 见源码 bug 769635 注释 —— 导致的客户端/合成器
状态不同步; 表现为 server mode 下指针卡在窗口里出不来) 。

**配套**: win11 域移除 USB tablet (server mode 不需要, 也避免设备把模式拉回 client;
配置备份 `~/win11-xml-backup-*.xml`); `~/vm-share` / virtiofs 共享目录废弃,
guest ↔ 宿主机 传文件改走 SSH (guest → 宿主机 sshd `192.168.122.1:22`; 防火墙全局
放行 22, 见 networking.nix)。

**验证**: 修复后 virt-manager 点击与 `Ctrl+Alt` 释放指针均正常。
(注: 同一套库在 remote-viewer 里 `Ctrl+Alt` 无效、`Shift+F12` 有效 —— 那是 virt-viewer
应用层自己会吃掉 Ctrl/Alt, 与本次修复无关。)

2026-09-29 `home.sessionVariables` 死配置的根因与修复 (HM 机制级) ——

**现象**: HM 侧设的一批会话变量 (EDITOR / VISUAL / XMODIFIERS / QT_IM_MODULES /
GLFW_IM_MODULE / INPUT_METHOD / QT_QPA_PLATFORM / JAVA_HOME / CARGO_HOME /
RUSTUP_HOME / LOCALE_ARCHIVE_2_27) **从未生效** —— 终端里 `echo $EDITOR` 是空的,
systemd user env 里只有 `XMODIFIERS` (那还是系统级 `/etc/set-environment` 经
`i18n.inputMethod` 给的, 与 HM 无关)。

**根因**: HM 的 `home.sessionVariables` **只打成一个包**
(`modules/home-environment.nix:656` → `home.sessionVariablesPackage`, 内容是
`etc/profile.d/hm-session-vars.sh`), **自身没有任何激活逻辑** —— 必须由某个 shell
模块 (`programs.bash` / `programs.zsh` / `programs.fish`) 去 source 才有意义
(bash.nix:269 / fish.nix:406 各自的注入点)。而本机两处都不成立:
fish 是用 `xdg.configFile."fish/config.fish"` 手挂的 (绕过 fish 模块),
bash/zsh 模块则根本没启用 ⇒ **没有任何消费者**: 变量包生成后无人引用, 甚至
没被任何 derivation 依赖 (实测 `~/.hm-session-vars.sh` 不存在、fish conf.d 无
`hm-session-vars.fish`、`environment.d` 里只有 LOCALE_ARCHIVE)。

**修复** (`modules/home/programs/fish.nix`): 改 `programs.fish.enable = true`,
配置迁到 `shellInit` / `interactiveShellInit` / `shellAliases` / `functions`
(7 个函数拆成独立文件; `fish_add_path` 必须在**无条件**的 shellInit 里, 因为
niri-session 是非交互 login shell)。HM 生成的 config.fish 会**无条件** source
`hm-session-vars.fish` (位置在 `status is-login` / `is-interactive` 判断之前)。
链路: fish ← niri-session 的 `exec -l fish -c 'niri-session -l'` → 变量进入
niri-session → `systemctl --user import-environment` 进 systemd → niri 及全部
子进程继承。这正是 niri 官方文档"要全局可见就放 login shell 配置"的路径 ——
反之 config.kdl 的 `environment{}` 块官方明确**不传播到 systemd** (fcitx5 服务
等 systemd 单元拿不到, 必须自带 `Service.Environment`, 见 fcitx5.nix:243)。

**配套**: niri config.kdl 的 `environment{}` 移除那 5 个输入法/平台变量 (改由 HM
单一来源提供, 消除双写); fcitx5.nix 注释写明生效链路 + "关闭 programs.fish.enable
会让这批变量重新变成死配置"的警告。

**验证**: systemd user env 从 1 条 → 7 条; `/proc/$(pgrep -x niri)/environ`
(它是进程**启动时**的环境, niri 自己 `setenv` 的内容不会出现在此) 里出现
`QT_IM_MODULES` ⇒ 证明变量确经 login shell 继承而来。

**可复用排查手法** (怀疑"变量设了没生效"时): ① `nix eval` 该选项是否真有值 →
② 读 HM/nixpkgs 源码找它的**落地机制** (打到哪个文件、由谁消费) → ③ 检查落地产物
是否存在、被谁引用 → ④ 直接读目标进程 `/proc/<pid>/environ` 定位。四步即可证伪,
不必猜。

2026-09-30 Ctrl+R (fzf 历史搜索) 选中后命令前两字符重复的根因与修复 (pty 字节级复现) ——

**现象**: Ctrl+R 选中历史命令上屏后, 命令前两个字符重复显示 (`echo x` → `ececho x`),
但执行结果与新写入的 fish_history 完全正常 (**纯渲染问题, 缓冲区未被污染**);
fzf 里空选取消 (无匹配直接 Enter) 时, 命令行整行消失。

**根因**: fish 重绘引擎与 `fzf --height` 对"光标在哪"的认知错位, 两层叠加:
1. fzf 退出时以 `\r` + `[A` + `[J` 擦除自己占用的行, 硬件光标停在 (命令行行, 0 列);
   而 fish 记住的光标位置是命令行文本起点 (prompt `❯ ` 之后, 2 列) —— 错位 2 列。
2. fish 的重绘是**增量**的: 只重画"相对自己屏幕模型有变化"的区域, 且首段用相对
   移动定位 → 实际落点左移 2 列, 前 2 字符盖到 prompt 上; 后续重绘段用 `\r`+`[N C`
   等绝对定位自纠, 又把整段文本写回正确位置 → 首 2 字符在开头"残留"一份。
   缓冲未变时 (fzf 取消) fish 判定无需重绘, 被 fzf 擦除的整行保持空白。
   (上游 fish-shell#10800 为同类问题, 标记 fish 4.0 已修; 本机 fish 4.7.1 变体仍在,
   触发条件含 `--height` + 两行 starship prompt; 空白行照样触发, 与预输入无关)

**修复**: 四个 fzf 绑定函数 (`_fzf_history` / `_fzf_files` / `_fzf_git_log` /
`_fzf_git_status`, `modules/home/programs/fish.nix`) 末尾**无条件**加
`commandline -f repaint` (fzf-git.sh#105 同款方案; 实测 `repaint` 即触发全量重绘,
无需 `force-repaint`)。放在函数末尾而非 `commandline -r` 之后, 使"空选/取消"路径
同样恢复整行。**不可删除此行** —— 它是对 fzf 退出副作用的唯一补偿。

**验证**: 自建 pty 驱动 + 最小 VT 模拟器 (一次性工具 `/tmp/fzf-repro.py`, 未入库;
自动回应 DSR 光标查询) 真实运行 fish+fzf, 逐指令追踪屏幕写入: 修复前空白行/预输入/
无匹配三场景分别复现"前 2 字符重复"与"整行消失", 修复后全部正确; 修复前后
fish_history 与执行结果均干净 —— 再次确认问题只在渲染层。

2026-10-10 VSCode Remote-SSH 报 `EROFS: read-only file system, open '~/.ssh/config'` 的根因与修复 ——

**现象**: VSCode 用 Remote-SSH 连接其他设备时弹窗: 命令 "Remote-SSH: 连接到主机..."
导致错误 / 发生了系统错误 (EROFS: read-only file system, open '/home/wbb/.ssh/config')。

**根因**: Remote-SSH 在"连接到主机/添加主机"流程会 open(O_WRONLY) 追写
`~/.ssh/config` 的 Host 段, 而 HM 的 `programs.ssh` 把 `~/.ssh/config` **软链到
只读 nix store** (`/nix/store/...-home-manager-files/.ssh/config`) —— 任何写入必
EROFS。只读软链是 HM 的通用行为, 只在「应用需要写配置」时暴露。

**修复** (`modules/home/programs/ssh.nix`, 切到该代际后生效):
1. `home.file.".ssh/config".target = ".ssh/config.hm"` —— HM 生成物重定向落
   `~/.ssh/config.hm` (store 只读软链), 让 `~/.ssh/config` 本体不被 HM 占用;
2. 激活钩子 `ssh-config-mutable` (`entryAfter [ "linkGeneration" ]`): **seed +
   自愈** —— 文件缺失 / 仍是旧软链 / Include 行丢失时重建 (单行 Include 版),
   其余时间不碰文件。

**语义 (初版"无条件刷新"同日推进为「混合模式」)**: 初版钩子是每次激活
`install -m 600` 无条件覆盖 (权威源含运行时写的全部内容 —— 同 id_ed25519 的
权威源哲学), 但「远程主机随时变化」的真实场景下, 每加一台设备都要改 ssh.nix +
rebuild 太硬。改为分层:
- **`~/.ssh/config` (可写实体主文件, 运行时区)**: 首行
  `Include /home/<user>/.ssh/config.hm`, 其余是运行时增删的 Host (VSCode
  "Add New SSH Host" / 手动追加) —— **跨 rebuild/重启持久保留**;
- **`~/.ssh/config.hm` (只读声明式片段)**: settings 渲染 (含 `"*"` 默认段),
  改 ssh.nix → rebuild 即生效 —— 声明式与运行时两部分互不打架;
- 纯临时设备还可零配置直连 (`ssh user@ip`, 不经 config), 三档按设备流动程度分层。
- 附实测: OpenSSH 10.5 对 `Include` 的相对路径 (解析到 `~/.ssh`) 与 `~` 形式
  都可解析; 最终取 eval 期展开的**绝对路径** (分发模板自动适配接收者家目录,
  解析零歧义)。first-match 语义: Include 展开在前、运行时追加在后 ——
  HostName/User/Port 等普通参数不受影响; 运行时块**无法覆盖** `"*"` 段已有
  参数 (如 Compression), 要覆盖须写进 settings。

**排查要点 (可复用)**:
- HM 激活项名字与顺序有据可查 (home-manager `modules/files.nix`):
  checkLinkTargets → writeBoundary → linkGeneration → 各钩子。需要「排在 HM 链接
  之后」的钩子用 `lib.hm.dag.entryAfter [ "linkGeneration" ]`; eval 后可从
  `home-manager-generation/activate` 里 grep `_iNote "Activating"` 验证实际顺序。
  旧代际曾管的路径在新代际缺席时, linkGeneration 的 cleanup 只删「软链进 store」
  的那种, 实体文件会跳过并告警 —— 无 clobber 风险。
- `home.file.<name>.target` 是官方选项 (`modules/lib/file-type.nix`, 默认 = attr 名),
  用它把「HM 生成物」与「用户侧可写文件」解耦 —— 避免在 `~/.ssh/config` 上引入
  `force = true` 硬覆盖 + 实体文件冲突检查的长期博弈。
- **免 root 端到端验证 HM 改动的技巧**: `nix build --impure --expr '...users.wbb.home.activationPackage'`
  可在普通用户下构建 HM 代际, 并直接执行其中的 `activate` (即
  home-manager-\<user\>.service 的运行内容) —— HM 侧改动无需等待 sudo 切换即可
  验证与生效 (系统代际切换后由 Home-Manager 服务再跑一遍, 幂等)。

2026-10-13 tuigreet 状态栏精简 + 「greetd 单元环境到不了 greeter」的机制级定位 ——

**动机**: tuigreet 状态栏常驻 `F2 Change command` / `F3 Choose session` /
`SESS Niri`。单会话主机上三者信息坍缩为同一事实 ("登录就是 Niri"): F3 列表
光标反色高亮且启动时由 remember-session 从 `/var/cache/tuigreet/lastsession-path`
同步到当前会话 (tuigreet greeter.rs:397), `SESS` 读数与它是同一份状态; F2 手输
命令入口则完全用不上。判定为冗余显示。最终按用户要求把**左侧 6 项提示全部隐去**
(含 ESC Reset), 状态栏仅剩右侧 CAPS LOCK 功能指示 (仅大写锁定时显示)。

**tuigreet 0.11.1 没有"按键切换状态栏显示"功能** (全量核对: 按键分支只有
Esc/←→/↑↓/Tab/Enter/字符/Backspace/Delete/^A/^E/^U/F2/F3/F4/F12, 无 status
相关分支; CLI 无旗标; `[keybindings]` 仅重映射 4 个菜单键, schema.rs:434-450)。
"默认隐藏 + 热键唤出"需上游 feature 或自维护 patch, 未做 —— 提示纯属装饰,
隐藏后按键功能不受影响。

**状态栏构成** (tuigreet 0.11.1 `ui/mod.rs:225-287`, 全部默认显示):
`ESC Reset` / `F2 Change command` (kb_command=2) / `F3 Choose session`
(kb_sessions=3) / `F12 Power` / `F4 Background` / `SESS|CMD <当前会话或命令>`
(Desktop 来源前缀 SESS + desktop `Name=`, 手输命令来源前缀 CMD) / 右侧
`CAPS LOCK` (仅开启时)。**隐藏提示不禁用按键** —— keyboard.rs 仅按键号分发,
与可见性无关。

**第一次尝试失败 —— `systemd.services.greetd.environment` 注入无效**:
设 `TUIGREET_STATUS_SHOW_*=0` 后实测 greeter 进程 environ 里没有这些变量,
`LANG` 也是 `en_US.UTF-8` 而非单元里设的 `zh_CN.UTF-8`。
**根因 (greetd `src/session/worker.rs`)**: greetd 拉起 greeter 子进程时的环境
只取 **PAM envlist** (`pam.getenvlist()` 后直接 execve), **不继承 daemon 自身
进程环境** —— 单元 `Environment=` 只装饰 greetd 自己。greeter 的 LANG 由
`/etc/pam/environment` 的 `LANG DEFAULT="en_US.UTF-8"` 定死 (源自
`i18n.defaultLocale`; locale.nix 的 `LC_*` 五项 extraLocaleSettings 倒是同经
pam_env 生效, 故 greeter 里 LC_TIME 等是 zh_CN)。这同时解释了 tuigreet 界面
恒英文 —— 且其内嵌 11 种语言 (ca/de/en/es/fr/it/pl/pt/ru/tr/uk) 根本没有
zh, 想要中文只能上游翻译或换图形 greeter。
**由此**: greetd.nix 里 `systemd.services.greetd.environment.LANG` 从未到过
tuigreet (2026-09-16 注释只发现它影响不到用户会话, 这次确认连 greeter 都影响
不到), 仅为 greetd 自身进程一致性保留。

**修复 (正道: tuigreet 0.11 配置文件)** —— `greetd.nix`:
```nix
environment.etc."tuigreet/config.toml".text = ''
  [layout.widgets.status_bar]
  show_reset = false            # ESC Reset
  show_command = false          # F2 Change command
  show_session = false          # F3 Choose session
  show_power = false            # F12 Power
  show_background = false       # F4 Background
  show_session_status = false   # SESS Niri (当前会话读数)
'';
```
配置加载优先级: defaults → `/etc/tuigreet/config.toml` →
`~/.config/tuigreet/config.toml` → `TUIGREET_*` 环境变量 → CLI 参数
(`tuigreet-config/src/parser.rs:36`)。可用开关共 7 个 (上表 6 个 +
show_caps_lock, 本机保留其默认 true 即右侧大写锁定指示);
`status_position = "hidden"` 整条隐藏 (含 CAPS LOCK, 未用)。
**注意热重载只在「进程启动时配置文件已存在」才启用** (`watcher.rs:83`),
启动后才出现的文件对运行中的 greeter 不可见, 需 respawn。

**验证**: ① `nix eval` etc 内容 ✓; ② 用 tuigreet 自带 `--config` 旗标喂真实
解析器: 正确配置通过 schema 校验 (走到预期的 `GREETD_SOCK must be defined`),
篡改 `show_command = "bogus"` 报 `invalid type` 且精确指向键名 —— 证明键真被
读取而非静默忽略 ✓; ③ restart greetd 换新 greeter 后目测状态栏无 F2/SESS ✓;
④ **配置热重载实测**: 后续两次改 `show_*` 开关 rebuild, 运行中的 greeter 进程
(pid 未变、未重启 greetd) 状态栏即时刷新 —— `watcher.rs` 的热重载链路真实可用
(前提: 进程启动时配置文件已存在)。

**附带发现**:
- **`systemctl restart greetd` 不会杀用户会话** —— 用户 niri 在 logind 独立
  session scope (不在 greetd cgroup), journal 实证 restart 只 SIGKILL 了
  greetd daemon 与 unix_chkpwd, 会话毫发无损。此前"restart 会踢掉会话"的
  判断是错的。
- **greetd.nix 过时注释修正**: "F2 可切换会话" → 实际 F2=手输命令、
  F3=会话列表 (greeter.rs:219-220 默认键位, 与屏上所见一致)。

2026-10-13 win11 虚拟机: 宿主↔guest 剪贴板/分辨率修复 + WebDAV 文件共享的不可修判定 ——

**背景**: win11 (libvirt) 的三项诉求 —— 剪贴板双向 / 分辨率自适应 / 文件共享。

**剪贴板 + 分辨率 (已交付)**:
- 根因: guest 缺 **spice-vdagent** (`com.redhat.spice.0` 通道 state=disconnected) ——
  SPICE 的剪贴板共享与动态分辨率都靠它, 两个问题同源;
- 修复: guest 安装 **spice-guest-tools** (官方 latest = 2018 版, 含 vdagent +
  QXL + vioserial + balloon; **注意不含 webdavd**) → 重启 guest → 通道 connected
  → 剪贴板双向 ✓ + virt-manager 的 `View → Scale Display → Auto resize` 生效 ✓。
- **传安装包进 guest 的"挂载法"** (scp 之外的通路): 宿主下载 → `xorriso -as mkisofs`
  做 ISO → 放 ventory U 盘 (`/run/media/wbb/D/wbb/`) → `virsh change-media win11
  sdb <iso> --update` **热换光驱** → guest 里从光驱安装。为什么放 U 盘: QEMU 读不了
  /home/wbb (700), U 盘挂载点 (root 属、可读) 是已验证可用的中转。

**WebDAV 文件共享 (结论: 不可修, 记录以免重蹈)**:
- 全链路本可通: virt-manager/virtinst 的官方通道名 = `org.spice-space.webdav.0`
  (源码实锤 `devices/char.py`); 加 `spiceport` 通道 (**不支持热插** —— 报
  "Hotplug unsupported for char device type 'spiceport'", 需 `--config` + VM 完整
  关机重开); guest 装 **spice-webdavd-x64-2.4.msi** (独立于 guest-tools 的包,
  官网 Other packages 栏)。
- 崩溃侦察链 (全有价值, 但最终死路):
  1. 服务 Running 却不开端口 → `Restart-Service` 后 9843 恢复监听 —— **启动时序**:
     服务先于 vioser 设备就绪, 首次失败不重试 (对策 `sc.exe config spice-webdavd
     start= delayed-auto`, 未及验证);
  2. `net use` 报**系统错误 67** → 另一依赖: Windows 的 **WebClient** 服务被公司
     安全基线禁用 → 启用后服务能维持一阵;
  3. **最终服务反复崩溃**, WER 实锤: `spice-webdavd.exe` 在**自带
     libglib-2.0-0.dll (2.58.3.0)** 中 `0xc0000005 @ 0x4e478` —— **每次崩溃偏移
     完全相同 (确定性, 代码级 bug, 与安全软件无关)**; 上游 2024-07 有同款 Win11
     报告 (spice-devel 邮件列表 "spice-webdavd service fails to start on
     Windows 11 guest in GNOME boxes") 至今无修复。
- **结论: Win11 guest 上不要再折腾 spice-webdavd**; 文件传输用 **scp**
  (guest→宿主 `192.168.122.1:22`, 22 全局放行; 图形化可上 WinSCP)。XML 里的
  webdav 通道保留 (无害; 上游修好即可直接用)。

2026-10-15 光标换用 Catppuccin Latte×Light —— 「光标三条链」机制定位与 GTK 缺口修复 ——

**背景**: 用户要求换光标 (bibata-cursors → catppuccin-cursors)。过程中暴露: 本仓
光标主题由**三条独立链路**共同决定, **必须四处同值**, 缺一即"双光标并存"或静默
fallback:

| 链路 | 管谁 | 位置 |
|------|------|------|
| niri config.kdl `cursor{ xcursor-theme }` | **桌面/合成器光标 (真源)** | `modules/home/niri/config.kdl` |
| `XCURSOR_THEME` 环境变量 | 非 GTK 的 Wayland 应用 (kitty/Qt 等) | `modules/nixos/desktop.nix` |
| gsettings `…interface.cursor-theme` | **GTK 应用** (Nautilus/Firefox 等) | `modules/home/default.nix` (dconf) |
| 包输出 | 主题资产本体 | `modules/nixos/packages.nix` (`catppuccin-cursors.<变体>`) |

**关键机制 (源码级)**:
- **niri 桌面光标不读 `XCURSOR_THEME` 环境变量**, 只认 config.kdl (`cursor.rs`:
  `CursorManager::new(&config.cursor.xcursor_theme, …)`); 且启动/重载时用该值
  **反向覆盖**子进程的 `XCURSOR_THEME` (`ensure_env`) —— config.kdl 才是真源。
  主题名失效时 niri **静默落到内建 fallback 光标** (`resources/cursor.rgba`,
  实测深色像素 95% = "黑箭头+白轮廓"), 不报任何错、日志无痕。
- **GTK on Wayland 不读 `XCURSOR_THEME`**, 只认 gsettings `cursor-theme`;
  未设 → Adwaita (实测 left_ptr 深色 54%, 同为黑箭头白轮廓)。修复走
  `dconf.settings` 而**非** HM `gtk` 模块 —— `~/.config/gtk-3.0/settings.ini`
  是 Noctalia 管的实体文件, `gtk.enable` 会撞 clobber (本仓已知雷型)。
- 验证手法 (本次自建): `/dev/vcs1` 直读 tty 屏幕; xcursor 二进制逐像素解析
  (主体/描边色占比, 判定主题是否真的加载); `grim -c` 截图+模板匹配在视频壁纸
  场景信噪比差, 已弃用。

**过程中的翻车 (记录在案)**:
1. 第一步只改 `XCURSOR_THEME`+包 → 漏 config.kdl 与 GTK dconf → 屏幕上的仍是
   fallback 黑箭头 (niri 反手用旧主题名覆盖了环境变量);
2. 补 config.kdl 时用 `#` 写 KDL 注释 → **整份 config 解析失败, niri 静默保留
   旧配置** (journal 可见 `error parsing KDL`), 光标当然没变。KDL 注释是
   `//`。与"KDL v2 无分号"同族陷阱 (见 memory)。

**最终选型**: Catppuccin **Latte × Light** —— 主体 `#eff1f5` (近纯白) + 灰蓝
描边 (`#6d7083` 系)。试用历程 Mocha×Rosewater (`#f5e0dc` 浅粉, 观感偏粉) →
Mocha×Light (`#cdd6f4` 中性) → Mauve → Latte×Light (近白, 用户终选)。
包结构: `catppuccin-cursors` 单包 **64 变体** (4 flavor × 16 色), **输出名驼峰**
(`latteLight`) 而**主题目录名全小写连字符** (`catppuccin-latte-light-cursors`),
四处引用拼写不同, 换主题时逐个核对。

**换主题操作清单**: 上述四处同改 → `./build.sh`。niri 经 config 热重载**即时**
生效 (桌面光标无需重启), GTK 应用新开窗口生效, 非 GTK 应用注销重登或重启该应用。
