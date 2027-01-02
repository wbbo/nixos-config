# 自建安装 ISO —— 零人工重装循环的入口 (2027-01)
# 构建 (任意有 nix flakes 的机器, 通常在测试 VM 上构建后传回宿主机):
#   nix build .#nixosConfigurations.nixos-install-iso.config.system.build.isoImage
#   产物: ./result/iso/*.iso (混合 BIOS/UEFI 引导)
# 与通用上游 ISO 的唯一差别: root 走公钥登录 (下方自动化操作机公钥),
# sshd 关闭密码认证 —— vmrun+ssh 自动化脚本可直接登入 Live 环境接管安装,
# 消除 "控制台 passwd root" 这最后一处人工步骤。
# 公钥是公开信息 (非机密), 但绑定了操作机 —— 换操作机时同步替换。
{ config, lib, pkgs, ... }:
{
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = lib.mkForce "prohibit-password";
      PasswordAuthentication = lib.mkForce false;
    };
  };
  users.users.root.openssh.authorizedKeys.keys = [
    # 自动化操作机公钥 (WSL wbb ~/.ssh/id_ed25519)
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKD/2L6dPPxsT2QRY6NN2VgCyAWptzH1vNYkZiVqFXf1 wangbobo@intra.nsfocus.com"
  ];
}
