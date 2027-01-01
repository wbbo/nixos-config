# sops-nix 集成: 声明式 secret 管理
# 加密的 secrets 文件签入 git, 部署时由主机 age 密钥自动解密到 /run/secrets/
{ config, lib, pkgs, ... }:
{
  sops = {
    # 默认 secrets 文件 (相对于 flake root)
    defaultSopsFile = ../../secrets/secrets.yaml;

    # 方案 B: 用 SSH 主机密钥替代 age 密钥对
    # sops-install-secrets 自动从 host key 派生 age 密钥解密,
    # 无需单独的 age keys.txt (依赖 .sops.yaml 中的 host key age 公钥)
    age.sshKeyPaths = [ "/etc/ssh/ssh_host_ed25519_key" ];

    secrets = {
      ### GitHub token netrc
      # Nix flake 拉取 GitHub inputs 时自动携带 token, 避免未认证 403
      # owner=mainUser: netrc 认证在 nix 客户端进程 (curl) 应用,
      # 非特权 `nix flake update` 也要能读; root (nixos-rebuild) 不受权限限制
      ### GitHub 凭据 (netrc 由 systemd github-netrc 服务生成三条目)
      github-username = {
        owner = config.mainUser;
        mode = "0400";
      };
      github-token = {
        owner = config.mainUser;
        mode = "0400";
      };

      ### git 提交身份 (user.name / user.email)
      # git.nix 激活钩子读取并生成 ~/.config/git/identity (programs.git.includes
      # 引用)。分发模板不含个人身份 —— 接收者在 secrets.yaml 填自己的。
      git-user-name = {
        owner = config.mainUser;
        mode = "0400";
      };
      git-user-email = {
        owner = config.mainUser;
        mode = "0400";
      };

      ### SSH 用户密钥 (id_ed25519 私钥 + 公钥)
      # ssh.nix 激活钩子再生 ~/.ssh/id_ed25519{,.pub}: 重装/换机一份 secrets
      # 恢复全部身份。私钥 YAML 块标量多行存储 (同 mihomo-subscription-url 先例)。
      # 同一 defaultSopsFile 还包含 host key 恢复字段（host-ssh-ed25519），
      # 仅供 restore-install.sh 用 --extract 读取，不在这里声明，避免写进用户 ~/.ssh。
      ssh-id-ed25519 = {
        owner = config.mainUser;
        mode = "0400";
      };
      # ssh-id-ed25519-pub 不入 secrets (可推导)：authorized_keys 注入与 ssh.nix
      # 各自用 ssh-keygen -y 现场推导 (2027-01-02 层级 3 精简)

      ### 主用户密码 (明文, sops 加密保护)
      # users.nix 激活时 mkpasswd 转 yescrypt 哈希注入 /etc/shadow (secrets 保持明文可维护)
      # neededForUsers: 解密到 /run/secrets-for-users/ (早于 users 段就绪)
      main-user-password = {
        neededForUsers = true;
      };

      ### mihomo 控制 API secret
      # 与登录密码解耦: 只用于 mihomo external-controller 的 Bearer 认证。
      # 非 neededForUsers: sops 解密到 /run/secrets/, 主用户可读取用于 WebUI 登录;
      # mihomo activation (root) 和 provider-check (root) 可读取。
      mihomo-api-secret = {
        owner = config.mainUser;
        mode = "0400";
      };
      ### Magpie S3 同步凭据（Cloudflare R2）
      # 服务运行于 mainUser，在 magpie-install 末尾读取并执行 s3 on。
      s3-access-key-id = {
        owner = config.mainUser;
        mode = "0400";
      };
      s3-secret-access-key = {
        owner = config.mainUser;
        mode = "0400";
      };
      s3-bucket = {
        owner = config.mainUser;
        mode = "0400";
      };
      s3-endpoint = {
        owner = config.mainUser;
        mode = "0400";
      };
      magpie-sync-passphrase = {
        owner = config.mainUser;
        mode = "0400";
      };

      ### mihomo 订阅 URL 列表 (YAML 块标量字符串, 每行一条)
      # 由 mihomo.nix activationScripts 按行解析, 生成 provider1/provider2/... (root 读)
      mihomo-subscription-url = {
        owner = "root";
        group = "root";
        mode = "0400";
      };
    };

    ### gh CLI 的 hosts.yml —— 声明式渲染 (sops.templates)
    # content 是含 ${placeholder} 的模板: 进 store 的只有占位符字符串
    # (<SOPS:sha256:PLACEHOLDER>), 真实 token 不落 /nix/store (全局可读)。
    # 系统激活时由 sops-install-secrets 以 root 渲染, 输出为
    # ~/.config/gh/hosts.yml 的符号链接 (指向 /run/secrets/rendered/)。
    # 语义: 整个文件由声明式拥有 —— gh auth login/logout 等运行时改动会被
    # 下次激活覆盖; 要加 GHE/多账号条目, 直接在本模板里加 (与手写钩子
    # 只盖 github.com 块不同)。git_protocol=ssh 配合 ssh.nix 的 Host 重写
    # (github.com → ssh.github.com:443, mihomo 下 22 端口不可达)。
    # 不持久化: 渲染值与链接都在 /run (tmpfs), 明文 token 不落 /persist,
    # 不会被 snapper 快照保留。
    templates."gh-hosts.yml" = {
      content = ''
        github.com:
            git_protocol: ssh
            users:
                ${config.sops.placeholder.github-username}:
            user: ${config.sops.placeholder.github-username}
            oauth_token: ${config.sops.placeholder.github-token}
      '';
      path = "${config.users.users.${config.mainUser}.home}/.config/gh/hosts.yml";
      owner = config.mainUser;
      mode = "0600";
    };
  };

  # 从 github-username + github-token 生成三条目 netrc
  # (netrc 协议需每个 host 独立 machine, 无法在值内合并;
  #  只填一次 user+token, 三个 host 由服务生成, boot 时运行)
  systemd.services.github-netrc = {
    description = "Generate GitHub netrc (three hosts)";
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = pkgs.writeShellScript "github-netrc-gen" ''
        TOKEN=$(cat /run/secrets/github-token)
        USER=$(cat /run/secrets/github-username)
        umask 077
        : > /run/secrets/github-netrc
        for host in api.github.com github.com codeload.github.com; do
          echo "machine $host login $USER password $TOKEN" >> /run/secrets/github-netrc
        done
        chown ${config.mainUser}:users /run/secrets/github-netrc
        chmod 0400 /run/secrets/github-netrc
      '';
    };
  };

  # 用户 SSH 公钥 (从 ssh-id-ed25519 私钥推导) 只注入 mainUser 的 ~/.ssh/authorized_keys。
  # root SSH 已由 services.nix 的 PermitRootLogin="no" 关闭，不再把用户 key
  # 注入 /root；激活时顺手移除历史上由本机制加入 root 的当前 key（迁移）。
  # secret 缺失 (首装未初始化) 静默跳过。
  system.activationScripts.ssh-authorized-keys =
    lib.stringAfter [ "users" "var" "setupSecrets" ] ''
      # pub 不入 secrets (可推导)：由私钥推导；推导失败 = 私钥损坏，按缺失跳过
      PUB=""
      if [ -r /run/secrets/ssh-id-ed25519 ]; then
        PUB="$(${pkgs.openssh}/bin/ssh-keygen -y -f /run/secrets/ssh-id-ed25519 2>/dev/null || true)"
      fi
      if [ -n "$PUB" ]; then
        # 迁移清理: 旧版本把同一把 key 注入 root；只删除当前 secret 对应的行，
        # 保留 root authorized_keys 里其它人工添加的 key。
        if [ -f /root/.ssh/authorized_keys ]; then
          ROOT_TMP="$(${pkgs.coreutils}/bin/mktemp)"
          ${pkgs.gnugrep}/bin/grep -vxF -e "$PUB" /root/.ssh/authorized_keys > "$ROOT_TMP" || true
          ${pkgs.coreutils}/bin/cat "$ROOT_TMP" > /root/.ssh/authorized_keys
          ${pkgs.coreutils}/bin/rm -f "$ROOT_TMP"
          ${pkgs.coreutils}/bin/chmod 600 /root/.ssh/authorized_keys
        fi

        # mainUser 的 authorized_keys 采用受管行标记：每次激活删除旧的
        # managed-by-secrets 行和当前 key 的旧式无标记行，再写当前 key。
        # 其它人工添加的 key 保留；历史上已被轮换掉的无标记 key 无法识别，
        # 需要人工清理一次。
        U_HOME="$(${pkgs.getent}/bin/getent passwd ${config.mainUser} | ${pkgs.coreutils}/bin/cut -d: -f6)"
        if [ -n "$U_HOME" ] && [ -d "$U_HOME" ]; then
          AUTH="$U_HOME/.ssh/authorized_keys"
          ${pkgs.coreutils}/bin/mkdir -p "$U_HOME/.ssh"
          ${pkgs.coreutils}/bin/chmod 700 "$U_HOME/.ssh"
          ${pkgs.coreutils}/bin/touch "$AUTH"
          TMP="$(${pkgs.coreutils}/bin/mktemp)"
          ${pkgs.gnugrep}/bin/grep -vxF -e "$PUB" "$AUTH" 2>/dev/null \
            | ${pkgs.gnugrep}/bin/grep -vE ' # managed-by-secrets$' > "$TMP" || true
          ${pkgs.coreutils}/bin/printf '%s # managed-by-secrets\n' "$PUB" >> "$TMP"
          ${pkgs.coreutils}/bin/cat "$TMP" > "$AUTH"
          ${pkgs.coreutils}/bin/rm -f "$TMP"
          ${pkgs.coreutils}/bin/chmod 600 "$AUTH"
          ${pkgs.coreutils}/bin/chown ${config.mainUser}:users "$U_HOME/.ssh" "$AUTH"
        fi
      fi
    '';
}
