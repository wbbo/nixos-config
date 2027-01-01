#!/usr/bin/env bash
# 从备份私钥恢复同身份并调用安装脚本。
# 统一入口: ./build.sh --backup-key /path/to/backup-key -d /dev/nvme0n1 \
#           [--desktop] (默认 headless; Live 环境下 build.sh 自动转入本脚本);
# --check-only 只校验不修改, 可手动直接运行。
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$SCRIPT_DIR"
source "$SCRIPT_DIR/scripts/common.sh"

# VT 控制台提前告知: 中文字形缺失是显示限制, 输出本身完好 (日志/ssh 可读)
tty_is_vt && warn_t "当前为 VT 控制台 (无中文字体), 中文细节将显示为方块; 关键步骤以英文提示。" \
  "NOTE: VT console without CJK fonts — Chinese detail lines show as boxes; key steps are printed in English."

BACKUP_KEY="${BACKUP_KEY:-$SCRIPT_DIR/mihomo/backup-key}"
DISK=""
INSTALL_PROFILE="headless"
CHECK_ONLY=0

usage() {
  cat <<'EOF'
用法: ./build.sh --backup-key <文件> -d <设备> [--desktop]
      (默认 headless, 只有 --desktop 需要明确指定; 统一入口, Live 环境下
       build.sh 自动转入本脚本)
手动调用: sudo ./scripts/restore-install.sh [选项]

从备份私钥恢复 host key，使用仓库中的 local.nix，然后通过 build.sh 调用安装流程。

选项:
  --backup-key <文件> 备份私钥（默认 <仓库>/mihomo/backup-key）
  -d, --disk <设备>  目标磁盘（安装时必需）
  --desktop          安装桌面配置（默认 headless, 只有 --desktop 需要明确指定）
  --check-only       只校验备份私钥和仓库，不修改 /etc/ssh、不安装
  -h, --help         显示帮助

说明:
  - 只在 Live ISO 下执行实际恢复；--check-only 可随时运行。
  - 备份私钥由 mihomo/key.sh 生成。
  - host key 从仓库 secrets/secrets.yaml 解密；该文件保留 host + backup recipients。
  - 本脚本不生成新 host key，也不执行 sops updatekeys。
  - Live 下 build.sh 会自动转发：带 --backup-key 转到本脚本，否则转 install.sh；
    日常环境 build.sh 会直接拒绝 --backup-key 并给出本脚本用法。
  - 与 install.sh 的固化范围一致：恢复 ed25519、rsa、mldsa44 host key
    （存在即恢复）；三类 key 都影响客户端 known_hosts。
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --backup-key)
      [ $# -ge 2 ] || die_t "--backup-key 需要文件参数" "--backup-key requires a file argument"
      BACKUP_KEY="$2"; shift 2 ;;
    --backup-key=*)
      BACKUP_KEY="${1#--backup-key=}"; shift ;;
    -d|--disk)
      [ $# -ge 2 ] || die_t "--disk 需要设备参数" "--disk requires a device argument"
      DISK="$2"; shift 2 ;;
    --disk=*)
      DISK="${1#--disk=}"; shift ;;
    --desktop)
      INSTALL_PROFILE="desktop"; shift ;;
    --headless)
      INSTALL_PROFILE="headless"; shift ;;
    --check-only)
      CHECK_ONLY=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    --)
      shift; break ;;
    *)
      die_t "未知参数: $1（使用 --help 查看用法）" "unknown argument: $1 (see --help)" ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die_t "请使用 sudo 运行" "run with sudo"

BACKUP_KEY="$(readlink -f "$BACKUP_KEY")"
[ -f "$BACKUP_KEY" ] || die_t "备份私钥不存在: $BACKUP_KEY（先运行 mihomo/key.sh）" "backup private key not found: $BACKUP_KEY (run mihomo/key.sh first)"
[ -r "$BACKUP_KEY" ] || die_t "备份私钥不可读: $BACKUP_KEY" "backup private key unreadable: $BACKUP_KEY"
[ -f "$SCRIPT_DIR/secrets/secrets.yaml" ] || die_t "仓库缺少 secrets/secrets.yaml" "repo lacks secrets/secrets.yaml"

# host key 由仓库 secrets/secrets.yaml 恢复；备份私钥不保存明文 host key。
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
      sops --config "$config" -d --extract "[\"ssh-mldsa44-ed25519\"]" "$host_secrets" > "$outdir/ssh_host_mldsa44_ed25519_key"
      sops --config "$config" -d --extract "[\"ssh-mldsa44-ed25519-pub\"]" "$host_secrets" > "$outdir/ssh_host_mldsa44_ed25519_key.pub"
    ' _ "$outdir" "$BACKUP_KEY" "$SCRIPT_DIR/.sops.yaml" "$SCRIPT_DIR/secrets/secrets.yaml"
  local f
  for f in "${HOST_KEY_FILES[@]}" "${HOST_PUB_FILES[@]}"; do
    [ -s "$outdir/$f" ] || die_t "解密后缺少 host key: $f" "host key missing after decrypt: $f"
  done
}

info_t "使用备份私钥: $BACKUP_KEY" "Using backup private key: $BACKUP_KEY"
if [ ! -s "$SCRIPT_DIR/.sops.yaml" ]; then
  die_t "仓库缺少 .sops.yaml" "repo lacks .sops.yaml"
fi

if [ "$CHECK_ONLY" -eq 1 ]; then
  CHECK_DIR="$(mktemp -d)"
  trap 'rm -rf "$CHECK_DIR"' EXIT
  extract_host_keys "$CHECK_DIR"
  info_t "host key 解密校验通过" "host key decrypt check passed"
  info_t "校验通过；--check-only 不修改 /etc/ssh，不执行安装" "check passed; --check-only touches neither /etc/ssh nor installs"
  exit 0
fi

# install.sh 自身也拒绝非 Live 环境；这里提前失败，避免先改 /etc/ssh
# 再被 install.sh 拒绝。
if [ "$(findmnt -no FSTYPE / 2>/dev/null || true)" != "tmpfs" ] \
   && [ ! -d /nix/.ro-store ]; then
  die_t "非 Live ISO：install.sh 会拒绝执行；--check-only 可单独校验备份私钥" "not a Live ISO: install.sh would refuse; use --check-only to verify the key alone"
fi

[ -n "$DISK" ] || die_t "缺少 --disk 参数" "--disk is required"
[ -b "$DISK" ] || die_t "目标磁盘不是块设备: $DISK" "target disk is not a block device: $DISK"

LOCAL_DEST="$SCRIPT_DIR/hosts/$(host_dir)/local.nix"
[ -f "$LOCAL_DEST" ] || die_t "仓库缺少 $LOCAL_DEST；请先从 hosts/default/local.nix.example 复制并修改" "repo lacks $LOCAL_DEST; copy hosts/default/local.nix.example first"

info_t "目标磁盘: $DISK" "Target disk: $DISK"
info_t "安装 profile: $INSTALL_PROFILE" "Install profile: $INSTALL_PROFILE"
info_t "将恢复 host key:" "Will restore host keys:"
for key in "${HOST_KEY_FILES[@]}"; do
  printf '  %s\n' "$key"
done
if tty_is_vt; then printf 'Will use %s\n' "$LOCAL_DEST"; else printf '将使用 %s\n' "$LOCAL_DEST"; fi
if tty_is_vt; then printf 'Type RESTORE to continue, anything else cancels: '; else printf '输入 RESTORE 继续，其他任意输入取消: '; fi
if ! read -r confirm || [ "$confirm" != "RESTORE" ]; then
  info_t "已取消" "Cancelled"
  exit 0
fi

# 保留现有 host key，安装失败时用于回滚 Live 环境。
KEY_BACKUP=""
if compgen -G "/etc/ssh/ssh_host_*" >/dev/null; then
  KEY_BACKUP="/root/restore-install-ssh-$(date +%Y%m%d-%H%M%S)"
  install -d -m700 "$KEY_BACKUP"
  cp -a /etc/ssh/ssh_host_* "$KEY_BACKUP"/
  warn_t "现有 SSH host key 已备份到 $KEY_BACKUP" "Existing SSH host keys backed up to $KEY_BACKUP"
fi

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
}

cleanup_on_exit() {
  local rc=$?
  if [ "$INSTALL_SUCCEEDED" -ne 1 ]; then
    warn_t "安装未成功，恢复 Live 环境中的 host key" "install failed; restoring the Live env's previous host keys"
    rollback_restore
  fi
  [ -z "$HOST_TMP" ] || rm -rf "$HOST_TMP"
  exit "$rc"
}
trap cleanup_on_exit EXIT

info_t "从仓库 secrets/secrets.yaml 解密 SSH host key" "Decrypting SSH host keys from repo secrets/secrets.yaml"
install -d -m700 /etc/ssh
HOST_TMP="$(mktemp -d)"
extract_host_keys "$HOST_TMP"
for base in "${HOST_KEY_FILES[@]}"; do
  install -m600 -o root -g root "$HOST_TMP/$base" "/etc/ssh/$base"
done
for base in "${HOST_PUB_FILES[@]}"; do
  install -m644 -o root -g root "$HOST_TMP/$base" "/etc/ssh/$base"
done

info_t "使用 $LOCAL_DEST" "Using $LOCAL_DEST"

info_t "开始安装: profile=$INSTALL_PROFILE disk=$DISK" "Starting install: profile=$INSTALL_PROFILE disk=$DISK"
set +e
"$SCRIPT_DIR/build.sh" -d "$DISK" "--$INSTALL_PROFILE"
INSTALL_RC=$?
set -e

if [ "$INSTALL_RC" -eq 0 ]; then
  INSTALL_SUCCEEDED=1
  info_t "build.sh 成功退出" "build.sh exited successfully"
else
  warn_t "build.sh 失败，退出码: $INSTALL_RC" "build.sh FAILED, exit code: $INSTALL_RC"
fi
exit "$INSTALL_RC"
