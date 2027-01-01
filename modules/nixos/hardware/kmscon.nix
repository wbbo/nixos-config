# headless 本地 TTY 使用 kmscon 渲染字体
# - desktop 仍由 greetd + Niri 接管 tty1, 不启用 kmscon
# - kmscon 读取 fontconfig, 可使用 Maple Mono NF CN 的 CJK/Nerd Font 字形
{ desktop, ... }:
{
  services.kmscon = {
    enable = !desktop;
    config = {
      font-name = "Maple Mono NF CN";
      font-size = 18;
      hwaccel = false;
    };
    extraOptions = "--term xterm-256color";
  };

  # kmscon 的 font-name 断言要求 fontconfig 开启
  fonts.fontconfig.enable = true;
}
