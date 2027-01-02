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
  v="$(sed 's/#.*//' "$local_nix" | grep -oP 'hibernate\.enable[[:space:]]*=[[:space:]]*(lib\.mkForce[[:space:]]*)?\K(true|false)' 2>/dev/null | head -1 || true)"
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

# ---- 仓库自带 mihomo (可选): 安装最前置代理 (2027-01 抽出, restore/install 共用) ----
# 原 install.sh 阶段1 的块, 抽为公共函数: restore-install.sh 解密 host key 的
# nix shell 拉取 (sops ~49MB, cache.nixos.org) 发生在 install.sh 之前, 此时
# 就要先用仓库自带 mihomo 拉起代理, 否则该步直连很慢 (2027-01 实测)。
setup_install_mihomo() {
# ---- 仓库自带 mihomo (可选): 安装最前置代理 ----
# mihomo/ (静态链接二进制 + 完整配置, gitignored, 使用者自行放置到仓库根) 存在时,
# 在安装流程最前面拉起, 并把本次安装的全部网络拉取 (disko/nixos-install/sops
# shell 等所有 nix 子进程) 导到它的 mixed-port 7890 —— Live CD 直连被墙环境
# (GitHub/nix cache 等) 靠它出网。拉起失败不阻断安装 (仅失去代理, 直连可用时
# 照常); 安装结束不 kill, 进程随 Live CD 会话结束 (reboot) 自然消失。
# 走显式代理环境变量而非依赖 TUN 透明接管: Live CD 的 /etc/resolv.conf 默认
# 指向网关 DNS, 解析返回真实 IP, TUN 侧只见 IP 按地址分流会误判直连 (实测
# cache.nixos.org 经 TUN 直连超时, 同节点显式代理传域名则 200 —— mihomo 按
# 域名规则兜底走代理); 脚本会在 mihomo 就绪后把 /etc/resolv.conf 指向
# 127.0.0.1 (NM 覆盖时仅告警, 环境变量兜底), TUN + 显式代理双通道出网。
MIHOMO_DIR="$SCRIPT_DIR/mihomo"
# 二进制经 scp/解压等方式拷入易丢可执行位 (gitignored 不受 git 管理), 存在即补
# (脚本体已强制 root, chmod 必成功; 失败仅回退原 -x 判据)
if [ -f "$MIHOMO_DIR/mihomo" ] && [ ! -x "$MIHOMO_DIR/mihomo" ]; then
  chmod +x "$MIHOMO_DIR/mihomo" 2>/dev/null || true   # set -e 下失败只回退 -x 判据
fi
if [ -x "$MIHOMO_DIR/mihomo" ]; then
  if ss -tln 2>/dev/null | grep -q ':7890 '; then
    info_t "mihomo 已在运行 (port 7890), 复用为安装代理" "mihomo already running (port 7890); reusing as install proxy"
    export_use_mihomo=1
  else
    info_t "检测到仓库自带 mihomo, 启动安装期代理..." "bundled mihomo found; starting install-time proxy..."
    nohup ./mihomo/mihomo -d ./mihomo >mihomo/mihomo.log 2>&1 &
    # 等待 mix-port 就绪 (最多 ~5s); if 形式防 grep 不匹配触发 set -e 退出
    for i in 1 2 3 4 5; do
      if ss -tln 2>/dev/null | grep -q ':7890 '; then
        break
      fi
      sleep 1
    done
    if ss -tln 2>/dev/null | grep -q ':7890 '; then
      info_t "mihomo 就绪: TUN + mixed-port 7890 (日志: mihomo/mihomo.log)" "mihomo ready: TUN + mixed-port 7890 (log: mihomo/mihomo.log)"
      export_use_mihomo=1
    else
      warn_t "mihomo 5s 内未就绪 (架构不符/配置错误?), 安装继续 (无代理)" "mihomo not ready in 5s (arch mismatch/bad config?); continuing without proxy"
      warn_t "  排查: cat $MIHOMO_DIR/mihomo.log" "  debug: cat $MIHOMO_DIR/mihomo.log"
    fi
  fi
  if [ "${export_use_mihomo:-0}" = 1 ]; then
    # Live CD 防火墙默认拒绝入站 (NixOS networking.firewall 默认开启, ISO 只读
    # 无法改 allowedTCPPorts), 运行时 iptables 放行代理/控制端口供 LAN 访问;
    # 失败不阻断 (仅 LAN 不可达, 本机代理不受影响)
    if command -v iptables >/dev/null 2>&1 \
       && iptables -I INPUT -p tcp --dport 7890 -j ACCEPT 2>/dev/null \
       && iptables -I INPUT -p tcp --dport 9090 -j ACCEPT 2>/dev/null; then
      info_t "防火墙已放行入站 7890/9090 (tcp), LAN 可访问" "firewall opened for inbound 7890/9090 (tcp); LAN reachable"
      # 7890: 模板 allow-lan: true, mihomo 绑全部接口, iptables 放行即通。
      # 9090: 控制 API 在 config.yaml 只绑 127.0.0.1:9090 (回环), LAN 面板访问
      # 经 PREROUTING DNAT 转到回环; conntrack 自动回程, 无需额外规则。失败仅
      # LAN 面板不可达, 本机 API/代理不受影响。Live CD 重启后规则消失 (临时)。
      # DNAT 到 127.0.0.1 的包默认被内核判 martian 丢弃 (route_localnet=0),
      # LAN→:9090 静默不通 (实测踩坑); 显式放行 127/8 经非 lo 接口
      sysctl -w net.ipv4.conf.all.route_localnet=1 >/dev/null 2>&1 \
        || warn_t "route_localnet=1 设置失败, LAN 访问面板可能不通" "route_localnet=1 failed; LAN panel access may not work"
      if iptables -t nat -A PREROUTING -p tcp --dport 9090 \
           -j DNAT --to-destination 127.0.0.1:9090 2>/dev/null; then
        info_t "控制 API DNAT 已配置: LAN :9090 → 127.0.0.1:9090" "control API DNAT configured: LAN :9090 -> 127.0.0.1:9090"
      else
        warn_t "控制 API DNAT 失败, LAN 面板可能不可达 (本机 API 不受影响)" "control API DNAT failed; LAN panel may be unreachable (local API unaffected)"
      fi
    else
      warn_t "防火墙放行不可用/失败, LAN 访问可能不通 (本机代理不受影响)" "firewall open unavailable/failed; LAN access may fail (local proxy unaffected)"
    fi
    # 控制面板 (external-controller 绑 127.0.0.1:9090 + secret; LAN 经上方 DNAT
    # 访问): 安装期可从局域网另一台机器开面板切节点
    if ss -tln 2>/dev/null | grep -q ':9090 '; then
      LAN_IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
      info_t "控制 API 就绪: 本机 http://127.0.0.1:9090/ui, LAN http://${LAN_IP}:9090/ui (secret 同 mihomo/config.yaml)" "control API ready: local http://127.0.0.1:9090/ui, LAN http://${LAN_IP}:9090/ui (secret = mihomo/config.yaml)"
    fi
    # TUN 透明代理需要本机 DNS 被 mihomo 接管 (fake-ip 入口): NM 的 rc-manager=
    # resolvconf 模式下 /etc/resolv.conf 是独立文件, 直接写入。与生产 resolv.conf
    # (mihomo.nix) 同构: 全写公网 DNS —— 查询出网即被 TUN dns-hijack any:53
    # 截回 mihomo 走 fake-ip, 不需要 127.0.0.1; MAXNS=3 满额全被劫持, 不存在
    # 混入网关 DNS 的污染路径 (网关/内网 DNS 因 route-exclude 绕过劫持, 会
    # 拿到污染应答且 mihomo 无域名元数据救不回, 绝不可入列)。NM 重新生成
    # (link 变化/DHCP 续约) 会覆盖回网关 DNS —— 失败仅告警, 此时 fake-ip
    # 断供, 由下方环境变量兜底 (nix 拉取确定可用); 面板切节点后可重试
    if printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\nnameserver 9.9.9.9\n' > /etc/resolv.conf 2>/dev/null \
       && grep -q '1.1.1.1' /etc/resolv.conf; then
      info_t "已设置本机 DNS: 1.1.1.1/8.8.8.8/9.9.9.9 (出网即被 TUN dns-hijack 截回 mihomo)" "local DNS set: 1.1.1.1/8.8.8.8/9.9.9.9 (queries are hijacked back to mihomo by TUN dns-hijack)"
    else
      warn_t "无法写入 /etc/resolv.conf, 本机 DNS 保持网关 -> 污染风险 (环境变量兜底不受影响)" "cannot write /etc/resolv.conf; DNS stays at gateway -> pollution risk (env-var fallback unaffected)"
    fi
    # TUN 透明代理已覆盖全部出站 (gvisor 栈读 TUN 包 → fake-ip 域名分流):
    # 实测无环境变量时 cache.nixos.org/github/channels/api.github.com 全通。
    # https_proxy 仅作冗余保险 —— TUN 依赖 listen(127.0.0.1:53) + resolv.conf
    # (上面刚设置) + fake-ip 路由覆盖; 若任一环节缺失 (NM 覆盖 resolv.conf、
    # Live CD 重启后运行态丢失), 显式代理仍是确定可用的兜底路径 (传域名给
    # mihomo, 不经本机 DNS)。留着无害 (no_proxy 已排除本机端口), 确定性优先。
    # 防火墙放行供 LAN 访问面板/代理 (Live CD 只读, 只能运行时 iptables)
    export https_proxy=http://127.0.0.1:7890 http_proxy=http://127.0.0.1:7890
    export no_proxy=localhost,127.0.0.1
    # nix-daemon 不继承 shell 环境 —— 也显式指向本机 mihomo (daemon 才真正
    # 执行二进制替换与源码拉取; 只靠 TUN/DNS 是兜底不是保证, 更不能依赖宿主机
    # 外部代理)。调用点均在首次 nix 调用前, restart 不会打断进行中的任务。
    if systemctl set-environment http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890 \
         HTTP_PROXY=http://127.0.0.1:7890 HTTPS_PROXY=http://127.0.0.1:7890 \
         no_proxy=localhost,127.0.0.1 NO_PROXY=localhost,127.0.0.1 2>/dev/null \
       && systemctl restart nix-daemon 2>/dev/null; then
      info_t "nix-daemon 代理已指向本机 mihomo (127.0.0.1:7890)" "nix-daemon proxy pointed at local mihomo (127.0.0.1:7890)"
    else
      warn_t "nix-daemon 代理注入失败 (TUN 兜底仍可用)" "failed to inject nix-daemon proxy (TUN fallback still applies)"
    fi
    info_t "TUN 透明代理已接管 (实测全链 200), 环境变量作冗余兜底 (7890, no_proxy=localhost)" "TUN transparent proxy active (verified 200); env vars kept as fallback (7890, no_proxy=localhost)"
  fi
fi
  # 无自带 mihomo (或拉起失败): 国内镜像兜底 (substituters 镜像 + nixpkgs 源镜像)
  if [ "${export_use_mihomo:-0}" != 1 ]; then
    setup_nix_mirror
  fi
}

# ---- 国内镜像兜底 (2027-01): 无自带 mihomo 时的加速路径 ----
# substituters 走 TUNA/USTC 的 nix-channels store 镜像 (cache.nixos.org 的国内
# 镜像, 签名相同); nixpkgs 源走 TUNA 的 nixexprs.tar.xz (免 GitHub 直连), 成功
# 后导出 NIXPKGS_REF=path:<目录> 供 nix shell "$NIXPKGS_REF#sops" 使用。
# 注意: flake.lock 里的 github 输入 (disko/sops-nix/HM 等) 仍需直连 GitHub 或
# 代理 —— 镜像只加速二进制缓存与 nixpkgs 源, 不能完全替代代理。
setup_nix_mirror() {
  export NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG
}substituters = https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store https://mirrors.ustc.edu.cn/nix-channels/store https://cache.nixos.org"
  info_t "无自带 mihomo: 启用国内 nix 镜像 (TUNA/USTC substituters)" "no bundled mihomo: enabling CN nix mirrors (TUNA/USTC substituters)"
  # daemon 才真正执行替换下载且不继承 shell env —— 同步注入 its NIX_CONFIG
  if systemctl set-environment NIX_CONFIG="substituters = https://mirrors.tuna.tsinghua.edu.cn/nix-channels/store https://mirrors.ustc.edu.cn/nix-channels/store https://cache.nixos.org" 2>/dev/null \
     && systemctl restart nix-daemon 2>/dev/null; then
    info_t "nix-daemon substituters 已切国内镜像" "nix-daemon substituters switched to CN mirrors"
  fi

  local tarball=/tmp/nixpkgs-mirror.tar.xz dir=/tmp/nixpkgs-mirror
  if ! command -v curl >/dev/null 2>&1; then
    warn_t "无 curl, 跳过镜像 nixpkgs 源 (仅 substituters 生效)" "no curl; skipping mirror nixpkgs source (substituters still active)"
    return 0
  fi
  local url ok=""
  for url in \
    https://mirrors.tuna.tsinghua.edu.cn/nix-channels/nixpkgs-unstable/nixexprs.tar.xz \
    https://mirrors.ustc.edu.cn/nix-channels/nixpkgs-unstable/nixexprs.tar.xz; do
    if curl -fsSL --connect-timeout 10 --max-time 300 -o "$tarball" "$url" 2>/dev/null; then
      ok=1; break
    fi
  done
  if [ -n "$ok" ] && rm -rf "$dir" && mkdir -p "$dir" && tar -xf "$tarball" -C "$dir" 2>/dev/null; then
    local fdir
    fdir=$(find "$dir" -maxdepth 2 -name flake.nix -printf '%h\n' 2>/dev/null | head -1)
    if [ -n "$fdir" ]; then
      export NIXPKGS_REF="path:$fdir"
      info_t "nixpkgs 源已从国内镜像就位: $fdir" "nixpkgs source ready from CN mirror: $fdir"
    else
      warn_t "镜像 nixpkgs 包无 flake.nix, 回退默认 nixpkgs" "mirror nixpkgs tarball has no flake.nix; falling back to default nixpkgs"
    fi
  else
    warn_t "国内镜像 nixpkgs 拉取失败, 回退默认 nixpkgs" "CN mirror nixpkgs fetch failed; falling back to default nixpkgs"
  fi
  rm -f "$tarball"
}
