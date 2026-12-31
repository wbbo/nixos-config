# Bootloader: GRUB (UEFI) + os-prober
# 双盘双 ESP (Windows 在 nvme0n1p1 独立 ESP): systemd-boot 只扫自身 ESP,
# 无法自动探测 Windows; grub 的 os-prober 全盘扫描, 跨盘 chainload bootmgfw.efi。
# 代价: 无 BLS boot counting 自动回滚 (新 generation 损坏需手动选旧条目)。
#
# 主题: vinceliuice/grub2-themes 官方 nixosModule —— 构建期生成主题包,
# 自动接线 boot.loader.grub.theme/splashImage/gfxmode, 无需跑上游 install.sh。
# 可选 theme: tela/vimix/stylish/whitesur; icon: color/white/whitesur;
# screen 需与显示器实际模式匹配 (1920x1080 → 1080p)。
{ inputs, pkgs, ... }:
{
  imports = [ inputs.grub2-themes.nixosModules.default ];

  boot.loader = {
    grub = {
      enable = true;
      efiSupport = true;
      device = "nodev";          # 双盘 UEFI: 只写 ESP, 不碰 MBR
      useOSProber = true;        # 全盘探测 Windows (跨盘跨 ESP)
      default = "saved";         # 记住上次选择的系统 (grubenv 记录, 不默认回 NixOS)
      # NVRAM 丢失时固件仍可从 ESP 的 EFI/BOOT/BOOTX64.EFI 启动。
      # 这台 ASUS 固件曾清掉 Boot#### NixOS 条目; 普通 rebuild 不会重装
      # bootloader (install-grub.pl 的 state 未变), 只能进 Live 修复。
      # 可移除安装同时写 EFI/BOOT 兜底, 但要求不写 NVRAM。
      efiInstallAsRemovable = true;
      # fallback grubx64.efi 的 prefix 通常是 EFI/BOOT, 需要同名 grub.cfg。
      # 每次生成菜单后同步一份, 避免 NVRAM 丢失后落到 grub rescue。
      extraInstallCommands = ''
        ${pkgs.coreutils}/bin/install -D -m644 /boot/grub/grub.cfg /boot/EFI/Boot/grub.cfg
      '';
      # copyKernels 不再开启: 它仅为 grub-btrfs 快照菜单服务 (快照引导链
      # 2026-09 移除, 回滚走 generation)。默认 false 时 GRUB 直接从
      # /nix/store 读内核 (GRUB 内建 btrfs 驱动, 本机已验证路径)。
    };
    grub2-theme = {
      enable = true;
      theme = "tela";            # tela (上游默认) / vimix / stylish / whitesur
      icon = "white";            # 深色背景配白色单色 logo
      screen = "1080p";           # 当前显示器实际 1920x1080
    };
    efi.canTouchEfiVariables = false;
    # 3s 菜单等待在本地启动链里约多 2s; 1s 足够按方向键/ESC,
    # 默认仍可用 grubenv saved_entry 选择上次系统。
    timeout = 1;
  };
}
