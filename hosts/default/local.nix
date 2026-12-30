# 本机定制: 主机名 / 用户名 (非机密, 纳入版本控制; 接收者改为自己的)
{ config, lib, pkgs, ... }:
{
  hostName = "wbb";                 # 主机名
  mainUser = lib.mkForce "wbb";     # 用户名 (覆盖模板默认 user)
  mihomo-ui = "zashboard";          # mihomo WebUI: metacubexd / yacd / zashboard

  # 第二块盘 (Seagate ST1000DM010 1T 机械盘, sda1, LABEL=data): 2026-12-23
  # 已从旧 NTFS 数据重新格式化为 btrfs。它不在 disko 里（重装系统盘不会动它），
  # 媒体目录由 modules/nixos/media-disk.nix 挂载并 bind。
  # 新增通用数据盘: mkfs.btrfs -L data2 /dev/sdX1，插入即自动挂到
  # /persist/extra/data2（无需改配置）。
  #
  # 2026-12-30: code/.codex 已并入 @persist（NVMe），由 snapper 的 persist
  # config 统一快照保护；不再使用 @persist/hot-data 嵌套子卷。
  # data 盘由 media-disk 独占，data-disk 只管理 data1/data2…，避免同一盘被
  # 两个服务重复挂载。
  dataDisk.labelPattern = "^data[1-9][0-9]*$";

  # 构建产物属于可重建数据: 放进不参与 snapper 的 @persist/hot-cache,
  # bind 到 code/aisam/build, 避免 15G build/out 进入 @persist 快照。
  systemd.services.hot-cache-bind = {
    description = "Bind build cache into ~/code/aisam/build";
    wantedBy = [ "multi-user.target" ];
    after = [ "local-fs.target" "home-${config.mainUser}-code.mount" ];
    partOf = [ "home-${config.mainUser}-code.mount" ];
    path = [ pkgs.coreutils pkgs.util-linux ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      src=/persist/hot-cache/aisam-build
      target=/home/${config.mainUser}/code/aisam/build
      mkdir -p "$src" "$target"
      chown ${config.mainUser}:${config.users.users.${config.mainUser}.group} "$src" "$target" || true

      if mountpoint -q "$target" && \
         [ "$(stat -c '%d:%i' "$src")" != "$(stat -c '%d:%i' "$target")" ]; then
        while mountpoint -q "$target"; do
          umount "$target" 2>/dev/null || break
        done
      fi
      if ! mountpoint -q "$target"; then
        mount --bind "$src" "$target"
      fi
    '';
  };


  # 媒体/文档数据盘：Videos/Pictures/Downloads/Documents 落到 sda(label=data)；
  # 无 sda 时服务自动跳过，impermanence 回退 NVMe 的 /persist，单硬盘可用。
  mediaDisk = {
    enable = true;
    dirs = [ "Videos" "Pictures" "Downloads" "Documents" ];
  };

  # GTX 960M (Maxwell) 启用专有驱动: 下面两行必须**成对**取消注释 (漏掉 open
  # 那行不会被 eval 断言拦截 —— legacy_580 也带 open 模块变体, 会静默加载失败)。
  # 这些选项只在 desktop profile 的 desktop-hardware.nix 被消费; headless 不加载
  # 图形/NVIDIA 模块。
  # 背景: stable(595)分支与 open 内核模块均不支持 Maxwell, 当前方案下 960M
  # 保持闲置 (无专有/nouveau, 等效空设备); 取消注释后 960M 常开 (+5~15W),
  # CUDA 12.x 可用 (CUDA 13 已移除 sm_50, 将来 nixpkgs 默认切 13 需钉 cuda_12_x)。
  # hardware.nvidia.package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
  # hardware.nvidia.open = lib.mkForce false;

  # 本机运行期补丁已入仓: hosts/default/mihomo-local-patch.sh。
  # activation 直接执行 Nix store 中的副本，不再依赖 /persist/local 的外部文件。
  system.activationScripts.mihomo-local = lib.stringAfter [ "mihomo-config" ] ''
    ${./mihomo-local-patch.sh}
  '';
}
