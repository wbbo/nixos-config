# 媒体/文档数据盘：把 Videos、Pictures、Downloads、Documents 等低频大目录
# bind 到第二块盘（默认 label=data，挂到 /persist/extra/data）。
#
# 单硬盘场景: 盘不存在时服务直接退出, 不产生 failed 单元; impermanence 仍然
# 从 /persist（NVMe）bind 这些目录, 功能不受影响。
# 多硬盘场景: 可改 label 选择另一块数据盘; 目录列表在 local.nix 配置。
#
# 与 data-disk.nix 的分工:
#   - media-disk.nix 独占 label=data，挂载媒体目录；
#     data-disk.nix 只管理 data1/data2… 通用盘，避免同一盘重复挂载。
#   - 本模块独立挂载 label=data 到 /persist/extra/data，承载媒体/文档，互不遮蔽。
#
# === 叠挂的成因与处理 (2026-12-29 实测) ===
# 正确层序: 盘上目录 bind 到 /persist/home/<user>/<dir> → impermanence 的
# home-<user>-<dir>.mount 再 bind 到 /home/<user>/<dir>。
# 实测: 三次切换后 /home/wbb/Documents 叠了 3 层 (mntid 61 源 nvme、
# 952 与 1202 同为 sda 源)，umount 要逐层 3 次。
# 成因: 每次 nixos-rebuild switch 都会重启内容变化的 .mount 单元；bind 类型
# (Type=none + Options=bind) 重启时并不保证先 umount，于是同目标再叠一层。
# 处理: 本脚本用 stat 的 dev:ino 判同目录（src 与 dst 指向同一目录就跳过）
# 而不是 mountpoint -q，并用 drop_dup 把完全相同的顶层抖掉；impermanence
# 生成的 unit 不在本仓可控范围，单次 switch 仍可能新增一层，但不会无限累积。
# 注: 不用 findmnt 比对 SOURCE —— 源在 @persist 这类“挂载根不为 /”的
# 子卷上时，device[/root] 会带上前缀，字串比较必然不等。
{ config, lib, pkgs, ... }:

let
  cfg = config.mediaDisk;
  owner = config.mainUser;
  userGroup = config.users.users.${owner}.group or "users";
  homeDir = "/home/${owner}";
  utils = import (pkgs.path + "/nixos/lib/utils.nix") { inherit lib config pkgs; };
  dirMountUnits = map (dir: "${utils.escapeSystemdPath "${homeDir}/${dir}"}.mount") cfg.dirs;

  mountScript = pkgs.writeShellScript "media-disk-mount" ''
    set -u
    ROOT=${lib.escapeShellArg cfg.mountRoot}
    LABEL=${lib.escapeShellArg cfg.label}
    ${pkgs.coreutils}/bin/mkdir -p "$ROOT"
    ${pkgs.systemd}/bin/udevadm settle --timeout=10 || true
    link="/dev/disk/by-label/$LABEL"
    [ -e "$link" ] || exit 0
    dev="$(${pkgs.coreutils}/bin/readlink -f "$link")"
    [ -n "$dev" ] && [ "$dev" != "$link" ] || exit 0
    [ "$(${pkgs.util-linux}/bin/blkid -s TYPE -o value "$dev" 2>/dev/null)" = "btrfs" ] || exit 0
    target="$ROOT/$LABEL"
    if ! ${pkgs.util-linux}/bin/mountpoint -q "$target"; then
      ${pkgs.coreutils}/bin/mkdir -p "$target"
      ${pkgs.util-linux}/bin/mount -t btrfs -o compress=zstd:3,noatime "$dev" "$target" || exit 0
      ${pkgs.coreutils}/bin/chown ${owner}:${userGroup} "$target" || true
    fi
    exit 0
  '';

  bindScript = pkgs.writeShellScript "media-dir-binds" (
    ''
      set -u
      ROOT=${lib.escapeShellArg cfg.mountRoot}
      LABEL=${lib.escapeShellArg cfg.label}
      disk="$ROOT/$LABEL"
      if ! ${pkgs.util-linux}/bin/mountpoint -q "$disk"; then
        exit 0
      fi

      # 幂等 + 去重。（详见文件头“叠挂”说明）
      # mountpoint -q 只回答“挂没挂”，回答不了“挂的是不是同一个目录”，因此同源
      # 重跑（每次 nixos-rebuild switch 都会重启相关的 .mount 单元）就会多叠一层。
      exec 9>/run/media-dir-binds.lock
      ${pkgs.util-linux}/bin/flock -n 9 || exit 0
      top() { ${pkgs.util-linux}/bin/findmnt -M "$1" -no SOURCE 2>/dev/null | tail -1; }
      second() { ${pkgs.util-linux}/bin/findmnt -M "$1" -no SOURCE 2>/dev/null | ${pkgs.gawk}/bin/awk '{a[NR]=$0} END { if (NR >= 2) print a[NR-1] }'; }
      drop_dup() {
        # 只删“完全相同的相邻两层”（device[/root] 字串相等），不同源不动
        while [ -n "$(second "$1")" ] && [ "$(top "$1")" = "$(second "$1")" ]; do
          ${pkgs.util-linux}/bin/umount "$1" 2>/dev/null || break
        done
      }
      ensure_bind() {
        [ -d "$1" ] && [ -d "$2" ] || return 0
        if [ "$(${pkgs.coreutils}/bin/stat -c '%d:%i' "$1" 2>/dev/null)" = \
             "$(${pkgs.coreutils}/bin/stat -c '%d:%i' "$2" 2>/dev/null)" ]; then
          drop_dup "$2"
          return 0
        fi
        ${pkgs.util-linux}/bin/mount --bind "$1" "$2" || true
      }
    ''
    + lib.concatStringsSep "\n" (
      map (dir: ''
        src="$disk/home/${owner}/"${lib.escapeShellArg dir}
        dst="/persist/home/${owner}/"${lib.escapeShellArg dir}
        for p in "$src" "$dst"; do
          if [ ! -d "$p" ]; then
            ${pkgs.coreutils}/bin/mkdir -p "$p"
            ${pkgs.coreutils}/bin/chown ${owner}:${userGroup} "$p" || true
          fi
        done
        ensure_bind "$src" "$dst"
      '') cfg.dirs
    )
    + ''
      exit 0
    ''
  );
in
{
  options.mediaDisk = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "把媒体/文档目录 bind 到第二块数据盘（无盘时自动回退 /persist）";
    };
    mountRoot = lib.mkOption {
      type = lib.types.str;
      default = "/persist/extra";
      description = "数据盘挂载根；实际挂载点为 <mountRoot>/<label>";
    };
    label = lib.mkOption {
      type = lib.types.str;
      default = "data";
      description = "数据盘 btrfs LABEL";
    };
    dirs = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [ "Videos" "Pictures" "Downloads" "Documents" ];
      description = "相对家目录、需落到数据盘的目录；必须已在 modules/home/persist.nix 中持久化";
    };
  };

  config = lib.mkIf cfg.enable {
    # media-disk 独占 label=data；data-disk 的默认 labelPattern 也匹配 data，
    # 两者同时启用会争抢同一块盘。local.nix 已把 data-disk 收窄到 data1..N，
    # 这里再加断言，避免后续配置回退时静默双挂载。
    assertions = lib.optional (config.dataDisk.enable
      && builtins.match config.dataDisk.labelPattern cfg.label != null) {
      assertion = false;
      message = "mediaDisk.label=${cfg.label} 与 dataDisk.labelPattern=${config.dataDisk.labelPattern} 冲突；请把 dataDisk.labelPattern 收窄到 data1..N";
    };

    systemd.services.media-disk = {
      description = "挂载媒体数据盘到 ${cfg.mountRoot}/${cfg.label}";
      wantedBy = [ "local-fs.target" ];
      before = [ "local-fs.target" ] ++ dirMountUnits;
      after = [ "systemd-udevd.service" ];
      path = [ pkgs.coreutils pkgs.util-linux pkgs.systemd ];
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${mountScript}";
      };
    };

    systemd.services.media-dir-binds = lib.mkIf (cfg.dirs != [ ]) {
      description = "把媒体/文档目录 bind 到数据盘（无盘自动跳过）";
      wantedBy = [ "local-fs.target" ];
      before = [ "local-fs.target" ] ++ dirMountUnits;
      after = [ "media-disk.service" ];
      path = [ pkgs.coreutils pkgs.util-linux ];
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${bindScript}";
      };
    };
  };
}
