# 系统级模块集合 —— 主机通过 `imports = [ ../../modules/nixos ]` 引入。
# 子目录按域分组（2027-01-02 目录重组）：
#   base/     全 profile 共用的基础系统
#   boot/     引导、文件系统、快照、持久化与数据盘
#   hardware/ 硬件与外设（跨 profile）
#   net/      网络与代理
#   desktop/  desktop profile 专属（无桌面安装时不加载）
#   security/ 秘密与访问
#   vm/       容器与虚拟机
{ desktop, lib, ... }:
{
  imports = [
    ./base
    ./boot
    ./hardware
    ./net
    ./security
    ./vm
  ] ++ lib.optionals desktop [
    ./desktop
  ];
}
