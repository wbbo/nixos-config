# 媒体/文档数据盘：把 Videos、Pictures、Downloads、Documents 等低频大目录
# bind 到第二块盘（默认 label=data，挂到 /persist/extra/data）。
#
# 单硬盘场景: 盘不存在时服务直接退出, 不产生 failed 单元; impermanence 仍然
# 从 /persist（NVMe）bind 这些目录, 功能不受影响。
# 多硬盘场景: 可改 label 选择另一块数据盘; 目录列表在 local.nix 配置。
#
# 与 data-disk.nix 的分工:
#   - data-disk.nix 的 mountRoot 已指向 /persist/hot，承载 code/.codex；
#   - 本模块独立挂载 label=data 到 /persist/extra/data，承载媒体/文档，互不遮蔽。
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
        if ! ${pkgs.util-linux}/bin/mountpoint -q "$dst"; then
          ${pkgs.util-linux}/bin/mount --bind "$src" "$dst" || true
        fi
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
