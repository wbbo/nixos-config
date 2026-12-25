# Home Manager 激活钩子每个 switch 强制重跑
# 背景: home-manager-<user>.service 只在其生成内容变化时才被 systemd 重启 ——
# 仅改 secrets.yaml (sops 层, 不参与 HM 求值) 或外部手动修复后跑 switch,
# 激活钩子不会重新评估, installNvm 这类
# "检查外部状态并修复"的钩子 (依赖 $HOME 下文件存在性) 会错过修复窗口
# (曾例: HM 外部装好工具后配置一直未生效, 2026-08-23 实测踩坑)。
# 解法: NixOS activation script 每次 nixos-rebuild switch 无条件执行, 在此
# restart HM 服务 → 全部激活钩子以最新 secrets 重跑 (幂等, 稳态 <1s)。
# 工具补装/自检服务 (magpie-install / claude-onboard / nvm-install) 的触发
# 放在 HM 激活钩子 triggerToolInstallers (modules/home/programs/magpie.nix)：
# 不在本脚本用 `systemctl --user --machine` 触发，原因有二：
# 1) 本脚本先于 switch-to-configuration 执行，此时 HM unit 软链还是旧代际，
#    在这里 start magpie-install 跑的是旧安装脚本，新加的检测/补装要等下一轮
#    timer 才生效；
# 2) switch 窗口内 --user --machine 连接可能整段不可达，实测 30s 轮询超时后
#    被静默跳过（2026-12-25 omp 未被检测到即此因）。
# - 顺序在 setupSecrets 之后: 否则 secrets 轮换时钩子读到旧值 (同 mihomo.nix 先例)
# - unit 名用 escapeSystemdPath: HM 对用户名如此命名, 含 '-' 会转义为 \x2d
#   (手工拼接会 unit not found 被 || 吞掉, 见 greetd.nix 记录的同款坑)
# - restart 而非 try-restart: try-restart 跳过 failed 状态的 unit,
#   违背"每次 switch 必评估"的语义
# - 代价: HM generation 有变化的 switch 中旧 generation 会被先激活一次
#   (随后 switch-to-configuration 再跑新 generation); 稳态重复 <1s, 可接受
{ config, lib, utils, ... }:
{
  system.activationScripts.home-manager-restart = lib.stringAfter [ "users" "var" "setupSecrets" ] ''
    if [ -x /run/current-system/sw/bin/systemctl ]; then
      /run/current-system/sw/bin/systemctl restart \
        home-manager-${utils.escapeSystemdPath config.mainUser}.service \
        || echo "警告: home-manager-${config.mainUser}.service 重启失败"
    fi
    # 首次安装 (nixos-install chroot) 时无运行中系统, 跳过
  '';
}
