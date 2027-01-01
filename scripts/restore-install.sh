#!/usr/bin/env bash
# 从 P0 备份恢复同身份并调用安装脚本。
# 用法: sudo ./scripts/restore-install.sh --p0 /path/to/nixos-p0-backup \
#         --disk /dev/nvme0n1 [--desktop|--headless]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"
source "$SCRIPT_DIR/scripts/common.sh"

P0="${P0:-$SCRIPT_DIR/mihomo/nixos-p0-backup}"
DISK=""
INSTALL_PROFILE="headless"
CHECK_ONLY=0
FORCE=0

usage() {
  cat <<'EOF'
用法: sudo ./scripts/restore-install.sh [选项]

从 P0 备份恢复 host key 和 local.nix，然后通过 build.sh 调用安装流程。

选项:
  --p0 <目录>        P0 备份目录（默认 <仓库>/mihomo/nixos-p0-backup）
  -d, --disk <设备>  目标磁盘（安装时必需）
  --desktop          安装桌面配置
  --headless         安装/保持无桌面配置（默认）
  --check-only       只校验 P0 和仓库，不修改 /etc/ssh、不安装
  --force            允许覆盖已有 local.nix（不能绕过 Live ISO 检查）
  -h, --help         显示帮助

说明:
  - 只在 Live ISO 下执行实际恢复；--check-only 可随时运行。
  - P0 必须包含 local/local.nix、sops/备份私钥和 SHA256SUMS。
  - host key 从仓库 secrets/host-ssh.yaml 解密；该文件仅用备份 key 加密。
  - 本脚本不生成新 host key，也不执行 sops updatekeys。
  - Live 下 build.sh 会自动转发：带 --p0 转到本脚本，否则转 install.sh；
    日常环境 build.sh 会直接拒绝 --p0 并给出本脚本用法。
  - 与 install.sh 的固化范围一致：恢复 ed25519、rsa、mldsa44 host key
    （存在即恢复）；三类 key 都影响客户端 known_hosts。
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
[ -f "$SCRIPT_DIR/secrets/host-ssh.yaml" ] || die "仓库缺少 secrets/host-ssh.yaml"
[ -f "$SCRIPT_DIR/secrets/secrets.yaml" ] || die "仓库缺少 secrets/secrets.yaml"
BACKUP_KEY="$P0/sops/sops-backup_ed25519"
[ -f "$BACKUP_KEY" ] || die "缺少 P0 SOPS 备份私钥: $BACKUP_KEY"

# host key 由仓库 secrets/host-ssh.yaml 恢复；P0 不再保存明文 host-ssh/。
# 三类 host key 都会进入客户端 known_hosts，不能只恢复其中一部分。
HOST_KEY_FILES=(ssh_host_ed25519_key ssh_host_rsa_key ssh_host_mldsa44_ed25519_key)
HOST_PUB_FILES=(ssh_host_ed25519_key.pub ssh_host_rsa_key.pub ssh_host_mldsa44_ed25519_key.pub)

extract_host_keys() {
  local outdir="$1"
  install -d -m700 "$outdir"
  nix --extra-experimental-features 'nix-command flakes' \
    shell nixpkgs#sops nixpkgs#ssh-to-age --command bash -c '
      set -euo pipefail
      outdir=$1
      backup_key=$2
      config=$3
      host_secrets=$4
      export SOPS_AGE_KEY_CMD="ssh-to-age -private-key -i $backup_key"
      umask 077
      sops --config "$config" -d --extract "[\"host-ssh-ed25519\"]" "$host_secrets" > "$outdir/ssh_host_ed25519_key"
      sops --config "$config" -d --extract "[\"host-ssh-ed25519-pub\"]" "$host_secrets" > "$outdir/ssh_host_ed25519_key.pub"
      sops --config "$config" -d --extract "[\"host-ssh-rsa\"]" "$host_secrets" > "$outdir/ssh_host_rsa_key"
      sops --config "$config" -d --extract "[\"host-ssh-rsa-pub\"]" "$host_secrets" > "$outdir/ssh_host_rsa_key.pub"
      sops --config "$config" -d --extract "[\"host-ssh-mldsa44-ed25519\"]" "$host_secrets" > "$outdir/ssh_host_mldsa44_ed25519_key"
      sops --config "$config" -d --extract "[\"host-ssh-mldsa44-ed25519-pub\"]" "$host_secrets" > "$outdir/ssh_host_mldsa44_ed25519_key.pub"
    ' _ "$outdir" "$BACKUP_KEY" "$SCRIPT_DIR/.sops.yaml" "$SCRIPT_DIR/secrets/host-ssh.yaml"
  local f
  for f in "${HOST_KEY_FILES[@]}" "${HOST_PUB_FILES[@]}"; do
    [ -s "$outdir/$f" ] || die "解密后缺少 host key: $f"
  done
}

info "校验 P0: $P0"
if ! (cd "$P0" && sha256sum -c SHA256SUMS); then
  die "P0 校验失败，拒绝恢复"
fi

if [ -x "$SCRIPT_DIR/scripts/check-stale-paths.sh" ]; then
  "$SCRIPT_DIR/scripts/check-stale-paths.sh" --p0-dir "$P0" \
    || die "发现旧 P0 路径引用，拒绝继续"
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  CHECK_DIR="$(mktemp -d)"
  trap 'rm -rf "$CHECK_DIR"' EXIT
  extract_host_keys "$CHECK_DIR"
  info "host key 解密校验通过"
  info "校验通过；--check-only 不修改 /etc/ssh，不执行安装"
  exit 0
fi

# install.sh 自身也拒绝非 Live 环境；这里提前失败，避免先改 /etc/ssh
# 再被 install.sh 拒绝。
if [ "$(findmnt -no FSTYPE / 2>/dev/null || true)" != "tmpfs" ] \
   && [ ! -d /nix/.ro-store ]; then
  die "非 Live ISO：install.sh 会拒绝执行；--check-only 可单独校验 P0"
fi

[ -n "$DISK" ] || die "缺少 --disk 参数"
[ -b "$DISK" ] || die "目标磁盘不是块设备: $DISK"

LOCAL_DEST="$SCRIPT_DIR/hosts/$(host_dir)/local.nix"
LOCAL_EXISTED=0
LOCAL_BACKUP=""
if [ -e "$LOCAL_DEST" ]; then
  [ "$FORCE" -eq 1 ] || die "已存在 $LOCAL_DEST；确认覆盖请加 --force"
  LOCAL_EXISTED=1
fi

info "目标磁盘: $DISK"
info "安装 profile: $INSTALL_PROFILE"
info "将恢复 host key:"
for key in "${HOST_KEY_FILES[@]}"; do
  printf '  %s\n' "$key"
done
printf '将覆盖 %s\n' "$LOCAL_DEST"
printf '输入 RESTORE 继续，其他任意输入取消: '
if ! read -r confirm || [ "$confirm" != "RESTORE" ]; then
  info "已取消"
  exit 0
fi

# 保留现有 host key/local.nix，安装失败时用于回滚 Live 环境。
KEY_BACKUP=""
if compgen -G "/etc/ssh/ssh_host_*" >/dev/null; then
  KEY_BACKUP="/root/restore-install-ssh-$(date +%Y%m%d-%H%M%S)"
  install -d -m700 "$KEY_BACKUP"
  cp -a /etc/ssh/ssh_host_* "$KEY_BACKUP"/
  warn "现有 SSH host key 已备份到 $KEY_BACKUP"
fi

if [ "$LOCAL_EXISTED" -eq 1 ]; then
  LOCAL_BACKUP="/root/restore-install-local-$(date +%Y%m%d-%H%M%S).nix"
  install -m600 "$LOCAL_DEST" "$LOCAL_BACKUP"
  warn "现有 local.nix 已备份到 $LOCAL_BACKUP"
fi

OWNER="$(stat -c '%u' "$SCRIPT_DIR")"
GROUP="$(stat -c '%g' "$SCRIPT_DIR")"
INSTALL_SUCCEEDED=0
HOST_TMP=""

rollback_restore() {
  local base pub
  for base in "${HOST_KEY_FILES[@]}"; do
    if [ -n "$KEY_BACKUP" ] && [ -f "$KEY_BACKUP/$base" ]; then
      install -m600 -o root -g root "$KEY_BACKUP/$base" /etc/ssh/
    else
      rm -f "/etc/ssh/$base"
    fi
    pub="$base.pub"
    if [ -n "$KEY_BACKUP" ] && [ -f "$KEY_BACKUP/$pub" ]; then
      install -m644 -o root -g root "$KEY_BACKUP/$pub" /etc/ssh/
    else
      rm -f "/etc/ssh/$pub"
    fi
  done
  if [ "$LOCAL_EXISTED" -eq 1 ] && [ -n "$LOCAL_BACKUP" ]; then
    install -m600 -o "$OWNER" -g "$GROUP" "$LOCAL_BACKUP" "$LOCAL_DEST"
  else
    rm -f "$LOCAL_DEST"
  fi
}

cleanup_on_exit() {
  local rc=$?
  if [ "$INSTALL_SUCCEEDED" -ne 1 ]; then
    warn "安装未成功，恢复 Live 环境中的 host key 和 local.nix"
    rollback_restore
  fi
  [ -z "$HOST_TMP" ] || rm -rf "$HOST_TMP"
  exit "$rc"
}
trap cleanup_on_exit EXIT

info "从仓库 secrets/host-ssh.yaml 解密 SSH host key"
install -d -m700 /etc/ssh
HOST_TMP="$(mktemp -d)"
extract_host_keys "$HOST_TMP"
for base in "${HOST_KEY_FILES[@]}"; do
  install -m600 -o root -g root "$HOST_TMP/$base" "/etc/ssh/$base"
done
for base in "${HOST_PUB_FILES[@]}"; do
  install -m644 -o root -g root "$HOST_TMP/$base" "/etc/ssh/$base"
done

info "恢复 $LOCAL_DEST"
install -m600 -o "$OWNER" -g "$GROUP" "$P0/local/local.nix" "$LOCAL_DEST"

info "开始安装: profile=$INSTALL_PROFILE disk=$DISK"
set +e
"$SCRIPT_DIR/build.sh" -d "$DISK" "--$INSTALL_PROFILE"
INSTALL_RC=$?
set -e

if [ "$INSTALL_RC" -eq 0 ]; then
  INSTALL_SUCCEEDED=1
  info "build.sh 成功退出"
else
  warn "build.sh 失败，退出码: $INSTALL_RC"
fi
exit "$INSTALL_RC"
