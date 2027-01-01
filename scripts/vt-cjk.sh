#!/usr/bin/env bash
# vt-cjk.sh —— 给 Live ISO 的 VT 控制台临时装载中文字体 (fbterm + 文泉驿微米黑)
#
# 背景 (2027-01-01, VM 实测): Linux VT 字形槽固定 512 个, 装不下 CJK,
#   安装脚本已按 tty_is_vt 在 VT 上输出英文; 想看中文细节行, 用本脚本换到
#   fbterm 终端即可。ISO 是 tmpfs, 重启后需重跑 (闭包已进 Nix store 缓存,
#   二次运行秒开)。
#
# 用法: bash scripts/vt-cjk.sh     在 VT 控制台内运行 (Ctrl+Alt+F2 之类)

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

tty_is_vt || die "请在 VT 控制台 (Ctrl+Alt+F*) 里运行本脚本; 当前是 ssh/图形终端, 本身就能显示中文"
[ "$(id -u)" = 0 ] || die "请用 sudo 运行"
[ -e /dev/fb0 ] || die "无 /dev/fb0 (虚拟机请启用显示设备)"

# 出网可能被墙: 优先沿用现有代理环境变量, 否则探测本机 mihomo 7890 兜底
if ! curl -sf --max-time 5 -o /dev/null https://cache.nixos.org; then
  if curl -sf --max-time 3 -o /dev/null -x http://127.0.0.1:7890 https://cache.nixos.org; then
    export http_proxy=http://127.0.0.1:7890 https_proxy=http://127.0.0.1:7890
    info "出网不通, 已复用本机 mihomo 7890 代理下载闭包"
  else
    warn "cache.nixos.org 直连与 7890 均不通, 尝试裸拉 (大概率超时)"
  fi
fi

FONT_DIR="$(nix-build '<nixpkgs>' -A wqy-microhei --no-out-link)" || die "wqy-microhei 拉取失败 (检查网络/代理)"
info "已就绪: fbterm + wqy-microhei ($(du -sh "$FONT_DIR" | cut -f1))"

# 独立 fontconfig: 只认文泉驿, 缓存放 tmpfs
FC_CONF="$(mktemp /tmp/vt-cjk-fontconfig.XXXXXX.conf)"
cat >"$FC_CONF" <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$FONT_DIR/share/fonts</dir>
  <cachedir>/tmp/vt-cjk-fccache</cachedir>
</fontconfig>
EOF
mkdir -p /tmp/vt-cjk-fccache

info "进入 fbterm 中文终端 (Ctrl+D 或 exit 退出回到原 VT)..."
# shellcheck disable=SC2016
FONTCONFIG_FILE="$FC_CONF" nix-shell -p fbterm --run 'exec fbterm'
