# Join a NixOS host to the hogwarts forest: Kerberos, SSSD, SSH keys from AD.
#
# This is nymphadora's inline krb5 and sssd block as a module, so the next
# NixOS member does not carry a third copy. nymphadora still has its own block:
# it is live, and moving it here is a separate change with its own deploy.
#
# One thing differs from nymphadora, on purpose: access follows the Ansible
# lab's convention (roles/linux_ad_join). lnx-<host>-users may log in,
# lnx-<host>-admins may log in and sudo. nymphadora predates that and uses
# "Nymphadora Logon" and Domain Admins. The groups must exist before the join
# is useful. ansible/provision.yml creates them for lab VMs; for a NixOS host,
# create them by hand on a DC.
#
# DNS IS NOT THIS MODULE'S JOB. The join does not register
# <host>.hogwarts.internal. nymphadora gets its record from its DHCP lease. A
# host with a static address needs a static A record on the DCs. SSSD could
# in theory register it (dyndns_update), but the nixpkgs sssd is built with
# no nsupdate path, so that update cannot run. It is off below so SSSD does
# not log a failure at every refresh.
#
# The join is one manual step after the first deploy, because it needs a
# password:
#   sudo realm join -U svc-lnx-join hogwarts.internal
#   sudo systemctl restart sssd
# Until then SSSD does not start (no keytab) and only the local key works.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.castle.adMember;
  host = config.networking.hostName;
  realm = lib.toUpper cfg.domain;
in
{
  options.castle.adMember = {
    enable = lib.mkEnableOption "Active Directory membership through SSSD";

    domain = lib.mkOption {
      type = lib.types.str;
      default = "hogwarts.internal";
      description = "AD DNS domain. The Kerberos realm is this name in upper case.";
    };

    domainControllers = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "10.20.3.10"
        "10.20.3.11"
      ];
      description = "DC addresses, in the order SSSD tries them. prongs, then padfoot.";
    };

    adminServer = lib.mkOption {
      type = lib.types.str;
      default = "prongs.hogwarts.internal";
      description = "Kerberos admin server.";
    };

    logonGroup = lib.mkOption {
      type = lib.types.str;
      default = "lnx-${host}-users";
      description = "AD group whose members may log in.";
    };

    sudoGroup = lib.mkOption {
      type = lib.types.str;
      default = "lnx-${host}-admins";
      description = "AD group whose members may log in and get passwordless sudo.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Gives the host its FQDN, which realm join and the DNS update both use.
    networking.domain = cfg.domain;

    security.krb5 = {
      enable = true;
      settings = {
        libdefaults = {
          default_realm = realm;
          dns_lookup_realm = false;
          dns_lookup_kdc = true;
          default_tgs_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
          default_tkt_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
          permitted_enctypes = "aes256-cts-hmac-sha1-96 aes128-cts-hmac-sha1-96";
        };
        realms.${realm} = {
          admin_server = cfg.adminServer;
          kdc = cfg.domainControllers;
        };
        domain_realm = {
          ".${cfg.domain}" = realm;
          "${cfg.domain}" = realm;
        };
      };
    };

    services.sssd = {
      enable = true;
      config = ''
        [sssd]
        domains = ${cfg.domain}
        config_file_version = 2
        services = nss, pam, ssh

        [domain/${cfg.domain}]
        ad_domain = ${cfg.domain}
        ad_server = ${lib.concatStringsSep ", " cfg.domainControllers}
        ad_hostname = ${host}.${cfg.domain}
        krb5_realm = ${realm}
        cache_credentials = True
        id_provider = ad
        access_provider = simple
        simple_allow_groups = ${cfg.logonGroup}, ${cfg.sudoGroup}
        krb5_store_password_if_offline = True
        default_shell = /bin/bash
        ldap_id_mapping = True
        use_fully_qualified_names = False
        fallback_homedir = /home/%u
        ldap_user_ssh_public_key = altSecurityIdentities
        dyndns_update = False
      '';
    };

    # Do not fail on the first boot, before the realm join: there is no keytab.
    systemd.services.sssd.unitConfig.ConditionPathExists = "/etc/krb5.keytab";

    services.openssh.settings = {
      AuthorizedKeysCommand = "/run/current-system/sw/bin/sss_ssh_authorizedkeys %u | sed 's/^SSHKey://'";
      AuthorizedKeysCommandUser = "root";
    };

    # Create the home directory at the first login of an AD user.
    security.pam.services.sshd.makeHomeDir = true;

    security.sudo.extraConfig = ''
      %${cfg.sudoGroup} ALL=(ALL) NOPASSWD: ALL
    '';

    environment.systemPackages = with pkgs; [
      adcli
      realmd
    ];
  };
}
