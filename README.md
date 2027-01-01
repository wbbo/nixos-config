# nixos-config

基于 **NixOS 26.11 Flakes** 的桌面/无桌面配置：Niri + Noctalia、btrfs + disko、sops-nix secrets、impermanence 家目录持久化。模块细节见 `AGENTS.md` 与 `doc/`。

- 本机定制：未跟踪的 `hosts/default/local.nix`（模板 `hosts/default/local.nix.example`）
- secrets：`secrets/secrets.yaml`（sops 密文）
- 安装：Live ISO + `./build.sh`
- 日常变更：`./build.sh`

## 安装

要求：**x86_64、EFI 启动、联网**；目标盘会被整盘清空。当前不支持 ARM。

### 重装/换盘（推荐）

适用于旧机退役、新机继承旧 host key。前提：Live ISO 已 clone 仓库，P0 已解包。

```bash
sudo ./build.sh \
  --p0 /path/to/nixos-p0-backup \
  --disk /dev/nvme0n1 \
  --desktop
```

`build.sh` 在 Live 环境检测到 `--p0` 即转入 `scripts/restore-install.sh`（直接调用该脚本等价）：校验 P0 的 `SHA256SUMS`、恢复 host key/`local.nix`，再通过 `build.sh` 调用 `install.sh`；覆盖前要求输入 `RESTORE`，失败会回滚。它不生成新 host key，也不改 `.sops.yaml`。默认 headless；只校验可加 `--check-only`。

### 全新安装/新 host key

```bash
git clone https://github.com/<你的GitHub用户名>/nixos-config.git ~/nixos-config
cd ~/nixos-config
cp hosts/default/local.nix.example hosts/default/local.nix
$EDITOR hosts/default/local.nix
```

修改 `hostName`、`mainUser`。`local.nix` 不入库；不要复制旧机器的 `hardware-configuration.nix`。

若仓库已有其他机器的 secrets，先生成新 host key，把 age 公钥追加到 `.sops.yaml`，再用 backup key 重加密：

```bash
sudo ssh-keygen -A
NEW_AGE=$(nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#ssh-to-age -c ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub)

SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i <backup-key>" \
  nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age -c sops updatekeys secrets/secrets.yaml
```

必须保留 `.sops.yaml` 中原有 backup recipient。旧 host key 和 backup key 都没有时，只能重建 secrets：

```bash
cp secrets/secrets.template.yaml secrets/secrets.yaml
```

然后填写 `main-user-password`、`mihomo-api-secret`、`github-username`、`github-token` 等字段并 sops 加密。

安装：

```bash
./build.sh -d /dev/nvme0n1           # 默认 headless
./build.sh -d /dev/nvme0n1 --desktop # 桌面
```

`build.sh` 会显示磁盘型号并要求完整输入设备路径或 `YES`；没有 `-f` 静默跳过。清盘前会预检 `mainUser` 和 secrets。

## 日常维护

```bash
./build.sh                 # 重建/切换（沿用 .install-profile）
./build.sh --desktop       # 切桌面
./build.sh --headless      # 切回 headless
```

`build.sh` 使用 `path:` 引用仓库，会纳入未跟踪的 `local.nix`；裸 `nixos-rebuild --flake .#nixos` 会忽略它。

编辑 secrets：

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#vim -c \
  sh -c 'export SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key"; EDITOR=vim sops secrets/secrets.yaml'
```

修改后 `./build.sh`。Docker 使用 `sudo docker ...`。

升级与回滚：

```bash
nix flake update
./build.sh
sudo nixos-rebuild switch --rollback
```

## 备份与恢复

关键材料：

| 数据 | 用途 |
|---|---|
| `ssh_host_ed25519_key` | sops 解密身份 |
| `sops-backup_ed25519` | 第二解密路径（`/home/wbb/code/nixos-config/mihomo/nixos-p0-backup/sops/sops-backup_ed25519`） |
| 签名 key/口令 | P0 归档签名，不是安装必需 |

本机 P0（`mihomo/` 被 `.gitignore` 忽略，`git clone` 不会带回）：

```text
/home/wbb/code/nixos-config/mihomo/nixos-p0-backup/
```

当前只有本机一份；应复制到外部加密介质。host key 和 backup key 都丢失时无法解密现有 secrets，只能重建。

## 旧 P0 路径检查

扫描仓库：

```bash
./scripts/check-stale-paths.sh
```

扫描 P0 目录：

```bash
sudo ./scripts/check-stale-paths.sh --p0-dir /home/wbb/code/nixos-config/mihomo/nixos-p0-backup
```

负向测试：临时写入旧路径，确认脚本返回 `STALE_COUNT=1` 和 `RC=1`：

```bash
tmp=$(mktemp -d)
legacy_prefix=/root/sops-backup-
legacy_path="${legacy_prefix}offline"
printf '%s\n' "$legacy_path" > "$tmp/stale.txt"
./scripts/check-stale-paths.sh --no-repo --p0-dir "$tmp"
echo "RC=$?"
rm -rf "$tmp"
```

CI 和 `restore-install.sh --check-only` 已自动执行该检查。

## 文件系统与安全

`hosts/default/disks.nix` 由 disko 管理：

- EFI 1G FAT32
- btrfs `@root` / `@nix` / `@persist` / `@swap`
- `@persist` 下嵌套 `.snapshots` 供 Snapper 使用
- `/mnt/btrfs-root` 挂载 btrfs 顶层

swapfile 由 `build.sh` 按内存适配；`hibernate-now` 会在 swap 小于内存时拒绝休眠。

- secrets 是 sops 密文，可提交；host key 只以 `secrets/host-ssh.yaml` 的 backup-only 密文提交，backup key 不可提交。
- `local.nix` 不入库，需随 P0 保存。
- 签名私钥/SSH 私钥只能放在受控位置；解密口令不放入归档或备份目录。
- 仅支持 `x86_64-linux`；ARM 需要新增 flake output 和硬件配置。

## 许可

[MIT](LICENSE)。
