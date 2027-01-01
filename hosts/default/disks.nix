# 声明式磁盘布局 —— 配合 disko (github:nix-community/disko) 使用
#
# install.sh 在安装时将 DISK_DEVICE_PLACEHOLDER 替换为目标磁盘路径,
# 然后调用: nix run github:nix-community/disko -- --mode zap_create_mount
#
# 修改子卷或挂载选项: fileSystems 由 disko 模块自动生成, 无需手动同步。
{
  disko.devices = {
    disk.main = {
      type = "disk";
      device = "DISK_DEVICE_PLACEHOLDER";
      content = {
        type = "gpt";
        partitions = {
          ESP = {
            size = "1G";
            type = "EF00";
            content = {
              type = "filesystem";
              format = "vfat";
              extraArgs = [ "-F" "32" "-n" "ESP" ];
              mountpoint = "/boot";
              mountOptions = [ "fmask=0077" "dmask=0077" ];
            };
          };
          root = {
            size = "100%";
            content = {
              type = "btrfs";
              extraArgs = [ "-f" "-L" "nixos" ];
              subvolumes = {
                "@root" = {
                  mountpoint = "/";
                  mountOptions = [ "compress=zstd:3" "noatime" ];
                };
                "@nix" = {
                  mountpoint = "/nix";
                  mountOptions = [ "compress=zstd:3" "noatime" ];
                };
                "@persist" = {
                  mountpoint = "/persist";
                  mountOptions = [ "compress=zstd:3" "noatime" ];
                };
                "@swap" = {
                  mountpoint = "/swap";
                  mountOptions = [ "noatime" ];
                  # swapfile 大小: install.sh/build.sh 按实际内存重写为与内存等大
                  # (上取整; 休眠要求 swap ≥ 内存)。这里的 16G 是未走适配脚本
                  # 时的保守默认，避免旧的 4G 默认在直接 disko/rebuild 时导致
                  # 休眠镜像写不下；内存大于 16G 仍应由 build.sh 适配。
                  swap.swapfile.size = "16G";
                };
                # 热缓存子卷: 构建产物等可重建数据, 不进入 @persist 快照;
                # 通过 hot-cache-bind 服务 bind 到 ~/code/aisam/build。
                "@persist/hot-cache" = {
                  mountpoint = null;
                  mountOptions = [ "noatime" "compress=zstd:3" ];
                };
                # libvirt 数据 (qcow2/nvram/swtpm): 独立子卷, 让 snapper 的
                # @persist 浅快照不钉住虚拟机镜像; 旧系统需手工转换, 见
                # modules/nixos/boot/persist.nix 的迁移说明。
                "@persist/var/lib/libvirt" = {
                  mountpoint = null;
                  mountOptions = [ "noatime" "compress=zstd:3" ];
                };
                # 快照存储: @persist 的嵌套子卷 .snapshots (btrfs-assistant.nix 头注释):
                # snapper 的非顶层布局需要它以 /persist/.snapshots 下 ".snapshots" 结尾命名,
                # 嵌套布局可被 btrfs-assistant 自动推断 restore 目标, 无需手工映射。
                # 必须声明 (而非依赖 snapper 兜底 mkdir): 否则落成普通目录,
                # timeline 快照会递归拷贝整个 .snapshots 目录树。
                # mountpoint = null: 不生成挂载 (父 @persist 挂载后自然可见)。
                "@persist/.snapshots" = {
                  mountpoint = null;
                  mountOptions = [ "noatime" ];
                };
              };
            };
          };
        };
      };
    };
  };
}
