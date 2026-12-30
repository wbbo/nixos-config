#!/bin/sh
set -eu
umask 077
PATH=/run/current-system/sw/bin:/run/wrappers/bin:/usr/bin:/bin
export PATH

CFG="${1:-/run/mihomo/config.yaml}"
BASE_PREV=/run/mihomo/config.yaml.local-base-prev
PATCHED_PREV=/run/mihomo/config.yaml.local-prev

[ -f "$CFG" ] || exit 0
if grep -q 'name: HOME-NSTUN' "$CFG"; then
  exit 0
fi

TMP="$(mktemp /run/mihomo/.config.yaml.XXXXXX)"
TMP2="${TMP}.1"
BASE_TMP="$(mktemp /run/mihomo/.config.base.XXXXXX)"
cleanup() { rm -f "$TMP" "$TMP2" "$BASE_TMP"; }
trap cleanup EXIT

cp "$CFG" "$TMP"
cp "$CFG" "$BASE_TMP"
chmod 0600 "$TMP" "$BASE_TMP"

OLD='route-exclude-address: ["10.0.0.0/8", "169.254.0.0/16", "192.168.0.0/16", "172.16.0.0/12", "127.0.0.0/8", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8"]'
NEW='route-exclude-address: ["10.65.0.0/21", "10.65.8.0/24", "10.65.10.0/23", "10.65.12.0/22", "10.65.16.0/20", "10.65.32.0/21", "10.65.40.0/24", "10.65.42.0/23", "10.65.44.0/22", "10.65.48.0/21", "10.65.56.0/22", "10.65.61.0/24", "10.65.62.0/23", "10.65.80.0/20", "10.65.96.0/19", "10.65.160.0/20", "10.65.203.0/24", "10.65.211.0/24", "10.65.212.0/22", "10.65.216.0/21", "10.65.224.0/20", "10.65.240.0/21", "10.65.248.0/22", "10.65.252.0/24", "10.65.254.0/23", "192.168.0.0/16", "172.16.0.0/12", "127.0.0.0/8", "169.254.0.0/16", "::1/128", "fc00::/7", "fe80::/10", "ff00::/8"]'

awk -v old="$OLD" -v new="$NEW" '
  index($0, old) { $0 = substr($0, 1, index($0, old) - 1) new substr($0, index($0, old) + length(old)) }
  { print }
' "$TMP" > "$TMP2"
mv "$TMP2" "$TMP"

awk '
  BEGIN { done = 0 }
  /^proxies:[[:space:]]*$/ && !done {
    print
    print "  - {name: HOME-NSTUN, type: socks5, server: 10.65.4.29, port: 7890, udp: true}"
    done = 1
    next
  }
  /^proxies:[[:space:]]*\[\][[:space:]]*$/ && !done {
    print "proxies:"
    print "  - {name: HOME-NSTUN, type: socks5, server: 10.65.4.29, port: 7890, udp: true}"
    done = 1
    next
  }
  { print }
  END { if (!done) exit 42 }
' "$TMP" > "$TMP2"
mv "$TMP2" "$TMP"

awk '
  BEGIN { done = 0 }
  /^rules:[[:space:]]*$/ && !done {
    print
    print "  - IP-CIDR,10.65.9.0/24,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.41.0/24,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.60.0/24,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.64.0/20,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.128.0/19,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.176.0/20,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.192.0/21,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.200.0/23,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.202.0/24,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.204.0/22,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.208.0/23,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.210.0/24,HOME-NSTUN,no-resolve"
    print "  - IP-CIDR,10.65.253.0/24,HOME-NSTUN,no-resolve"
    done = 1
    next
  }
  { print }
  END { if (!done) exit 43 }
' "$TMP" > "$TMP2"
mv "$TMP2" "$TMP"

if ! grep -q 'route-exclude-address: \["10.65.0.0/21"' "$TMP" \
   || ! grep -q 'name: HOME-NSTUN' "$TMP" \
   || ! grep -q 'IP-CIDR,10.65.128.0/19,HOME-NSTUN,no-resolve' "$TMP"; then
  echo "mihomo-local-patch: patch validation failed" >&2
  exit 1
fi

SYSTEMCTL=/run/current-system/sw/bin/systemctl
if [ -x "$SYSTEMCTL" ]; then
  BIN="$("$SYSTEMCTL" show -p ExecStart --value mihomo.service 2>/dev/null \
    | sed -n 's/.*path=\([^ ;]*\).*/\1/p' | head -n 1 || true)"
  if [ -n "$BIN" ] && [ -x "$BIN" ]; then
    if ! "$BIN" -t -d /persist/var/lib/mihomo -f "$TMP" >/dev/null 2>&1; then
      echo "mihomo-local-patch: generated config failed mihomo -t" >&2
      exit 1
    fi
  fi
fi

BASE_CHANGED=0
if [ ! -f "$BASE_PREV" ] || ! cmp -s "$BASE_TMP" "$BASE_PREV"; then
  BASE_CHANGED=1
fi
PATCHED_CHANGED=0
if [ ! -f "$PATCHED_PREV" ] || ! cmp -s "$TMP" "$PATCHED_PREV"; then
  PATCHED_CHANGED=1
fi

install -m 0600 "$TMP" "$CFG"
install -m 0600 "$BASE_TMP" "$BASE_PREV"
install -m 0600 "$TMP" "$PATCHED_PREV"

if [ -x "$SYSTEMCTL" ]; then
  STATE="$("$SYSTEMCTL" show -p ActiveState --value mihomo.service 2>/dev/null || true)"
  case "$STATE" in
    active|activating|reloading)
      if [ "$BASE_CHANGED" = 1 ] || [ "$PATCHED_CHANGED" = 1 ]; then
        "$SYSTEMCTL" restart mihomo.service
      fi
      ;;
  esac
fi
