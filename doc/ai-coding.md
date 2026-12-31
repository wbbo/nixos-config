# AI Coding 方案（Magpie + Codex + Pi）

本机 AI Coding 由 **Magpie** 统一提供模型网关、路由、额度与 Library；终端 Agent 保留
**Codex CLI** 与 **pi**。两者都通过本机 Magpie 网关访问模型，不依赖单独的厂商配置。

## 组件

| 组件 | 作用 |
|---|---|
| Magpie | 本地网关 `127.0.0.1:3425`、Web UI `127.0.0.1:3430`、模型路由、Library 同步 |
| Codex CLI | 终端 Coding Agent，直连 Magpie |
| pi | 终端 Coding Agent，插件与本地扩展由 `~/.pi/agent` 管理 |
| context-mode | 大输出治理、索引与代码执行；由 Pi 或 Magpie 各自按需安装，NixOS 不安装、不写清单 |
| agent-setup | Magpie Library skill；维护 Codex 状态行、Pi `single-footer.ts` |

> bili/billion-context 与 context-mode 都由各 Agent/工具自己按需安装；NixOS 只声明
> `~/.config/magpie`、`~/.pi` 等数据目录的持久化，不写插件清单，也不创建两边共享的
> 包目录或 symlink。

## Codex

配置文件：

```text
~/.codex/config.toml
```

当前关键接线：

```toml
openai_base_url = "http://127.0.0.1:3425/backend-api/codex"
experimental_realtime_ws_base_url = "http://127.0.0.1:3425/v1/realtime"

[model_providers.magpie]
base_url = "http://127.0.0.1:3425/v1"
```

Codex 不再经过 8788 或额外代理链。`modules/home/programs/magpie.nix` 只保留：

- Magpie / Pi / RTK 工具与服务安装
- Magpie 的最小引导（S3、Web key）
- 不写 Codex/Pi 配置，不写插件清单，不安装 bili/context-mode

Codex 与 Pi 的配置文件由各自工具/Magpie 同步管理，NixOS 不覆盖。

验证：

```bash
codex doctor
```

## Pi

安装位置（npm 全局装到 ~/.local，`pi update` 依赖该布局自更新；
2027-01-01 迁移，原 `~/.local/share/pi` --prefix 安装已废弃删除）：

```text
~/.local/lib/node_modules/@earendil-works/pi-coding-agent
~/.local/bin/pi
```

Pi 配置：

```text
~/.pi/agent/settings.json
~/.pi/agent/extensions/
```

本机扩展：

```text
magpie.ts           Magpie 分类/图片模型
rtk.ts              bash 命令经 rtk 改写
```

`single-footer.ts` 由 `agent-setup` skill 的模板生成：

```bash
bash ~/.config/magpie/library/skills/agent-setup/scripts/install-single-footer.sh
```

模板同步链路：

```text
Magpie Library
→ agent-setup/scripts/single-footer.ts
→ 当前设备 ~/.pi/agent/extensions/single-footer.ts
```

## Magpie 同步

`~/.config/magpie/sync.json` 当前保持 Library、providers、memory 等同步。agent settings
同步默认关闭，避免远端快照覆盖本机 Agent 配置。

## 构建与验证

```bash
cd ~/code/nixos-config
./build.sh
```

只构建不切换：

```bash
nixos-rebuild build --flake .#nixos
```

文档原则：只描述当前架构；历史迁移细节放在 Git 历史中，不写回本文。
