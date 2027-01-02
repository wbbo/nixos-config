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

前提：Live ISO 中运行；已 clone 本仓库且 `mihomo/key.sh` 已放回 `mihomo/`。

```bash
# 生成 host/user key 和 mihomo/backup-key
bash mihomo/key.sh

# 统一入口 build.sh：Live 环境检测到 --backup-key 自动转入 restore-install.sh
sudo ./build.sh \
  --backup-key /home/wbb/code/nixos-config/mihomo/backup-key \
  --disk /dev/nvme0n1 \
  --desktop
```

流程：校验 backup-key → 从 secrets.yaml 解密 ed25519 host 私钥并推导 `.pub` →
校验 Live ISO → 列出目标盘/profile/指纹（不再要求 RESTORE 确认，清盘确认在
`install.sh`：`[n/Y]` 确认，回车默认 Y）→ 旧 key 备份到 `/root/restore-install-ssh-*` 后恢复 →
转 `build.sh` 安装（成功保留、失败回滚 host key）。

`--check-only` 只校验不改动，任意环境可运行（Live 下也可经 `build.sh
--backup-key <文件> --check-only` 转发）：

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

rsa/mldsa44 不入 secrets，由 sshd 首启自动生成（重装后指纹变化，已接受）。

host key 的事实来源是仓库 `secrets/secrets.yaml`；备份私钥只负责解密该文件。

## 手动解密（脚本不可用时）

backup-key 是 OpenSSH 私钥，先 `ssh-to-age` 转 age key 再经
`SOPS_AGE_KEY_FILE` 提供（实测：`SOPS_AGE_KEY_CMD` 同样可用——sops 会执行该命令并消费
其输出，`nix-shell --run` 嵌套场景也已实测；此前记为「不生效、原因未定位」系误诊——
当时用 Live ISO 烘焙的 host key 解密，被 sops 以 identity mismatch 拒绝，而其错误文案
"Did not find keys in locations" 列表不列 CMD 来源，看起来像 CMD 未被消费。统一用
转换 + `SOPS_AGE_KEY_FILE` 只是工程偏好：少一层引号转义、密钥可先落盘 chmod 600 校验）；
Live ISO 烘焙的 `/etc/ssh` 身份也可能不匹配 recipient#1，故固定走 backup-key
通道）。缺工具先 `nix-shell -p sops ssh-to-age`。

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

`mihomo/` 不入库（gitignore）：`key.sh` 与 `backup-key` 需复制到外部受控位置。
host key 与 backup key 都丢失则现有 secrets 无法解密，只能重建。
