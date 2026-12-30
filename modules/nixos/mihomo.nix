# Mihomo 代理 (clash-meta 内核) + TUN 透明代理 + 系统 DNS
# 配置文件: activation 生成到 /run/mihomo/config.yaml (tmpfs 无持久残留,
# 含订阅凭据经 LoadCredential 挂载供 DynamicUser 读取)
# 配置模板: mihomo.template.yaml (同目录)
# WebUI: 本地托管 (默认 metacubexd, 可用 mihomo-ui 选项切换 yacd/zashboard),
#        浏览器开 http://127.0.0.1:9090/ui (external-ui)
# config.yaml 需包含 routing-mark: 255 避免 mihomo 自身流量被 TUN 劫持造成死循环
{ config, lib, pkgs, ... }:
let
  # 本地规则集 (Nix store 固定版本): 首次安装/无网/CDN 不可达时 mihomo 立即有规则,
  # activation 不做任何 curl 下载; 更新规则集需更新 rev 后 rebuild。
  ruleset = pkgs.callPackage ./mihomo-ruleset.nix { };

  # 规则集清单 (单点维护): 模板 rule-providers 段由此生成; file 使用 Nix store
  # 中的本地 YAML payload (Upstream .txt 实际为 YAML)。
  ruleProviders = [
    { name = "reject"; behavior = "domain"; file = "reject.yaml"; }
    { name = "icloud"; behavior = "domain"; file = "icloud.yaml"; }
    { name = "apple"; behavior = "domain"; file = "apple.yaml"; }
    { name = "google"; behavior = "domain"; file = "google.yaml"; }
    { name = "proxy"; behavior = "domain"; file = "proxy.yaml"; }
    { name = "direct"; behavior = "domain"; file = "direct.yaml"; }
    { name = "private"; behavior = "domain"; file = "private.yaml"; }
    { name = "gfw"; behavior = "domain"; file = "gfw.yaml"; }
    { name = "tld-not-cn"; behavior = "domain"; file = "tld-not-cn.yaml"; }
    { name = "telegramcidr"; behavior = "ipcidr"; file = "telegramcidr.yaml"; }
    { name = "cncidr"; behavior = "ipcidr"; file = "cncidr.yaml"; }
    { name = "lancidr"; behavior = "ipcidr"; file = "lancidr.yaml"; }
    { name = "applications"; behavior = "classical"; file = "applications.yaml"; }
  ];
  # 模板 $RULE_PROVIDERS 占位: file provider, 无 url/interval, 无网络下载。
  ruleProviderYaml = lib.concatMapStringsSep "\n"
    (p: "  ${p.name}: {type: file, behavior: ${p.behavior}, path: ./ruleset/${p.file}}")
    ruleProviders;

  # WebUI 面板包 (本地托管, 经激活脚本链接到 /persist/var/lib/mihomo/ui)
  uis = {
    # nixpkgs 自带, 官方适配 mihomo
    metacubexd = pkgs.metacubexd;
    # 经典面板: 构建产物在 gh-pages 分支 (haishanh/yacd)
    yacd = pkgs.fetchFromGitHub {
      owner = "haishanh";
      repo = "yacd";
      rev = "09eb9389a7109eafd35118cbf7c2ac0860190b01";
      sha256 = "0lcfv7q500ib2zc619dih02l6441s80mrw38kbxfnxq6d5inr9a9";
    };
    # 现代风格: 构建产物在 gh-pages 分支 (Zephyruso/zashboard)
    zashboard = pkgs.fetchFromGitHub {
      owner = "Zephyruso";
      repo = "zashboard";
      rev = "3ca08fe14748c686c65c8e6987191b32490a7101";
      sha256 = "07kdpjkqw11mbx0b9p6r588687h6ln001hhp7n5gacwmaib9nycx";
    };
  };
in {
  options.mihomo-ui = lib.mkOption {
    type = lib.types.enum [ "metacubexd" "yacd" "zashboard" ];
    default = "metacubexd";
    description = "mihomo WebUI 面板 (本地托管): metacubexd / yacd / zashboard";
  };

  config = {
    services.mihomo = {
      enable = true;
      # config 由 activation 生成到 /run (tmpfs, 无持久残留): 含订阅凭据,
      # 经 LoadCredential 挂到 /run/credentials/mihomo.service/ 供 DynamicUser 读取
      configFile = "/run/mihomo/config.yaml";
      tunMode = true;
    };

    # 部署时自动生成 config.yaml 到 /run/mihomo/: 模板 + sops 订阅 URL 列表。
    # 为什么用 activation 而非 preStart: 模块的 LoadCredential 在服务启动最早阶段
    # (ExecStartPre 之前) 挂载配置, preStart 生成的文件来不及; activation 在系统
    # 激活期运行, 早于任何服务启动, 时序满足。config 落 /run (tmpfs) 而非持久层:
    # 配置本质无状态, 每次开机/rebuild 重新生成, 无残留。
    # 依赖 setupSecrets (sops 解密全部 secret) 之后运行; setupSecretsForUsers 只解
    # neededForUsers, 冷启动时 mihomo 的 secret 未就绪会回退占位。
    system.activationScripts.mihomo-config = lib.stringAfter [ "var" "setupSecrets" ] ''
      mkdir -p /run/mihomo
      # 本地规则集从 Nix store 同步到持久缓存: 首次安装/清空 persist 时零网络;
      # mihomo 的 SAFE_PATHS 只允许 -d 数据目录，不能直接读 /nix/store。
      RULESET_DIR=/persist/var/lib/mihomo/ruleset
      mkdir -p "$RULESET_DIR"
      chmod 0755 "$RULESET_DIR"
      for name in \
        apple applications cncidr direct gfw google icloud lancidr \
        private proxy reject telegramcidr tld-not-cn; do
        ${pkgs.coreutils}/bin/install -m644 \
          "${ruleset}/$name.yaml" "$RULESET_DIR/$name.yaml"
      done

      # secret 缺失时用占位(分发模板可构建), 正式机由 sops 提供
      # mihomo API secret 复用主用户密码; 该 secret 是 neededForUsers,
      # 实际位于 /run/secrets-for-users/ (经 sops.secrets...path 引用, 早于 users 段就绪)
      API_SECRET="$(cat ${config.sops.secrets.main-user-password.path} 2>/dev/null || echo 'changeme')"
      # 订阅 URL 列表: secret 值为 YAML 块标量字符串, 每行一条 URL (sops-nix 仅支持字符串 secret)
      # secret 缺失 (分发模板) → 空数组, 由下方占位兜底; sub("\\r$") 兼容 CRLF 行尾
      SUB_JSON="$(cat /run/secrets/mihomo-subscription-url 2>/dev/null \
        | ${pkgs.jq}/bin/jq -R -s 'split("\n") | map(sub("\\r$"; "") | select(length > 0))')"
      # 只接受真实 http(s) 订阅；模板占位值不启动 mihomo。
      SUB_JSON="$(printf '%s' "$SUB_JSON" | ${pkgs.jq}/bin/jq '[.[] | select(test("^https?://") and (test("YOUR-PROVIDER|REPLACE_ME") | not))]')"
      MIHOMO_ENABLED=0
      if [ "$(printf '%s' "$SUB_JSON" | ${pkgs.jq}/bin/jq 'length')" -gt 0 ]; then
        MIHOMO_ENABLED=1
        ${pkgs.coreutils}/bin/touch /run/mihomo/enabled
      else
        ${pkgs.coreutils}/bin/rm -f /run/mihomo/enabled
        echo "mihomo-subscription-url 缺失/为空/占位, 跳过 mihomo 启动" >&2
      fi
      # 按列表顺序生成 provider1/provider2/... 段 (flow style 与 rule-providers 一致)
      PROVIDERS="$(printf '%s' "$SUB_JSON" | ${pkgs.jq}/bin/jq -r 'to_entries | map("  provider\(.key + 1): {url: \(.value | @json), type: http, interval: 14400}") | join("\n")')"
      # 空列表仍生成占位段避免模板空段；无 enabled marker 时服务不会启动
      if [ -z "$PROVIDERS" ]; then
        PROVIDERS='  provider1: {url: "https://YOUR-PROVIDER/SUBSCRIBE?token=REPLACE_ME", type: http, interval: 14400}'
      fi
      # 本地规则集由 Nix 侧 ruleProviders 清单生成 (模板 $RULE_PROVIDERS 占位)
      RULE_PROVIDERS='${ruleProviderYaml}'
      export API_SECRET PROVIDERS RULE_PROVIDERS
      ${pkgs.envsubst}/bin/envsubst '$API_SECRET $PROVIDERS $RULE_PROVIDERS' < ${./mihomo.template.yaml} > /run/mihomo/config.yaml
      chmod 0600 /run/mihomo/config.yaml  # 含订阅 token/API secret, 仅 root 可读 (LoadCredential 由 root 读)
      # config 更新后重载 mihomo (绝对路径: activation PATH 无 systemd, 裸命令会 127)
      # 首次安装 (nixos-install chroot) 时 /run/current-system 尚未建立, 热重载无意义, 跳过
      # config 内容未变时跳过 restart: 每次 rebuild 无条件 restart 会重建 TUN 设备与
      # 策略路由, 窗口内直连流量被墙, 误伤同窗口的下载类激活钩子 (magpie/nvm)
      # prev 同放 /run: 开机首次生成时 prev 不存在 → try-restart, 但 mihomo 未启动
      # (try-restart 对未运行服务是 no-op), 无副作用
      if [ "$MIHOMO_ENABLED" = 1 ]; then
        if [ -x /run/current-system/sw/bin/systemctl ]; then
          MIHOMO_CONFIG_PREV=/run/mihomo/config.yaml.prev
          if ! ${pkgs.diffutils}/bin/cmp -s /run/mihomo/config.yaml "$MIHOMO_CONFIG_PREV" 2>/dev/null; then
            ${pkgs.coreutils}/bin/cp /run/mihomo/config.yaml "$MIHOMO_CONFIG_PREV"
            /run/current-system/sw/bin/systemctl try-restart mihomo
          fi
        fi
      else
        if [ -x /run/current-system/sw/bin/systemctl ]; then
          /run/current-system/sw/bin/systemctl stop mihomo 2>/dev/null || true
        fi
      fi
    '';

    # 本地托管 WebUI: 所选面板链接到 /persist/var/lib/mihomo/ui,
    # 经下方 BindPaths(/persist/var/lib/mihomo→/var/lib/private/mihomo) 出现在服务内
    # /var/lib/private/mihomo/ui (模块 ExecStart 的 -d 数据目录), config.yaml 的
    # external-ui: ./ui 相对 -d 解析, 路径匹配。
    # 数据按 FHS 落 /persist/var/lib/mihomo (状态数据在 /var/lib, 与
    # /persist/var/lib/nixos 同先例); config.yaml 在 /run (无持久残留)。
    system.activationScripts.mihomo-ui = lib.stringAfter [ "var" ] (
      let ui = uis.${config.mihomo-ui}; in ''
        mkdir -p /persist/var/lib/mihomo
        ln -sfn ${ui} /persist/var/lib/mihomo/ui
      ''
    );

    # 本机 fake-ip 闭环: dns-hijack any:53 把 TUN 内所有 53 查询截回 mihomo,
    # 本机 resolv.conf 写什么公网上游都等价 —— NM dns=none 拦掉 DHCP 下发的
    # 网关 DNS (route-exclude 段绕过劫持, 拿到的是污染应答且 mihomo 无域名
    # 元数据救不回, 绝不可用)。mihomo 挂则解析挂, 明确取舍。
    # 注意: 这条链路走 TUN 内部劫持, **不经过 dns.listen** —— 2026-09-16 已删除
    # 模板里的 listen ":53" 与其配套的防火墙 53 放行 (本机解析不受影响, 全机
    # 无任何组件把 DNS 指向 127.0.0.1)。要做"LAN 设备把本机当 DNS"的旁路由时
    # 再加回, 且建议用 networking.firewall.interfaces.<内网网卡>.allowed{UDP,TCP}
    # Ports 按接口放行 —— 全局 allowedUDPPorts/TCPPorts 等于在任何接入的网络上
    # 开放解析器 (代理端口 7890 的 LAN 共享走 proxy-lan 动态开关 —— allow-lan
    # 保持 true 让 mihomo 绑全部接口, 防火墙默认拒绝 + sudo proxy-lan on|off
    # 插拔放行规则, 见 proxy-lan.nix)。
    # resolv.conf 静态化: 三条公网 DNS (MAXNS=3 恰满, 全被劫持回 mihomo, 写谁
    # 只是语义摆设), 真正作用是把网关/内网 DNS 挡在列外。关 resolvconf 防
    # openresolv -u 把静态文件覆盖成 NM dns=none 下的空文件 (其 wrapper 变为
    # 显式报错, dispatcher 不再装)。
    networking.networkmanager.dns = "none";

    # 允许 DynamicUser=mihomo 绑定 53 端口 (DNS) + 操作 TUN 设备
    # + 尝试识别发起进程 (CAP_SYS_PTRACE): PROCESS-NAME 规则要靠枚举
    # /proc/<pid>/fd 把 socket inode 映射回进程, 而读**别的用户**的
    # /proc/<pid>/fd 需要 PTRACE_MODE_READ —— DynamicUser 身份下无此权限。
    # ⚠ 实测结论 (2026-09-13): 本能力与下方 ProtectProc/ProcSubset 全部补齐
    # 之后, 连接表里的进程名**依然是 "?"** (连自己发起的 curl 也认不出),
    # 证据指向 TUN 入口流量无 socket 可回溯的固有限制。所以**本机所有
    # PROCESS-NAME 规则实际都不生效** —— 依赖它们直达的需求 (如 Steam 联机)
    # 必须在 mihomo.template.yaml 用 DOMAIN-SUFFIX / IP-CIDR 表达 (已如此处理,
    # 见该文件 Steam/Valve 段; 不要把注释写成"进程识别已恢复")。
    # 这几项配置保留: 无害, 进程识别若将来恢复即可直接受益。
    # 无订阅时不启动服务；activation 生成 marker, 首启/rebuild 都生效。
    systemd.services.mihomo.unitConfig.ConditionPathExists = "/run/mihomo/enabled";

    # 不等 network-online (省 3s) 后，mihomo 可能早于路由/DNS 就绪而拉不到订阅；
    # NetworkManager 报告 up/连接变化时重启一次，让 provider 在真实网络下刷新。
    networking.networkmanager.dispatcherScripts = [
      {
        source = pkgs.writeShellScript "mihomo-network-refresh" ''
          # NetworkManager dispatcher: $1=接口, $2=动作
          # 不用 connectivity-change: mihomo 自己建 TUN 会触发它, 造成 restart 死循环。
          # 只看物理网卡 up；忽略 mihomo TUN/lo/容器网桥，并用时间戳防抖。
          case "$2" in
            up|vpn-up)
              case "$1" in
                lo|Mihomo|mihomo|tun*|docker*|br-*|veth*|virbr*|podman*) exit 0 ;;
              esac
              [ -e /run/mihomo/enabled ] || exit 0
              stamp=/run/mihomo-network-refresh.stamp
              now=$(${pkgs.coreutils}/bin/date +%s)
              last=$(cat "$stamp" 2>/dev/null || echo 0)
              if [ $((now - last)) -lt 15 ]; then exit 0; fi
              printf '%s\n' "$now" > "$stamp"
              ${pkgs.systemd}/bin/systemctl restart mihomo.service 2>/dev/null || true
              ;;
          esac
        '';
      }
    ];

    systemd.services.mihomo.serviceConfig = {
      AmbientCapabilities = lib.mkForce "CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW CAP_SYS_PTRACE";
      CapabilityBoundingSet = lib.mkForce "CAP_NET_ADMIN CAP_NET_BIND_SERVICE CAP_NET_RAW CAP_SYS_PTRACE";
      # gVisor netstack 需要 epoll_wait 等不在 @system-service 白名单中的 syscall
      SystemCallFilter = lib.mkForce [];
      # 进程识别的后半截: 光有 CAP_SYS_PTRACE 不够, systemd 默认还挂了
      # ProtectProc=invisible (私有 /proc, 其他用户进程不可见) + ProcSubset=pid
      # (/proc/net/* 不可见) —— 二者任一都会让 mihomo 找不到 socket 的属主。
      # 实测: 加能力后连接表进程名仍是 "?" (自己发起的 curl 也认不出)。
      # ptraceable = 允许带 CAP_SYS_PTRACE 的进程查看/跟踪其它进程;
      # all = 放开非 pid 的 /proc 项 (mihomo 要读 /proc/net/* 定位 socket inode)。
      ProtectProc = lib.mkForce "ptraceable";
      ProcSubset = lib.mkForce "all";
      # 状态数据持久化: 模块 ExecStart 用 -d /var/lib/private/mihomo (DynamicUser 的
      # StateDirectory 位于 /var/lib/private/<name>), 直接映射 /persist/var/lib/mihomo
      # 到该路径 (结构一致, 零概念转换); cache.db/ui 相对 -d 解析,
      # 经 BindPaths 落持久层。
      BindPaths = [
        "/persist/var/lib/mihomo:/var/lib/private/mihomo"
      ];
    };

    # 首次安装后的 HM 激活会触发工具安装钩子 (magpie/nvm),
    # 钩子探测 127.0.0.1:7890 走代理下载 —— mihomo 必须先行, 否则直连被墙必失败。
    # After= 仅排序不阻塞: mihomo 起不来 (如 secrets 未初始化, 无订阅配置) 时
    # HM 照常激活, 工具由 timeout 兜底记警告, 初始化 secrets 后 rebuild 补装。
    systemd.services."home-manager-${config.mainUser}".after = [ "mihomo.service" ];

    # 确保持久化目录在 BindPaths 前存在
    # tmpfiles 阶段 mihomo 用户尚未创建 (DynamicUser), 用 root 创建后
    # systemd 会在服务启动时 chown 到动态 uid (StateDirectory 机制)
    #
    # 注意: BindPaths 把此目录绑定到服务内 /var/lib/mihomo, mihomo 需写入
    # cache.db。DynamicUser 的 uid 动态, 无法用静态属主,
    # 且 StateDirectory 机制只 chown /var/lib/mihomo(宿主) 而不 chown 本目录,
    # 故用 0777 (目录仅存 cache.db/订阅缓存, 非敏感; 规则集已 Nix store 本地化)。
    # GEOIP/GEOSITE 数据库不再需要: 规则集化 (RULE-SET cncidr/private 等替代
    # GEOIP 规则), 零 geo 文件依赖，零规则集下载依赖 (见 mihomo.template.yaml)。
    systemd.tmpfiles.rules = [
      "d /persist/var/lib/mihomo 0777 root root - -"
    ];

    # 订阅 URL 有效但上游返回 0 个节点时，服务仍会 active；启动后周期检查
    # provider 总节点数，全部为 0 才记一条 warning（单个空 provider 不告警）。
    # 用 timer 而非 ExecStartPost，避免网络/API 慢时拖住启动链。
    systemd.services.mihomo-provider-check = {
      description = "检查 mihomo provider 是否真的拿到了节点";
      after = [ "mihomo.service" ];
      unitConfig.ConditionPathExists = "/run/mihomo/enabled";
      path = with pkgs; [ coreutils curl jq ];
      script = ''
        set -u
        secret_file=/run/secrets-for-users/main-user-password
        [ -r "$secret_file" ] || exit 0
        secret=$(cat "$secret_file")
        i=0
        while [ "$i" -lt 6 ]; do
          body=$(curl -fsS --max-time 3 \
            -H "Authorization: Bearer $secret" \
            http://127.0.0.1:9090/providers/proxies 2>/dev/null) || {
            i=$((i + 1)); sleep 5; continue
          }
          total=$(printf '%s' "$body" | jq '[.providers[]? | (.proxies // []) | length] | add // 0' 2>/dev/null) || total=
          if [ -n "$total" ]; then
            if [ "$total" -eq 0 ]; then
              echo "mihomo-provider-check: 所有 provider 节点数为 0 (检查订阅/网络)" >&2
            fi
            exit 0
          fi
          i=$((i + 1)); sleep 5
        done
        echo "mihomo-provider-check: 无法从 API 读取 provider 状态" >&2
        exit 0
      '';
      serviceConfig = {
        Type = "oneshot";
        Nice = 19;
      };
    };
    systemd.timers.mihomo-provider-check = {
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "60s";
        OnUnitActiveSec = "5min";
        Unit = "mihomo-provider-check.service";
      };
    };

    # TUN 需要 ip_forward=1 (mixed/system 栈通过内核 TUN 设备路由)
    boot.kernel.sysctl = {
      "net.ipv4.ip_forward" = 1;
      "net.ipv6.conf.all.forwarding" = 1;
    };

    # === TUN 防火墙兼容 (参考 nixpkgs PR #517118) ===
    # NixOS 默认 nftables + rp_filter=2 会丢弃 TUN 接口上源 IP 为
    # private/fake-ip 范围的数据包, 导致 TCP 连接无法建立。
    networking.firewall.checkReversePath = "loose";
    networking.firewall.trustedInterfaces = [ "Mihomo" ];

    # 系统 DNS 静态化 (见上方 dns=none 注释): 1.1.1.1/8.8.8.8 + 9.9.9.9
    # (Quad9, 恶意域名过滤, 常用第三极) —— 全为公网 DNS, 查询出网即被
    # dns-hijack any:53 截回 mihomo 走 fake-ip。
    networking.resolvconf.enable = false;
    environment.etc."resolv.conf".text = ''
      nameserver 1.1.1.1
      nameserver 8.8.8.8
      nameserver 9.9.9.9
      options edns0
    '';
  };
}
