# 硬件基线: 微码 + 可再分发固件
# profile 分层 (2027-01 minimal 二轮): minimal (测试 VM / 纯服务器) 裁掉
#   - linux-firmware: 全仓最大单项闭包 (数百 MB), VM 无需;
#     裸金属 minimal 服务器若网卡需要固件 (iwlwifi / 部分型号 r8169),
#     在 local.nix 用 mkForce 打开, 否则可能报 "no suitable firmware found"。
#   - microcode: 仅裸金属有意义, VM 无效。
# 用 mkDefault 保持 local.nix 可覆盖性 (原为 mkDefault true / 普通赋值)。
{ lib, profile ? "headless", ... }:
{
  hardware.cpu.intel.updateMicrocode = lib.mkDefault (profile != "minimal");
  hardware.cpu.amd.updateMicrocode = lib.mkDefault (profile != "minimal");
  ### 可再分发固件 (linux-firmware): iwlwifi 无线固件等。
  ### 装前 /run/current-system/firmware 仅有 regulatory.db,
  ### iwlwifi 报 "no suitable firmware found" → Wi-Fi 设备完全缺失。
  hardware.enableRedistributableFirmware = lib.mkDefault (profile != "minimal");
}
