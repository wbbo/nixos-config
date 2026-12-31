# QEMU/KVM guest 适配：虚拟磁盘、网卡、串口与 guest agent。
# 与 vmware.nix 一样对物理机没有实际影响；虚拟机可获得可启动的 virtio 模块。
{ lib, ... }:
{
  services.qemuGuest.enable = true;

  boot.initrd.availableKernelModules = [
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "virtio_net"
    "virtio_console"
    "virtio_balloon"
    "virtio_rng"
    "virtio_gpu"
    "9p"
    "9pnet_virtio"
    "qemu_fw_cfg"
  ];

  boot.kernelModules = [
    "virtio_pci"
    "virtio_blk"
    "virtio_scsi"
    "virtio_net"
    "virtio_console"
    "virtio_balloon"
    "virtio_rng"
    "virtio_gpu"
  ];
}
