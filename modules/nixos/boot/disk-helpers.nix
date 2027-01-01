# 数据盘挂载 / 家目录 bind 的共享实现。
#
# data-disk 与 media-disk 的差异只在“发现哪些 LABEL”和“哪些目录映射到哪个
# LABEL”；具体的 btrfs 校验、幂等 mount、stat dev:ino 去重、bind 失败不阻断
# 等逻辑必须完全一致，否则两块盘会逐渐出现不同的叠挂行为。这里把两段脚本
# 收敛到同一生成器，模块只保留各自的选项与 systemd 单元编排。
{ lib, pkgs }:

let
  coreutils = "${pkgs.coreutils}/bin";
  util-linux = "${pkgs.util-linux}/bin";
  systemd = "${pkgs.systemd}/bin";

  mountScript = { name, root, owner, userGroup, pattern ? null, label ? null }:
    pkgs.writeShellScript name ''
      set -u
      ROOT=${lib.escapeShellArg root}

      ${coreutils}/mkdir -p "$ROOT"
      # 冷启动时 /dev/disk/by-label 可能还没建好，最多等 10s；不等待某块盘
      # 出现，因此缺盘时不会拖慢启动。
      ${systemd}/udevadm settle --timeout=10 || true

      mount_label() {
        local label="$1"
        local link="/dev/disk/by-label/$label"
        local dev target

        [ -e "$link" ] || return 0
        dev="$(${coreutils}/readlink -f "$link")"
        [ -n "$dev" ] && [ "$dev" != "$link" ] || return 0
        [ "$(${util-linux}/blkid -s TYPE -o value "$dev" 2>/dev/null)" = "btrfs" ] || return 0

        target="$ROOT/$label"
        ${util-linux}/mountpoint -q "$target" && return 0
        # 同一设备已经挂到别处时不再重复挂载，避免同一 btrfs 文件系统出现
        # 两个挂载点后被不同模块同时写入。
        ${util-linux}/findmnt -n "$dev" >/dev/null 2>&1 && return 0

        ${coreutils}/mkdir -p "$target"
        if ${util-linux}/mount -t btrfs -o compress=zstd:3,noatime "$dev" "$target"; then
          ${coreutils}/chown ${lib.escapeShellArg "${owner}:${userGroup}"} "$target" || true
        fi
      }

      ${if pattern != null then ''
        # 扫描所有匹配的 LABEL；正则来自配置，按原样交给 bash =~。
        for link in /dev/disk/by-label/*; do
          [ -e "$link" ] || continue
          label="''${link##*/}"
          [[ "$label" =~ ${pattern} ]] || continue
          mount_label "$label"
        done
      '' else ''
        mount_label ${lib.escapeShellArg label}
      ''}
      exit 0
    '';

  bindScript = { name, root, owner, userGroup, lock, binds }:
    pkgs.writeShellScript name (
      ''
        set -u
        ROOT=${lib.escapeShellArg root}

        # 幂等 + 去重：mountpoint -q 只回答“挂没挂”，回答不了“挂的是不是同一个
        # 目录”，同源重跑（nixos-rebuild switch 或 hotplug）会多叠一层。
        # 用 stat 的 dev:ino 判同目录，并用 drop_dup 清掉完全相同的相邻层。
        exec 9>${lib.escapeShellArg lock}
        ${util-linux}/flock -n 9 || exit 0
        top() { ${util-linux}/findmnt -M "$1" -no SOURCE 2>/dev/null | tail -1; }
        second() { ${util-linux}/findmnt -M "$1" -no SOURCE 2>/dev/null | ${pkgs.gawk}/bin/awk '{a[NR]=$0} END { if (NR >= 2) print a[NR-1] }'; }
        drop_dup() {
          while [ -n "$(second "$1")" ] && [ "$(top "$1")" = "$(second "$1")" ]; do
            ${util-linux}/umount "$1" 2>/dev/null || break
          done
        }
        ensure_bind() {
          [ -d "$1" ] && [ -d "$2" ] || return 0
          if [ "$(${coreutils}/stat -c '%d:%i' "$1" 2>/dev/null)" = \
               "$(${coreutils}/stat -c '%d:%i' "$2" 2>/dev/null)" ]; then
            drop_dup "$2"
            return 0
          fi
          ${util-linux}/mount --bind "$1" "$2" || true
        }
      ''
      + lib.concatStringsSep "\n" (
        map (bind: ''
          disk=${lib.escapeShellArg "${root}/${bind.label}"}
          if ${util-linux}/mountpoint -q "$disk"; then
            src=${lib.escapeShellArg "${root}/${bind.label}/home/${owner}/${bind.dir}"}
            dst=${lib.escapeShellArg "/persist/home/${owner}/${bind.dir}"}
            for p in "$src" "$dst"; do
              if [ ! -d "$p" ]; then
                ${coreutils}/mkdir -p "$p"
                ${coreutils}/chown ${lib.escapeShellArg "${owner}:${userGroup}"} "$p" || true
              fi
            done
            ensure_bind "$src" "$dst"
          fi
        '') binds
      )
      + ''
        exit 0
      ''
    );
in
{
  inherit mountScript bindScript;
}
