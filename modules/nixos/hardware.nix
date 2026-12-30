# 硬件:CPU 微码与可再分发固件 (图形/蓝牙见 desktop-hardware.nix)
{ lib, ... }:
{
  ### CPU 微码固定双开 (Intel/AMD): 内核按 CPU 厂商匹配加载, 另一家无效但无害;
  ### install.sh 已移除微码检测 (hardware-configuration.nix 不再包含微码行)。
  ### Haswell TSC_DEADLINE errata 要求 ≥0x22 (装前实测 0x1c 报 Firmware Bug)。
  ### 用普通字面量而非 mkDefault: 手动 nixos-generate-config 接管时其微码行是
  ### mkDefault(1000), 字面量(100) 直接覆盖, 不会同优先级冲突; 需要禁用时
  ### 在 local.nix 用 mkForce 覆盖。
  hardware.cpu.intel.updateMicrocode = true;
  hardware.cpu.amd.updateMicrocode = true;

  ### 可再分发固件 (linux-firmware): iwlwifi 无线固件等。
  ### 装前 /run/current-system/firmware 仅有 regulatory.db,
  ### iwlwifi 报 "no suitable firmware found" → Wi-Fi 设备完全缺失。
  hardware.enableRedistributableFirmware = lib.mkDefault true;

}
