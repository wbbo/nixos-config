#!/usr/bin/env bash
# 检查仓库和已解包的 P0 目录中是否残留旧 backup key 路径。
# 用法:
#   scripts/check-stale-paths.sh
#   sudo scripts/check-stale-paths.sh --p0-dir /home/wbb/code/nixos-config/mihomo/nixos-p0-backup
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
LEGACY_ROOT="/root/sops-backup-"
LEGACY_PATH="${LEGACY_ROOT}offline"
SCAN_REPO=1
P0_DIRS=()
STALE_COUNT=0

usage() {
  cat <<'EOF'
用法: scripts/check-stale-paths.sh [选项]

扫描仓库 tracked 文件和 P0 解包目录中的旧 backup key 路径。

选项:
  --p0-dir <目录>   额外扫描一个已解包的 P0 目录，可重复
  --no-repo         不扫描仓库
  -h, --help        显示帮助

退出码: 0 无残留；1 发现残留或参数错误
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --p0-dir)
      [ $# -ge 2 ] || { echo "缺少 --p0-dir 参数" >&2; exit 1; }
      P0_DIRS+=("$2")
      shift 2 ;;
    --p0-dir=*)
      P0_DIRS+=("${1#--p0-dir=}")
      shift ;;
    --no-repo)
      SCAN_REPO=0
      shift ;;
    -h|--help)
      usage
      exit 0 ;;
    *)
      echo "未知参数: $1" >&2
      usage >&2
      exit 1 ;;
  esac
done

scan_grep() {
  local file="$1" out
  if out="$(grep -nHF -- "$LEGACY_PATH" "$file" 2>/dev/null)"; then
    while IFS= read -r line; do
      echo "STALE_REFERENCE=$line"
      STALE_COUNT=$((STALE_COUNT + 1))
    done <<< "$out"
  fi
}

if [ "$SCAN_REPO" -eq 1 ]; then
  git -C "$SCRIPT_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1 \
    || { echo "不在 Git 仓库内，无法扫描仓库" >&2; exit 1; }

  mapfile -d '' FILES < <(git -C "$SCRIPT_DIR" ls-files -z)
  for f in "${FILES[@]}"; do
    scan_grep "$SCRIPT_DIR/$f"
  done
fi

for dir in "${P0_DIRS[@]}"; do
  [ -d "$dir" ] || { echo "P0 目录不存在: $dir" >&2; exit 1; }
  [ -r "$dir" ] || { echo "P0 目录不可读: $dir（需要 sudo）" >&2; exit 1; }
  while IFS= read -r -d '' f; do
    scan_grep "$f"
  done < <(find "$dir" -type f -print0)
done

echo "STALE_COUNT=$STALE_COUNT"
if [ "$STALE_COUNT" -ne 0 ]; then
  exit 1
fi
