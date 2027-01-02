# nixos-config

基于 **NixOS 26.11 Flakes** 的桌面/无桌面配置：Niri + Noctalia、btrfs + disko、sops-nix secrets、impermanence 家目录持久化。模块细节见 `AGENTS.md` 与 `doc/`。

- 本机定制：未跟踪的 `hosts/default/local.nix`（模板 `hosts/default/local.nix.example`）
- secrets：`secrets/secrets.yaml`（sops 密文）
- 安装：Live ISO + `./build.sh`
- 日常变更：`./build.sh`

## 安装

要求：**x86_64、EFI 启动、联网**；目标盘会被整盘清空。当前不支持 ARM。

### 重装/换盘（推荐）

适用于旧机退役、新机继承旧 host key。前提：Live ISO 已 clone 仓库，已从本机密钥备份执行 `mihomo/key.sh` 生成 `mihomo/backup-key`。

```bash
sudo ./build.sh \
  --backup-key /path/to/nixos-config/mihomo/backup-key \
  --disk /dev/nvme0n1 \
  --desktop
```

Live 环境检测到 `--backup-key` 即转入 `scripts/restore-install.sh`：解密 secrets.yaml、恢复 host key，用仓库 `local.nix` 经 `install.sh` 安装；清盘前在 `install.sh` 做 `[n/Y]` 确认（回车默认 Y），失败回滚；不生成新 host key、不改 `.sops.yaml`。默认 headless（`--minimal` 更精简），`--check-only` 只校验（底层脚本仅供调试）。

### 全新安装/新 host key

```bash
git clone https://github.com/<你的GitHub用户名>/nixos-config.git ~/nixos-config
cd ~/nixos-config
cp hosts/default/local.nix.example hosts/default/local.nix
$EDITOR hosts/default/local.nix
```

修改 `hostName`、`mainUser`。`local.nix` 不入库；不要复制旧机器的 `hardware-configuration.nix`。

若仓库已有其他机器的 secrets：生成新 host key，新 age 公钥追加进 `.sops.yaml` 后用 backup key 重加密（backup 私钥先 `ssh-to-age` 转 age key 再 `SOPS_AGE_KEY_FILE` 提供，详见 [doc/restore.md](doc/restore.md) 手动解密段）：

```bash
sudo ssh-keygen -A
NEW_AGE=$(nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#ssh-to-age -c ssh-to-age -i /etc/ssh/ssh_host_ed25519_key.pub)

T=$(mktemp -d) && nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age -c sh -c "ssh-to-age -private-key -i <backup-key> \
  > $T/k && chmod 600 $T/k && SOPS_AGE_KEY_FILE=$T/k sops updatekeys secrets/secrets.yaml"
```

必须保留 `.sops.yaml` 原有 backup recipient。两者都丢失时只能重建：`cp secrets/secrets.template.yaml secrets/secrets.yaml`，然后填写 `main-user-password`、`github-username`、`github-token` 等字段并 sops 加密。

安装：

```bash
./build.sh -d /dev/nvme0n1           # 默认 headless
./build.sh -d /dev/nvme0n1 --desktop # 桌面
./build.sh -d /dev/nvme0n1 --minimal # 最小层 (最快)
```

`build.sh` 会显示磁盘型号并做 `[n/Y]` 确认（回车默认 Y）；没有 `-f` 静默跳过。清盘前会预检 `mainUser` 和 secrets。

## 日常维护

```bash
./build.sh                 # 重建/切换（默认 headless）
./build.sh --desktop       # 切到桌面
./build.sh --minimal       # 最小层
```

`build.sh` 使用 `path:` 引用仓库，会纳入未跟踪的 `local.nix`；裸 `nixos-rebuild --flake .#nixos` 与 `nix eval .#…` 走 Git 树快照，会忽略它（`local.nix` 被 gitignore；此时 `mainUser` 回落 `user` 等默认值，求值结果与最终产物不一致）。在仓库里做手工求值/排查请同样用 `nix eval "path:$PWD#…"` 对齐语义。

编辑 secrets：

```bash
sudo nix --extra-experimental-features 'nix-command flakes' \
  shell nixpkgs#sops nixpkgs#ssh-to-age nixpkgs#vim -c \
  sh -c 'K=$(mktemp -d)/k; ssh-to-age -private-key -i /etc/ssh/ssh_host_ed25519_key < /etc/ssh/ssh_host_ed25519_key > $K && chmod 600 $K && SOPS_AGE_KEY_FILE=$K EDITOR=vim sops secrets/secrets.yaml'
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
| `secrets/secrets.yaml` | 业务 secret + ed25519 host key；host + backup recipients |
| `mihomo/key.sh` | 本机私钥备份脚本（700，gitignore） |
| `mihomo/backup-key` | 由 `key.sh` 生成，供 `restore-install.sh --backup-key` 使用 |

`mihomo/` 被 `.gitignore` 忽略；`key.sh` 和 `backup-key` 必须单独复制到受控位置。完整恢复步骤见 [doc/restore.md](doc/restore.md)。

当前只有本机一份；应复制到外部加密介质。host key 和 backup key 都丢失时无法解密现有 secrets，只能重建。

## 文件系统与安全

`hosts/default/disks.nix` 由 disko 管理：

- EFI 1G FAT32
- btrfs `@root` / `@nix` / `@persist` / `@swap`
- `@persist` 下嵌套 `.snapshots` 供 Snapper 使用
- `/mnt/btrfs-root` 挂载 btrfs 顶层

swapfile 由 `build.sh` 按内存适配；`hibernate-now` 会在 swap 小于内存时拒绝休眠。

- secrets 密文可提交（backup key 除外）；`local.nix`、签名/SSH 私钥不入库不进备份，解密口令不进归档。
- 仅支持 `x86_64-linux`；ARM 需要新增 flake output 和硬件配置。

## 许可

[MIT](LICENSE)。
