# 可选功能开关
# profile 的桌面裁剪由 flake specialArg / build.sh 决定，不在本文件重复开关。
{ lib, ... }:
{
  options.features.audio.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "启用 PipeWire/rtkit 音频栈 (headless 的 pigma 也需要)";
  };
}
