# git 提交身份 —— 非机密信息不入 secrets (2027-01-02 层级 3 精简)。
#
# user.name / user.email 会随每个提交公开发布, 不属于秘密; 迁到 local.nix
# (未跟踪) 后, secrets.yaml 只保留真 secret。经 hosts/default/configuration.nix
# 的 extraSpecialArgs 传给 Home Manager, git.nix 激活钩子生成
# ~/.config/git/identity 并经 programs.git.includes 引用。
#
# 覆盖方式 (hosts/*/local.nix 中):
#   gitUserName = "Alice";
#   gitUserEmail = "12345678+alice@users.noreply.github.com";
{ lib, ... }:
{
  options.gitUserName = lib.mkOption {
    type = lib.types.str;
    default = "";
    example = "alice";
    description = "git 提交署名 (user.name), 由 local.nix 提供, git.nix 激活钩子消费";
  };

  options.gitUserEmail = lib.mkOption {
    type = lib.types.str;
    default = "";
    example = "12345678+alice@users.noreply.github.com";
    description = "git 提交邮箱 (user.email), 建议 GitHub noreply 地址; 由 local.nix 提供";
  };
}
