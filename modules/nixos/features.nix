# 可选功能开关
# 安装阶段可先装 headless (无桌面), 之后切换到 desktop。
{ lib, ... }:
{
  options.features.desktop.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "启用 Niri/Noctalia 桌面、greetd、音视频/外设与桌面软件包";
  };

  options.features.audio.enable = lib.mkOption {
    type = lib.types.bool;
    default = true;
    description = "启用 PipeWire/rtkit 音频栈 (headless 的 pigma 也需要)";
  };
}
