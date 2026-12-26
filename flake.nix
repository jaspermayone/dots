{
  description = "@jaspermayone's NixOS and nix-darwin config";

  inputs = {
    # Nixpkgs
    nixpkgs.url = "github:nixos/nixpkgs/nixos-26.05";
    nixpkgs-unstable.url = "github:nixos/nixpkgs/nixos-unstable";

    # NixOS hardware configuration
    hardware.url = "github:NixOS/nixos-hardware/master";

    # Home manager
    home-manager.url = "github:nix-community/home-manager/release-26.05";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";

    # Nix-Darwin
    # Theming for luna only (nix/hosts/luna/theme.nix). The release branch
    # matches nixpkgs; move it with the next nixpkgs release.
    stylix = {
      url = "github:nix-community/stylix/release-26.05";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    nix-darwin.url = "github:nix-darwin/nix-darwin/nix-darwin-26.05";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";

    # follows keeps agenix off its own nixpkgs/home-manager/darwin trees.
    # nix/darwin/default.nix builds inputs.agenix.packages.<system>.default, so
    # without these the agenix binary came from a second, 25.05 nixpkgs.
    agenix = {
      url = "github:ryantm/agenix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.home-manager.follows = "home-manager";
      inputs.darwin.follows = "nix-darwin";
    };

    claude-desktop = {
      url = "github:k3d3/claude-desktop-linux-flake";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    import-tree.url = "github:vic/import-tree";

    nur = {
      url = "github:nix-community/NUR";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    deploy-rs = {
      url = "github:serokell/deploy-rs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    tangled = {
      url = "git+https://tangled.org/tangled.org/core";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    zmx = {
      url = "github:neurosnap/zmx";
    };

    rust-fp = {
      url = "github:ChocolateLoverRaj/rust-fp";
    };

    tgirlpkgs = {
      url = "github:tgirlcloud/pkgs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    strings = {
      url = "github:jaspermayone/strings";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # links: the processor for the LinkAce inbox, used on remus only. The repo
    # is private, so the input uses SSH (the 1Password agent on remus).
    links = {
      url = "git+ssh://git@github.com/jaspermayone/links";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # mailtrail: the email archive indexer (singlefeather/mailtrail). alastor
    # runs it on a timer. The repo is private, so the input uses SSH.
    mailtrail = {
      url = "git+ssh://git@github.com/singlefeather/mailtrail";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    try = {
      url = "github:tobi/try";
    };

    # wsx: terminal UI for coding agent sessions in git worktrees.
    wsx = {
      url = "github:bakedbean/workspacex";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    authentik-nix = {
      # authentik 2026.8.5: authentik-nix main as of 2026-10-26. Needs
      # go_1_27 and pnpm_12, so nixpkgs 26.05 from 2026-10-31 or later.
      # Pin a rev, not main, and move one feature release at a time:
      # authentik refuses to migrate across a skipped release.
      url = "github:nix-community/authentik-nix/48ddf622759f590470b69374fd999f08de96d190";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Patchwork Labs org infra (public). alastor runs Weave from its
    # nixosModules.weave-alastor. Bump with `nix flake update patchwork-infra`.
    patchwork-infra = {
      url = "github:patchworklabsorg/infra";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.agenix.follows = "agenix";
      inputs.disko.follows = "disko";
      inputs.deploy-rs.follows = "deploy-rs";
    };

    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      nixpkgs-unstable,
      agenix,
      home-manager,
      nur,
      nix-darwin,
      deploy-rs,
      tangled,
      tgirlpkgs,
      rust-fp,
      strings,
      try,
      ...
    }@inputs:
    let
      outputs = inputs.self.outputs;

      # Overlay to make unstable packages available as pkgs.unstable.*
      # Also includes custom packages
      unstable-overlays = {
        nixpkgs.overlays = [
          (final: prev: {
            unstable = import nixpkgs-unstable {
              system = final.stdenv.hostPlatform.system;
              config.allowUnfree = true;
            };

            # 25.11's docker-28.5.2 is marked insecure (unpatched CVEs on the
            # EOL branch); take the patched release from unstable until the
            # flake moves to 26.05.
            docker = final.unstable.docker;

            # pipx 1.8.0's tests assert the exact spec-string format an older
            # `packaging` produced ("name@ url" vs "name @ url"); the code is
            # fine, only the tests are stale. Skip them until nixpkgs bumps.
            pipx = prev.pipx.overridePythonAttrs (_: {
              doCheck = false;
            });

            # Upstream mise release; nixpkgs is too old for `mise bootstrap`.
            mise = prev.callPackage ./nix/packages/mise { };

            # PDS v0.4.600 (@atproto/pds 0.6.0) from nixpkgs master; the pin has
            # 0.4.5034 (0.5.34). pdsadmin takes its version and src from this.
            # Drop when the pin packages @atproto/pds 0.6.0 or later.
            bluesky-pds = prev.callPackage ./nix/packages/bluesky-pds { };

            # Git 2.98: 2.56.1 and later fix six CVEs (RCE on a recursive clone).
            # `git branch --delete-merged` needs 2.56. The nixpkgs pin has 2.54.
            # A separate name, so packages that build against `git` do not rebuild.
            # Drop once nixpkgs ships 2.98.
            git-latest = prev.git.overrideAttrs (old: rec {
              version = "2.98.0";
              src = prev.fetchurl {
                url = "https://www.kernel.org/pub/software/scm/git/git-${version}.tar.xz";
                hash = "sha256-5H2KJ7CTp/HDu33QsRr5qfGHsUtiNJAz9F5+PHrRVyU=";
              };
              # 2.98 already has the osxkeychain fix and the darwin unicode
              # filename (precompose) fix. The t1517 test patch does not
              # apply, and the tests are off.
              patches = builtins.filter (
                p:
                !(
                  prev.lib.hasInfix "t1517" (baseNameOf p)
                  || prev.lib.hasInfix "osxkeychain" (baseNameOf p)
                  || prev.lib.hasInfix "unicode-filename" (baseNameOf p)
                )
              ) old.patches;
              doInstallCheck = false;
            });

            # Custom packages
            zmx-binary = prev.callPackage ./nix/packages/zmx { };
            wut = final.unstable.callPackage ./nix/packages/wut { };
            phial = final.unstable.callPackage ./nix/packages/phial { };
            qmd = prev.callPackage ./nix/packages/qmd { };
            supergateway = prev.callPackage ./nix/packages/supergateway { };
            projn = prev.callPackage ./nix/packages/projn { };
            git-worktree-clean = prev.callPackage ./nix/packages/git-worktree-clean { };
            sfnt2woff-zopfli = prev.callPackage ./nix/packages/sfnt2woff-zopfli { };
            fizzy-cli = prev.callPackage ./nix/packages/fizzy-cli { };
            bore-auth = prev.callPackage ./nix/packages/bore-auth { };
            satmux = prev.callPackage ./nix/packages/satmux { };
            waybar-gcal = prev.callPackage ./nix/packages/waybar-gcal { };
            research-sources = prev.callPackage ./nix/packages/research-sources { };

            # classroom50's two gh extensions; same monorepo, same tag, one file.
            gh-teacher = prev.callPackage ./nix/packages/classroom50-cli {
              variant = "teacher";
              vendorHash = "sha256-Nu7qfJ12FMN3Y7lfD0zbvU0EwSswV8PykWStP4WxUYc=";
            };
            gh-student = prev.callPackage ./nix/packages/classroom50-cli {
              variant = "student";
              vendorHash = "sha256-VzmXSUqRTsq/cMFumTVg0NmzYyMX8KWM5U4flmW98wI=";
            };

            # Caddy with Cloudflare DNS plugin for ACME DNS challenges
            caddy-cloudflare = prev.caddy.withPlugins {
              plugins = [ "github.com/caddy-dns/cloudflare@v0.2.2" ];
              hash = "sha256-dnhEjopeA0UiI+XVYHYpsjcEI6Y1Hacbi28hVKYQURg=";
            };
          })
        ];
      };

      # Helper function to create NixOS configurations (workstations/full hosts)
      mkNixos =
        hostname: system:
        nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs outputs hostname; };
          modules = [
            { nixpkgs.hostPlatform = system; }
            ./nix/hosts/${hostname}/configuration.nix
            ./nix/modules/system/nh.nix
            ./nix/modules/system/port-conflicts.nix
            ./nix/modules/system/probes
            ./nix/modules/system/tailscale-deferred-restart.nix
            agenix.nixosModules.default
            tgirlpkgs.nixosModules.default
            inputs.disko.nixosModules.disko
            unstable-overlays
            nur.modules.nixos.default
            home-manager.nixosModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.backupFileExtension = "backup";
              home-manager.extraSpecialArgs = {
                inherit inputs outputs hostname;
                isDarwin = false;
              };
              home-manager.users.jsp = import ./nix/home;
            }
          ];
        };

      # Lightweight variant for headless servers — skips home-manager so dev
      # tooling (atuin, shell plugins, etc.) is not compiled on machines that
      # will never run an interactive user session.
      mkNixosServer =
        hostname: system:
        nixpkgs.lib.nixosSystem {
          specialArgs = { inherit inputs outputs hostname; };
          modules = [
            { nixpkgs.hostPlatform = system; }
            ./nix/hosts/${hostname}/configuration.nix
            ./nix/modules/system/nh.nix
            ./nix/modules/system/port-conflicts.nix
            ./nix/modules/system/probes
            ./nix/modules/system/tailscale-deferred-restart.nix
            agenix.nixosModules.default
            inputs.disko.nixosModules.disko
            unstable-overlays
          ];
        };

      # Helper function to create Darwin configurations
      mkDarwin =
        hostname: system:
        nix-darwin.lib.darwinSystem {
          specialArgs = { inherit inputs outputs hostname; };
          modules = [
            { nixpkgs.hostPlatform = system; }
            ./nix/darwin
            ./nix/hosts/${hostname}
            agenix.darwinModules.default
            unstable-overlays
            nur.modules.darwin.default
            home-manager.darwinModules.home-manager
            {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.backupFileExtension = "backup";
              home-manager.extraSpecialArgs = {
                inherit inputs outputs hostname;
                isDarwin = true;
              };
              home-manager.users.jsp = import ./nix/home;
            }
          ];
        };
    in
    {
      # NixOS configurations
      # Available through 'nixos-rebuild --flake .#hostname'
      nixosConfigurations = {
        alastor = mkNixos "alastor" "aarch64-linux";
        # Laptop, deployed on itself with `nrs`, so no deploy.nodes entry.
        luna = mkNixos "luna" "x86_64-linux";
        nymphadora = mkNixos "nymphadora" "x86_64-linux";
        mrm-staging = mkNixosServer "mrm-staging" "x86_64-linux";
        mrm-prod = mkNixosServer "mrm-prod" "x86_64-linux";
        hedwig = mkNixosServer "hedwig" "x86_64-linux";
        winky = mkNixosServer "winky" "x86_64-linux";
        rosmerta = mkNixosServer "rosmerta" "x86_64-linux";
        howler = mkNixosServer "howler" "x86_64-linux";
        arthur = mkNixosServer "arthur" "x86_64-linux";
      };

      # Darwin configurations
      # Available through 'darwin-rebuild switch --flake .#hostname'
      darwinConfigurations = {
        remus = mkDarwin "remus" "aarch64-darwin";
        dippet = mkDarwin "dippet" "aarch64-darwin";
      };

      # Formatters
      formatter.x86_64-linux = nixpkgs.legacyPackages.x86_64-linux.nixfmt-tree;
      formatter.aarch64-darwin = nixpkgs.legacyPackages.aarch64-darwin.nixfmt-tree;

      # Deploy-rs configurations
      # Available through 'deploy .#alastor'
      deploy.nodes = {
        alastor = {
          hostname = "alastor";
          # RemoteCommand=none + -T override the zmx auto-attach in ~/.ssh/config,
          # which would otherwise break deploy-rs and nix remote-build SSH connections.
          sshOpts = [
            "-T"
            "-o"
            "RemoteCommand=none"
          ];
          # alastor never builds its own system. It is a 2-core / 11G box that
          # sits in swap, and a Go or Rust build there stops ssh and https from
          # answering until scripts/alastor-reboot. That happened on
          # 2026-12-03, when a deploy built phial 0.1.15 on it.
          #
          # remoteBuild was on from 4832c6b (2026-07-27) only because remus had
          # no Linux builder then. remus now has nix.linux-builder (nix/darwin),
          # an aarch64-linux VM, so deploy-rs builds the whole closure there and
          # copies it. alastor only downloads. dippet has no builder (Determinate
          # Nix), so deploy alastor from remus.
          #
          # Do not turn this back on, and do not pass --remote-build: a missing
          # builder must fail on the Mac. alastor also sets max-jobs = 0, so any
          # build that still reaches it fails at once.
          #
          # To see what a deploy would have to build before you start it:
          #   nix build --dry-run \
          #     .#nixosConfigurations.alastor.config.system.build.toplevel
          remoteBuild = false;
          # Rollback was off from 2026-10-31 to 2026-11-01 while every deploy
          # ended in exit 4: the bus started at boot was the old dbus-daemon
          # under a dbus-broker unit with Type=notify-reload, so each reload
          # timed out. A reboot on 2026-11-01 fixed it and the next deploy
          # ended clean, so rollback is on again. If a deploy ever reports
          # "rolled back" with the services fine, check the dbus reload first.
          #
          # On 2026-12-12 two good activations rolled back for other reasons.
          # 1) id_mldsa44 has a passphrase and no agent holds it, so ssh asked
          #    on two connections at once and the confirmation got
          #    "Permission denied". 2) With the 1Password key deploy-rs printed
          #    "Deployment confirmed", but alastor still timed out waiting for
          #    it: the Traefik restart makes activation slow. What worked:
          #      deploy -s --magic-rollback false --ssh-opts="-T -o
          #      RemoteCommand=none -o IdentitiesOnly=yes -o
          #      IdentityFile=~/.ssh/id_ed25519.pub" "<flake>?rev=<sha>#alastor"
          # autoRollback still covers a failed activation in that case.
          magicRollback = true;
          autoRollback = true;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.aarch64-linux.activate.nixos self.nixosConfigurations.alastor;
          };
        };
        nymphadora = {
          hostname = "nymphadora.hogwarts.internal";
          # Every host except alastor builds its own system (2026-12-23).
          remoteBuild = true;
          # Same trap as the mrm hosts below, hit on 2026-09-16: the first
          # deploy's confirmation timed out (activation restarted tailscaled
          # and sshd), the rollback re-activated the 25.11 generation 17, and
          # that generation's switch-to-configuration spun at 100% CPU holding
          # /run/nixos/switch-to-configuration.lock. Turn both back on once a
          # 26.05 generation is the one a rollback would land on.
          #
          # From off site, deploy with --hostname 100.86.50.40: this hostname
          # is the home network's DNS, and MagicDNS is off on remus.
          magicRollback = false;
          autoRollback = false;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.nymphadora;
          };
        };
        mrm-staging = {
          hostname = "mrm-staging.wildebeest-stargazer.ts.net";
          # The host builds its own system, like every host except alastor.
          remoteBuild = true;
          # Both rollback paths are off. The 25.11 generation still on these
          # hosts has a switch-to-configuration that spins at 99% CPU and never
          # exits. Every rollback ran it, wedged the host and kept
          # /run/nixos/switch-to-configuration.lock, so the next deploy stopped
          # with "Could not acquire lock" and the app stayed down.
          #
          # Magic rollback cannot work here in any case: activation restarts
          # sshd and tailscaled, which cuts the connection deploy-rs confirms
          # over, so the confirmation always times out.
          #
          # Turn both back on once every mrm host has booted a 26.05 generation
          # and there is a known-good one to roll back to.
          magicRollback = false;
          autoRollback = false;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.mrm-staging;
          };
        };
        mrm-prod = {
          hostname = "mrm-prod.wildebeest-stargazer.ts.net";
          # The host builds its own system, like every host except alastor.
          remoteBuild = true;
          # Same reason as mrm-staging above.
          magicRollback = false;
          autoRollback = false;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.mrm-prod;
          };
        };
        hedwig = {
          # A static A record on the hogwarts DCs (docs/hedwig.md). If the name
          # does not resolve where you are, deploy with --hostname 10.100.20.71.
          hostname = "hedwig.hogwarts.internal";
          # The guest builds its own system. remus is aarch64, and the x86_64
          # nix-docker-builder is not always up.
          remoteBuild = true;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.hedwig;
          };
        };
        winky = {
          # A static A record on the hogwarts DCs (docs/winky.md). If the name
          # does not resolve where you are, deploy with --hostname 10.100.20.72.
          hostname = "winky.hogwarts.internal";
          # The guest builds its own system. remus is aarch64, and the x86_64
          # nix-docker-builder is not always up.
          remoteBuild = true;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.winky;
          };
        };
        rosmerta = {
          # A static A record on the hogwarts DCs (docs/rosmerta.md). If the
          # name does not resolve where you are, deploy with --hostname 10.100.20.73.
          hostname = "rosmerta.hogwarts.internal";
          # The guest builds its own system. remus is aarch64, and the x86_64
          # nix-docker-builder is not always up. open-webui is unfree, so
          # cache.nixos.org has no build of it: the first deploy builds it here.
          remoteBuild = true;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.rosmerta;
          };
        };
        howler = {
          # A static A record on the hogwarts DCs (docs/howler.md, step 3).
          # If the name does not resolve where you are, deploy with
          # --hostname 10.100.20.70.
          hostname = "howler.hogwarts.internal";
          # Like winky and rosmerta: the guest builds its own system, because
          # remus is aarch64 and the x86_64 nix-docker-builder is not always up.
          remoteBuild = true;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.howler;
          };
        };
        arthur = {
          # A static A record on the hogwarts DCs (docs/arthur.md, step 2).
          # If the name does not resolve where you are, deploy with
          # --hostname 10.20.3.74.
          hostname = "arthur.hogwarts.internal";
          # Like winky and rosmerta: the guest builds its own system, because
          # remus is aarch64 and the x86_64 nix-docker-builder is not always up.
          remoteBuild = true;
          # The activation never waits for a web slot: the module starts it
          # with --no-block and never restarts one on a switch. What can take
          # time is the database container's first pull. 600 seconds, not
          # the default 240, so a slow first pull does not roll back.
          activationTimeout = 600;
          profiles.system = {
            sshUser = "jsp";
            user = "root";
            path = deploy-rs.lib.x86_64-linux.activate.nixos self.nixosConfigurations.arthur;
          };
        };
      };

      # Validation checks for deploy-rs.
      checks = builtins.mapAttrs (system: deployLib: deployLib.deployChecks self.deploy) deploy-rs.lib;
    };
}
