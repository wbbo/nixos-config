{
  description = "NixOS 26.11 + Niri + Noctalia Shell 桌面配置 (可分发模板)";

  inputs = {
    # NixOS 26.11 发行分支 (社区标准: github tarball + netrc 三条目认证, 见 nix.nix)
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";

    # Home Manager
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Noctalia Shell —— 面板/通知/启动器/锁屏/壁纸(替代 waybar+mako+swaybg)
    # quickshell 由 noctalia 内部管理,无需在此声明
    # 固定到已验证的 rev，升级时手动改 rev 后 nix flake lock --update-input noctalia，
    # 避免 nix flake update 把主分支未验证的 quickshell API 变动带进来。
    # (分支解析走 api.github.com, 凭据由 github-netrc 的 api.github.com 条目提供,
    #  见 secrets.template.yaml; 安装期用 GITHUB_TOKEN 环境变量, 见 install.sh)
    # 注意: 不 follow 我们的 26.11 nixpkgs —— Noctalia 官方用 nixos-unstable
    # 构建, follows 到 26.11 会导致旧 quickshell/luau 编译出插件 API 只支持 3-4
    # (mpvpaper 插件需 API 9)。上游默认用 tarball 输入, 每次 rebuild 都会重新
    # 下载/解包 nixexprs.tar.zst; 这里改成同一 rev 的 github 输入并让 noctalia
    # follows 它: 版本与 noctalia 当前锁定完全一致, 但可走 Git 缓存与增量求值。
    nixpkgs-unstable = {
      url = "github:NixOS/nixpkgs/23bf3288d87fd6d46b0f2ef6e7050b770839f5d6";
    };
    noctalia = {
      url = "github:noctalia-dev/noctalia-shell/454e206ebf0303e69e9ad491cd95cf00dbd01055";
      inputs.nixpkgs.follows = "nixpkgs-unstable";
    };

    # disko —— 声明式分区 & 格式化 (替代 install.sh 的手工分区逻辑)
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # impermanence —— 声明式持久化 (home.persistence, boot 期 root bind mount)
    # 无 release tag, 社区直接跟 master; 注意 API 为重构版:
    # HM 模块由 NixOS 模块自动注入 (homeManagerModules 输出已废弃报错),
    # home.persistence 的 attr 名为持久化根路径 (不含家目录, 自动拼接)
    impermanence = {
      url = "github:nix-community/impermanence";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
    };

    # sops-nix —— 秘密管理 (age 加密, secrets 签入 git, 部署时主机密钥解密)
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # GRUB 主题 —— vinceliuice/grub2-themes 自带 nixosModule,
    # 构建期经其 install.sh 生成主题并接线 boot.loader.grub.theme
    # (theme=tela/vimix/stylish/whitesur, screen 按显示器分辨率选)
    grub2-themes = {
      url = "github:vinceliuice/grub2-themes";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, ... }@inputs: let
    # 固定主机名 —— 仅决定 flake 输出名 (nixosConfigurations.<hostName>) 与 networking.hostName 默认值。
    # 实际主机名/用户名在未跟踪的 hosts/<hostDir>/local.nix 覆盖 (networking.hostName / mainUser), 无需修改此处。
    # 模板: hosts/<hostDir>/local.nix.example；build.sh 使用 path: 引用以纳入该本机文件。
    hostName = "nixos";
    # 物理主机目录 —— hosts/<hostDir>/ 下的配置目录 (可独立于 hostName 命名)
    hostDir = "default";
    # 目标系统架构 (packages / nixosConfigurations 复用)
    system = "x86_64-linux";
    # profile 分层: minimal(最小) < headless(默认) < desktop(桌面); desktop 布尔由它派生
    mkNixos = profile: extraModules: nixpkgs.lib.nixosSystem {
      system = system;
      specialArgs = {
        inherit inputs;
        # hostName 经 specialArgs 下发到各模块 (networking.nix 等引用)
        hostName = hostName;
        desktop = profile == "desktop";
        inherit profile;
      };
      modules = [ ./hosts/${hostDir}/configuration.nix ] ++ extraModules;
    };
    # nixosConfigurations 绑在 let 里: outputs 导出它, checks 回归检查也引用它
    nixosConfigurations = {
      # 有桌面: 默认安装目标
      ${hostName} = mkNixos "desktop" [ ];
      # 无桌面: 首次安装可先装这个, 首启后 ./build.sh 切到桌面
      "${hostName}-headless" = mkNixos "headless" [ ];
      # 最小层: 仅 git/ssh/bash 等系统必需 (测试 VM / 纯服务器, 安装最快)
      "${hostName}-minimal" = mkNixos "minimal" [ ];
      # 自建安装 ISO: key-only root ssh 的零人工安装入口 (构建/用法见
      # hosts/default/install-iso.nix 头注释) —— 不读 local.nix/configuration.nix
      "${hostName}-install-iso" = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          "${inputs.nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
          ./hosts/${hostDir}/install-iso.nix
        ];
      };
    };
  in {
    packages.${system} = {
      # 导出 disko 包: install.sh 用 `nix run .#disko` 做分区 (锁定版本, 避免拉 master 触发 403)
      disko = inputs.disko.packages.${system}.disko;
      # disko-install: 新版安装引擎 (format + nixos-install; 要求 >=32G 内存
      # 且 Live 可写 store >=24G, 否则用 classic)
      disko-install = inputs.disko.packages.${system}.disko-install;
    };

    inherit nixosConfigurations;

    # eval 回归检查 (CI: nix flake check --no-build 会求值 checks, 失败直接红):
    # 防 services.nix / git.nix 的浅合并覆盖回归 (2027-01: config 顶层 `//` 右侧
    # 同名 `services` 键整块替换基础块 → headless/desktop 丢 openssh.enable,
    # sshd 单元消失 22 端口 refused; git core.autocrlf 同病)。
    # 断言用 eval 期 throw, 通过时产出空派生供 --no-build 跳过。
    checks.${system} =
      let
        inherit (nixpkgs) lib;
        cfgs = {
          ${hostName} = nixosConfigurations.${hostName}.config;
          "${hostName}-headless" = nixosConfigurations."${hostName}-headless".config;
          "${hostName}-minimal" = nixosConfigurations."${hostName}-minimal".config;
        };
        checkOne = name: c:
          let
            at = path: lib.attrByPath path null c;
            core = lib.attrByPath [ "home-manager" "users" c.mainUser "programs" "git" "settings" "core" ] { } c;
            base = [
              { what = "services.openssh.enable=true"; ok = at [ "services" "openssh" "enable" ] == true; }
              { what = "services.openssh.openFirewall=false"; ok = at [ "services" "openssh" "openFirewall" ] == false; }
              { what = "services.openssh.settings.PasswordAuthentication=false"; ok = at [ "services" "openssh" "settings" "PasswordAuthentication" ] == false; }
              { what = "services.openssh.settings.PermitRootLogin=no"; ok = at [ "services" "openssh" "settings" "PermitRootLogin" ] == "no"; }
              { what = "logind HandleLidSwitch=ignore"; ok = at [ "services" "logind" "settings" "Login" "HandleLidSwitch" ] == "ignore"; }
              { what = "git core.autocrlf=input"; ok = (core.autocrlf or null) == "input"; }
            ];
            extra =
              if name == "${hostName}-minimal" then
                [ { what = "minimal 无 git core.editor (nvim 已裁)"; ok = !(core ? editor); } ]
              else [
                { what = "git core.editor=nvim"; ok = (core.editor or null) == "nvim"; }
                { what = "git core.credential.helper=libsecret"; ok = lib.attrByPath [ "credential" "helper" ] null core == "libsecret"; }
              ];
          in
          map (x: if x.ok then null else "${name}: ${x.what}") (base ++ extra);
        failed = lib.filter (x: x != null) (lib.concatLists (lib.mapAttrsToList checkOne cfgs));
      in {
        profile-settings =
          if failed != [ ] then
            throw "profile 配置回归检查失败 (浅合并覆盖?):\n${lib.concatStringsSep "\n" failed}"
          else
            nixpkgs.legacyPackages.${system}.runCommand "profile-settings-regression-ok" { } "mkdir -p $out";
      };
  };

}
