# Noctalia 包 (本地补丁版) —— 供同层模块共用, 经 _module.args 暴露为 noctaliaPkg
#
# 补丁 patches/noctalia-annotation-ime.patch 针对上游 5.8.0 (c72e80d26,
# "fix(capture): enable IME in screenshot annotation (#5786)") 重基, 上游已合入
# IME 接线 / 基础文本度量 / preedit 渲染, 本补丁只保留上游仍缺的三块:
#
#   1. 标注器文字编辑增强: 到画布边界自动折行 + 垂直钳制 (超出底部整体上移保持可见)
#      + Ctrl+A 全选 (高亮/替换/清除) + 折行感知的 caret (末行 y/高, 由
#      pango_layout_get_cursor_pos 提供) + 文字编辑期间 Ctrl+C/Ctrl+S 先提交文字再
#      执行复制/保存 (否则按键被吞); 其它带修饰键的组合不再插入文本。
#   2. 拖动残影修复 (上游 bug): 脏矩形越界时 copyArgb32RectToRgba / updateSubImage
#      对越界矩形整体拒绝更新, 屏幕残留旧像素; 改为裁剪到边界后上传。
#   3. 标注文字字体: 上游把字体族硬编码为 "Sans Bold", 补丁改为可设置, 由
#      ScreenshotService 每次截图时注入 shell.font_family (text::resolveFontFamily,
#      默认 sans-serif); 字体变更时一并清空度量缓存。
#   (另含 IME delete_surrounding_text 按字节精确回退 removeTrailingBytes, 以及
#   select-all 与 IME 提交的协同。)
#
# 基础版本: 上游 5.8.0 (c72e80d267182fa1db79b044cdcaaa4f8478c83c, 2026-12-19)。
# 上游再升级后需 dry-run 核对应用情况; 若上游补齐 #2/#3 后即可删本文件 + patch
# 文件 + 两处引用, 回到 noctalia.packages.<system>.default。
{ pkgs, noctalia, ... }:
{
  _module.args.noctaliaPkg =
    noctalia.packages.${pkgs.stdenv.hostPlatform.system}.default.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ../../../patches/noctalia-annotation-ime.patch ];
    });
}
