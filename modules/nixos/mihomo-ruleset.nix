# Mihomo 规则集本地分发源 (Loyalsoldier/clash-rules, 固定 release rev)。
# 固定原因是 rule-provider 首次启动不能依赖网络下载；更新走 flake rebuild。
# Upstream .txt 实际是 YAML payload；这里复制为 .yaml, 与 mihomo 规则语义一致。
{ fetchFromGitHub, runCommand }:
runCommand "mihomo-ruleset-2026-12-30"
{
  src = fetchFromGitHub {
    owner = "Loyalsoldier";
    repo = "clash-rules";
    rev = "c3a755d47a8760e5a1b767479f5c741a9fbe60c2";
    hash = "sha256-g2wRB9hjJ9AiYfHa8VLDJzL3F1XcRniwYCLaIuXy66c=";
  };
} ''
  mkdir -p "$out"
  for name in \
    apple applications cncidr direct gfw google icloud lancidr \
    private proxy reject telegramcidr tld-not-cn; do
    install -Dm644 "$src/$name.txt" "$out/$name.yaml"
  done
''
