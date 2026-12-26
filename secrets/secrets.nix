# Agenix secrets configuration
#
# This file declares which keys can decrypt which secrets: SSH keys, classic
# age keys (remus-classic), or post-quantum age keys from recipients/.
# Run `agenix -e <secret>.age` to create/edit secrets.

let
  # User SSH public keys
  jsp = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHm7lo7umraewipgQu1Pifmoo/V8jYGDHjBTmt+7SOCe me@jaspermayone.com";

  # remus's classic age key, ~/.config/age/identity.classic. It decrypts the
  # classic secrets on remus in place of a file copy of the jsp key above. That
  # copy also signed in to every host, and it was in the B2 backup, which the
  # servers can read. This key opens secrets only, and only on remus. The jsp
  # key stays a recipient: it is in 1Password, the way back if remus is lost.
  remus-classic = "age1c9h39ky72h04c5tk72253cdlur3cwqzgz2kktsgpej0ssccdw53qf5a8ve";

  # Host SSH public keys
  alastor = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFwkC1CiWpLB10NNVaJwu4LSyiL0wM7ExI1VoKqIsgeG root@alastor-vnic";
  dippet = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOqi0ZRAHUqBL4zolSeVTgp1oZ6HKD+Hq5AktpLolely jsp@Dippet";
  nymphadora = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKsKNW8psG4OWte25O9AyW8vEWWHjQUCT5UX4zANpNzs root@nymphadora";
  mrm-staging = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOAiaH7+DLZHI6KcQ0G2vhgZ+VDP+AZ+02bLXkaLZ0ZH root@mrm-staging";
  mrm-prod = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFRsUBfAa0maAGFm0LBWOYAhGB0QRL9eNBjpGYVhgWcA root@mrm-prod";
  luna = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFD0vVr+NR7Oc8JuKbHCw8ai7j5lj1tK1+J4+M2rNI95 root@luna";
  # Not in allHosts on purpose: howler needs only its own secret, not the
  # shared tunnel and knot tokens that `all` grants.
  howler = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHZ6+QWyT8jcsuDiVkp6aNbQSzmV6ji4Tuyw1HN/l083 root@howler";

  # Groups for convenience
  allUsers = [
    jsp
    remus-classic
  ];
  allHosts = [
    alastor
    dippet
    nymphadora
    mrm-staging
    mrm-prod
    luna
  ];
  all = allUsers ++ allHosts;

  # Post-quantum recipients: hybrid ML-KEM-768 + X25519 age keys
  # (`age-keygen -pq`), one public key per file in recipients/. A host's key is
  # made on its first activation by nix/modules/system/age-identity, which
  # writes it to <path>.pub. age refuses to mix these with the ssh-ed25519 keys
  # above in one file, so a secret lists either PQ keys only or classic keys only.
  #
  # admin: the editing key, kept in 1Password (Private vault, "agenix admin age
  #   identity (post-quantum)"). It is the way back if remus is lost.
  # remus: ~/.config/age/identity.pq on remus. Edit a PQ secret with
  #   `agenix -e <name>.age -i ~/.config/age/identity.pq`.
  #
  # Re-encryption does not protect a value that was already in git: its
  # classic copies stay in the history on GitHub. Only a value set after the
  # move to PQ is safe from "harvest now, decrypt later", so rotate a secret
  # to give it that protection.
  #
  # The secrets that dippet reads stay classic until dippet has a PQ key. It
  # gets one when it is reset. Secrets that no host reads have pqUsers only.
  # A file that is not one PQ public key stops the evaluation, so a truncated
  # or wrong key fails at `agenix -r`, not at a host's activation.
  pq =
    name:
    let
      key = builtins.replaceStrings [ "\n" ] [ "" ] (builtins.readFile (./recipients + "/${name}.pq"));
    in
    if builtins.match "age1pq1[02-9ac-hj-np-z]{1900,}" key != null then
      key
    else
      throw "secrets/recipients/${name}.pq is not an age1pq1 public key";
  admin-pq = pq "admin";
  remus-pq = pq "remus";
  alastor-pq = pq "alastor";
  nymphadora-pq = pq "nymphadora";
  # rosmerta makes its age key at its first deploy. Until recipients/rosmerta.pq
  # exists, its secrets have the users as recipients only.
  rosmerta-pq = if builtins.pathExists ./recipients/rosmerta.pq then [ (pq "rosmerta") ] else [ ];
  # arthur (phish.directory) likewise: a list, empty until recipients/arthur.pq
  # exists (docs/arthur.md).
  arthur-pq = if builtins.pathExists ./recipients/arthur.pq then [ (pq "arthur") ] else [ ];
  mrm-staging-pq = pq "mrm-staging";
  mrm-prod-pq = pq "mrm-prod";
  luna-pq = pq "luna";
  pqUsers = [
    admin-pq
    remus-pq
  ];
in
{
  # frp authentication token (used by both server and clients)
  # This is the shared secret between frps and bore clients
  "frps-token.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Cloudflare API credentials for ACME DNS challenge
  # Format: CF_DNS_API_TOKEN=xxxxx
  "cloudflare-credentials.age".publicKeys = pqUsers ++ [
    alastor-pq
    nymphadora-pq
  ];

  # Bore client token (same as frps-token, but separate file for clarity)
  # Used on client machines (remus, etc)
  "bore-token.age".publicKeys = all;

  # Tangled Knot server secret
  # Generate with: openssl rand -hex 32
  "knot-secret.age".publicKeys = pqUsers;

  "pds.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # If using Resend SMTP, include API key here too
  "pds-mailer.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # WiFi passwords for NixOS machines
  # Format: NETWORK_PSK=password
  "wifi-passwords.age".publicKeys = pqUsers;

  # GitHub token for knot-sync service
  # Format: GITHUB_TOKEN=ghp_xxxxx
  "knot-sync-github-token.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # GitHub Personal Access Token for Claude Code MCP server
  # Format: ghp_xxxxx (just the token, no prefix)
  "claude-github-token.age".publicKeys = all;

  # Atuin encryption key for sync
  # Contains the raw encryption key for Atuin shell history sync
  "atuin-key.age".publicKeys = all;

  # luna's Wi-Fi: DORM_PSK, EDUROAM_IDENTITY and EDUROAM_PASSWORD, read by
  # NetworkManager's ensureProfiles in nix/hosts/luna/configuration.nix.
  "wifi-luna.age".publicKeys = pqUsers ++ [ luna-pq ];

  # Espanso secrets (sensitive text expansions)
  # Contains: email addresses, EINs, personal addresses
  "espanso-secrets.age".publicKeys = pqUsers ++ [ luna-pq ];

  # NPM registry tokens
  # Contains: npmjs.org and GitHub packages auth tokens
  "npmrc.age".publicKeys = all;

  # Restic backup secrets (for B2 or any S3-compatible storage)
  # restic/env.age: B2_ACCOUNT_ID and B2_ACCOUNT_KEY (or AWS_ACCESS_KEY_ID, etc.)
  # restic/repo.age: Repository URL (e.g., b2:bucket-name:/path)
  # restic/password.age: Repository encryption password
  "mailtrail-env.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "restic/env.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "restic/repo.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "restic/password.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Strings pastebin server secrets
  # Format: AUTH_PASSWORD=yourpassword
  "strings-hogwarts.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "strings-witcc.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Strings CLI credentials (for use on client machines)
  # Format: STRINGS_USER=username\nSTRINGS_PASS=password
  "strings-cli.age".publicKeys = all;

  # DocuSeal SMTP password (Google Workspace app password)
  # Format: SMTP_PASSWORD=your-app-password
  "docuseal-smtp.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Grafana SMTP password on nymphadora, for the email alerts.
  # The Google app password of mayonejautomate@gmail.com.
  # Format: GF_SMTP_PASSWORD=your-app-password
  "grafana-smtp-env.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # ntfy access token of the `grafana` user on ntfy.hogwarts.dev, for the
  # push copy of the Grafana alerts. That user can only write the `alerts` topic.
  # Format: GRAFANA_NTFY_TOKEN=tk_...
  "grafana-ntfy-env.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # OpenRouter API key for the usage poller on nymphadora (telemetry module,
  # openrouter.keyFile). An ordinary inference key: GET /api/v1/key reports
  # on the key that calls it, so use the key that the council's free seats use.
  # Format: the key alone (sk-or-v1-...).
  "openrouter-usage-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Password of the read-only MariaDB account grafana@10.100.20.101 on
  # quibbler. It reads one view per database: dnslogs (the Technitium query
  # log) and executor_archive (the Executor tool call archive). Grafana on
  # nymphadora reads it with $__file. The same value is
  # vault_dns_report_grafana_db_password in the Ansible vault, which creates
  # the account and owns its grants (ansible/dns-report.yml, role dns_report,
  # dns_report_readers). The name still says dnslogs to stay in step with that
  # vault key; the account is not DNS-only.
  # Format: the password alone, no newline at the end.
  "grafana-dnslogs-password.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # TRMNL homelab status on nymphadora (nix/modules/services/trmnl-homelab).
  # The webhook URL of the private plugin "Homelab status" (id 568060):
  # https://trmnl.com/api/custom_plugins/<UUID>. Anyone with the URL can
  # write to the screen, so it is a secret. Format: the URL alone.
  "trmnl-homelab-webhook.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # exportarr on nymphadora (nix/hosts/nymphadora/configuration.nix, arrApps):
  # the API key of each *arr app on pensieve, from Settings > General.
  # Format: the key alone, no newline at the end.
  "exportarr-sonarr-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];
  "exportarr-radarr-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];
  "exportarr-prowlarr-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Cleanuparr on pensieve (TrueNAS app, http://10.20.3.21:30263): the password
  # of its only account, user jsp. No host reads it; it is here so the login is
  # not lost. Format: the password alone, no newline at the end.
  "cleanuparr-admin-password.age".publicKeys = pqUsers;

  # Open WebUI Claude chat for guests on rosmerta (nix/modules/services/chat).
  # OPENAI_API_KEYS is an Anthropic API key of the separate guest workspace in
  # the Console, which has its own monthly spend limit. Not the claude-api-env
  # key. The OAuth pair is from the Authentik provider of the application
  # open-webui. Format: an env file, one KEY=VALUE a line:
  #   OPENAI_API_KEYS=sk-ant-...
  #   OAUTH_CLIENT_ID=<id>
  #   OAUTH_CLIENT_SECRET=<secret>
  #   WEBUI_SECRET_KEY=<openssl rand -hex 32>
  # rosmerta-pq is a list: empty until rosmerta's first deploy (docs/rosmerta.md).
  "open-webui-env.age".publicKeys = pqUsers ++ rosmerta-pq;

  # TRMNL account API key "nymphadora trmnl-homelab takeover" (account >
  # Developer), made 2026-12-12. Scope: Read and Content, only the BWRY
  # device (47660) and the plugin settings Homelab status (568060) and
  # Spotify Dashboard (260767). The job hides the other playlist items while
  # the screen has alerts. Format: the key alone (trmnl_...), no newline.
  "trmnl-takeover-api-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Read-only Proxmox API token for the pve exporter and the TRMNL job on
  # nymphadora: the existing ansible@pve!audit token (PVEAuditor). Format:
  # an env file, one KEY=VALUE a line:
  #   PVE_USER=ansible@pve
  #   PVE_TOKEN_NAME=audit
  #   PVE_TOKEN_VALUE=<secret>
  #   PVE_VERIFY_SSL=false
  "pve-exporter-env.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Read-only TrueNAS API key on pensieve, for the pool state on the TRMNL
  # screen. Format: the key alone.
  "truenas-readonly-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Supergateway MCP API keys
  # Format: JSON with API keys for each MCP
  # { "omnifocus": ["key1", "key2"], "other-mcp": ["key3"] }
  "mcp-api-keys.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # MBTA API key for the MBTA MCP server running on dippet
  "mbta-api-key.age".publicKeys = [
    jsp
    remus-classic
    dippet
  ];

  # UniFi Site Manager API key for the dorm DNS failover on dippet
  # (unifi/dns_failover.py). It is the same key as ~/.config/unifi-sitemanager.key
  # on remus, and it reaches every console that the key owner owns.
  "unifi-sitemanager-key.age".publicKeys = [
    jsp
    remus-classic
    dippet
  ];

  # 17track API key for the parcel tracking MCP server running on dippet
  "17track-api-key.age".publicKeys = [
    jsp
    remus-classic
    dippet
  ];

  # Crane services — GitHub PAT for cloning cranebrowser/services (read-only)
  "crane-services-token.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Crane services — HMAC_SECRET for ext_proxy
  "crane-services-hmac.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Crane services — JWT_SECRET for accounts + memory services
  # Generate with: openssl rand -base64 32
  "crane-services-jwt.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Authentik environment variables
  "authentik-env.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # l4 image CDN environment variables
  # Format: S3_ACCESS_KEY_ID, S3_SECRET_ACCESS_KEY, S3_ENDPOINT, R2_PUBLIC_URL,
  #         AUTH_TOKEN, SLACK_BOT_TOKEN, SLACK_SIGNING_SECRET
  "l4-env.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # WIT Calendar backend runtime secrets.
  # Format:
  #   RAILS_MASTER_KEY=...
  #   CALENDAR_DATABASE_PASSWORD=...   (Rails DB password)
  #   POSTGRES_PASSWORD=...            (same value — postgres container init)
  #   RESEND_API_KEY=re_...            (SMTP password for outgoing mail)
  "wit-calendar-env.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # phish.directory core on arthur (nix/modules/services/phish-directory).
  # Format: an env file, one KEY=VALUE a line:
  #   RAILS_MASTER_KEY=<config/credentials/production.key of phishdirectory/core>
  #   PHISH_DIRECTORY_DATABASE_PASSWORD=<openssl rand -hex 32>
  #   POSTGRES_PASSWORD=<the same value>
  # arthur-pq is a list: empty until arthur's first deploy (docs/arthur.md).
  "phish-directory-env.age".publicKeys = pqUsers ++ arthur-pq;

  # weave-env.age and weave-staging-env.age moved to patchworklabsorg/infra
  # (secrets/secrets.nix there).

  # Ollama BasicAuth credentials for Traefik (htpasswd format)
  # Generate with: htpasswd -nB ollama | tr -d '\n'
  # agenix -e ollama-basicauth.age
  "ollama-basicauth.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # GitHub PAT (read-only) for cloning usetill/cleanroom on alastor.
  # File contents: raw token only, e.g. github_pat_xxxxxxxxxxxxxxxxxxxx
  "till-github-token.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # till server runtime env vars.
  # Required: DATABASE_URL=postgresql://till@/till
  # Optional: APP_URL, GITHUB_APP_ID, GITHUB_APP_PRIVATE_KEY,
  #           GITHUB_WEBHOOK_SECRET, GITHUB_OAUTH_CLIENT_ID, GITHUB_OAUTH_CLIENT_SECRET
  "till-server-env.age".publicKeys = pqUsers ++ [ alastor-pq ];

  "grafana-admin-password.age".publicKeys = pqUsers ++ [ nymphadora-pq ];
  "grafana-oauth-env.age".publicKeys = pqUsers ++ [ nymphadora-pq ];
  "influxdb-admin-password.age".publicKeys = pqUsers ++ [ nymphadora-pq ];
  "influxdb-token.age".publicKeys = pqUsers ++ [ nymphadora-pq ];
  "otel-bearer-token.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  "unpoller-env.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Site Manager API key (unifi.ui.com) that UnPoller on nymphadora uses to poll
  # the dorm console (504 Suite) through api.ui.com. One line, the key only. It
  # is a key only for UnPoller: revoke it at unifi.ui.com without touching
  # the key that unifi/site_zbf.py uses.
  "unpoller-dorm-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # TechSpot kiosk ingest (nix/modules/services/techspot-kiosk). One line: the bearer token
  # the "[QK2] Telemetry sync" flow in the WIT tenant sends. The flow holds the
  # same value; flows/telemetry-sync/create-flow.py in the kiosk repo sets it.
  "techspot-kiosk-token.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  "mentordb-staging-env.age".publicKeys = pqUsers ++ [ mrm-staging-pq ];
  "mentordb-prod-env.age".publicKeys = pqUsers ++ [ mrm-prod-pq ];

  "phial-env.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # The krater relay on alastor (nix/modules/services/krater-relay). It stays off
  # until all four files exist.
  # key: the relay's WireGuard key, from `wg genkey`.
  # peers: one line for each slot, `198.18.0.2 <public key>`.
  # blocked: public networks that no job may reach, one in a line.
  # ntfy: one line, `header = "Authorization: Bearer tk_..."`. The token may only
  #   write to the topic krater-relay.
  "krater-relay-key.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "krater-relay-peers.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "krater-relay-blocked.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "krater-relay-ntfy.age".publicKeys = pqUsers ++ [ alastor-pq ];

  # Restic backups.
  #
  # remus decrypts these with its PQ key, ~/.config/age/identity.pq
  # (castle.ageIdentity in nix/hosts/remus/default.nix), listed as remus-pq in
  # pqUsers. The classic secrets it reads use ~/.config/age/identity.classic,
  # the remus-classic key above.
  "restic-env.age".publicKeys = pqUsers ++ [
    alastor-pq
    mrm-prod-pq
    mrm-staging-pq
  ];
  "restic-password.age".publicKeys = pqUsers ++ [
    alastor-pq
    mrm-prod-pq
    mrm-staging-pq
  ];

  # One repository per host. Each host runs its own weekly prune, and a prune
  # repacks the whole repository under an exclusive lock, so a shared URL would
  # mean four repacks a week and hosts blocking each other.
  "restic-repo-alastor.age".publicKeys = pqUsers ++ [ alastor-pq ];
  "restic-repo-remus.age".publicKeys = pqUsers;

  # Settings file of the links CLI (~/dev/projects/links): LINKACE_TOKEN and
  # SEERR_API_KEY as KEY=VALUE lines. remus only, because links runs there by hand.
  "links-env.age".publicKeys = pqUsers;

  # Claude API key for scripts run by hand on remus (Batch jobs for LinkAce and
  # Mealie), as one ANTHROPIC_API_KEY=... line. The Console org gets $200 of API
  # credit a month. phial on alastor has its own key in phial-env.
  "claude-api-env.age".publicKeys = pqUsers;

  # GitHub deploy keys with write access, one for each repo, for unattended Crane
  # runs on remus while 1Password is locked (nix/hosts/remus/crane-push.nix).
  # Format: an OpenSSH private key with no passphrase, with its last newline.
  # New key: ssh-keygen -t ed25519, then `gh repo deploy-key add --allow-write`.
  "crane-deploy-key.age".publicKeys = pqUsers;
  "crane-checkpoints-deploy-key.age".publicKeys = pqUsers;

  # Bing Webmaster Tools API key of the Single Feather account, for the
  # aeo-audit demand.mjs `bing` command (keyword volumes). remus only, because
  # audits run there by hand. Format: one BING_WMT_API_KEY=... line.
  "bing-wmt-env.age".publicKeys = pqUsers;

  # Search Console OAuth file of the Single Feather gsc-ai-report skill
  # (client_id, client_secret, refresh_token; webmasters.readonly only), made
  # by `gsc.mjs login`. remus only. After a new login, encrypt the new
  # ~/.config/gsc/oauth.json again, or the next activation puts the old one back.
  "gsc-oauth.age".publicKeys = pqUsers;
  "restic-repo-mrm-prod.age".publicKeys = pqUsers ++ [ mrm-prod-pq ];
  "restic-repo-mrm-staging.age".publicKeys = pqUsers ++ [ mrm-staging-pq ];
  # arthur (phish.directory) has its own three restic secrets, not the shared
  # restic-env.age and restic-password.age: it is public and renders untrusted
  # pages, so it must not hold the key that opens every host's backup.
  #   restic-env-arthur.age       a storage key that reaches arthur's
  #                               repository only, as KEY=VALUE lines with the
  #                               same names as in restic-env.age
  #   restic-repo-arthur.age      the repository URL, one line
  #   restic-password-arthur.age  a new restic password, one line
  # nix/hosts/arthur turns the backup on when all three exist (docs/arthur.md).
  "restic-env-arthur.age".publicKeys = pqUsers ++ arthur-pq;
  "restic-repo-arthur.age".publicKeys = pqUsers ++ arthur-pq;
  "restic-password-arthur.age".publicKeys = pqUsers ++ arthur-pq;

  "grafana-secret-key.age".publicKeys = pqUsers ++ [ nymphadora-pq ];

  # Oracle Cloud API signing key (PEM), for out-of-band control of alastor
  # with the oci CLI: a deploy that drives the host into swap leaves ssh
  # useless, and this is the way back without the web console.
  #
  # Dev machines only, matching the tryEnabled list that installs oci: remus
  # and luna. dippet gets it back after its reset, with its own PQ key.
  "oci-key.age".publicKeys = pqUsers ++ [ luna-pq ];

  # PJSIP auth sections for the phones on howler, one [<ext>-auth] block per
  # extension. Format: nix/modules/services/asterisk/default.nix.
  # Classic, not PQ: howler has no age-identity key yet. Re-encrypted on
  # 2026-12-14 to add remus-classic, so `agenix -r` and `agenix -e` work on
  # remus. Move it to pqUsers ++ [ howler-pq ] once howler imports age-identity.
  "asterisk-pjsip-auth.age".publicKeys = allUsers ++ [ howler ];

  # mirror, the voice service for the desk phone on dippet (jaspermayone/mirror):
  # ANTHROPIC_API_KEY and MIRROR_PIN, one KEY=value per line. Classic, not PQ:
  # dippet has no PQ recipient file yet. Move it to pqUsers ++ [ dippet-pq ]
  # once secrets/recipients/dippet.pq exists.
  "mirror-env.age".publicKeys = allUsers ++ [ dippet ];

  # Written to their paths on remus by nix/hosts/remus/default.nix. No server
  # reads them.
  "ansible-vault-pass.age".publicKeys = pqUsers;
  "ansible-vault-pass-patchwork.age".publicKeys = pqUsers;
  "now-unifi-key.age".publicKeys = pqUsers;
  "mailtrail-patchwork-hidden-address.age".publicKeys = pqUsers;
  "mailtrail-patchwork-ingest-token.age".publicKeys = pqUsers;
  "mailtrail-singlefeather-hidden-address.age".publicKeys = pqUsers;
  "mailtrail-singlefeather-ingest-token.age".publicKeys = pqUsers;
  "patchwork-pve-token.age".publicKeys = pqUsers;
  "wespta-reader-keystore.age".publicKeys = pqUsers;
  "wespta-reader-keystore-properties.age".publicKeys = pqUsers;
}
