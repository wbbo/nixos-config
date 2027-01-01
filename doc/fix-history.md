# 代码审查与修复记录（历史）

2026-08-31 全仓 max 级审查 (10 角度 + 本机实测验证), 6 项 findings 全部修复:

| # | 问题 | 修复 | commit |
|---|------|------|--------|
| 1 | mihomo 控制 API 绑 0.0.0.0 (secret 复用登录密码, LAN 可访问 WebUI) | `external-controller` 写死 `127.0.0.1:9090`, `ss -tlnp` 实测确认 | `69e3572` |
| 2 | `_fzf_git_status` 对未暂存行 " M path" 提取出 "M path" → git fatal | 状态列后取子串 + 剥 git C 引用 (含空格路径) 引号 + 统一 `git diff HEAD` (未跟踪走 `--no-index /dev/null`); if 块内 `set -l` 是块级作用域, 修改变量须无 `-l` | `a0037b6` |
| 3 | `_fzf_files`/`_fzf_history` 插入未转义, 含空格/引号条目被重新分词破坏 | `string escape` / `--print0` + `string split0` 单参数回填 | `a0037b6` |
| 4 | 安装钩子 `-x` 判据遇超时打断留下的半截可执行文件 → 自愈永久失效 | `--version` 鸭子判据, 损坏先 `rm` 再全量重装 | `4be29ae` |
| 5 | 静态 `resume_offset` 在 btrfs balance / 重装后过期, 唤醒静默丢会话 | 构建期探测注入 boot.nix (根 sudo 或 `sudo -n`), 探测失败保留仓库回退值 + `hibernate-now` 休眠前告警 | `265ff95` |
| 6 | 规则集单 CDN (jsdelivr), 缓存空 + CDN 不可达时规则静默落空直落 MATCH,PROXY | 三 CDN (cdn/fastly/gcore) 激活期预拉 /persist 缓存, marker 24h 防重试轰炸 | `69e3572` |

同时落地的相关修复: rime 词库持久化中途迁移竞态 (fcitx5 运行时再生 yaml 挡住 bind,
activation 失败 exit 4) —— `persistMigrate` 激活钩子自动迁移 + 一次性手工收尾。
2026-09-05 起钩子退役: rime 持久化已从「2 目录 + 2 文件 bind」整并为一个目录级
bind (`.local/share/fcitx5/rime`), 文件级 bind 竞态不复存在, 详见 modules/home/persist.nix。

2026-09-14 HM 激活失败的根因定位 (journal 逐条回溯 + 本机实测) —— 实体文件定时炸弹:

**现象**: `./build.sh` **半激活失败** —— NixOS 侧切换成功, 只有
`home-manager-wbb.service` 报 `Existing file '~/.config/systemd/user/
<旧安装单元>.service' would be clobbered`, `switch-to-configuration` 退出码 4,
**用户态配置全部未生效, 而系统看起来"没报大错"**。

**根因**: journal 显示 2026-09-09 18:24:28 排查**当时另一次** HM 激活失败
(`Failed to perform post-reload tasks` → `timed out waiting on channel`) 时,
从仓库目录用 sudo 执行了一条把单元文件从 nix store `cp` 到 `~/.config/systemd/user/`
的命令以便对照检查 —— 该路径 HM 用**符号链接**管理, `cp` 落地的是**实体文件**,
HM 拒绝覆盖 (这是保护手写单元不被误删的机制)。

**为什么潜伏 5 天才引爆** (最反直觉的一环): HM 的链接检查是**增量**的 —— 只对
「跨代际内容有变化」的路径执行。该单元内容直到 09-14 才变动:
`bb33b54` 更新 flake inputs → nixpkgs rev 变更 → 当时某个旧安装服务（已移除）的
`writeShellScript` 所引用依赖 (curl/tar/gzip/zstd/jq) 的 store 路径全变 → 新 hash →
单元内容变化 → 12:12 首次构建尝试重链, 撞上实体文件。**触发条件是「内容变化」而非
「文件存在」**, 所以它本质是定时炸弹: 埋下后静默, 直到某次 `nix flake update` 后的
第一次构建才炸。旁证: 09-10 / 09-11 各有 8 / 12 次 HM 激活**全部成功**,
09-10~09-13 零失败。

**同类问题第 4 次**: `fonts.nix`(对照实验留下的同名普通文件, 该文件已随 WPS
兼容项清理于 2026-09-26 删除) /
`fish.nix:20`(fish 首启自动生成的 config.fish) / `fcitx5.nix:132`(GUI 手动生成的
profile) 各有一条 `force = true` 记录同一模式。区别在于 **`systemd.user.services`
没有 `force` 选项**, 这次只能手工清掉。

**防护**:
- `build.sh` 增 `preflight_hm_clobber` —— 用当前代际的 `home-files` 树做期望清单,
  在 switch 前报出 HM 管理路径下的实体文件 (实测 12ms / 87 条目)。**只告警不中止**:
  内容未变时本次构建本可成功, 不该被预检拦下。局限: 只覆盖当前代际已在管的路径,
  新代际新增路径撞上实体文件仍由 HM 自行报错。
- (2026-09-18) 预检按 **HM 自己的 force 清单**过滤, 消除误报: 从代际目录 `activate`
  引用的 `check-link-targets.sh` 提取 `forcedPaths=(...)` (HM 依各文件的 force = true
  生成) —— 这些路径 HM 跳过冲突检查、`ln -Tsf` 强制替换, 实体文件无害。此前
  firefox 的 `search.json.mozlz4` (运行时必被改写) 每次 rebuild 都误报, 噪声淹没真信号。
  清单从 HM 产物实时提取, 不维护第二份。两个坑: ① gcroots 的 `home-files` 是符号
  链接, 对它 `readlink -f` 后 `dirname` 只得到 `/nix/store`, 定位 activate 必须用
  未解析路径; ② `grep -oE '"\$HOME"/[^"]+'` 会把数组字面量末尾的 `)` 一起吞掉,
  字符类须排除 `)`, 否则最后一条永不匹配。
- **排查纪律**: 查看 store 里的文件内容用 `cat` 直接读, 或落到 `/tmp`;
  **绝不要 `cp` 到 `$HOME` 下的 HM 管理路径** —— 这次的 `cp` 就是为了"方便反复看"。
- 同批修掉的相邻隐患: `build.sh` 的 adapt/restore 改为 `trap ... EXIT` 兜底 ——
  原先 `restore_adapt` 是 switch 之后的显式调用, 而脚本是 `set -euo pipefail`,
  中间任何失败都会跳过还原, 把本机硬件值 (hostPlatform / swapfile / resume_offset)
  留在工作区, 一旦顺手 commit 就进了分发模板 (这次失败即实例)。

2026-09-28 SPICE 控制台"鼠标点不动"的根因定位与修复 (源码级, 三层叠加) ——

**现象**: virt-manager 的 SPICE 控制台里指针可见可移动, 但**点击完全无效**;
键盘正常, guest 侧完全正常 (用 QEMU `input-send-event` 注入实测可点击、可开开始菜单)。

**根因 (三层, 每层都有日志或源码证据)**:
1. **spice-gtk 0.42 把 `GdkEventButton.state` 原样当按键掩码发给服务端**, 而
   GDK-Wayland 按下事件的 state **不含刚按下的键** (SPICE_DEBUG 实测 `press: state 0x0`
   与 `release: state 0x100`) → 服务端永远认为"没有键被按下"。
2. **spice-gtk 客户端默认主动请求 client mouse mode** (`channel-main.c:267`
   `requested_mouse_mode = SPICE_MOUSE_MODE_CLIENT`, 1692 行还会持续重试) ——
   删掉 VM 的 USB tablet 也没用, 客户端一连上就把模式拉回 client。
3. **spice-server 0.16 (`inputs-channel.cpp`) 在 client mode 下普通按键只有 vdagent
   一条通路** (press 分支: 有 agent → `reds_handle_agent_mouse_event()`, 否则只调
   tablet 的 `wheel()`, 普通按键直接丢弃); 而本机 guest 的 vdagent 注入进不了 Windows
   (公司终端安全软件拦合成输入的嫌疑最大) → 按键全部丢失。
   再叠加 Windows「键入时隐藏指针」: 收不到鼠标移动就一直不显示光标 —— 于是表现为
   "看不到指针也点不动" (实测: 客户端侧光标一直停在 `set_cursor: flags 1, size 0`)。

**修复** (`patches/spice-gtk-wayland-mouse.patch`, 5 处 hunk; overlay 见 libvirt.nix):
按下 `| button_mask` / 抬起 `& ~button_mask` (**X11 下按位或幂等, 不影响 X11**) +
客户端改请求 **server mode** (按键经 `sif->motion/buttons` 直接写入 QEMU 设备状态,
彻底绕开 vdagent) + `try_mouse_ungrab` 无条件解开 Wayland 指针锁定、释放序列一律走
释放路径 (修 `grab_broken` 被有意忽略 —— 见源码 bug 769635 注释 —— 导致的客户端/合成器
状态不同步; 表现为 server mode 下指针卡在窗口里出不来) 。

**配套**: win11 域移除 USB tablet (server mode 不需要, 也避免设备把模式拉回 client;
配置备份 `~/win11-xml-backup-*.xml`); `~/vm-share` / virtiofs 共享目录废弃,
guest ↔ 宿主机 传文件改走 SSH (guest → 宿主机 sshd `192.168.122.1:22`; 防火墙全局
放行 22, 见 networking.nix)。

**验证**: 修复后 virt-manager 点击与 `Ctrl+Alt` 释放指针均正常。
(注: 同一套库在 remote-viewer 里 `Ctrl+Alt` 无效、`Shift+F12` 有效 —— 那是 virt-viewer
应用层自己会吃掉 Ctrl/Alt, 与本次修复无关。)

2026-09-29 `home.sessionVariables` 死配置的根因与修复 (HM 机制级) ——

**现象**: HM 侧设的一批会话变量 (EDITOR / VISUAL / XMODIFIERS / QT_IM_MODULES /
GLFW_IM_MODULE / INPUT_METHOD / QT_QPA_PLATFORM / JAVA_HOME / CARGO_HOME /
RUSTUP_HOME / LOCALE_ARCHIVE_2_27) **从未生效** —— 终端里 `echo $EDITOR` 是空的,
systemd user env 里只有 `XMODIFIERS` (那还是系统级 `/etc/set-environment` 经
`i18n.inputMethod` 给的, 与 HM 无关)。

**根因**: HM 的 `home.sessionVariables` **只打成一个包**
(`modules/home-environment.nix:656` → `home.sessionVariablesPackage`, 内容是
`etc/profile.d/hm-session-vars.sh`), **自身没有任何激活逻辑** —— 必须由某个 shell
模块 (`programs.bash` / `programs.zsh` / `programs.fish`) 去 source 才有意义
(bash.nix:269 / fish.nix:406 各自的注入点)。而本机两处都不成立:
fish 是用 `xdg.configFile."fish/config.fish"` 手挂的 (绕过 fish 模块),
bash/zsh 模块则根本没启用 ⇒ **没有任何消费者**: 变量包生成后无人引用, 甚至
没被任何 derivation 依赖 (实测 `~/.hm-session-vars.sh` 不存在、fish conf.d 无
`hm-session-vars.fish`、`environment.d` 里只有 LOCALE_ARCHIVE)。

**修复** (`modules/home/programs/fish.nix`): 改 `programs.fish.enable = true`,
配置迁到 `shellInit` / `interactiveShellInit` / `shellAliases` / `functions`
(7 个函数拆成独立文件; `fish_add_path` 必须在**无条件**的 shellInit 里, 因为
niri-session 是非交互 login shell)。HM 生成的 config.fish 会**无条件** source
`hm-session-vars.fish` (位置在 `status is-login` / `is-interactive` 判断之前)。
链路: fish ← niri-session 的 `exec -l fish -c 'niri-session -l'` → 变量进入
niri-session → `systemctl --user import-environment` 进 systemd → niri 及全部
子进程继承。这正是 niri 官方文档"要全局可见就放 login shell 配置"的路径 ——
反之 config.kdl 的 `environment{}` 块官方明确**不传播到 systemd** (fcitx5 服务
等 systemd 单元拿不到, 必须自带 `Service.Environment`, 见 fcitx5.nix:243)。

**配套**: niri config.kdl 的 `environment{}` 移除那 5 个输入法/平台变量 (改由 HM
单一来源提供, 消除双写); fcitx5.nix 注释写明生效链路 + "关闭 programs.fish.enable
会让这批变量重新变成死配置"的警告。

**验证**: systemd user env 从 1 条 → 7 条; `/proc/$(pgrep -x niri)/environ`
(它是进程**启动时**的环境, niri 自己 `setenv` 的内容不会出现在此) 里出现
`QT_IM_MODULES` ⇒ 证明变量确经 login shell 继承而来。

**可复用排查手法** (怀疑"变量设了没生效"时): ① `nix eval` 该选项是否真有值 →
② 读 HM/nixpkgs 源码找它的**落地机制** (打到哪个文件、由谁消费) → ③ 检查落地产物
是否存在、被谁引用 → ④ 直接读目标进程 `/proc/<pid>/environ` 定位。四步即可证伪,
不必猜。

2026-09-30 Ctrl+R (fzf 历史搜索) 选中后命令前两字符重复的根因与修复 (pty 字节级复现) ——

**现象**: Ctrl+R 选中历史命令上屏后, 命令前两个字符重复显示 (`echo x` → `ececho x`),
但执行结果与新写入的 fish_history 完全正常 (**纯渲染问题, 缓冲区未被污染**);
fzf 里空选取消 (无匹配直接 Enter) 时, 命令行整行消失。

**根因**: fish 重绘引擎与 `fzf --height` 对"光标在哪"的认知错位, 两层叠加:
1. fzf 退出时以 `\r` + `[A` + `[J` 擦除自己占用的行, 硬件光标停在 (命令行行, 0 列);
   而 fish 记住的光标位置是命令行文本起点 (prompt `❯ ` 之后, 2 列) —— 错位 2 列。
2. fish 的重绘是**增量**的: 只重画"相对自己屏幕模型有变化"的区域, 且首段用相对
   移动定位 → 实际落点左移 2 列, 前 2 字符盖到 prompt 上; 后续重绘段用 `\r`+`[N C`
   等绝对定位自纠, 又把整段文本写回正确位置 → 首 2 字符在开头"残留"一份。
   缓冲未变时 (fzf 取消) fish 判定无需重绘, 被 fzf 擦除的整行保持空白。
   (上游 fish-shell#10800 为同类问题, 标记 fish 4.0 已修; 本机 fish 4.7.1 变体仍在,
   触发条件含 `--height` + 两行 starship prompt; 空白行照样触发, 与预输入无关)

**修复**: 四个 fzf 绑定函数 (`_fzf_history` / `_fzf_files` / `_fzf_git_log` /
`_fzf_git_status`, `modules/home/programs/fish.nix`) 末尾**无条件**加
`commandline -f repaint` (fzf-git.sh#105 同款方案; 实测 `repaint` 即触发全量重绘,
无需 `force-repaint`)。放在函数末尾而非 `commandline -r` 之后, 使"空选/取消"路径
同样恢复整行。**不可删除此行** —— 它是对 fzf 退出副作用的唯一补偿。

**验证**: 自建 pty 驱动 + 最小 VT 模拟器 (一次性工具 `/tmp/fzf-repro.py`, 未入库;
自动回应 DSR 光标查询) 真实运行 fish+fzf, 逐指令追踪屏幕写入: 修复前空白行/预输入/
无匹配三场景分别复现"前 2 字符重复"与"整行消失", 修复后全部正确; 修复前后
fish_history 与执行结果均干净 —— 再次确认问题只在渲染层。

2026-10-10 远程 SSH 客户端写入 `~/.ssh/config` 报 `EROFS: read-only file system, open '~/.ssh/config'` 的根因与修复 ——

**现象**: 远程 SSH 客户端连接其他设备时弹窗: 命令 "连接到主机..."
导致错误 / 发生了系统错误 (EROFS: read-only file system, open '/home/wbb/.ssh/config')。

**根因**: 远程 SSH 客户端在"连接到主机/添加主机"流程会 open(O_WRONLY) 追写
`~/.ssh/config` 的 Host 段, 而 HM 的 `programs.ssh` 把 `~/.ssh/config` **软链到
只读 nix store** (`/nix/store/...-home-manager-files/.ssh/config`) —— 任何写入必
EROFS。只读软链是 HM 的通用行为, 只在「应用需要写配置」时暴露。

**修复** (`modules/home/programs/ssh.nix`, 切到该代际后生效):
1. `home.file.".ssh/config".target = ".ssh/config.hm"` —— HM 生成物重定向落
   `~/.ssh/config.hm` (store 只读软链), 让 `~/.ssh/config` 本体不被 HM 占用;
2. 激活钩子 `ssh-config-mutable` (`entryAfter [ "linkGeneration" ]`): **seed +
   自愈** —— 文件缺失 / 仍是旧软链 / Include 行丢失时重建 (单行 Include 版),
   其余时间不碰文件。

**语义 (初版"无条件刷新"同日推进为「混合模式」)**: 初版钩子是每次激活
`install -m 600` 无条件覆盖 (权威源含运行时写的全部内容 —— 同 id_ed25519 的
权威源哲学), 但「远程主机随时变化」的真实场景下, 每加一台设备都要改 ssh.nix +
rebuild 太硬。改为分层:
- **`~/.ssh/config` (可写实体主文件, 运行时区)**: 首行
  `Include /home/<user>/.ssh/config.hm`, 其余是运行时增删的 Host (客户端
  "Add New SSH Host" / 手动追加) —— **跨 rebuild/重启持久保留**;
- **`~/.ssh/config.hm` (只读声明式片段)**: settings 渲染 (含 `"*"` 默认段),
  改 ssh.nix → rebuild 即生效 —— 声明式与运行时两部分互不打架;
- 纯临时设备还可零配置直连 (`ssh user@ip`, 不经 config), 三档按设备流动程度分层。
- 附实测: OpenSSH 10.5 对 `Include` 的相对路径 (解析到 `~/.ssh`) 与 `~` 形式
  都可解析; 最终取 eval 期展开的**绝对路径** (分发模板自动适配接收者家目录,
  解析零歧义)。first-match 语义: Include 展开在前、运行时追加在后 ——
  HostName/User/Port 等普通参数不受影响; 运行时块**无法覆盖** `"*"` 段已有
  参数 (如 Compression), 要覆盖须写进 settings。

**排查要点 (可复用)**:
- HM 激活项名字与顺序有据可查 (home-manager `modules/files.nix`):
  checkLinkTargets → writeBoundary → linkGeneration → 各钩子。需要「排在 HM 链接
  之后」的钩子用 `lib.hm.dag.entryAfter [ "linkGeneration" ]`; eval 后可从
  `home-manager-generation/activate` 里 grep `_iNote "Activating"` 验证实际顺序。
  旧代际曾管的路径在新代际缺席时, linkGeneration 的 cleanup 只删「软链进 store」
  的那种, 实体文件会跳过并告警 —— 无 clobber 风险。
- `home.file.<name>.target` 是官方选项 (`modules/lib/file-type.nix`, 默认 = attr 名),
  用它把「HM 生成物」与「用户侧可写文件」解耦 —— 避免在 `~/.ssh/config` 上引入
  `force = true` 硬覆盖 + 实体文件冲突检查的长期博弈。
- **免 root 端到端验证 HM 改动的技巧**: `nix build --impure --expr '...users.wbb.home.activationPackage'`
  可在普通用户下构建 HM 代际, 并直接执行其中的 `activate` (即
  home-manager-\<user\>.service 的运行内容) —— HM 侧改动无需等待 sudo 切换即可
  验证与生效 (系统代际切换后由 Home-Manager 服务再跑一遍, 幂等)。

2026-10-13 tuigreet 状态栏精简 + 「greetd 单元环境到不了 greeter」的机制级定位 ——

**动机**: tuigreet 状态栏常驻 `F2 Change command` / `F3 Choose session` /
`SESS Niri`。单会话主机上三者信息坍缩为同一事实 ("登录就是 Niri"): F3 列表
光标反色高亮且启动时由 remember-session 从 `/var/cache/tuigreet/lastsession-path`
同步到当前会话 (tuigreet greeter.rs:397), `SESS` 读数与它是同一份状态; F2 手输
命令入口则完全用不上。判定为冗余显示。最终按用户要求把**左侧 6 项提示全部隐去**
(含 ESC Reset), 状态栏仅剩右侧 CAPS LOCK 功能指示 (仅大写锁定时显示)。

**tuigreet 0.11.1 没有"按键切换状态栏显示"功能** (全量核对: 按键分支只有
Esc/←→/↑↓/Tab/Enter/字符/Backspace/Delete/^A/^E/^U/F2/F3/F4/F12, 无 status
相关分支; CLI 无旗标; `[keybindings]` 仅重映射 4 个菜单键, schema.rs:434-450)。
"默认隐藏 + 热键唤出"需上游 feature 或自维护 patch, 未做 —— 提示纯属装饰,
隐藏后按键功能不受影响。

**状态栏构成** (tuigreet 0.11.1 `ui/mod.rs:225-287`, 全部默认显示):
`ESC Reset` / `F2 Change command` (kb_command=2) / `F3 Choose session`
(kb_sessions=3) / `F12 Power` / `F4 Background` / `SESS|CMD <当前会话或命令>`
(Desktop 来源前缀 SESS + desktop `Name=`, 手输命令来源前缀 CMD) / 右侧
`CAPS LOCK` (仅开启时)。**隐藏提示不禁用按键** —— keyboard.rs 仅按键号分发,
与可见性无关。

**第一次尝试失败 —— `systemd.services.greetd.environment` 注入无效**:
设 `TUIGREET_STATUS_SHOW_*=0` 后实测 greeter 进程 environ 里没有这些变量,
`LANG` 也是 `en_US.UTF-8` 而非单元里设的 `zh_CN.UTF-8`。
**根因 (greetd `src/session/worker.rs`)**: greetd 拉起 greeter 子进程时的环境
只取 **PAM envlist** (`pam.getenvlist()` 后直接 execve), **不继承 daemon 自身
进程环境** —— 单元 `Environment=` 只装饰 greetd 自己。greeter 的 LANG 由
`/etc/pam/environment` 的 `LANG DEFAULT="en_US.UTF-8"` 定死 (源自
`i18n.defaultLocale`; locale.nix 的 `LC_*` 五项 extraLocaleSettings 倒是同经
pam_env 生效, 故 greeter 里 LC_TIME 等是 zh_CN)。这同时解释了 tuigreet 界面
恒英文 —— 且其内嵌 11 种语言 (ca/de/en/es/fr/it/pl/pt/ru/tr/uk) 根本没有
zh, 想要中文只能上游翻译或换图形 greeter。
**由此**: greetd.nix 里 `systemd.services.greetd.environment.LANG` 从未到过
tuigreet (2026-09-16 注释只发现它影响不到用户会话, 这次确认连 greeter 都影响
不到), 仅为 greetd 自身进程一致性保留。

**修复 (正道: tuigreet 0.11 配置文件)** —— `greetd.nix`:
```nix
environment.etc."tuigreet/config.toml".text = ''
  [layout.widgets.status_bar]
  show_reset = false            # ESC Reset
  show_command = false          # F2 Change command
  show_session = false          # F3 Choose session
  show_power = false            # F12 Power
  show_background = false       # F4 Background
  show_session_status = false   # SESS Niri (当前会话读数)
'';
```
配置加载优先级: defaults → `/etc/tuigreet/config.toml` →
`~/.config/tuigreet/config.toml` → `TUIGREET_*` 环境变量 → CLI 参数
(`tuigreet-config/src/parser.rs:36`)。可用开关共 7 个 (上表 6 个 +
show_caps_lock, 本机保留其默认 true 即右侧大写锁定指示);
`status_position = "hidden"` 整条隐藏 (含 CAPS LOCK, 未用)。
**注意热重载只在「进程启动时配置文件已存在」才启用** (`watcher.rs:83`),
启动后才出现的文件对运行中的 greeter 不可见, 需 respawn。

**验证**: ① `nix eval` etc 内容 ✓; ② 用 tuigreet 自带 `--config` 旗标喂真实
解析器: 正确配置通过 schema 校验 (走到预期的 `GREETD_SOCK must be defined`),
篡改 `show_command = "bogus"` 报 `invalid type` 且精确指向键名 —— 证明键真被
读取而非静默忽略 ✓; ③ restart greetd 换新 greeter 后目测状态栏无 F2/SESS ✓;
④ **配置热重载实测**: 后续两次改 `show_*` 开关 rebuild, 运行中的 greeter 进程
(pid 未变、未重启 greetd) 状态栏即时刷新 —— `watcher.rs` 的热重载链路真实可用
(前提: 进程启动时配置文件已存在)。

**附带发现**:
- **`systemctl restart greetd` 不会杀用户会话** —— 用户 niri 在 logind 独立
  session scope (不在 greetd cgroup), journal 实证 restart 只 SIGKILL 了
  greetd daemon 与 unix_chkpwd, 会话毫发无损。此前"restart 会踢掉会话"的
  判断是错的。
- **greetd.nix 过时注释修正**: "F2 可切换会话" → 实际 F2=手输命令、
  F3=会话列表 (greeter.rs:219-220 默认键位, 与屏上所见一致)。

2026-10-13 win11 虚拟机: 宿主↔guest 剪贴板/分辨率修复 + WebDAV 文件共享的不可修判定 ——

**背景**: win11 (libvirt) 的三项诉求 —— 剪贴板双向 / 分辨率自适应 / 文件共享。

**剪贴板 + 分辨率 (已交付)**:
- 根因: guest 缺 **spice-vdagent** (`com.redhat.spice.0` 通道 state=disconnected) ——
  SPICE 的剪贴板共享与动态分辨率都靠它, 两个问题同源;
- 修复: guest 安装 **spice-guest-tools** (官方 latest = 2018 版, 含 vdagent +
  QXL + vioserial + balloon; **注意不含 webdavd**) → 重启 guest → 通道 connected
  → 剪贴板双向 ✓ + virt-manager 的 `View → Scale Display → Auto resize` 生效 ✓。
- **传安装包进 guest 的"挂载法"** (scp 之外的通路): 宿主下载 → `xorriso -as mkisofs`
  做 ISO → 放 ventory U 盘 (`/run/media/wbb/D/wbb/`) → `virsh change-media win11
  sdb <iso> --update` **热换光驱** → guest 里从光驱安装。为什么放 U 盘: QEMU 读不了
  /home/wbb (700), U 盘挂载点 (root 属、可读) 是已验证可用的中转。

**WebDAV 文件共享 (结论: 不可修, 记录以免重蹈)**:
- 全链路本可通: virt-manager/virtinst 的官方通道名 = `org.spice-space.webdav.0`
  (源码实锤 `devices/char.py`); 加 `spiceport` 通道 (**不支持热插** —— 报
  "Hotplug unsupported for char device type 'spiceport'", 需 `--config` + VM 完整
  关机重开); guest 装 **spice-webdavd-x64-2.4.msi** (独立于 guest-tools 的包,
  官网 Other packages 栏)。
- 崩溃侦察链 (全有价值, 但最终死路):
  1. 服务 Running 却不开端口 → `Restart-Service` 后 9843 恢复监听 —— **启动时序**:
     服务先于 vioser 设备就绪, 首次失败不重试 (对策 `sc.exe config spice-webdavd
     start= delayed-auto`, 未及验证);
  2. `net use` 报**系统错误 67** → 另一依赖: Windows 的 **WebClient** 服务被公司
     安全基线禁用 → 启用后服务能维持一阵;
  3. **最终服务反复崩溃**, WER 实锤: `spice-webdavd.exe` 在**自带
     libglib-2.0-0.dll (2.58.3.0)** 中 `0xc0000005 @ 0x4e478` —— **每次崩溃偏移
     完全相同 (确定性, 代码级 bug, 与安全软件无关)**; 上游 2024-07 有同款 Win11
     报告 (spice-devel 邮件列表 "spice-webdavd service fails to start on
     Windows 11 guest in GNOME boxes") 至今无修复。
- **结论: Win11 guest 上不要再折腾 spice-webdavd**; 文件传输用 **scp**
  (guest→宿主 `192.168.122.1:22`, 22 全局放行; 图形化可上 WinSCP)。XML 里的
  webdav 通道保留 (无害; 上游修好即可直接用)。

2026-10-15 光标换用 Catppuccin Latte×Light —— 「光标三条链」机制定位与 GTK 缺口修复 ——

**背景**: 用户要求换光标 (bibata-cursors → catppuccin-cursors)。过程中暴露: 本仓
光标主题由**三条独立链路**共同决定, **必须四处同值**, 缺一即"双光标并存"或静默
fallback:

| 链路 | 管谁 | 位置 |
|------|------|------|
| niri config.kdl `cursor{ xcursor-theme }` | **桌面/合成器光标 (真源)** | `modules/home/niri/config.kdl` |
| `XCURSOR_THEME` 环境变量 | 非 GTK 的 Wayland 应用 (kitty/Qt 等) | `modules/nixos/desktop/desktop.nix` |
| gsettings `…interface.cursor-theme` | **GTK 应用** (Nautilus/Firefox 等) | `modules/home/default.nix` (dconf) |
| 包输出 | 主题资产本体 | `modules/nixos/base/packages.nix` (`catppuccin-cursors.<变体>`) |

**关键机制 (源码级)**:
- **niri 桌面光标不读 `XCURSOR_THEME` 环境变量**, 只认 config.kdl (`cursor.rs`:
  `CursorManager::new(&config.cursor.xcursor_theme, …)`); 且启动/重载时用该值
  **反向覆盖**子进程的 `XCURSOR_THEME` (`ensure_env`) —— config.kdl 才是真源。
  主题名失效时 niri **静默落到内建 fallback 光标** (`resources/cursor.rgba`,
  实测深色像素 95% = "黑箭头+白轮廓"), 不报任何错、日志无痕。
- **GTK on Wayland 不读 `XCURSOR_THEME`**, 只认 gsettings `cursor-theme`;
  未设 → Adwaita (实测 left_ptr 深色 54%, 同为黑箭头白轮廓)。修复走
  `dconf.settings` 而**非** HM `gtk` 模块 —— `~/.config/gtk-3.0/settings.ini`
  是 Noctalia 管的实体文件, `gtk.enable` 会撞 clobber (本仓已知雷型)。
- 验证手法 (本次自建): `/dev/vcs1` 直读 tty 屏幕; xcursor 二进制逐像素解析
  (主体/描边色占比, 判定主题是否真的加载); `grim -c` 截图+模板匹配在视频壁纸
  场景信噪比差, 已弃用。

**过程中的翻车 (记录在案)**:
1. 第一步只改 `XCURSOR_THEME`+包 → 漏 config.kdl 与 GTK dconf → 屏幕上的仍是
   fallback 黑箭头 (niri 反手用旧主题名覆盖了环境变量);
2. 补 config.kdl 时用 `#` 写 KDL 注释 → **整份 config 解析失败, niri 静默保留
   旧配置** (journal 可见 `error parsing KDL`), 光标当然没变。KDL 注释是
   `//`。与"KDL v2 无分号"同族陷阱 (见 memory)。

**最终选型**: Catppuccin **Latte × Light** —— 主体 `#eff1f5` (近纯白) + 灰蓝
描边 (`#6d7083` 系)。试用历程 Mocha×Rosewater (`#f5e0dc` 浅粉, 观感偏粉) →
Mocha×Light (`#cdd6f4` 中性) → Mauve → Latte×Light (近白, 用户终选)。
包结构: `catppuccin-cursors` 单包 **64 变体** (4 flavor × 16 色), **输出名驼峰**
(`latteLight`) 而**主题目录名全小写连字符** (`catppuccin-latte-light-cursors`),
四处引用拼写不同, 换主题时逐个核对。

**换主题操作清单**: 上述四处同改 → `./build.sh`。niri 经 config 热重载**即时**
生效 (桌面光标无需重启), GTK 应用新开窗口生效, 非 GTK 应用注销重登或重启该应用。

2026-12-29 `/bin/bash` 不存在（`#!/bin/bash` 脚本 bad interpreter）:

**现象**: 第三方 `install.sh`、npm 包的 bin 包装只要 shebang 写死 `#!/bin/bash`,
就报 `bad interpreter: No such file or directory`; 直觉上像"没装 bash", 实际
`/run/current-system/sw/bin/bash` 早就存在 (programs.bash.enable), 也在
`/etc/shells` 里。

**根因**: NixOS 根文件系统的 `/bin` 下只提供 `/bin/sh` (指向 bash-interactive
的 sh), **从不提供 /bin/bash**; 且没有对应 NixOS 选项 —— `environment.binsh`
只管 `/bin/sh`, 而且要求解释器能跑 login shell。nix-ld 只影响 ELF 动态链接,
对 shebang 路径无效。

**修复**: `modules/nixos/base/packages.nix` 加 tmpfiles 强制软链
`L+ /bin/bash → ${pkgs.bashInteractive}/bin/bash` (`/bin` 只读, 只能由
activation 期的 tmpfiles 建; 取 bashInteractive 与 `/bin/sh` 同包)。

**验证**: `nix eval .#nixosConfigurations.nixos.config.systemd.tmpfiles.rules` 见该行 →
`nixos-rebuild build --flake .#nixos` 通过 → 构建产物的
`lib/tmpfiles.d/00-nixos.conf:6` 含该行; 切换后 `ls -l /bin/bash`、
`bash -c 'echo ok'` 直接可用 (不经 `/run/current-system/sw/bin` 前缀)。

2026-12-30 启动优化：移除 NetworkManager-wait-online 并实测:

**改动**: `systemd.services.NetworkManager-wait-online.enable = lib.mkForce false`
(实测该单元 2.981s; 本机只有 docker/mihomo 依赖, docker 无常驻容器);
mihomo 改由 NetworkManager dispatcher 在物理网卡 up 后重启刷新 provider,
忽略 `Mihomo`/`lo`/`tun*`/容器网桥并 15s 防抖, 避免 TUN up 事件触发 restart 死循环。

**实测 (2026-12-30 重启后)**: firmware 8.089s + loader 2.018s + kernel 397ms
+ initrd 3.049s + userspace 3.640s = **17.196s**; 改前为 22.068s,
节省 4.872s。`NetworkManager-wait-online.service` masked/inactive;
mihomo 17:54:31 启动, dispatcher 17:54:34 重启一次后 active,
provider 6 个节点, 代理 204, `systemctl --failed` 为空。

**注意**: 若以后 docker 常驻容器强依赖 early network-online, 需恢复该单元
或给容器服务单独加依赖, 不要直接依赖本次禁用。
