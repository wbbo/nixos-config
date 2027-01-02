{ lib, profile ? "headless", ... }:
{
  imports = lib.optionals (profile != "minimal") [
    # 容器与虚拟机: minimal (测试 VM / 纯服务器) 不装 docker / libvirt,
    # 省掉 docker-compose、qemu_kvm、swtpm、virt-manager 与 spice-gtk 补丁 overlay。
    ./docker.nix
    ./libvirt.nix
  ];
}
