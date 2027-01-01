# headless 本地 TTY 使用 kmscon 渲染字体
# - desktop 仍由 greetd + Niri 接管 tty1, 不启用 kmscon
# - kmscon 读取 fontconfig, 可使用 Maple Mono NF CN 的 CJK/Nerd Font 字形
{ desktop, lib, profile ? "headless", ... }:
{
  services.kmscon = {
    # minimal 无字体也不起本地 TTY 渲染, 连 kmscon 一起裁掉
    enable = !desktop && profile != "minimal";
    config = {
      font-name = "Maple Mono NF CN";
      font-size = 18;
      hwaccel = false;
    };
    extraOptions = "--term xterm-256color";
  };

  # kmscon 的 font-name 断言要求 fontconfig 开启
  # kmscon 的 font-name 断言要求 fontconfig 开启; minimal 无 kmscon 无需它
  fonts.fontconfig.enable = lib.mkIf (profile != "minimal") true;
}
