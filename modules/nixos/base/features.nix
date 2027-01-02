# 可选功能开关
# profile 的桌面裁剪由 flake specialArg / build.sh 决定，不在本文件重复开关。
{ lib, ... }:
{
  options.features.audio.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "启用 PipeWire/rtkit 音频栈 (headless 的 pigma 也需要)";
  };

  options.hibernate.enable = lib.mkOption {
    type = lib.types.bool;
    default = false;
    description = ''
      休眠约束开关 (2027-01): false (默认) = swapfile 目标 max(RAM/2, 1G)
      (内核休眠镜像 LZO 压缩, 常规用量放得下); true = 目标 RAM 等大 (全量
      保守线, 内存常占满仍要保证休眠的机器)。三端统一消费: adapt-hardware.sh
      重写 disks.nix / build.sh 漂移块 / hibernate-now 运行时检查。
    '';
  };
}
