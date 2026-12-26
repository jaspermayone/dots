# Home Manager configuration
# Shared between NixOS and Darwin
{
  config,
  pkgs,
  lib,
  hostname,
  isDarwin,
  inputs,
  ...
}:

let
  # Where the Macs keep their checkout of this flake (see the bootstrap steps
  # in README.md). The NixOS hosts set their own path in hosts/<name>/.
  flakePath = "${config.home.homeDirectory}/dev/dots";

  # Try - ephemeral workspace manager (local dev machines only)
  tryEnabled = lib.elem hostname [
    "remus"
    "dippet"
    "luna"
  ];
  tryPath = "${config.home.homeDirectory}/dev/tries";

  # The 1Password SSH agent socket. luna runs the 1Password app
  # (programs._1password-gui), and on Linux the app puts its socket here.
  onePasswordAgent =
    if isDarwin then
      "\"~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock\""
    else
      "~/.1password/agent.sock";

  # Package is patched to bake in the nix ruby path so `try init`'s generated
  # shell function doesn't pick up mise's ruby via /usr/bin/env.
  # Remove once https://github.com/tobi/try/pull/116 is merged and flake updated.
  tryPackage =
    let
      ruby = pkgs.ruby_3_3;
      system = pkgs.stdenv.hostPlatform.system;
    in
    (inputs.try.packages.${system}.default).overrideAttrs (_: {
      installPhase = ''
        mkdir -p $out/bin
        cp try.rb $out/bin/try
        cp -r lib $out/bin/
        chmod +x $out/bin/try

        # The shebang too: the Linux build sandbox has no /usr/bin/env, so
        # the tryInit build below failed with exit 255 and no output when
        # nixos-install built luna (2026-11-03). macOS sandboxes have it.
        substituteInPlace $out/bin/try \
          --replace "/usr/bin/env ruby '" "${ruby}/bin/ruby '" \
          --replace-fail "#!/usr/bin/env ruby" "#!${ruby}/bin/ruby"

        wrapProgram $out/bin/try \
          --prefix PATH : ${ruby}/bin \
          --set GEM_HOME "${ruby}/lib/ruby/gems/3.3.0" \
          --set GEM_PATH "${ruby}/lib/ruby/gems/3.3.0"
      '';
    });

  # `try init` only prints a static shell function, but it spawns Ruby to do
  # it. The upstream module runs it on every shell start, which costs about
  # 50ms. Generate the same text once at build time and source the result.
  tryInit = pkgs.runCommand "try-init.zsh" { } ''
    ${tryPackage}/bin/try init ${tryPath} > $out
  '';
in

{
  imports = [
    ./bore.nix
    ../modules/home/shell.nix
    ../modules/home/ssh.nix
    ../modules/home/git.nix
    ../modules/home/configs.nix
    ../modules/home/agents
    ../modules/home/rea.nix
    inputs.try.homeModules.default
  ];

  home.stateVersion = "24.05";

  # Let Home Manager manage itself
  programs.home-manager.enable = true;

  home.username = "jsp";
  home.homeDirectory = lib.mkForce (if isDarwin then "/Users/jsp" else "/home/jsp");

  # Environment variables
  home.sessionVariables = {
    EDITOR = "nano";
    VISUAL = "nano";
    PAGER = "less";

    # Opt out of the Modern Web Guidance tool's anonymous usage reporting.
    # The skill reads this at each run, so it covers every machine.
    DISABLE_TELEMETRY = "1";

    # The oci CLI warns on every command that ~/.oci/config is world-readable.
    # It is: Home Manager writes it as a symlink into the store. The warning
    # assumes the config may hold an inline API key, and this one does not.
    # It carries only the tenancy, user and region, and names a key_file that
    # agenix keeps at mode 400. There is nothing to protect in the file
    # itself, so the warning is noise rather than a finding.
    OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING = "True";
  };

  # Direnv for per-project environments
  programs.direnv = {
    enable = true;
    enableZshIntegration = true;
    nix-direnv.enable = true;
    # Quiet loads: no env diff (a flake dev shell exports ~80 stdenv
    # variables) and no status lines. Errors still print (logError
    # ignores the filter). Needs direnv >= 2.36.
    # Not log_format = "-": the man page says it disables logging, but
    # 2.37.1 uses it as a Printf format and prints
    # "-%!!(MISSING)(EXTRA string=unloading)". An empty log_format is
    # ignored. "^$" matches no status line, so none prints.
    config.global = {
      hide_env_diff = true;
      log_filter = "^$";
    };
  };

  # nh - Nix CLI helper. Wraps nixos-rebuild/darwin-rebuild with
  # nix-output-monitor progress and an nvd diff of the new generation.
  # The NixOS hosts get nh and NH_FLAKE from the system module
  # (../modules/system/nh.nix), so only the Macs need the flake path here.
  # Garbage collection is a system job on both platforms, so no clean timer.
  programs.nh = {
    enable = true;
    flake = lib.mkIf isDarwin flakePath;
  };

  # Try - ephemeral workspace manager (local dev machines only)
  # The upstream module's shell integration stays off. It evaluates
  # `try init` at each shell start. The build-time result is sourced below.
  programs.try = {
    enable = false;
    path = tryPath;
    package = tryPackage;
  };

  programs.zsh.initContent = lib.mkIf tryEnabled ''
    source ${tryInit}
  '';

  # Ghostty terminal (installed as app bundle on macOS, skip nixpkgs package)
  programs.ghostty = {
    enable = true;
    package = null;
    # systemd socket activation requires a package; disable on packageless installs
    systemd.enable = false;
  };

  # RC files from ../../configs/rc/ directory (each file is linked as-is to ~/)
  home.file =
    builtins.listToAttrs (
      map (name: {
        name = name;
        value = {
          source = ../../configs/rc/${name};
        };
      }) (builtins.attrNames (builtins.readDir ../../configs/rc))
    )
    // {
      # Ghostty config (keybindings, settings)
      # Hyper key = caps lock = ctrl+alt+super+shift
      ".config/ghostty/config".text = ''
        # Split panes (hyper+wasd)
        keybind = ctrl+alt+super+shift+w=new_split:up
        keybind = ctrl+alt+super+shift+s=new_split:down
        keybind = ctrl+alt+super+shift+a=new_split:left
        keybind = ctrl+alt+super+shift+d=new_split:right

        # Navigate splits (hyper+arrow)
        keybind = ctrl+alt+super+shift+up=goto_split:top
        keybind = ctrl+alt+super+shift+down=goto_split:bottom
        keybind = ctrl+alt+super+shift+left=goto_split:left
        keybind = ctrl+alt+super+shift+right=goto_split:right
      '';
    }
    // lib.optionalAttrs (!isDarwin) {
      # Discord settings (skip update nag on NixOS)
      ".config/discord/settings.json".text = builtins.toJSON { SKIP_HOST_UPDATE = true; };
    }
    // lib.optionalAttrs tryEnabled {
      # Oracle Cloud CLI config. These are identifiers, not secrets: the only
      # secret is the signing key, which agenix writes to the key_file path
      # below (nix/hosts/luna/configuration.nix and nix/hosts/remus/default.nix).
      # The console shows this block when the API key is created.
      #
      # The key deliberately lives outside ~/.oci. agenix creates a secret's
      # parent directory as root, so putting it here made ~/.oci root-owned
      # and Home Manager could not write this file into it. Linux keeps the
      # agenix default under /run; darwin needs a real path, because macOS
      # clears /private/var/run at boot.
      ".oci/config".text = ''
        [DEFAULT]
        user=ocid1.user.oc1..aaaaaaaa5ghvk7lhmmjphbm6darnbygq5vuagnk4juzbwiknhsegqszs6amq
        fingerprint=24:b3:04:9a:9c:21:56:65:52:5d:c0:1c:46:ae:dd:04
        tenancy=ocid1.tenancy.oc1..aaaaaaaayy7sqzovbpf52m6zy46ymkmay4ipakmmnkwc4m3rwq2aoglahxea
        region=us-ashburn-1
        key_file=${
          if isDarwin then "${config.home.homeDirectory}/.config/oci-api-key.pem" else "/run/agenix/oci-key"
        }
      '';
    };

  home.packages =
    with pkgs;
    [
      eza
      fizzy-cli
      git-worktree-clean # `git worktree-clean`, remove merged worktrees
      phial # phial + phial-client, memory server CLI (phial.hogwarts.dev)
      rustup
    ]
    # 1Password CLI. On macOS it comes from the 1password-cli cask in
    # nix/darwin/default.nix instead: nixpkgs lags the upstream release, and two
    # copies on PATH meant the older Nix one shadowed the cask.
    ++ lib.optionals (!stdenv.isDarwin) [ _1password-cli ]
    ++ lib.optionals stdenv.isDarwin [
      pkgs.qmd
      pkgs.satmux # inflight Wi-Fi multiplexer; the server runs on a throwaway VM per flight
      pkgs.research-sources # `rsrc`; read-social-post uses it for reel transcripts (needs Ego Lite)
    ]
    # wsx - agent sessions in git worktrees (local dev machines only)
    ++ lib.optionals tryEnabled [
      # Tests off on Linux: in the nixos-install sandbox for luna
      # (2026-11-03) the test run was killed by SIGTERM (exit 143) partway
      # through its 2311 tests; upstream already skips two process tests for
      # the same kind of reason. macOS keeps the tests. Remove when a Linux
      # sandbox build passes with them on.
      (inputs.wsx.packages.${stdenv.hostPlatform.system}.default.overrideAttrs (_: {
        doCheck = !stdenv.hostPlatform.isLinux;
      }))
    ]
    # codex - OpenAI coding agent CLI (local dev machines only). From unstable: the
    # stable 0.133.0 is too old for the server's model list and fails at startup.
    ++ lib.optionals tryEnabled [ pkgs.unstable.codex ]
    # oci - Oracle Cloud CLI, for out-of-band control of alastor when the host
    # itself is unreachable. Added 2026-11-29 after a deploy put a Go build on
    # alastor's 2 cores and drove it into swap: TCP still accepted but no
    # userspace answered, so ssh was useless and the only way back was the
    # Oracle web console. `oci compute instance action --action SOFTRESET`
    # does the same thing from a terminal.
    #
    # It reads ~/.oci/config, which names an API signing key. That key is a
    # secret: put it in agenix and point the config at the decrypted path.
    # Do not commit a key or an OCID-bearing config to this repo.
    ++ lib.optionals tryEnabled [ pkgs.oci-cli ];

  # Git configuration
  jsp.git.enable = true;

  # SSH configuration
  jsp.ssh = {
    enable = true;
    zmx.enable = true;

    hosts = {
      # Default settings for all hosts
      "*" = {
        addKeysToAgent = "yes";
        extraOptions = {
          SetEnv.TERM = "xterm-256color";
          # Prefer post-quantum key exchange. macOS includes
          # /etc/ssh/crypto.conf (-> crypto/apple.conf), which moves
          # ecdh-sha2-nistp256 to the front of the list, so every server that
          # offers P-256 (the UniFi gateways, Proxmox, other Macs) negotiated
          # classical ECDH even when it also offers ML-KEM. ~/.ssh/config is
          # read first and the first value wins, so this overrides it. The ^
          # keeps the rest of the default list. Hosts with their own
          # KexAlgorithms above this block (esports-sw) keep theirs.
          KexAlgorithms = "^mlkem768x25519-sha256,sntrup761x25519-sha512";
        };
        identityAgent = onePasswordAgent;
      };

      # Alastor (tunnel server, named after Mad-Eye Moody)
      alastor = {
        hostname = "tun.hogwarts.channel";
        user = "jsp";
        zmx = true; # auto-attach zmx session
        extraOptions.SetEnv.TERM = "xterm-256color";
      };

      # ESPORTS-SW-01, the Catalyst switch in the esports lab. Only reachable
      # from the lab VLAN, so ./lab-net.sh has to be on first.
      #
      # The IOS image predates modern SSH crypto and offers nothing better than
      # SHA-1 key exchange, CBC ciphers and an RSA host key. Acceptable because
      # that VLAN has no gateway and no route off itself. Keep every one of
      # these scoped to this host and never global.
      esports-sw = {
        hostname = "172.16.0.254";
        user = "mayonej";
        extraOptions = {
          KexAlgorithms = "+diffie-hellman-group14-sha1";
          HostKeyAlgorithms = "+ssh-rsa";
          PubkeyAcceptedAlgorithms = "+ssh-rsa";
          Ciphers = "+aes256-cbc";
          MACs = "+hmac-sha1";
          # The switch allows only 3 auth retries. The agent offers four keys,
          # which exhausted them before the password prompt was ever reached.
          PubkeyAuthentication = "no";
          PreferredAuthentications = "password";
        };
      };

      # GitHub
      "github.com" = {
        hostname = "github.com";
        user = "git";
        identityAgent = onePasswordAgent;
        extraOptions = {
          PubkeyAcceptedAlgorithms = "+ssh-ed25519";
          HostkeyAlgorithms = "+ssh-ed25519";
        };
      };
    }
    # Sign in to the NixOS hosts with the post-quantum key (~/.ssh/id_mldsa44,
    # see ../hosts/jsp-authorized-keys.nix). remus only: this file is shared by
    # every host, and only remus has the key file. On luna or dippet the block
    # would leave no key to offer, and every ssh and deploy to these hosts
    # would fail.
    #
    # ssh offers every agent key before any key file, so without IdentitiesOnly
    # the 1Password Ed25519 key always signs in first and this key is never
    # used. The costs:
    # - No automatic fall back to the 1Password key for these hosts. Fall back
    #   by hand, while 1Password is unlocked, with
    #   `ssh -o IdentityFile=~/.ssh/id_ed25519.pub <host>`.
    # - The key has a passphrase and no agent can hold it, so a command with
    #   no terminal (scripts, agents, launchd jobs) cannot sign in, and a
    #   deploy asks for it once for each connection it opens (nix copy,
    #   activate, confirm). Do not add ControlMaster here to save prompts: the
    #   magicRollback confirm would then reuse a connection opened before the
    #   activation, so a deploy that breaks new SSH logins would confirm and
    #   not roll back. A slow passphrase at the confirm step makes deploy-rs
    #   roll back, which is the safe failure.
    # - A host gets the key only when it is deployed. Deploy every host before
    #   you switch remus to this block. luna has no deploy node: run `nrs` on
    #   luna itself first, or `ssh luna` from remus fails.
    #
    # User jsp only, so other accounts (fundingfindr@alastor) keep the agent.
    # Both the alias and the HostName are listed, because Match Host compares
    # whichever one is in effect. A connection by IP does not match.
    // lib.optionalAttrs (hostname == "remus") {
      "Match Host alastor,tun.hogwarts.channel,nymphadora,nymphadora.hogwarts.internal,winky,winky.hogwarts.internal,mrm-prod,mrm-prod.wildebeest-stargazer.ts.net,mrm-staging,mrm-staging.wildebeest-stargazer.ts.net,luna User jsp" =
        {
          identityFile = "~/.ssh/id_mldsa44";
          identitiesOnly = true;
        };
    };
  };
}
