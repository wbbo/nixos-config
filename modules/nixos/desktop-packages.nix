# 桌面 profile 的系统级图形/办公/外设软件包
{ pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    ### 桌面管理 / 办公
    btrfs-assistant             # Snapper/btrfs 图形管理 (Qt)
    libreoffice                 # 办公套件; 默认含 zh-CN
    libva-utils

    ### Wayland 工具链
    wl-clipboard
    wl-clip-persist             # 剪贴板持久化, 由 niri spawn-at-startup 拉起
    wf-recorder                 # niri record-toggle (Mod+Alt+R)

    ### 美化 / 光标
    catppuccin-cursors.latteLight

    ### 文件管理
    # Nautilus override: 将 nautilus-python 加载器软链进 Nautilus 自己的扩展目录。
    (pkgs.nautilus.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        ln -sf ${pkgs.nautilus-python}/lib/nautilus/extensions-4/libnautilus-python.so \
          $out/lib/nautilus/extensions-4/libnautilus-python.so
      '';
    }))
    yazi

    ### 图像查看
    imv
  ];
}
