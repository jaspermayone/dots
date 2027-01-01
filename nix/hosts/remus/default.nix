# Remus - MacBook Pro M4 (dev laptop)
{
  config,
  pkgs,
  lib,
  inputs,
  hostname,
  ...
}:

{
  # Host-specific overrides go here
  # Most configuration is inherited from nix/darwin/default.nix and nix/home/default.nix

  imports = [
    ../../modules/system/restic-darwin
    ../../modules/system/nix-docker-builder
    ../../modules/system/lab-ca-trust
    ../../modules/system/age-identity
    ../../modules/system/quiet-indexing
    ./crane-push.nix
  ];

  # Keep Spotlight and Time Machine off code and agent state, so that agents
  # writing all day do not keep mds_stores busy (see the module header).
  castle.quietIndexing.enable = true;

  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). It lives in ~/.config so that jsp can
  # also edit secrets with it: agenix -i ~/.config/age/identity.pq. The classic
  # key below stays until every secret has post-quantum recipients only.
  castle.ageIdentity = {
    enable = true;
    path = "/Users/jsp/.config/age/identity.pq";
    owner = "jsp:staff";
  };

  # The classic agenix identity: a remus-only age key (remus-classic in
  # secrets/secrets.nix), made by hand with age-keygen on 2026-12-09. It
  # replaced /Users/jsp/.ssh/id_ed25519, a file copy of the 1Password key that
  # also signed in to every host. Like identity.pq, it is out of the backup.
  # No module makes this file. If it is lost, export the jsp key from 1Password
  # to a file, run age-keygen for a new key, put it in secrets.nix, run
  # agenix -r -i <export> -i ~/.config/age/identity.pq (or the 1Password PQ
  # admin key if identity.pq is gone too), then delete the export.
  age.identityPaths = [ "/Users/jsp/.config/age/identity.classic" ];

  # Agenix secrets for bore client.
  #
  # symlink = false for the same reason as atuin-key below: macOS clears
  # /private/var/run on every boot, so a secret that lives in /run/agenix is a
  # dangling symlink until activate-system runs about a minute later.
  age.secrets.bore-token = {
    file = ../../../secrets/bore-token.age;
    path = "/Users/jsp/.config/bore/token";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Oracle Cloud API signing key, for the oci CLI. ~/.oci/config points at it.
  #
  # It goes in ~/.config, not ~/.oci: agenix creates the parent as root, and
  # Home Manager owns ~/.oci for its own config file. ~/.config already
  # exists and belongs to the user, so nothing collides.
  #
  # With this, rebooting alastor when it stops answering ssh is:
  #   oci compute instance action --action SOFTRESET --instance-id <ocid>
  #
  # symlink = false for the same reason as bore-token above.
  age.secrets.oci-key = {
    file = ../../../secrets/oci-key.age;
    path = "/Users/jsp/.config/oci-api-key.pem";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Atuin encryption key for auto-login.
  #
  # symlink = false writes the key straight to `path` instead of symlinking it
  # into /run/agenix. macOS clears /private/var/run on every boot, and agenix
  # only refills it when activate-system runs about a minute later. In that
  # window the symlink dangles.
  #
  # A dangling key is not a soft failure for atuin. `atuin init zsh` calls
  # Settings::paths_ok(), which returns false if db_path, record_store_path,
  # key_path, or meta.db_path is a broken symlink. It then prints "Atuin
  # settings paths are broken" and emits no shell hooks, so every shell opened
  # in that window records no history for its whole life.
  #
  # The key stays readable across reboots this way. It is the same plaintext
  # on the same disk either way: agenix mounts no ramfs on darwin, so
  # /run/agenix is a plain directory under /private/var/run.
  age.secrets.atuin-key = {
    file = ../../../secrets/atuin-key.age;
    path = "/Users/jsp/.local/share/atuin/key";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Espanso secret matches (emails, EINs, addresses). espanso loads every
  # .yml in the match directory, so this file sits next to the public match
  # files from nix/modules/home/configs.nix. symlink = false for the same reason as
  # atuin-key above: espanso starts at login, before activate-system refills
  # /run/agenix.
  age.secrets.espanso-secrets = {
    file = ../../../secrets/espanso-secrets.age;
    path = "/Users/jsp/Library/Application Support/espanso/match/secrets.yml";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Settings of the links CLI: LINKACE_TOKEN and SEERR_API_KEY. links reads
  # ~/.config/links/env when Jasper runs it by hand, so the file is owned by jsp.
  # symlink = false puts a real file there, as for espanso-secrets above, so the
  # file stays readable when /run/agenix is empty.
  age.secrets.links-env = {
    file = ../../../secrets/links-env.age;
    path = "/Users/jsp/.config/links/env";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Claude API key (ANTHROPIC_API_KEY=...) for scripts run by hand, such as the
  # LinkAce and Mealie Batch jobs. Same layout as links-env above. Not in
  # ~/.config/anthropic, because the ant CLI keeps its sign-in profiles there.
  age.secrets.claude-api-env = {
    file = ../../../secrets/claude-api-env.age;
    path = "/Users/jsp/.config/claude-api/env";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Bing Webmaster Tools API key (BING_WMT_API_KEY=...) for the Single Feather
  # aeo-audit skill. demand.mjs reads ~/.config/bing-wmt/env when the variable
  # is not set. Same layout as links-env above.
  age.secrets.bing-wmt-env = {
    file = ../../../secrets/bing-wmt-env.age;
    path = "/Users/jsp/.config/bing-wmt/env";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Search Console OAuth file for the Single Feather gsc-ai-report skill.
  # gsc.mjs reads it at this path. See secrets.nix for what to do after a new
  # `gsc.mjs login`.
  age.secrets.gsc-oauth = {
    file = ../../../secrets/gsc-oauth.age;
    path = "/Users/jsp/.config/gsc/oauth.json";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  # Files that were only on this Mac until 2026-12-26: the Ansible vault
  # passwords, API tokens and the Android signing key of the wespta reader app
  # (lose that key and the installed app cannot be updated). Each switch writes
  # these files again, so after a change to one, run agenix -e on its secret too.
  #
  # agenix makes a missing folder as root, so make these as jsp first.
  system.activationScripts.preActivation.text = ''
    /usr/bin/sudo -u jsp -H /bin/mkdir -p \
      /Users/jsp/.config/mailtrail /Users/jsp/.config/patchwork /Users/jsp/.config/wespta-reader
  '';
  age.secrets.ansible-vault-pass = {
    file = ../../../secrets/ansible-vault-pass.age;
    path = "/Users/jsp/.vault-pass";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.ansible-vault-pass-patchwork = {
    file = ../../../secrets/ansible-vault-pass-patchwork.age;
    path = "/Users/jsp/.vault-pass-patchwork";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.now-unifi-key = {
    file = ../../../secrets/now-unifi-key.age;
    path = "/Users/jsp/.config/now-unifi.key";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.mailtrail-patchwork-hidden-address = {
    file = ../../../secrets/mailtrail-patchwork-hidden-address.age;
    path = "/Users/jsp/.config/mailtrail/patchwork-hidden-address";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.mailtrail-patchwork-ingest-token = {
    file = ../../../secrets/mailtrail-patchwork-ingest-token.age;
    path = "/Users/jsp/.config/mailtrail/patchwork-ingest-token";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.mailtrail-singlefeather-hidden-address = {
    file = ../../../secrets/mailtrail-singlefeather-hidden-address.age;
    path = "/Users/jsp/.config/mailtrail/singlefeather-hidden-address";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.mailtrail-singlefeather-ingest-token = {
    file = ../../../secrets/mailtrail-singlefeather-ingest-token.age;
    path = "/Users/jsp/.config/mailtrail/singlefeather-ingest-token";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.patchwork-pve-token = {
    file = ../../../secrets/patchwork-pve-token.age;
    path = "/Users/jsp/.config/patchwork/pve-token";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.wespta-reader-keystore = {
    file = ../../../secrets/wespta-reader-keystore.age;
    path = "/Users/jsp/.config/wespta-reader/release.jks";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };
  age.secrets.wespta-reader-keystore-properties = {
    file = ../../../secrets/wespta-reader-keystore-properties.age;
    path = "/Users/jsp/.config/wespta-reader/keystore.properties";
    symlink = false;
    owner = "jsp";
    mode = "600";
  };

  # Weekly Search Console archive of every property the login can see, so
  # each client keeps its history past the 16 months Google keeps. Monday
  # 07:00: `archive-all` pulls the new days, writes alerts.json per property
  # and weekly-<date>.json, and shows a notification when there are alerts.
  launchd.user.agents.gsc-archive = {
    serviceConfig = {
      ProgramArguments = [
        "${pkgs.nodejs}/bin/node"
        "/Users/jsp/.agents/skills/gsc-ai-report/scripts/gsc.mjs"
        "archive-all"
        "/Users/jsp/dev/work/singlefeather/gsc-archive"
      ];
      StartCalendarInterval = [
        {
          Weekday = 1;
          Hour = 7;
          Minute = 0;
        }
      ];
      StandardOutPath = "/Users/jsp/Library/Logs/gsc-archive.log";
      StandardErrorPath = "/Users/jsp/Library/Logs/gsc-archive.log";
    };
  };

  # Restic backup credentials. env holds the B2 application key
  # (B2_ACCOUNT_ID / B2_ACCOUNT_KEY), repo holds the b2:bucket:path URL, and
  # password holds the repository encryption password. The backup LaunchDaemon
  # runs as root, so these stay root-owned in /run/agenix.
  #
  # env and password are shared with the other backed-up hosts; the repo URL is
  # per host, so each host prunes its own repository and never blocks another.
  age.secrets.restic-env = {
    file = ../../../secrets/restic-env.age;
    mode = "400";
  };
  age.secrets.restic-repo = {
    file = ../../../secrets/restic-repo-remus.age;
    mode = "400";
  };
  age.secrets.restic-password = {
    file = ../../../secrets/restic-password.age;
    mode = "400";
  };

  # Nightly backup of the home directory to B2. See nix/modules/system/restic-darwin;
  # /bin/sh needs Full Disk Access before ~/Desktop, ~/Documents and
  # ~/Downloads are readable by the daemon.
  castle.backup.enable = true;

  # x86_64-linux build machine. nix.linux-builder in ../../darwin covers
  # aarch64-linux only, so without this every x86_64-linux host (nymphadora,
  # mrm-prod, mrm-staging) fails to build here, and so does
  # `nix flake check`.
  castle.nixDockerBuilder.enable = true;

  # Trust the hogwarts CA, in both of the trust stores macOS keeps. Without it
  # every lab TLS service fails to verify here: curl on the NetBox and Wazuh
  # APIs, and the browser on the Technitium consoles and the AD FS sign-in page.
  # See ../../modules/system/lab-ca-trust; it reads the chain the Ansible tree exports.
  castle.labCaTrust.enable = true;

  # Diagnostic: log the open TCP socket count of mDNSResponder and the en0
  # address every 5 minutes to /var/log/dnsleak.log, to track a suspected
  # mDNSResponder socket leak. Remove when the leak is found or ruled out.
  #
  # At 1000 sockets it alerts once, until the count drops again: a desktop
  # notification in jsp's session, and a mail to jsp. The mail goes through
  # the built-in postfix, which launchd starts on demand and which delivers
  # locally to /var/mail/jsp, so no SMTP relay or credential is needed. Read
  # it with `mail`.
  launchd.daemons.dnsleak-log = {
    script = ''
      pid=$(/usr/bin/pgrep -x mDNSResponder)
      n=$(/usr/sbin/lsof -nP -p "$pid" -a -iTCP 2>/dev/null | /usr/bin/wc -l | /usr/bin/tr -d ' ')
      ip=$(/usr/sbin/ipconfig getifaddr en0 || echo none)
      echo "$(/bin/date '+%F %T') pid=$pid tcp=$n ip=$ip" >> /var/log/dnsleak.log

      threshold=1000
      state=/var/tmp/dnsleak.alerted

      if [ "$n" -ge "$threshold" ]; then
        if [ ! -f "$state" ]; then
          /usr/bin/touch "$state"
          msg="mDNSResponder is holding $n TCP sockets (ip $ip). DNS may stall soon."

          # desktop notification in jsp's session
          uid=$(/usr/bin/id -u jsp)
          /bin/launchctl asuser "$uid" /usr/bin/sudo -u jsp /usr/bin/osascript \
            -e "display notification \"$msg\" with title \"DNS leak\" sound name \"Basso\""

          # local mail to /var/mail/jsp
          printf 'Subject: [remus] DNS leak at %s sockets\n\n%s\n\nLast log lines:\n%s\n' \
            "$n" "$msg" "$(/usr/bin/tail -12 /var/log/dnsleak.log)" \
          | /usr/sbin/sendmail jsp
        fi
      else
        /bin/rm -f "$state"
      fi
    '';
    serviceConfig.StartInterval = 300;
  };

  # Put the sticky bit back on /private/tmp when something removes it. On
  # 2026-12-26 it was 0777 after a boot, so any local process could replace
  # another user's files there, and Claude Code turned off its cross-session
  # messaging. The likely cause is the Autodesk Access service, which runs as
  # root: its provenance mark was on the directory. Each repair is logged to
  # /var/log/tmp-sticky-bit.log. Remove this when Autodesk is gone from remus
  # and the log shows no new repair after a few reboots.
  launchd.daemons.tmp-sticky-bit = {
    script = ''
      if [ ! -k /private/tmp ]; then
        mode=$(/usr/bin/stat -f %Sp /private/tmp)
        /bin/chmod 1777 /private/tmp
        echo "$(/bin/date '+%F %T') /private/tmp was $mode, set to 1777" >> /var/log/tmp-sticky-bit.log
      fi
    '';
    serviceConfig.RunAtLoad = true;
    serviceConfig.StartInterval = 300;
  };

  # Laptop-specific nix packages
  environment.systemPackages = with pkgs; [
    coreutils
    libyaml
    awscli2
    yubikey-manager
    logisim-evolution
    micromdm # includes mdmctl CLI
    # links: sorts and processes the LinkAce inbox. Reads ~/.config/links/env.
    inputs.links.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  # Homebrew on remus is declarative: a switch uninstalls every formula, cask
  # and tap that the lists here and in nix/darwin/default.nix do not name.
  # Hand installs piled up without this (2026-12-20: 40 of 76 formulae were
  # not listed, and some were copies of tools Nix already puts first on PATH).
  # "uninstall" and not "zap", so app settings and caches stay. To keep a new
  # tool, add it here before the next switch.
  homebrew.onActivation.cleanup = "uninstall";

  # Taps for the remus-only formulae and casks below. Without them, cleanup
  # would untap them.
  homebrew.taps =
    map
      (name: {
        inherit name;
        trusted = true;
      })
      [
        "antoniorodr/memo"
        "entireio/tap"
        "hashicorp/tap"
        "openclaw/tap"
        "openhue/cli"
        "razvandimescu/tap"
        "simonbs/wut"
        "steipete/tap"
        "xykong/tap"
      ];

  # Laptop-specific homebrew packages. Only tools that nixpkgs does not have
  # or that Nix does not already install: a copy here is shadowed on PATH.
  homebrew.brews = [
    # Embedded development
    "dfu-util"
    "open-ocd"
    "stlink"
    "minicom"
    "tio"
    "jimtcl"

    # Cloud and dev CLIs
    "azure-cli"
    "dotnet"
    "gemini-cli"
    "hashicorp/tap/terraform"
    "render"
    "rtk"
    "simonbs/wut/wut"

    # Build and VCS tools
    "automake"
    "git-gui" # gitk and git gui; the Nix git does not ship them
    "jj"
    "quilt"

    # Diagnostics
    "hyperfine"
    "iperf3"
    "mole"
    "testdisk"
    "razvandimescu/tap/numa"

    # Agent tools
    "openai-whisper" # read-social-post skill transcribes reels with it
    "summarize"
    "antoniorodr/memo/memo"
    "steipete/tap/imsg"
    "openclaw/tap/peekaboo" # moved here from steipete/tap on 2026-12-22
    "openhue/cli/openhue-cli"
  ];

  # Remus-specific homebrew casks
  homebrew.casks = [
    "basictex"
    "entireio/tap/entire"
    "gcloud-cli"
    "ghostty"
    "gitkraken-cli"
    "halloy"
    "homebrew-app"
    "iterm2"
    "linearmouse"
    "macpacker"
    "macusb"
    "ngrok"
    "openlogi"
    "oracle-jdk@25"
    "t3-code"
    "xquartz"
    "xykong/tap/flux-markdown"
    # `brew bundle` needs its `code` command for homebrew.vscode below, and cleanup
    # removes a VS Code cask that is not listed. bundle adopts a hand-installed app.
    "visual-studio-code"
    # Hopper, REA's deep-analysis provider (nix/modules/home/rea.nix), is not a cask:
    # the cask installs a demo build in /Applications, and the licensed copy lives in
    # ~/Applications (2026-12-03).
    "libreoffice"
  ];

  # VS Code extensions. With cleanup = "uninstall" above, a switch also removes
  # each extension that is not in this list: add a new one here to keep it.
  homebrew.vscode = [
    "aaron-bond.better-comments"
    "anthropic.claude-code"
    "arrterian.nix-env-selector"
    "bbenoist.nix"
    "bradlc.vscode-tailwindcss"
    "daylerees.rainglow"
    "expo.vscode-expo-tools"
    "github.vscode-codeql"
    "graphite.gti-vscode"
    "jnoortheen.nix-ide"
    "kickbacksai.kickbacks-ai"
    "kisstkondoros.vscode-gutter-preview"
    "llvm-vs-code-extensions.lldb-dap"
    "marlinfirmware.auto-build"
    "marus25.cortex-debug"
    "mcu-debug.debug-tracker-vscode"
    "mcu-debug.memory-view"
    "mcu-debug.peripheral-viewer"
    "mcu-debug.rtos-views"
    "mechatroner.rainbow-csv"
    "microsoft-isvexptools.powerplatform-vscode"
    "mkhl.direnv"
    "ms-azuretools.vscode-azure-functions-web"
    "ms-azuretools.vscode-azurefunctions"
    "ms-azuretools.vscode-azureresourcegroups"
    "ms-azuretools.vscode-containers"
    "ms-dotnettools.csdevkit"
    "ms-dotnettools.csharp"
    "ms-dotnettools.vscode-dotnet-runtime"
    "ms-mssql.data-workspace-vscode"
    "ms-mssql.mssql"
    "ms-mssql.sql-bindings-vscode"
    "ms-mssql.sql-database-projects-vscode"
    "ms-python.debugpy"
    "ms-python.python"
    "ms-python.vscode-pylance"
    "ms-python.vscode-python-envs"
    "ms-sarifvscode.sarif-viewer"
    "ms-vscode-remote.remote-containers"
    "ms-vscode-remote.remote-ssh"
    "ms-vscode-remote.remote-ssh-edit"
    "ms-vscode.cmake-tools"
    "ms-vscode.cpp-devtools"
    "ms-vscode.cpptools"
    "ms-vscode.cpptools-extension-pack"
    "ms-vscode.cpptools-themes"
    "ms-vscode.powershell"
    "ms-vscode.remote-explorer"
    "ms-vsliveshare.vsliveshare"
    "paulober.pico-w-go"
    "pinage404.nix-extension-pack"
    "platformio.platformio-ide"
    "raspberry-pi.raspberry-pi-pico"
    "redhat.vscode-yaml"
    "servicenow.fluent-language-extension"
    "svelte.svelte-vscode"
    "swiftlang.swift-vscode"
    "visualstudiotoolsforunity.vstuc"
    "vscode-icons-team.vscode-icons"
    "wakatime.vscode-wakatime"
  ];

  # Local names for dev servers. macOS owns the rest of /etc/hosts, so this adds
  # only the names that are missing.
  system.activationScripts.extraActivation.text =
    lib.concatMapStrings
      (name: ''
        if ! /usr/bin/awk -v n=${name} '!/^#/ { for (i = 2; i <= NF; i++) if ($i == n) f = 1 } END { exit !f }' /etc/hosts; then
          printf '127.0.0.1\t%s\n' ${name} >> /etc/hosts
        fi
      '')
      [
        "www.mlh.local"
        "api.mlh.local"
        "auth.mlh.local"
        "admin.mlh.local"
        "veritas.pd.local"
        "idp.pwl.local"
        "core.pd.local"
        "fundingfindr.localhost"
      ];

  # The three AD forests. DCs as in the Ansible group_vars (ad_dcs), PDC
  # emulator first. A forest answers only while remus can route to its VLAN
  # (on the LAN, or over that forest's WireGuard tunnel).
  environment.etc =
    let
      forests = {
        "hogwarts.internal" = {
          prongs = "10.20.3.10";
          padfoot = "10.20.3.11";
        };
        "singlefeather.internal" = {
          peregrine = "10.80.3.10";
          gyrfalcon = "10.80.3.11";
        };
        "patchwork.internal" = {
          loom = "10.90.3.10";
          spindle = "10.90.3.11";
        };
      };
      # Attr sets sort by name, so list the PDC emulator first by hand.
      pdcFirst = {
        "hogwarts.internal" = [
          "prongs"
          "padfoot"
        ];
        "singlefeather.internal" = [
          "peregrine"
          "gyrfalcon"
        ];
        "patchwork.internal" = [
          "loom"
          "spindle"
        ];
      };
      dcs =
        domain:
        map (name: {
          inherit name;
          ip = forests.${domain}.${name};
        }) pdcFirst.${domain};
      realm = lib.toUpper;
    in
    # Split DNS: only *.<forest>.internal goes to that forest's DCs, which are
    # the only servers authoritative for it. Everything else keeps the normal
    # resolver. Lookups for an unreachable forest time out after 2 seconds.
    lib.mapAttrs' (
      domain: _:
      lib.nameValuePair "resolver/${domain}" {
        text = lib.concatMapStrings (dc: "nameserver ${dc.ip}\n") (dcs domain) + "timeout 2\n";
      }
    ) forests
    // {
      # Kerberos realms for kinit. Heimdal falls back to DNS SRV lookups, but
      # an explicit realm entry still works when split DNS is not in place.
      # The KDCs are addresses, not names: loom and spindle still publish dead
      # IPv6 addresses (fd00:100:90::/64 and 2606:1440:228:7a0b::/64), and
      # Heimdal waits on them, 4 seconds per request, before it tries IPv4
      # (2026-12-23, RDP sign-in to loom). Names are fine again when those
      # AAAA records are gone.
      # The hash is the hand-written file this replaced, so activation can
      # take it over.
      "krb5.conf" = {
        knownSha256Hashes = [ "7bae9d4408fbeef83d08d15838b493603caaaa882df61766a18ba9e6e2fb8645" ];
        text = ''
          [libdefaults]
              default_realm = HOGWARTS.INTERNAL
              default_ccache_name = FILE:/tmp/krb5cc_%{uid}

          [realms]
          ${lib.concatStrings (
            lib.mapAttrsToList (domain: _: ''
              ${"    "}${realm domain} = {
              ${
                lib.concatMapStrings (dc: "        kdc = ${dc.ip}\n") (dcs domain)
              }        admin_server = ${(lib.head (dcs domain)).name}.${domain}
                  }
            '') forests
          )}
          [domain_realm]
          ${lib.concatStrings (
            lib.mapAttrsToList (domain: _: ''
              ${"    "}.${domain} = ${realm domain}
                  ${domain} = ${realm domain}
            '') forests
          )}'';
      };

      # MagicDNS without Tailscale DNS. accept-dns is off on remus (set by hand in
      # Tailscale.app: `tailscale set --accept-dns=false`), because its forwarder
      # sent each campus lookup to more than one WIT DC and dropped the slow reply,
      # and the ICMP port-unreachable bursts got flagged (INC0280977, 2026-11-17).
      # This file sends only the tailnet suffix to quad-100. The hash is the
      # hand-written file this replaced. Remove it if accept-dns goes back on.
      "resolver/wildebeest-stargazer.ts.net" = {
        knownSha256Hashes = [ "5e491a98cc5fec44e4302b92b8a5801505cf1966ff664612225fa29cba7331ac" ];
        text = ''
          nameserver 100.100.100.100
          timeout 2
        '';
      };
    };

  # With accept-dns off, Tailscale no longer adds its search domain, so short
  # names (`ssh alastor`) stop resolving. Set it here. A static list replaces the
  # DHCP search list on these services, so wit.private is listed again for campus.
  # AX88179A is left out: it carries manual WIT DNS servers, and nix-darwin would
  # clear them. Remove this with the resolver file above.
  networking.knownNetworkServices = [
    "Wi-Fi"
    "USB 10/100/1G/2.5G/5G LAN"
  ];
  networking.search = [
    "wildebeest-stargazer.ts.net"
    "wit.private"
  ];

  # Keep the lab off the Tailscale tunnel when Site Magic or a home LAN can reach
  # it, so accept-routes can stay on everywhere. It is a global switch: off at
  # the dorm also dropped the esports subnet routes (172.16.0.0/24,
  # 10.64.0.96/27), and on at the dorm sent 10.100.20.0/24 through ollivander
  # on top of Site Magic, which hung pensieve SMB (2026-12-02).
  #
  # On the dorm Jasper LAN (10.30.5.0/24, was 10.10.0.0/24) or a home LAN
  # (10.100.0.0/16 and the renumbered 10.N.3.0/24 networks), this
  # adds the two /25 halves of the Servers VLAN through the LAN router, for the
  # new range 10.20.3.0/24 and the old 10.100.20.0/24 (still bridged until the
  # renumber bridges come off, 2026-12-24). They are longer than Tailscale's
  # /24s, so the kernel picks them. Elsewhere it deletes
  # them, and the /24 through ollivander applies again.
  #
  # The address prefix alone is not proof: a hotel can hand out 10.10.0.x, and
  # some home VLANs may not reach the lab. A ping reply is not proof either,
  # because any router can answer a ping for any address, and then lab SMB and
  # Kerberos would leave the tunnel in clear text. So the router's MAC address
  # must be in trustedRouters below. Then it pings ollivander (10.20.3.62) or
  # a hogwarts DC (10.20.3.10), bound to that interface, which goes through
  # the LAN router and not the tunnel. With an unknown router or no reply, it
  # uses Tailscale. Add a router with `arp -n <router ip>` while on that LAN.
  # A MAC address can be spoofed, so this stops a stray network, not an
  # attacker who knows the MAC. The MAC check and the route both use the
  # interface that passed, so a second network with the same router IP cannot
  # take the traffic. While DHCP has no router yet, the lab uses Tailscale.
  #
  # It runs on each network change (resolv.conf is rewritten then) and every
  # 2 minutes as a fallback. Check the path with `route -n get 10.20.3.62`;
  # log in /var/log/lab-route-bypass.log. Remove it if ollivander stops
  # advertising the lab, or if Site Magic goes away. Removing the daemon does
  # not remove routes it added: after the switch, run
  # `sudo route -n delete -net 10.20.3.0/25` and the same for 10.20.3.128/25,
  # 10.100.20.0/25 and 10.100.20.128/25.
  launchd.daemons.lab-route-bypass = {
    script = ''
      log=/var/log/lab-route-bypass.log
      probes="10.20.3.62 10.20.3.10" # ollivander, a hogwarts DC
      # MAC addresses of the LAN routers that may carry lab traffic, lowercase
      # with two digits per octet. The home UniFi gateway is not listed yet.
      trustedRouters="a8:9c:6c:98:4b:95" # dorm Jasper LAN, 10.30.5.1

      want=""
      wantIfc=""
      for ifc in $(/sbin/ifconfig -l); do
        case "$ifc" in utun* | lo* | bridge* | awdl* | llw*) continue ;; esac
        ip=$(/usr/sbin/ipconfig getifaddr "$ifc" 2>/dev/null) || continue
        case "$ip" in
          10.20.3.* | 10.100.20.*)
            # on the lab VLAN itself: the LAN route is direct, so no bypass
            want=""
            break
            ;;
          10.30.5.* | 10.10.0.* | 10.100.*)
            router=$(/usr/sbin/ipconfig getoption "$ifc" router 2>/dev/null)
            [ -n "$router" ] || continue # DHCP is not done here yet
            # one ping fills the ARP entry; arp prints "8" for "08", so pad
            /sbin/ping -b "$ifc" -c 1 -t 2 -q "$router" >/dev/null 2>&1
            mac=$(/usr/sbin/arp -n -i "$ifc" "$router" 2>/dev/null | /usr/bin/awk '
              $4 ~ /:/ { n = split(tolower($4), o, ":"); s = ""
                for (i = 1; i <= n; i++) s = s (i > 1 ? ":" : "") (length(o[i]) == 1 ? "0" : "") o[i]
                print s; exit }')
            case " $trustedRouters " in
              *" ''${mac:-none} "*) ;;
              *)
                echo "$(/bin/date '+%F %T') $ifc router $router (''${mac:-no mac}) is not trusted" >> "$log"
                continue
                ;;
            esac
            for probe in $probes; do
              # any reply out of 3 counts, so one lost packet does not flap
              if /sbin/ping -b "$ifc" -c 3 -t 4 -q "$probe" >/dev/null 2>&1; then
                want=$router
                wantIfc=$ifc
                break 2
              fi
            done
            ;;
        esac
      done

      target=''${want:+$want $wantIfc} # gateway and interface, or empty for Tailscale
      changed=no
      for net in 10.20.3.0/25 10.20.3.128/25 10.100.20.0/25 10.100.20.128/25; do
        # netstat drops trailing zero octets: 10.20.3.0/25 shows as 10.20.3/25
        shown=''${net/.0\/25//25}
        # gateway and interface, so a route on the wrong interface is replaced
        cur=$(/usr/sbin/netstat -rn -f inet | /usr/bin/awk -v d="$shown" '$1 == d { print $2 " " $4; exit }')
        [ "$cur" = "$target" ] && continue
        if [ -n "$cur" ]; then
          /sbin/route -n delete -net "$net" >/dev/null 2>>"$log" || continue
        fi
        if [ -n "$want" ]; then
          /sbin/route -n add -net "$net" "$want" -ifp "$wantIfc" >/dev/null 2>>"$log" || continue
        fi
        echo "$(/bin/date '+%F %T') $net ''${cur:-tailscale} -> ''${target:-tailscale}" >> "$log"
        changed=yes
      done

      # Drop host routes the kernel cloned from the tunnel route, so open
      # connections move to the new path at once.
      if [ "$changed" = yes ]; then
        /usr/sbin/netstat -rn -f inet \
          | /usr/bin/awk '$1 ~ /^10\.(20\.3|100\.20)\.[0-9]+$/ && $4 ~ /^utun/ { print $1 }' \
          | while read -r host; do /sbin/route -n delete -host "$host" >/dev/null 2>&1; done
      fi
    '';
    serviceConfig = {
      RunAtLoad = true;
      StartInterval = 120;
      WatchPaths = [ "/private/var/run/resolv.conf" ];
    };
  };

  # Set the hostname
  networking.hostName = "remus";
  networking.computerName = "Remus";

  # Host firewall, on since 2027-01-01. Until then it was off, and dev servers
  # that listen on every interface (traverse on 4173, Docker ports) were open to
  # each network this Mac joined. Downloaded apps must be allowed by name before
  # they can accept a connection. Apple's own software stays allowed, because
  # Handoff (rapportd) and AirPlay (ControlCenter) have no entry of their own.
  #
  # Not blockAllIncoming: that also stops `tailscale serve` and AirDrop. To allow
  # one app: sudo /usr/libexec/ApplicationFirewall/socketfilterfw --unblockapp <path>
  # A Nix or uv binary gets a new path on each update and needs it again. That
  # includes the uv Python on port 8790 that howler's line 7099 calls.
  networking.applicationFirewall = {
    enable = true;
    blockAllIncoming = false;
    allowSigned = true;
    allowSignedApp = false;
    enableStealthMode = true;
  };

  # Apple's python3 and ruby are signed, so macOS would allow them, and with them
  # any script they run. /usr/bin/python3 is only a shim: the process that listens
  # is the Python.app of Xcode or the Command Line Tools. The Tailscale extension
  # is a downloaded app, so it is allowed here; its folder name is a UUID.
  system.activationScripts.postActivation.text = lib.mkAfter ''
    fw=/usr/libexec/ApplicationFirewall/socketfilterfw
    for app in /usr/bin/python3 /usr/bin/ruby \
      /Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.*/Resources/Python.app \
      /Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.*/Resources/Python.app; do
      [ -e "$app" ] || continue
      { "$fw" --add "$app" && "$fw" --blockapp "$app"; } >/dev/null || echo "firewall: could not block $app" >&2
    done
    for app in /Library/SystemExtensions/*/io.tailscale.ipn.macsys.network-extension.systemextension; do
      [ -e "$app" ] || continue
      { "$fw" --add "$app" && "$fw" --unblockapp "$app"; } >/dev/null || echo "firewall: could not allow $app" >&2
    done
  '';

  # DNS filter away from home: configs/dns/quad9-away.mobileconfig. macOS lets no
  # script install a profile, so open the file once and approve it in System
  # Settings > General > Device Management. It turns itself off where DHCP hands
  # out the Technitium pair or the hogwarts DCs, which forward to it. Change its
  # server rule if they get new addresses. It is not a security boundary: a
  # network that hands out one of those addresses, or blocks Quad9, turns the
  # filter off. Apple deprecated this payload type in macOS 27, so check
  # `scutil --dns` after a major update.
}
