# 本机定制: 主机名 / 用户名 (非机密, 纳入版本控制; 接收者改为自己的)
{ config, lib, ... }:
{
  hostName = "wbb";                 # 主机名
  mainUser = lib.mkForce "wbb";     # 用户名 (覆盖模板默认 user)
  mihomo-ui = "zashboard";          # mihomo WebUI: metacubexd / yacd / zashboard

  # 第二块盘 (Seagate ST1000DM010 1T 机械盘, sda1, LABEL=data): 2026-12-23
  # 已从旧 NTFS 数据重新格式化为 btrfs。它不在 disko 里（重装系统盘不会动它），
  # 由 modules/nixos/data-disk.nix 启动时自动挂到 /persist/hot/data；
  # 无盘或未格式化时零等待跳过，Bottles 数据回退 /persist。
  # 新增数据盘: mkfs.btrfs -L data2 /dev/sdX1，插入即自动挂到
  # /persist/hot/data2（无需改配置）。
  #
  # 2026-12-28 热数据迁移: code/.codex 已从 sda 复制到 NVMe 的
  # @persist/hot-data 嵌套子卷（不进入 @persist 的 snapper 快照），
  # 下面的 dataDisk.dirs 仍以 label=data 为键，但 dataDisk.mountRoot 指向
  # /persist/hot，因此实际 bind 源为 NVMe；sda 保留旧副本作为回退。
  dataDisk.mountRoot = "/persist/hot";
  dataDisk.dirs = {
    "code" = "data";
    ".codex" = "data";
  };

  # NVMe 热数据子卷：嵌套在 @persist 下，所以不被 @persist 的 hourly/daily
  # 快照包含（btrfs 浅快照不递归子卷），避免 15G 构建产物把快照撑大。
  fileSystems."/persist/hot/data" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "btrfs";
    options = [ "subvol=/@persist/hot-data" "noatime" "compress=zstd:3" ];
    neededForBoot = true;
  };
  systemd.tmpfiles.rules = [ "d /persist/hot 0755 root root -" ];
  # 必须先挂好 NVMe 子卷，extra-disks 才不会把 sda 的 label=data 挂到同一路径。
  systemd.services.extra-disks.after = [ "persist-hot-data.mount" ];

  # 媒体/文档数据盘：Videos/Pictures/Downloads/Documents 落到 sda(label=data)；
  # 无 sda 时服务自动跳过，impermanence 回退 NVMe 的 /persist，单硬盘可用。
  mediaDisk = {
    enable = true;
    dirs = [ "Videos" "Pictures" "Downloads" "Documents" ];
  };

  # GTX 960M (Maxwell) 启用专有驱动: 下面两行必须**成对**取消注释 (漏掉 open
  # 那行不会被 eval 断言拦截 —— legacy_580 也带 open 模块变体, 会静默加载失败)。
  # 背景: stable(595)分支与 open 内核模块均不支持 Maxwell, 当前方案下 960M
  # 保持闲置 (无专有/nouveau, 等效空设备); 取消注释后 960M 常开 (+5~15W),
  # CUDA 12.x 可用 (CUDA 13 已移除 sm_50, 将来 nixpkgs 默认切 13 需钉 cuda_12_x)。
  # hardware.nvidia.package = config.boot.kernelPackages.nvidiaPackages.legacy_580;
  # hardware.nvidia.open = lib.mkForce false;

  # 本机运行期补丁入口: 补丁脚本与特殊代理配置放在仓库外 (/persist/local),
  # 避免把机器专属规则提交到 nixos-config。
  system.activationScripts.mihomo-local = lib.stringAfter [ "mihomo-config" ] ''
    if [ -x /persist/local/bin/mihomo-local-patch ]; then
      /persist/local/bin/mihomo-local-patch
    fi
  '';
}
