# 额外数据盘（多盘扩展 / 动态接入）—— 统一挂在 /persist 下的扩展目录
#
# === 为什么不是把额外盘直接挂到 /persist 本身 ===
# /persist 是系统盘 btrfs 的 @persist 子卷：disko 声明、neededForBoot = true、
# impermanence 的持久化根、snapper 的 SUBVOLUME（/persist/.snapshots）、
# /var/lib/nixos、docker、libvirt 全在它上面。把另一块盘挂到 /persist 会整体
# 遮蔽这些数据；缺盘时又因 neededForBoot 直接无法启动。因此额外盘统一挂在
# <mountRoot>/<LABEL>（默认 /persist/extra/data）：
#   - 仍在 /persist 树内，路径直观、随持久化卷一起出现；
#   - 但不是启动必需：盘不在时只是少一块扩展存储，启动照常（也不会 failed）。
#   注意：额外盘上的内容不在 @persist 的 snapper 快照里。
#
# === 约定 ===
# 额外盘是独立 btrfs 文件系统，按 LABEL 寻址（不依赖 sdX/nvmeXnY 设备名：
# 加盘导致设备名漂移不影响任何挂载）。LABEL 匹配 labelPattern（默认
# ^data[0-9]*$，即 data / data1 / data2 …）的盘会被自动挂到
# <mountRoot>/<LABEL>，目录属主设为 mainUser，可直接写入。
#
# === 为什么用 oneshot 脚本而不是 systemd.mounts ===
# systemd 的 .mount 单元会隐式依赖对应的 .device 单元；设备不存在时启动要等
# 90 秒超时（journal: "Timed out waiting for device" → "Dependency failed for
# /data"），即使写了 ConditionPathExists 也一样（2026-12-23 实测，本机每次
# 开机的 userspace 时间大半耗在这里）。脚本扫描 + mount 没有这个依赖：
# 无盘时零等待、零 failed 单元。
#
# === 动态扩充 ===
# 新盘只需 `sudo mkfs.btrfs -L data2 /dev/sdX1`：启动时自动挂载；运行中插入
# 时由 extra-disks-hotplug.path（监听 /dev/disk/by-label 变化）触发的同一脚本挂载，
# 无需改配置、无需 rebuild、无需重启。
#
# === 把家目录迁到额外盘（可选）===
# dataDisk.dirs = { "code" = "data"; } 表示 ~/code 的持久化数据落到
# /persist/extra/data/home/<user>/code：
#   extra-dir-binds.service 先把额外盘目录 bind 到 /persist/home/<user>/<dir>
#   （必须早于 impermanence 生成的 home-<user>-<dir>.mount，后者再把它 bind 到
#   ~/<dir>）；盘不在时跳过，impermanence 照常从系统盘 @persist 的目录 bind
#   （回退系统盘；若旧副本已删则只剩空目录）。目录必须在 modules/home/persist.nix
#   的持久化清单里。
#
# === 首次使用一块数据盘（会清空该盘）===
#   sudo sfdisk /dev/sdX          # GPT + 单分区（类型 L = Linux filesystem）
#   sudo mkfs.btrfs -f -L data /dev/sdX1
# 迁移 ~/code 示例（先停写）：
#   sudo mkdir -p /persist/extra/data/home/<user>/code
#   sudo cp -a /persist/home/<user>/code/. /persist/extra/data/home/<user>/code/
#   在 local.nix 设 dataDisk.dirs."code" = "data"; → ./build.sh → 重启生效
#   （旧数据留在 @persist 作为无盘回退；确认无误后删掉可腾出系统盘空间，
#    此后无盘时这些目录就是空的）
#
# Bottles 数据目录：有 data 盘时用 <mountRoot>/data/bottles，否则回退
# /persist/home/<user>/.var/app/com.usebottles.bottles（两处都持久化；bind 而不是
# 符号链接——flatpak 沙盒的 bubblewrap 拒绝绝对软链，见 persist.nix）。
{ config, lib, pkgs, ... }:
let
  cfg = config.dataDisk;
  owner = config.mainUser;
  userGroup = config.users.users.${owner}.group or "users";
  homeDir = "/home/${owner}";

  # systemd 单元转义（与 nixpkgs 的 utils.escapeSystemdPath 同一实现），
  # 用来给 impermanence 生成的 home-<user>-<dir>.mount 排序。
  utils = import (pkgs.path + "/nixos/lib/utils.nix") { inherit lib config pkgs; };
  dirMountUnits = map (dir: "${utils.escapeSystemdPath "${homeDir}/${dir}"}.mount") (
    lib.attrNames cfg.dirs
  );

  mountScript = pkgs.writeShellScript "extra-disks-mount" ''
    set -u
    ROOT=${lib.escapeShellArg cfg.mountRoot}
    mkdir -p "$ROOT"
    # 冷启动时 /dev/disk/by-label 可能还没建好，最多等 10s（不等待"某块盘"出现，
    # 所以缺盘时不会拖延启动）。
    ${pkgs.systemd}/bin/udevadm settle --timeout=10 || true
    for link in /dev/disk/by-label/*; do
      [ -e "$link" ] || continue
      label="''${link##*/}"
      [[ "$label" =~ ${cfg.labelPattern} ]] || continue
      dev="$(${pkgs.coreutils}/bin/readlink -f "$link")"
      [ -n "$dev" ] && [ "$dev" != "$link" ] || continue
      [ "$(${pkgs.util-linux}/bin/blkid -s TYPE -o value "$dev" 2>/dev/null)" = "btrfs" ] || continue
      target="$ROOT/$label"
      ${pkgs.util-linux}/bin/mountpoint -q "$target" && continue
      ${pkgs.util-linux}/bin/findmnt -n "$dev" >/dev/null 2>&1 && continue
      mkdir -p "$target"
      if ${pkgs.util-linux}/bin/mount -t btrfs -o compress=zstd:3,noatime "$dev" "$target"; then
        chown ${owner}:${userGroup} "$target" || true
      fi
    done
    exit 0
  '';

  dirBindScript = pkgs.writeShellScript "extra-dir-binds" (
    ''
      set -u
      ROOT=${lib.escapeShellArg cfg.mountRoot}

      # 幂等 + 去重：mountpoint -q 只回答“挂没挂”，回答不了“挂的是不是同一个目录”，
      # 同源重跑（每次 nixos-rebuild switch 会重启相关 .mount 单元，外加 hotplug path）
      # 就会多叠一层 -> umount 要多次、findmnt 噪声大。改用 stat 的 dev:ino 判同目录。
      exec 9>/run/extra-dir-binds.lock
      ${pkgs.util-linux}/bin/flock -n 9 || exit 0
      top() { ${pkgs.util-linux}/bin/findmnt -M "$1" -no SOURCE 2>/dev/null | tail -1; }
      second() { ${pkgs.util-linux}/bin/findmnt -M "$1" -no SOURCE 2>/dev/null | ${pkgs.gawk}/bin/awk '{a[NR]=$0} END { if (NR >= 2) print a[NR-1] }'; }
      drop_dup() {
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
      lib.mapAttrsToList (
        dir: label:
        let
          rel = lib.escapeShellArg "${homeDir}/${dir}";
        in
        ''
          disk="$ROOT"/${lib.escapeShellArg label}
          if ${pkgs.util-linux}/bin/mountpoint -q "$disk"; then
            src="$disk"${rel}
            dst="/persist"${rel}
            for p in "$src" "$dst"; do
              if [ ! -d "$p" ]; then
                mkdir -p "$p"
                chown ${owner}:${userGroup} "$p" || true
              fi
            done
            ensure_bind "$src" "$dst"
          fi
        ''
      ) cfg.dirs
    )
    + ''
      exit 0
    ''
  );
in
{
  options.dataDisk = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "启用额外数据盘自动挂载（无盘时自动跳过）与 Bottles bind";
    };

    mountRoot = lib.mkOption {
      type = lib.types.str;
      default = "/persist/extra";
      description = "额外数据盘的挂载根（实际挂载点为 <mountRoot>/<LABEL>）";
    };

    labelPattern = lib.mkOption {
      type = lib.types.str;
      default = "^data[0-9]*$";
      description = "自动挂载的磁盘 LABEL 正则（bash =~ 语法），默认 data / data1 / data2 …";
    };

    dirs = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        "code" = "data";
      };
      description = ''
        把 impermanence 持久化的家目录落到额外盘：目录名（相对家目录）→ 磁盘 LABEL。
        目录必须在 modules/home/persist.nix 的持久化清单里；盘不在时跳过，
        impermanence 绑定 @persist 下原目录（无旧副本即空目录）。
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # 扫描并挂载额外数据盘（无盘时直接退出，不生成任何 failed 单元）
    systemd.services.extra-disks = {
      description = "挂载额外数据盘到 ${cfg.mountRoot}";
      wantedBy = [ "local-fs.target" ];
      # 必须早于 impermanence 的绑定单元（extra-dir-binds 依赖本服务完成）。
      before = [ "local-fs.target" ] ++ dirMountUnits;
      after = [ "systemd-udevd.service" ];
      path = [
        pkgs.coreutils
        pkgs.util-linux
        pkgs.systemd
      ];
      # 普通 service 默认 After=sysinit.target，而 local-fs.target 在 sysinit
      # 之前 → 不关默认依赖会形成排序环（switch-to-configuration 报
      # "Transaction order is cyclic"）。impermanence 的 mount 单元同样如此。
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${mountScript}";
      };
    };

    # 运行中插入/更换数据盘：/dev/disk/by-label 变化即重扫。必须用独立的
    # hotplug 服务，不能直接触发 extra-disks.service：systemd 会给被 path
    # 触发的服务自动加 After=<path 单元>，而 path 单元默认 After=sysinit.target，
    # local-fs.target 又在 sysinit 之前 → 形成排序环：
    #   local-fs ← home-wbb-code.mount ← extra-disks.service ← extra-disks.path
    #   ← sysinit ← local-fs
    # （2026-12-23 重启实测：systemd 删除 local-fs.target 的启动 job 破环，
    # 系统状态 degraded）。独立服务只被 path 触发，不参与 local-fs 排序。
    systemd.services.extra-disks-hotplug = {
      description = "热插拔新数据盘时重新扫描挂载并刷新下游 bind";
      path = [
        pkgs.coreutils
        pkgs.util-linux
        pkgs.systemd
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${mountScript}";
        # 挂载完成后再刷新依赖数据盘的 bind：bottles-data 在开机无盘时
        # 已按“跳过”成功并 RemainAfterExit，仅挂载不会让它重新执行 ——
        # 热插拔后必须 restart 才能把额外盘 bind 到 /persist 路径。
        # extra-dir-binds 仅在配置了 dataDisk.dirs 时存在，不存在时跳过。
        ExecStartPost =
          let
            systemctl = "${pkgs.systemd}/bin/systemctl";
          in
          ''
            ${systemctl} try-restart --no-block bottles-data.service || true
            if ${systemctl} cat extra-dir-binds.service >/dev/null 2>&1; then
              ${systemctl} try-restart --no-block extra-dir-binds.service || true
            fi
          '';
      };
    };

    systemd.paths.extra-disks-hotplug = {
      description = "监听 /dev/disk/by-label 变化并挂载新数据盘";
      wantedBy = [ "multi-user.target" ];
      pathConfig.PathChanged = "/dev/disk/by-label";
    };

    # 把登记的家目录 bind 到额外盘（盘不在则跳过，impermanence 绑回 @persist 原目录）
    systemd.services.extra-dir-binds = lib.mkIf (cfg.dirs != { }) {
      description = "把登记的家目录 bind 到额外数据盘（无盘自动跳过）";
      wantedBy = [ "local-fs.target" ];
      before = [ "local-fs.target" ] ++ dirMountUnits;
      after = [ "extra-disks.service" ];
      path = [
        pkgs.coreutils
        pkgs.util-linux
      ];
      unitConfig.DefaultDependencies = false;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${dirBindScript}";
      };
    };

    # Bottles (flatpak) 数据目录: 有 data 盘挂额外盘, 无盘挂 /persist —— 两种都是持久化。
    # 为什么不用 impermanence 管这个目录: 它的 HM 激活 bind 晚于 local-fs, 会在
    # 有盘时叠加一层 /persist bind 遮住额外盘的数据; 且它的清单无法按运行时
    # 条件切换。为什么用 bind 而不是符号链接: flatpak 启动时由 bubblewrap 以
    # RESOLVE_BENEATH 解析 ~/.var/app/<appid>, 绝对符号链接会被拒绝
    # ("absolute symlink not allowed for RESOLVE_BENEATH"), 应用直接启动失败;
    # bind mount 对沙盒是普通目录, 透明无感。
    # 该服务总是成功 (无盘时回退 /persist), 因此不会产生 failed 单元。
    systemd.services.bottles-data = {
      description = "Bind-mount Bottles data dir (data disk if present, else /persist)";
      after = [ "local-fs.target" ];
      wantedBy = [ "multi-user.target" ];
      path = [
        pkgs.util-linux
        pkgs.coreutils
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        target=/home/${config.mainUser}/.var/app/com.usebottles.bottles
        mkdir -p "$target"
        if mountpoint -q ${cfg.mountRoot}/data; then
          src=${cfg.mountRoot}/data/bottles
          mkdir -p "$src"
        else
          # 无盘: 落到 @persist (snapper 保护, 重装/回滚保留)
          src=/persist/home/${config.mainUser}/.var/app/com.usebottles.bottles
          mkdir -p "$src"
        fi
        if mountpoint -q "$target" && \
           [ "$(stat -c '%d:%i' "$src")" != "$(stat -c '%d:%i' "$target")" ]; then
          # 热插拔后源从 /persist 切到 data 盘（或相反）: 先卸掉旧 bind，
          # 否则 mountpoint -q 为真会一直沿用旧源。
          while mountpoint -q "$target"; do
            umount "$target" 2>/dev/null || break
          done
        fi
        if ! mountpoint -q "$target"; then
          mount --bind "$src" "$target"
        fi
        chown ${config.mainUser}:${config.users.users.${config.mainUser}.group} "$src" "$target"
      '';
    };

    # bind 挂载点的父目录: 重装后 @root 上的 .var/app 不存在时, systemd 无法
    # 创建挂载点。tmpfiles 在 sysinit 阶段先建好 (早于 local-fs 挂载)。
    systemd.tmpfiles.rules = [
      "d /home/${config.mainUser}/.var/app 0755 ${config.mainUser} ${config.mainUser} -"
    ];
  };
}
