# VMware guest 适配：虚拟磁盘/网卡/显卡与 guest tools。
# 该模块导入后对物理机没有实际影响；VMware 虚拟机会获得可启动的 initrd 模块。
{ lib, ... }:
{
  virtualisation.vmware.guest.enable = true;

  # 根盘可能是 vmw_pvscsi；网卡为 vmxnet3；vmwgfx 供图形控制台/VMware 显卡。
  boot.initrd.availableKernelModules = [
    "vmw_pvscsi"
    "vmxnet3"
    "vmw_vmci"
    "vmwgfx"
  ];

  boot.kernelModules = [
    "vmw_vmci"
    "vmwgfx"
    "vmxnet3"
  ];
}
