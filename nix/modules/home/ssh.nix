{
  config,
  lib,
  pkgs,
  ...
}:
with lib;
let
  cfg = config.jsp.ssh;
in
{
  options.jsp.ssh = {
    enable = mkEnableOption "SSH configuration";

    zmx = {
      enable = mkEnableOption "zmx integration for persistent sessions";
      hosts = mkOption {
        type = types.listOf types.str;
        default = [ ];
        description = "List of host patterns to enable zmx auto-attach (e.g., 'pve.*')";
      };
    };

    extraConfig = mkOption {
      type = types.lines;
      default = "";
      description = "Extra SSH configuration";
    };

    hosts = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            hostname = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Hostname or IP address";
            };

            port = mkOption {
              type = types.nullOr types.int;
              default = null;
              description = "SSH port";
            };

            user = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Username for SSH connection";
            };

            identityFile = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Path to SSH identity file";
            };

            identityAgent = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Path to SSH agent socket";
            };

            identitiesOnly = mkOption {
              type = types.nullOr types.bool;
              default = null;
              description = "Only use specified identity files";
            };

            forwardAgent = mkOption {
              type = types.nullOr types.bool;
              default = null;
              description = "Enable SSH agent forwarding";
            };

            addKeysToAgent = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Add keys to SSH agent (yes/no/confirm/ask)";
            };

            extraOptions = mkOption {
              # Values pass straight into programs.ssh.settings, whose renderer
              # takes structured values for some directives (e.g. SetEnv wants
              # an attrset), so this cannot be restricted to strings.
              type = types.attrsOf types.anything;
              default = { };
              description = "Additional SSH options for this host, using upstream directive names";
            };

            zmx = mkOption {
              type = types.bool;
              default = false;
              description = "Enable zmx persistent sessions for this host";
            };
          };
        }
      );
      default = { };
      description = "SSH host configurations";
    };
  };

  config = mkIf cfg.enable {
    # Install zmx and autossh when zmx is enabled
    home.packages = optionals cfg.zmx.enable [
      pkgs.zmx-binary
      pkgs.autossh
    ];

    programs.ssh = {
      enable = true;
      enableDefaultConfig = false;

      settings =
        let
          zmxOptions = attach: {
            RemoteCommand = "export PATH=$HOME/.nix-profile/bin:$PATH; zmx attach ${attach}";
            RequestTTY = "yes";
            ControlPath = "~/.ssh/cm-%r@%h:%p";
            ControlMaster = "auto";
            ControlPersist = "10m";
          };

          # Convert jsp.ssh.hosts to SSH config blocks (upstream directive names)
          hostConfigs = mapAttrs (
            name: hostCfg:
            optionalAttrs (hostCfg.hostname != null) { HostName = hostCfg.hostname; }
            // optionalAttrs (hostCfg.port != null) { Port = hostCfg.port; }
            // optionalAttrs (hostCfg.user != null) { User = hostCfg.user; }
            // optionalAttrs (hostCfg.identityFile != null) { IdentityFile = hostCfg.identityFile; }
            // optionalAttrs (hostCfg.identitiesOnly != null) { IdentitiesOnly = hostCfg.identitiesOnly; }
            // optionalAttrs (hostCfg.forwardAgent != null) { ForwardAgent = hostCfg.forwardAgent; }
            // optionalAttrs (hostCfg.addKeysToAgent != null) { AddKeysToAgent = hostCfg.addKeysToAgent; }
            // optionalAttrs (hostCfg.identityAgent != null) { IdentityAgent = hostCfg.identityAgent; }
            // hostCfg.extraOptions
            # Only put zmx options in Host block when no user is specified (fallback).
            # When user is set, a scoped Match block is generated in zmxMatchBlocks instead,
            # so zmx doesn't fire for other users (e.g. fundingfindr@alastor).
            // optionalAttrs (hostCfg.zmx && hostCfg.user == null) (zmxOptions "%n")
          ) cfg.hosts;

          # For zmx hosts that have a user set, emit a Match block scoped to that user
          # so zmx options don't apply when connecting as a different user.
          # Must sort after the corresponding Host block: the Match's User
          # criterion only matches once that block's User directive is in
          # effect (unless -l was given explicitly).
          zmxMatchBlocks = listToAttrs (
            concatMap (
              name:
              let
                hostCfg = cfg.hosts.${name};
              in
              optional (hostCfg.zmx && hostCfg.user != null) {
                name = "Match Host ${name} User ${hostCfg.user}";
                value = hm.dag.entryAfter [ name ] (zmxOptions "%n");
              }
            ) (attrNames cfg.hosts)
          );

          # Create zmx pattern hosts if enabled
          zmxPatternHosts =
            if cfg.zmx.enable then
              listToAttrs (
                map (
                  pattern:
                  let
                    patternHost = cfg.hosts.${pattern} or { };
                  in
                  {
                    name = pattern;
                    value =
                      optionalAttrs (patternHost.hostname or null != null) { HostName = patternHost.hostname; }
                      // optionalAttrs (patternHost.port or null != null) { Port = patternHost.port; }
                      // optionalAttrs (patternHost.user or null != null) { User = patternHost.user; }
                      // zmxOptions "%k";
                  }
                ) cfg.zmx.hosts
              )
            else
              { };

          # Default host block, required when extraConfig is set
          defaultBlock =
            if cfg.extraConfig != "" then
              {
                "*" = { };
              }
            else
              { };
        in
        defaultBlock // hostConfigs // zmxMatchBlocks // zmxPatternHosts;

      extraConfig = cfg.extraConfig;
    };

    # Add shell aliases for zmx usage
    programs.zsh.shellAliases = mkIf cfg.zmx.enable {
      zmls = "zmx list";
      zmk = "zmx kill";
      zma = "zmx attach";
      ash = "autossh -M 0 -q";
      sshraw = "ssh -o RemoteCommand=none -t";
    };
  };
}
