# nixos-config

基于 **NixOS 26.11 Flakes** 的桌面/无桌面配置：Niri + Noctalia、btrfs + disko、sops-nix secrets、impermanence 家目录持久化。

- 本机定制：未跟踪的 `hosts/default/local.nix`（模板 `hosts/default/local.nix.example`）
- 加密 secrets：`secrets/secrets.yaml`
- 新机安装：Live ISO + `scripts/install.sh`
- 日常变更：`./build.sh`

更细的模块设计见 `AGENTS.md` 与 `doc/`。

---

## 新机器安装

要求：**x86_64、EFI 启动、联网**；目标盘会被整盘清空。当前不支持 ARM。

> 下文示例默认 `P0=/root/nixos-p0-backup`；如果从 4.29 归档恢复，先用该机 SSH 私钥在 4.29 上解密，再通过加密通道把所需文件取回，路径赋给 `P0`。

### 0. 最快重装：一条命令（继承旧身份）

前提：Live ISO 已 clone 本仓库，P0 已解包为目录。

```bash
sudo ./scripts/restore-install.sh \
  --p0 /path/to/nixos-p0-backup \
  --disk /dev/nvme0n1 \
  --desktop
```

脚本会校验 P0 的 `SHA256SUMS`、恢复 host key 和 `local.nix`，然后调用 `scripts/install.sh`。它不生成新 host key，也不修改 `.sops.yaml` 或 secrets。默认 headless；只校验不安装可加 `--check-only`。

> 只适用于旧机退役、新机继承旧 host key 的场景；新旧机并存时改用下方 B 方案。

### 1. 选择 host key 方案

`secrets.yaml` 用 host key 解密，先决定：

**A. 旧机退役，新机继承旧身份（最简单）**

优先使用上面的 `restore-install.sh` 一条命令。需要手动恢复时：

```bash
P0="${P0:-/root/nixos-p0-backup}"
sudo install -d -m700 /etc/ssh
sudo sh -c "install -m600 '$P0'/host-ssh/ssh_host_*_key /etc/ssh/"
sudo sh -c "install -m644 '$P0'/host-ssh/ssh_host_*.pub /etc/ssh/"
```

之后直接使用仓库中现有 `secrets.yaml`，不要重新生成。

**B. 新旧机器并存，新机使用新 host key**

在 Live ISO 生成新 key：

```bash
sudo ssh-keygen -A
NEW_AGE=$(nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#ssh-to-age -c ssh-to-age \
  -i /etc/ssh/ssh_host_ed25519_key.pub)
```

把 `$NEW_AGE` **追加**到 `.sops.yaml` 的 `age:` 折叠块，保留原有 host/backup recipient。然后用备份 key 让现有 secrets 认识新 key：

```bash
P0="${P0:-/root/nixos-p0-backup}"
sudo install -d -m700 /root/sops-backup-offline
sudo install -m600 "$P0"/sops/sops-backup_ed25519 /root/sops-backup-offline/
BACKUP_KEY=$(mktemp)
sudo install -m600 -o "$(id -u)" -g "$(id -g)" \
  /root/sops-backup-offline/sops-backup_ed25519 "$BACKUP_KEY"
SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i $BACKUP_KEY" \
  nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age -c sops updatekeys secrets/secrets.yaml
rm -f "$BACKUP_KEY"
```

> 没有旧 host key，也没有 backup key 时无法解密现有 secrets；必须先找回其中一把。

### 2. 克隆并放置本机配置

```bash
git clone https://github.com/<你的GitHub用户名>/nixos-config.git ~/nixos-config
cd ~/nixos-config
P0="${P0:-/root/nixos-p0-backup}"

sudo install -m600 -o "$(id -u)" -g "$(id -g)" \
  "$P0"/local/local.nix hosts/default/local.nix
$EDITOR hosts/default/local.nix
```

修改：

```nix
hostName = "新主机名";
mainUser = lib.mkForce "新用户名";
```

`local.nix` 已被 `.gitignore` 忽略，当前未跟踪；历史提交中曾包含过它，不要依赖历史版本。**不要用旧机器的 `hardware-configuration.nix`**。

### 3. secrets 处理

- **克隆本仓库/已有 secrets**：保留仓库中的 `secrets/secrets.yaml`，不要用 `secrets/secrets.template.yaml` 覆盖它。
- **确实要重建 secrets（如全新项目模板）**：才从模板创建；先按第 1 节把本机 host key 加入 `.sops.yaml`，再执行：

```bash
cp secrets/secrets.template.yaml secrets/secrets.yaml
sudo nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#vim -c sh -c '
    export SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key"
    sops --encrypt --in-place secrets/secrets.yaml
    EDITOR=vim sops secrets/secrets.yaml
  '
```

至少填写 `main-user-password`、`mihomo-api-secret`、`github-username`、`github-token`。

### 4. 安装

```bash
# 默认 headless
sudo ./scripts/install.sh --disk /dev/nvme0n1

# 首次即安装桌面
sudo ./scripts/install.sh --disk /dev/nvme0n1 --desktop
```

`--disk` 换成目标盘。脚本会显示磁盘型号/序列号，并要求完整输入设备路径或 `YES`；**没有 `-f` 静默跳过入口**。

安装脚本自动完成：分区格式化 → 硬件适配 → secrets 解密/host key 固化 → 系统安装。安装器会在清盘前预检 `mainUser` 和 `secrets.yaml`。

---

## 日常维护

```bash
./build.sh                 # 日常重建/切换（沿用 .install-profile）
./build.sh --desktop       # 切桌面
./build.sh --headless      # 切回 headless
```

`build.sh` 使用 `path:` 引用仓库，因此会纳入未跟踪的 `local.nix`；直接用裸 `nixos-rebuild --flake .#nixos` 会忽略 `local.nix`，不要这样用。

### 编辑 secrets

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#vim -c \
  sh -c 'export SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key"; EDITOR=vim sops secrets/secrets.yaml'
```

修改后执行 `./build.sh`。Docker 日常命令使用 `sudo docker ...`（主用户不在 docker 组）。

### 升级与回滚

```bash
nix flake update
./build.sh

sudo nixos-rebuild switch --rollback
# 或重启时在 GRUB 选择旧 generation
```

---

## 备份、重装与换机

必须区分三类 key：

| 数据 | 用途 |
|---|---|
| `ssh_host_ed25519_key` | sops 解密身份 |
| `sops-backup_ed25519` | 第二解密路径 |
| 签名 key/口令 | P0 归档签名，不是安装必需 |

当前本机 P0 备份：

```text
/root/nixos-p0-backup/
```

远端第二位置：

```text
wbb@10.65.4.29:/home/wbb/offline-backup/
```

该目录包含加密归档、工具包、签名材料、SSH key 副本和 `MANIFEST.txt`；host key、backup key 和 `local.nix` 在归档内，需先解密归档才能取得。它和 4.29 上的主归档位于同一台主机，**不是异地备份**，条件允许时应复制到外部加密介质。

### 同机重装

1. 恢复 P0 中的 host key；
2. 使用仓库现有 secrets；
3. 恢复 `local.nix`；
4. 执行安装命令。

### 换新机

- 旧机退役：恢复旧 host key，直接安装；
- 新旧并存：生成新 host key，追加 recipient，用 backup key 执行 `sops updatekeys`，再安装。

### key 丢了

- 有 backup key：用 backup key 解密并重新加密；
- host key 和 backup key 都丢失：只能重新生成 secrets，再录入密码、订阅 URL 等。

安装完成后建议重新生成 P0 备份并更新 fingerprint；不要沿用旧机器的 `hardware-configuration.nix`。

---

## 文件系统与目录

`hosts/default/disks.nix` 由 disko 声明：

- EFI 1G FAT32
- btrfs `@root` / `@nix` / `@persist` / `@swap`
- `@persist` 下嵌套 `.snapshots`，供 Snapper 使用
- `/mnt/btrfs-root` 挂载 btrfs 顶层，供快照工具枚举

主要目录：

```text
flake.nix
build.sh
scripts/install.sh
scripts/adapt-hardware.sh
scripts/restore-install.sh
hosts/default/
  configuration.nix
  disks.nix
  local.nix.example
  local.nix              # 未跟踪
  hardware-configuration.nix
modules/nixos/
modules/home/
secrets/
```

swapfile 由 `build.sh` 按内存适配；`hibernate-now` 会在 swap 小于内存时拒绝休眠。

---

## 安全

- `secrets.yaml` 是 sops 密文，可随 Git 提交；host key 和 backup key 不可提交。
- `local.nix` 不入库，需随 P0 备份保存。
- 签名私钥、SSH 私钥的离线副本只能放在受控位置，不能提交到 Git 或放入归档；解密口令独立保存，绝不放入归档或备份目录。
- 当前仓库仅支持 `x86_64-linux`；ARM 需要新增 flake output 和硬件配置。

## 许可

[MIT](LICENSE)。
