#!/usr/bin/env bash
# 从 P0 备份恢复同身份并调用安装脚本。
# 用法: sudo ./scripts/restore-install.sh --p0 /path/to/nixos-p0-backup \
#         --disk /dev/nvme0n1 [--desktop|--headless]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"
source "$SCRIPT_DIR/scripts/common.sh"

P0="${P0:-/root/nixos-p0-backup}"
DISK=""
INSTALL_PROFILE="headless"
CHECK_ONLY=0
FORCE=0

usage() {
  cat <<'EOF'
用法: sudo ./scripts/restore-install.sh [选项]

从 P0 备份恢复 host key 和 local.nix，然后调用 scripts/install.sh。

选项:
  --p0 <目录>        P0 备份目录（默认 /root/nixos-p0-backup）
  -d, --disk <设备>  目标磁盘（安装时必需）
  --desktop          安装桌面配置
  --headless         安装/保持无桌面配置（默认）
  --check-only       只校验 P0 和仓库，不修改 /etc/ssh、不安装
  --force            非 Live 环境或覆盖已有 local.nix 时继续
  -h, --help         显示帮助

说明:
  - 只在 Live ISO 下执行实际恢复；--check-only 可随时运行。
  - P0 必须包含 host-ssh/、local/local.nix 和 SHA256SUMS。
  - 本脚本不生成新 host key，也不执行 sops updatekeys。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --p0)
      [ $# -ge 2 ] || die "--p0 需要目录参数"
      P0="$2"; shift 2 ;;
    --p0=*)
      P0="${1#--p0=}"; shift ;;
    -d|--disk)
      [ $# -ge 2 ] || die "--disk 需要设备参数"
      DISK="$2"; shift 2 ;;
    --disk=*)
      DISK="${1#--disk=}"; shift ;;
    --desktop)
      INSTALL_PROFILE="desktop"; shift ;;
    --headless)
      INSTALL_PROFILE="headless"; shift ;;
    --check-only)
      CHECK_ONLY=1; shift ;;
    --force)
      FORCE=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    --)
      shift; break ;;
    *)
      die "未知参数: $1（使用 --help 查看用法）" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "请使用 sudo 运行"

P0="$(readlink -f "$P0")"
[ -d "$P0" ] || die "P0 目录不存在: $P0"
[ -f "$P0/SHA256SUMS" ] || die "缺少 $P0/SHA256SUMS"
[ -f "$P0/local/local.nix" ] || die "缺少 $P0/local/local.nix"
[ -f "$P0/host-ssh/ssh_host_ed25519_key" ] || die "缺少 P0 ed25519 host key"
[ -f "$P0/host-ssh/ssh_host_ed25519_key.pub" ] || die "缺少 P0 ed25519 host key 公钥"
[ -f "$SCRIPT_DIR/secrets/secrets.yaml" ] || die "仓库缺少 secrets/secrets.yaml"

shopt -s nullglob
HOST_KEYS=("$P0"/host-ssh/ssh_host_*_key)
HOST_PUBS=("$P0"/host-ssh/ssh_host_*.pub)
shopt -u nullglob

[ "${#HOST_KEYS[@]}" -gt 0 ] || die "P0/host-ssh 中没有 host key"
for key in "${HOST_KEYS[@]}"; do
  [ -f "${key}.pub" ] || die "host key 缺少公钥: ${key}.pub"
done

info "校验 P0: $P0"
if ! (cd "$P0" && sha256sum -c SHA256SUMS); then
  die "P0 校验失败，拒绝恢复"
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  info "校验通过；--check-only 不修改 /etc/ssh，不执行安装"
  exit 0
fi

IS_LIVE=0
if [ "$(findmnt -no FSTYPE / 2>/dev/null || true)" = "tmpfs" ] || [ -d /nix/.ro-store ]; then
  IS_LIVE=1
fi
if [ "$IS_LIVE" -eq 0 ] && [ "$FORCE" -ne 1 ]; then
  die "当前不是 Live ISO；如确认要覆盖本机 host key，请加 --force"
fi
if [ "$IS_LIVE" -eq 0 ]; then
  warn "非 Live 环境：即将覆盖 /etc/ssh 下的 host key"
fi

[ -n "$DISK" ] || die "缺少 --disk 参数"
[ -b "$DISK" ] || die "目标磁盘不是块设备: $DISK"

# 保留现有 host key/local.nix，避免误操作后无法恢复。
if compgen -G "/etc/ssh/ssh_host_*" >/dev/null; then
  KEY_BACKUP="/root/restore-install-ssh-$(date +%Y%m%d-%H%M%S)"
  install -d -m700 "$KEY_BACKUP"
  cp -a /etc/ssh/ssh_host_* "$KEY_BACKUP"/
  warn "现有 SSH host key 已备份到 $KEY_BACKUP"
fi

LOCAL_DEST="$SCRIPT_DIR/hosts/$(host_dir)/local.nix"
if [ -e "$LOCAL_DEST" ]; then
  [ "$FORCE" -eq 1 ] || die "已存在 $LOCAL_DEST；确认覆盖请加 --force"
  LOCAL_BACKUP="/root/restore-install-local-$(date +%Y%m%d-%H%M%S).nix"
  install -m600 "$LOCAL_DEST" "$LOCAL_BACKUP"
  warn "现有 local.nix 已备份到 $LOCAL_BACKUP"
fi

info "恢复 SSH host key"
install -d -m700 /etc/ssh
for key in "${HOST_KEYS[@]}"; do
  install -m600 -o root -g root "$key" /etc/ssh/
done
for pub in "${HOST_PUBS[@]}"; do
  install -m644 -o root -g root "$pub" /etc/ssh/
done

OWNER="$(stat -c '%u' "$SCRIPT_DIR")"
GROUP="$(stat -c '%g' "$SCRIPT_DIR")"
info "恢复 $LOCAL_DEST"
install -m600 -o "$OWNER" -g "$GROUP" "$P0/local/local.nix" "$LOCAL_DEST"

info "开始安装: profile=$INSTALL_PROFILE disk=$DISK"
exec "$SCRIPT_DIR/scripts/install.sh" --disk "$DISK" "--$INSTALL_PROFILE"
