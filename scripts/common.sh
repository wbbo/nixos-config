#!/usr/bin/env bash
# 公共函数库: install.sh / scripts/adapt-hardware.sh / build.sh source 复用。
# 依赖调用者先定义 SCRIPT_DIR (仓库根目录绝对路径), 再 source 本文件:
#   source "$SCRIPT_DIR/scripts/common.sh"

# 彩色输出 (统一三个脚本风格)
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
info() { echo -e "${GREEN}==>${NC} $*"; }
warn() { echo -e "${YELLOW}⚠${NC}  $*"; }
die()  { echo -e "${RED}✗${NC}  $*" >&2; exit 1; }

# ---- 双语输出: VT 控制台无 CJK 字形, 关键信息切英文 (2027-01) ----
# Linux VT 控制台字体固定 512 字形位, 内核字体不含汉字: Live ISO 在 VMware/
# 物理控制台上跑安装时, 中文一律显示为方块 (实测)。ssh (/dev/pts/N) 与图形
# 终端由终端侧渲染, 中文正常; 无 tty (重定向进日志) 也按中文处理, 保证
# install.log 始终是完整中文。只给关键横幅/确认提示/致命错误双语, 细节信息
# 保持中文 (通过 ssh 或看日志阅读), 避免全量维护两套文案。
tty_is_vt() {
  case "$(tty 2>/dev/null)" in
    /dev/tty[0-9]*) return 0 ;;
    *) return 1 ;;
  esac
}
# t <中文> <英文>: VT 控制台输出英文, 其余 (ssh/图形终端/日志) 输出中文。
t() {
  if tty_is_vt; then
    printf '%s\n' "$2"
  else
    printf '%s\n' "$1"
  fi
}
# 双语变体: info_t/warn_t/die_t <中文> <英文>
info_t() { info "$(t "$1" "$2")"; }
warn_t() { warn "$(t "$1" "$2")"; }
die_t()  { die  "$(t "$1" "$2")"; }

# 从 flake.nix 解析主机名 (let hostName, 覆盖 default)
# 注意 || true: set -euo pipefail 下 grep 无匹配会让命令替换静默终止整个脚本,
# 导致 :-nixos 兜底不可达
host_name() {
  local n
  n="$(grep -oP 'hostName = "\K[^"]+' "$SCRIPT_DIR/flake.nix" 2>/dev/null | head -1 || true)"
  echo "${n:-nixos}"
}

# 从 flake.nix 解析主机目录 (let hostDir, 覆盖 default)
host_dir() {
  local d
  d="$(grep -oP 'hostDir = "\K[^"]+' "$SCRIPT_DIR/flake.nix" 2>/dev/null | head -1 || true)"
  echo "${d:-default}"
}

# ---- 休眠开关 + swapfile 目标 (2027-01) ----
# local.nix 的 hibernate.enable (默认 false): false → 目标 max(RAM/2, 1G)
# (内核休眠镜像 LZO 压缩, 常规用量放得下); true → 目标 = RAM 等大 (全量保守线)。
# 三端消费 (adapt-hardware.sh 重写 disks.nix / build.sh 漂移块 / boot.nix
# hibernate-now 运行时检查), 公式必须一致 —— 改这里即同步 bash 两端;
# boot.nix 侧同公式硬编码 (nix 构建期拿不到 bash helper)。
hibernate_enabled() {
  local local_nix v
  local_nix="$SCRIPT_DIR/hosts/$(host_dir)/local.nix"
  [ -f "$local_nix" ] || { echo false; return; }
  v="$(grep -oP 'hibernate\.enable[[:space:]]*=[[:space:]]*(lib\.mkForce[[:space:]]*)?\K(true|false)' "$local_nix" 2>/dev/null | head -1 || true)"
  echo "${v:-false}"
}

# swap_target_g <MEM_MB>: 按 hibernate.enable 算 swapfile 目标 GiB (整数)
swap_target_g() {
  local mem_mb="${1:?swap_target_g 需要 MEM_MB}"
  if [ "$(hibernate_enabled)" = "true" ]; then
    echo $(( (mem_mb + 1023) / 1024 ))          # ceil(RAM), 休眠全量线
  else
    local half=$(( (mem_mb + 2047) / 2048 ))    # ceil(RAM/2)
    [ "$half" -lt 1 ] && half=1                 # 下限 1G
    echo "$half"
  fi
}

# 替换文件内容但永不改变其属主/属组 (无论 root 还是普通用户运行):
# 已存在的文件直接截断写同一个 inode, 属主不变; 文件不存在时新建后对齐
# 仓库根目录属主 (install.sh 全新安装场景, 其仓库属 root)。内容从 stdin 读入。
# 替代 sed -i / cat >: 二者经"临时文件 + rename"会换 inode, 属主随运行者漂移
# —— root 跑过一次适配后, 普通用户 rebuild 就"权限不够"。
replace_preserving_owner() {
  local file="$1" owner=""
  [ -e "$file" ] && owner="$(stat -c %u:%g "$file" 2>/dev/null || true)"
  cat > "$file"
  if [ -z "$owner" ]; then
    owner="$(stat -c %u:%g "${SCRIPT_DIR:-.}" 2>/dev/null || echo 0:0)"
    chown "$owner" "$file" 2>/dev/null || true
  fi
}

# sed -E 就地替换 (保属主): 先把 sed 输出完整落到临时文件, 再经
# replace_preserving_owner 写回目标。不能直接 `sed "$file" | replace "$file"`:
# 管道两侧并发, 左 sed 读目标、右 cat 截断目标, 顺序无保证 —— 内存紧张 (Live CD
# 安装期) 时 cat 的 O_TRUNC 可能先于 sed 的 open+read, 目标被清成 0 字节
# (boot.nix 曾因此被清空, nixos-install 求值报 syntax error)。临时文件中转后,
# 写回时数据已就绪且不再读目标, 竞态彻底消除。
sed_replace() {
  local expr="$1" file="$2" tmp rc
  tmp="$(mktemp "${TMPDIR:-/tmp}/sed-replace.XXXXXX")" || return 1
  if sed -E "$expr" "$file" >"$tmp"; then
    replace_preserving_owner "$file" <"$tmp"
    rc=$?
  else
    rc=1
  fi
  rm -f "$tmp"
  return "$rc"
}

# 注入 resume_offset 数值到 boot.nix (adapt-hardware.sh 常规 rebuild 与
# install.sh disko 后补探共用): 仅替换数值, 其余内容不动; 注入失败非零退出,
# 由调用方决定降级方式 (set -e 环境下勿裸调用)
inject_resume_offset() {
  local offset="$1" cfg="$SCRIPT_DIR/modules/nixos/boot/boot.nix"
  sed_replace "s|resume_offset=[0-9]+|resume_offset=${offset}|" "$cfg"
}

# 还原 adapt-hardware.sh 产生的配置改动 (hardware-configuration.nix + disks.nix
# + boot.nix 的 resume_offset): 适配是构建期临时状态 (rebuild/install 构建时生效,
# 系统已固化), 完成后还原保持仓库干净 (分发模板语义); 精确限定三个文件,
# 不碰 local.nix 等用户改动。失败时静默保留改动 (便于排障)。
#
# 还原源是 adapt_backup 存的「适配前原样内容」, 不是 git HEAD: 工作区若有
# 未提交改动, git restore --worktree 会把它们一并抹掉 (2026-12-23 实际发生:
# boot.nix 的 NixOS 26.11 迁移改动被 build.sh 的还原钩子还原成 HEAD 旧版,
# 下次构建才以 boot.initrd.systemd.enable 断言失败). 只有备份目录不存在时
# 才退回 git restore 兜底。
# 属主契约: 写回原 inode (cat > 文件) 不换属主; 逐文件记录 restore 前属主并
# 原样恢复 —— 无论运行者是 root 还是普通用户, 属主/属组始终不变。
adapt_backup_dir() {
  local gd
  gd="$(git rev-parse --git-dir 2>/dev/null || true)"
  [ -n "$gd" ] || gd="${SCRIPT_DIR:-.}/.git"
  case "$gd" in /*) ;; *) gd="$(pwd)/$gd" ;; esac
  printf '%s/adapt-orig' "$gd"
}

# 在 adapt-hardware.sh 改写三个文件之前调用: 快照原样内容到 .git/adapt-orig。
# 用 .ready 标记快照完整（否则无法区分「没备份过」和「适配前文件不存在」）。
# 若发现上次适配留下的 .ready，说明上次在 restore 前被 SIGKILL/断电中断：
# 先把旧快照还原，绝不能把已适配文件当成原始文件重新备份。
# 删除 .git/adapt-orig: root 跑过 build/install 后目录可能属 root,
# 普通用户后续构建需要 sudo 兜底；build.sh 已提前 sudo -v 预热。
remove_adapt_tree() {
  local path="$1"
  rm -rf "$path" 2>/dev/null && return 0
  sudo -n rm -rf "$path" 2>/dev/null && return 0
  return 1
}

adapt_backup() {
  local dir f b owner
  dir="$(host_dir)"
  b="$(adapt_backup_dir)"
  if [ -f "$b/.ready" ]; then
    warn "检测到上次适配未正常还原, 先恢复旧备份再重新适配"
    restore_adapt
    if [ -f "$b/.ready" ]; then
      die "上次适配备份还原失败 ($b/.ready 仍存在), 请人工检查后再构建"
    fi
  fi
  remove_adapt_tree "$b" \
    || die "无法清理适配备份目录 $b (权限异常), 请人工检查"
  mkdir -p "$b"
  for f in "hosts/${dir}/hardware-configuration.nix" "hosts/${dir}/disks.nix" \
           "modules/nixos/boot/boot.nix"; do
    if [ -f "$f" ]; then
      mkdir -p "$b/$(dirname "$f")"
      cp -p "$f" "$b/$f"
    fi
  done
  : > "$b/.ready"
  # root 跑 build/install 时把备份交还给仓库属主, 避免下次普通用户 rm 不掉。
  if [ "$(id -u)" = 0 ]; then
    owner="$(stat -c %u:%g "$(git rev-parse --git-dir 2>/dev/null || echo .git)" 2>/dev/null || true)"
    [ -n "$owner" ] && chown -R "$owner" "$b" 2>/dev/null || true
  fi
}

restore_adapt() {
  local dir root_dir f owner b failed=0
  dir="$(host_dir)"
  root_dir="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  b="$(adapt_backup_dir)"
  for f in "hosts/${dir}/hardware-configuration.nix" "hosts/${dir}/disks.nix" \
           "modules/nixos/boot/boot.nix"; do
    owner="$(stat -c %u:%g "$f" 2>/dev/null || true)"
    [ -n "$owner" ] || owner="$(stat -c %u:%g "$root_dir" 2>/dev/null || true)"
    if [ -f "$b/.ready" ]; then
      if [ -f "$b/$f" ]; then
        cat "$b/$f" > "$f" 2>/dev/null || cp -p "$b/$f" "$f" || failed=1
      else
        # 适配前该文件不存在（如首次生成 hardware-configuration.nix）
        rm -f "$f" 2>/dev/null || true
      fi
    else
      git restore --worktree "$f" 2>/dev/null || true
    fi
    [ -n "$owner" ] && [ -e "$f" ] && chown "$owner" "$f" 2>/dev/null || true
  done
  # 只有全部还原成功才清标记；失败则保留备份，下一次 adapt_backup 会重试。
  if [ "$failed" = 0 ]; then
    rm -f "$b/.ready" 2>/dev/null || sudo -n rm -f "$b/.ready" 2>/dev/null || failed=1
  fi
  return "$failed"
}
