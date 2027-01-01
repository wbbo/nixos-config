# NixOS 恢复说明

> 刷新：2027-01-02；secrets 使用 `s3-*` 密钥名；host key 精简为 ed25519 一对。

## 保留的材料

| 材料 | 说明 |
|---|---|
| `secrets/secrets.yaml` | 业务 secret + ed25519 host 私钥（pub 由私钥推导，不入 secrets）；保留 host + backup 两个 recipient |
| `mihomo/key.sh` | 本机私钥备份脚本（700，gitignore） |
| `mihomo/backup-key` | 由 `key.sh` 生成，`restore-install.sh --backup-key` 使用（600，gitignore） |

`key.sh` 内嵌固定备份私钥，可重复执行，只生成 `mihomo/backup-key`。

## 一键重装（继承旧身份）

前提：

- 在 Live ISO 中运行；
- 已 clone 本仓库，并已把本机的 `mihomo/key.sh` 放回仓库的 `mihomo/`；
- `secrets/secrets.yaml` 在仓库中。

```bash
# 生成 host/user key 和 mihomo/backup-key
bash mihomo/key.sh

# 统一入口 build.sh：Live 环境检测到 --backup-key 自动转入 restore-install.sh
sudo ./build.sh \
  --backup-key /home/wbb/code/nixos-config/mihomo/backup-key \
  --disk /dev/nvme0n1 \
  --desktop
```

脚本流程：

1. 校验备份私钥可读，解密 `secrets/secrets.yaml` 中的 ed25519 host 私钥（唯一 host 条目），并推导出配套 `.pub`。
2. 确认当前是 Live ISO。
3. 显示目标磁盘、profile 和将恢复的 host key。
4. **要求输入 `RESTORE` 确认**；其他输入取消，不修改 `/etc/ssh`。
5. 备份现有 host key 到 `/root/restore-install-ssh-*`。
6. 恢复 host key。
7. 经 `./build.sh -d <盘>` 转入 `scripts/install.sh` 安装；成功保留结果，失败回滚 host key。

只校验、不修改、不安装（校验工具，任意环境可直接运行；Live 下也可经 `./build.sh --backup-key <文件> --check-only` 转发）：

```bash
sudo bash scripts/restore-install.sh \
  --backup-key /home/wbb/code/nixos-config/mihomo/backup-key \
  --check-only
```

`--check-only` 可在非 Live 环境运行；实际恢复模式只接受 Live ISO。

## host key 范围

恢复 ed25519 host 私钥（secrets.yaml 仅存私钥一条；`.pub` 由私钥推导）：

```text
ssh_host_ed25519_key        # 解密自 secrets.yaml
ssh_host_ed25519_key.pub    # ssh-keygen -y 现场推导
```

rsa/mldsa44 不再入 secrets：由 sshd 首启自动生成，重装后指纹会变
（2027-01-02 精简，已确认可接受）。

host key 的事实来源是仓库 `secrets/secrets.yaml`；备份私钥只负责解密该文件。

## 手动解密（脚本不可用时）

backup-key 是 OpenSSH 私钥，sops 不能直接使用：先用 `ssh-to-age` 转成 age
key，再经 `SOPS_AGE_KEY_FILE` 提供身份。实测（sops 3.13.3）两点：①
`SOPS_AGE_KEY_CMD` 环境变量方式不可靠（未生效，原因未定位）；② Live ISO
自带的 `/etc/ssh` 身份不一定匹配 recipient#1（烘焙身份可能不同），因此固定走
backup-key（recipient#2）这条通道。环境里没有 sops/ssh-to-age 时先
`nix-shell -p sops ssh-to-age` 进入再执行。

```bash
cd /path/to/nixos-config
tmp=$(mktemp -d)
ssh-to-age -private-key -i mihomo/backup-key < mihomo/backup-key > "$tmp/agekey"
chmod 600 "$tmp/agekey"
export SOPS_AGE_KEY_FILE="$tmp/agekey"
sops --config .sops.yaml -d --extract '["host-ssh-ed25519"]' secrets/secrets.yaml > "$tmp/ssh_host_ed25519_key"
chmod 600 "$tmp/ssh_host_ed25519_key"
ssh-keygen -y -f "$tmp/ssh_host_ed25519_key" > "$tmp/ssh_host_ed25519_key.pub"
sudo install -d -m700 /etc/ssh
sudo install -m600 "$tmp"/ssh_host_*_key /etc/ssh/
sudo install -m644 "$tmp"/ssh_host_*_key.pub /etc/ssh/
rm -rf "$tmp"
```

## 备份建议

`mihomo/` 被 `.gitignore` 忽略；`key.sh` 和 `backup-key` 必须单独复制到受控位置。当前只有本机一份时，应复制到外部加密介质。host key 和 backup key 都丢失后无法解密现有 secrets，只能重建。
