# 系统服务:SSH / 蓝牙 / 电源 / nix-ld
# profile 分层 (2027-01 minimal 精简): minimal 档只保留 SSH + logind;
# 电源策略 / MCE 观测 / nix-ld (magpie 运行时) / SSH 临时密码开关为非 minimal,
# blueman (GTK 蓝牙托盘, 需图形会话) 收紧到 desktop 专属。
{ lib, pkgs, profile ? "headless", ... }:
let
  # GTK3 + WebKitGTK 4.1 及其完整运行时库闭包：magpie 是 glibc 预编译二进制，
  # 经 nix-ld 加载时整个运行时库闭包都必须在 NIX_LD_LIBRARY_PATH 里。
  # (惰性求值: 仅非 minimal 分支引用时才会实例化, minimal 不产生该闭包)
  magpieNixLdLibs = pkgs.runCommand "magpie-nix-ld-libs" { } ''
    mkdir -p $out/lib
    while IFS= read -r p; do
      [ -d "$p/lib" ] || continue
      for f in "$p"/lib/*; do
        [ -e "$f" ] || continue
        ln -sfn "$f" "$out/lib/''${f##*/}"
      done
    done < ${pkgs.closureInfo { rootPaths = [ pkgs.webkitgtk_4_1 pkgs.gtk3 ]; }}/store-paths
  '';
in
{
  # config 必须用 mkMerge 组合, 不能用顶层 `//` 浅合并 —— 右操作数同名顶层
  # 键 (如 `services`) 会整块替换左值。2027-01 实测: headless/desktop 档的
  # openssh.enable/openFirewall/settings/logind 全被非 minimal 块的 `services`
  # 覆盖掉 → sshd 单元消失 (22 端口 refused); minimal 块为空所以没事。
  config = lib.mkMerge [
    {
    services.openssh.enable = true;
    # ⚠ openFirewall 默认 true 会把 22 偷偷加回 networking.firewall.allowedTCPPorts
    # (全局放行), 让 networking.nix 的来源白名单形同虚设 —— 实测 firewall-start
    # 里两条 --dport 22 并存才抓到。必须显式关。
    services.openssh.openFirewall = false;
    # 仅密钥认证, 且禁止 root SSH 登录: 22 端口按 networking.nix 的
    # allowedTCPPorts 开放, 但 root 只能走本地控制台/Live ISO 恢复。
    # 不把主用户 SSH 公钥注入 root authorized_keys（公钥由激活钩子从私钥推导），
    # 避免用户 key 泄露后直接获得 root 远程登录能力。
    services.openssh.settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
    # logind 对合盖不动作 (不挂起; 锁屏由 niri switch-events 执行,
    # 见 modules/home/niri/config.kdl)。台式机无 lid 事件, 无害。
    # 26.05 起旧选项 services.logind.lidSwitch* 已废弃, 改用 settings.Login 映射
    # logind.conf 的 HandleLidSwitch*。注意三项默认值独立: battery=suspend,
    # external-power=suspend, docked=ignore —— 只设主项时插电合盖仍会挂起
    # (曾踩坑), 故三项显式全设 ignore。
    # 想要合盖挂起的机器在 local.nix 用 mkForce 覆盖为 "suspend"。
    services.logind.settings.Login = {
      HandleLidSwitch = "ignore";
      HandleLidSwitchExternalPower = "ignore";
      HandleLidSwitchDocked = "ignore";
    };
  }
    (lib.mkIf (profile != "minimal") {
    # 临时密码登录开关: sshd 配置为首次匹配生效 —— 全局 no 先设置, Match 组内
    # 的 yes 只对组成员生效 (非成员无感)。开关本体是组成员的动态增删
    # (ssh-temp-password on|off, 见 ssh-temp-password.nix), 不需要 reload sshd。
    # Match 块必须放 extraConfig 最前 —— Match 之后的所有行都属于其作用域。
    # minimal 档连同 security/ssh-temp-password.nix 成对裁掉, 固定 key-only。
    services.openssh.extraConfig = ''
      Match Group temp-ssh-password
          PasswordAuthentication yes
          KbdInteractiveAuthentication yes
    '';
    # 组必须与 Match 同批声明 (sshd 启动时校验 Match Group 指向的组存在,
    # 不存在则拒绝启动)。members 留空 = 默认无人可用密码登录;
    # ssh-temp-password on 动态加入的用户在 rebuild/重启后可能被声明复位
    # (可预期行为: 临时授权自动过期, off 命令兜底)。
    users.groups.temp-ssh-password = { };
    # power-profiles-daemon: headless 笔记本/台式机也可用 powerprofilesctl 调档, 保持非 minimal。
    services.power-profiles-daemon.enable = true;
    # MCE (机器检查异常) 记录解码 —— i9-13900KF 存在 Vmin Shift 不可逆劣化
    # (2026-09 确诊: 随机用户态 SIGSEGV + MCE, nix/pigma/rime_deployer
    # 多进程受累), rasdaemon 持续解码 MCE 供观测缓解效果与劣化速度:
    #   ras-mc-ctl --summary / --errors
    # (26.05 module 位于 hardware.rasdaemon, 非 services.hardware)
    hardware.rasdaemon.enable = true;
    # nix-ld: 提供 /lib /lib64 真实 glibc 加载器兼容, 让非 NixOS 二进制能运行。
    # magpie 带 GUI 的预编译二进制另需 GTK3 + WebKitGTK 4.1 运行时库闭包。
    # minimal 不装 magpie (HM magpie 模块非 minimal 才导入), 整块裁掉 ——
    # 关键是省掉 webkitgtk_4_1 + gtk3 的完整闭包 (数百 MB)。
    programs.nix-ld.enable = true;
    programs.nix-ld.libraries = [ magpieNixLdLibs ];
    # 官方 install.sh 在 NixOS 上无发行版包管理器且 ldconfig -p 读不到缓存，
    # 仅靠 /usr/lib 等目录探测运行库；补两个探测点，使无参数安装默认选
    # 带 GUI 的 magpie（运行时实际加载仍走 nix-ld）。
    systemd.tmpfiles.rules = [
      "L+ /usr/lib/libwebkit2gtk-4.1.so.0 - - - - ${magpieNixLdLibs}/lib/libwebkit2gtk-4.1.so.0"
      "L+ /usr/lib/libgtk-3.so.0 - - - - ${magpieNixLdLibs}/lib/libgtk-3.so.0"
    ];
  })
    (lib.mkIf (profile == "desktop") {
    # blueman: GTK 蓝牙管理器/托盘 —— 依赖图形会话与 hardware.bluetooth
    # (仅 desktop-hardware.nix 启用), headless 上是死重, 二轮收紧到 desktop (2027-01)。
    services.blueman.enable = true;
  })
    (lib.mkIf (profile == "minimal") {
    # 文档产物 (nixos 手册 HTML + man 页 + nix manual, 实测 ~70 MiB) 在
    # 最小安装层没有查阅场景; nixos-rebuild 也不依赖它们。
    documentation.enable = false;
    # registry 的 nixpkgs 条目改指上游 —— NixOS 默认写成 build 时的本地
    # store 路径引用, 会把整份 nixpkgs 源码树 (~208 MiB) 内嵌进每个系统
    # 闭包 (实测链路: toplevel → etc → etc-nix-registry.json → source)。
    # 指向 GitHub 后 registry.json 只存文本引用; 代价是 nixpkgs#… 这类
    # 临时求值走上游分支而非与配置同源的 pin, minimal (测试 VM/纯服务器)
    # 可接受。headless/desktop 保留默认以维持 "配置与 registry 同源"。
    nix.registry.nixpkgs.to = {
      type = "github";
      owner = "NixOS";
      repo = "nixpkgs";
      ref = "nixos-26.11";
    };
  })
  ];
}
