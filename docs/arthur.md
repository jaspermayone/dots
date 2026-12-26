# arthur runbook (phish.directory production)

arthur runs [phish.directory](https://phish.directory), the Rails app in `phishdirectory/core`.
The config is `nix/hosts/arthur/` and `nix/modules/services/phish-directory/`.

phish.directory ran on dippet behind a Cloudflare tunnel. dippet was reset, and the site has
answered 530 since then. On 2026-12-18 Jasper chose a new Proxmox VM for it, not alastor or
dippet. Arthur Weasley ran the office that found counterfeit protective objects: he found the
fakes, and phish.directory finds fake sites.

| | |
|---|---|
| VM | pve01, VMID 170, vnet `hserv` (VLAN 20), 2 cores, 4 GB, 40 GB on `trunk-vms`, 2 GB swap file at `/swapfile` (not in the backup) |
| Address | 10.20.3.74/24, static |
| Name | arthur.hogwarts.internal, a static A record on the DCs |
| Tailnet | `arthur.wildebeest-stargazer.ts.net`, tags `tag:app` and `tag:phish-directory` |
| URL | https://phish.directory, proxied by Cloudflare, then alastor's Traefik |
| Image | `ghcr.io/phishdirectory/core`, built by the Publish image workflow in `phishdirectory/core` |
| State | `/var/lib/phish-directory`: `db/` (PostgreSQL 17, live only), `storage/` (Active Storage), `dumps/` (nightly `pg_dump` of the primary database), `slot-*.image`, `image-ref`, `active-slot` |
| Backup | restic of `/var/lib` at 02:00, after the dump at 01:30, to arthur's own repository with arthur's own key. `db/` is excluded: the dumps are the only database copy, and the queue, cache and cable databases are not backed up |

VMID 170 and 10.20.3.74 are not checked against pve01 or the network. Step 2 checks them. If
one changes, change it in `proxmox_vm_specs`, in `nix/hosts/arthur/configuration.nix`, in
`flake.nix` and in this table.

```mermaid
flowchart LR
  user[Browser or API client] -->|HTTPS| cf[Cloudflare proxy]
  cf -->|HTTPS, XFF: client| traefik[alastor Traefik]
  traefik -->|tailnet tcp:3000<br/>XFF: client, edge| a[web slot a]
  traefik -->|tailnet tcp:3002| b[web slot b]
  subgraph arthur
    a --> db[(PostgreSQL 17<br/>primary, cache, queue, cable)]
    b --> db
    a --> st[/storage/]
    b --> st
  end
  a -->|mail| pm[Postmark]
  pm -->|inbound webhook| cf
  ci[GitHub Actions<br/>tag:ci-phish-directory] -->|tailnet tcp:22,<br/>forced command| arthur
  ci -->|push| ghcr[ghcr.io/phishdirectory/core]
  a -.->|pull| ghcr
```

## How it runs

- Two web slots, `phish-directory-web@a` and `phish-directory-web@b`. Each is one container
  with Thruster and Puma. Outside a deploy, one slot runs.
- Each slot has its own Solid Queue container, `phish-directory-jobs@a` and
  `phish-directory-jobs@b`, with the slot's image. A slot starts its jobs unit, and a stop of
  the slot stops it. The jobs container has a CPU weight of 35 against 100 for the web
  container, and a cap of 1.5 CPUs (`atelier.services.phish-directory.jobs`), so Puma gets most of
  the CPU when both are busy. Before 2026-12-19, Solid Queue ran inside Puma, and a backlog of checks made `/up`
  slower than Traefik's 2 second timeout, so the site answered 503. The SQL that jobs send runs
  in PostgreSQL, at the same weight as Puma, so a backlog can still slow pages that query the
  database.
- `phish-directory-deploy <image>` runs in a transient systemd unit, so a dropped SSH session
  does not stop it, and it takes a lock, so two deploys cannot overlap. If an earlier deploy
  still runs (for example after a CI job timed out), it waits up to 20 minutes for it.
  1. It writes the image to the idle slot's own file and starts that slot: pull,
     `rails db:prepare`, start.
  2. It waits for `/up` on the new slot.
  3. It waits until the new slot's Solid Queue supervisor and a worker have a heartbeat in
     `solid_queue_processes` (up to 3 minutes), and checks that they still run 15 seconds later.
  4. On success it records the image and the active slot, waits 10 seconds, and stops the old
     slot.
  5. On a failure it stops the new slot, with its jobs, and removes its image file. The
     serving slot is not touched.
- A slot that fails three starts in ten minutes stops trying. A jobs unit has no such limit:
  it starts again every 30 seconds. A jobs unit that keeps failing shows in
  `systemctl status 'phish-directory-jobs@*'` and its journal. The site keeps working, but no
  checks, webhooks or reports run. Fix the cause, then run `sudo phish-directory-deploy --swap`.
- nixos-rebuild and deploy-rs never restart a web slot. After a change to the module or to the
  env file, run `sudo phish-directory-deploy --swap`. It moves the current image to the other
  slot with no downtime.
- A stop of PostgreSQL or of Docker stops the serving slot. When PostgreSQL starts again, it
  starts `phish-directory-start`, which starts the slot in `active-slot` (Docker starts
  PostgreSQL the same way). The slot then has a cold start. This is a short outage of about
  a minute. A `deploy .#arthur` that changes the `phish-directory-db` unit or the Docker
  package does this, so plan such a deploy like an app deploy.
- `deploy .#arthur` has an activation timeout of 600 seconds (`flake.nix`), because the first
  activation pulls the images.
- Each slot publishes on loopback only. Socket proxies carry slot a to tailnet port 3000 and
  slot b to 3002, and the firewall opens those ports on `tailscale0` only.
- The client address passes through every hop:
  1. Cloudflare sets `CF-Connecting-IP` to the client and appends the client to
     `X-Forwarded-For`.
  2. Traefik trusts Cloudflare's ranges (`forwardedHeaders.trustedIPs`), appends the edge it
     saw, and removes the `Forwarded` header.
  3. Thruster (`FORWARD_HEADERS=true`) appends the Docker gateway.
  4. The app (`config/client_ip.rb`) skips its own hops (loopback, the private ranges and the
     tailnet) from the right. The first other address is the edge. If the edge is a
     Cloudflare address, the client is `CF-Connecting-IP`. If not, the client is the edge.
     `request.remote_ip`, Rack::Attack and the logs all use this answer.
- Traefik retries a failed request on the other slot for GET and HEAD only. It sends HSTS for
  one year, without `includeSubDomains` and `preload`.
- There is no Redis. Cache, queue and cable are Solid Cache, Solid Queue and Solid Cable, in
  their own databases in the same PostgreSQL container.
- Every app secret except three is in `config/credentials/production.yml.enc` in the app repo,
  which `RAILS_MASTER_KEY` opens: Postmark (`postmark_api_token`), Lockbox, Blind Index, the
  Action Mailbox ingress password, and the vendor API keys.

## Rules for this runbook

- Never print a secret value. Every command below pipes values into `agenix` or `gh`. If a
  command would show a value, stop and use the piped form.
- `~/Backups/dippet-2026-12-14` is the only copy of the production data. Never write to it.
- The cutover waits for a verified backup (step 8).

## 0. Before you start

1. Merge the `ci-publish-image` branch of `phishdirectory/core`. It fixes the Dockerfile,
   trusts the proxies, and adds the Publish image workflow.
2. Check that the workflow pushed the image of the merge commit, and that the package is
   public. Keep the SHA for step 6:

   ```bash
   gh run list --repo phishdirectory/core --workflow publish.yml --branch main --status success -L 1 --json headSha -q '.[0].headSha'
   gh api orgs/phishdirectory/packages/container/core --jq .visibility
   ```

   If the package is private, make it public in the package settings, or give the module a
   `registryCredentialsFile` with a `read:packages` token.
3. The infra branch goes in two PRs. The last commit of the branch is the DNS change, and it
   gets its own PR at the cutover (step 10). Keep its hash, then open the first PR now, for
   every commit before it:

   ```bash
   git rev-parse feature-phishdirectory-vm > ~/phishdirectory-dns-commit
   git push origin feature-phishdirectory-vm~1:refs/heads/feature-phishdirectory-vm
   gh pr create --repo jaspermayone/infra --head feature-phishdirectory-vm --base main
   ```

   Merge it. CI then applies the tailnet policy (`tag:phish-directory`,
   `tag:ci-phish-directory`), which step 4 needs.

## 1. A second copy of the backup

The dippet backup is the only copy of the data. Before anything reads it, copy it to a second
disk, and check both copies against the checksums:

```bash
B=~/Backups/dippet-2026-12-14
C=/Volumes/<second disk>/dippet-2026-12-14   # not the disk that holds $B
rsync -a "$B/" "$C/"
for d in "$B" "$C"; do
  (cd "$d" && grep -E '\./(home\.tar\.zst|postgres/phish_directory_production\.dump)$' SHA256SUMS | shasum -a 256 -c -)
done
```

Each copy must say `OK` for both files. If a line fails, stop.

## 2. Check the VMID and the address

On pve01, check that VMID 170 is free:

```bash
ssh pve01 qm list | awk '$1 == 170'
```

Check that 10.20.3.74 is not in the DHCP leases on the hogwarts PDC and not on any guest agent.
Do not ping-sweep the VLAN: the gateway answers ICMP for the whole subnet
(`ansible/inventory/group_vars/all/proxmox.yml`, the `nutcracker` note).

## 3. Provision and install

From `ansible/` on remus:

```bash
ansible-playbook provision-nixos.yml -e vm_name=arthur
```

The playbook clones the shell, makes the AD groups and DNS records, and installs `.#arthur`
with nixos-anywhere. Add the A record `arthur.hogwarts.internal` -> 10.20.3.74 if the
playbook did not.

The install activates the system once. That makes the host's age key. The app and the backup
stay off, and the build warns about both.

## 4. Join the tailnet

On arthur:

```bash
sudo tailscale up --advertise-tags=tag:app,tag:phish-directory
```

`tag:ingress -> tag:app` already allows tcp:3000 and tcp:3002.

## 5. The secrets

Run these from the root of this repo on remus. `ID` holds the identities that agenix needs:

```bash
ID=(-i ~/.config/age/identity.pq -i ~/.config/age/identity.classic)
```

1. Copy the host's public age key. It is a public key:

   ```bash
   ssh arthur.hogwarts.internal cat /var/lib/agenix/identity.pq.pub > secrets/recipients/arthur.pq
   ```

2. Make the env file. The master key is `config/credentials/production.key` of
   `phishdirectory/core`. The database password is new: nothing else uses it.

   ```bash
   cd secrets
   pw=$(openssl rand -hex 32)
   {
     printf 'RAILS_MASTER_KEY=%s\n' "$(cat ~/dev/projects/phishdirectory/core/config/credentials/production.key)"
     printf 'PHISH_DIRECTORY_DATABASE_PASSWORD=%s\n' "$pw"
     printf 'POSTGRES_PASSWORD=%s\n' "$pw"
   } | agenix -e phish-directory-env.age "${ID[@]}"
   unset pw
   ```

3. Make arthur's own backup secrets. arthur does not get the shared `restic-env.age` and
   `restic-password.age`: it is public and renders untrusted pages, so it must not hold a key
   that opens the backups of other hosts.

   1. In the storage provider's console, make a bucket or a prefix for arthur, and an
      application key that can reach only that bucket or prefix. This can need Jasper.
   2. Find the variable names that the shared env file uses. This shows the names only:

      ```bash
      agenix -d restic-env.age "${ID[@]}" | cut -d= -f1
      ```

   3. Read the new key pair into two variables without showing it, then write the three
      files. Put the names from the step above in place of `NAME_1` and `NAME_2`:

      ```bash
      read -rs KEY_ID; read -rs KEY_SECRET
      printf 'NAME_1=%s\nNAME_2=%s\n' "$KEY_ID" "$KEY_SECRET" | agenix -e restic-env-arthur.age "${ID[@]}"
      unset KEY_ID KEY_SECRET
      read -rs REPO_URL   # the same form as the other restic-repo-*.age files, with arthur's bucket or prefix
      printf '%s\n' "$REPO_URL" | agenix -e restic-repo-arthur.age "${ID[@]}"
      unset REPO_URL
      openssl rand -hex 32 | agenix -e restic-password-arthur.age "${ID[@]}"
      ```

   4. Keep a copy of `restic-password-arthur.age` where the other restic passwords are kept.
      A backup is no use without its password.

4. `git add` the new files (the flake sees tracked files only), and commit.

## 6. First deploy

1. In `nix/hosts/arthur/configuration.nix`, set `firstImageSha` to the SHA from step 0. The
   module refuses the all-zero placeholder and moving tags such as `:main`. Commit.
2. Deploy:

   ```bash
   deploy .#arthur
   ```

   The activation starts PostgreSQL, then starts web slot a with `--no-block`, so it does not
   wait for the cold start. The first `db:prepare` makes all four databases with an empty
   schema. Step 7 replaces the primary one.
3. Check that the slot answers:

   ```bash
   ssh arthur.hogwarts.internal 'systemctl status phish-directory-web@a --no-pager; curl -fsS -o /dev/null -w "%{http_code}\n" http://127.0.0.1:13000/up'
   ```

## 7. Restore the data

1. Copy the dump to arthur, into a directory that only `jsp` can read, and compare the sums:

   ```bash
   B=~/Backups/dippet-2026-12-14
   ssh arthur.hogwarts.internal 'install -d -m 700 ~/restore'
   scp "$B/postgres/phish_directory_production.dump" arthur.hogwarts.internal:restore/
   ssh arthur.hogwarts.internal 'chmod 600 ~/restore/phish_directory_production.dump && sha256sum ~/restore/phish_directory_production.dump'
   (cd "$B" && grep -E '\./postgres/phish_directory_production\.dump$' SHA256SUMS)
   ```

   The two sums must be the same.

2. Check that the archive opens, before anything is dropped. On arthur:

   ```bash
   docker exec -i phish-directory-db pg_restore -l < ~/restore/phish_directory_production.dump | grep -c 'TABLE DATA'
   ```

   It must print a number above zero. If `pg_restore` fails, stop: nothing has changed yet.

3. Copy the Active Storage files (308 files on 2026-12-14). Extract only
   `server/pd-core/storage/` into a scratch directory on remus, then stream it to arthur:

   ```bash
   T=$(mktemp -d)
   zstd -dc "$B/home.tar.zst" | tar -xf - -C "$T" server/pd-core/storage
   find "$T/server/pd-core/storage" -type f | wc -l
   # COPYFILE_DISABLE: macOS tar adds a ._ file for each file with extended attributes.
   COPYFILE_DISABLE=1 tar -C "$T/server/pd-core/storage" -cf - . | ssh arthur.hogwarts.internal \
     'sudo tar -xf - -C /var/lib/phish-directory/storage && sudo chown -R 1000:1000 /var/lib/phish-directory/storage'
   rm -rf "$T"
   ```

4. On arthur, stop the web slots, and replace the empty primary database with the dump. The
   queue, cache and cable databases stay empty.

   ```bash
   sudo systemctl stop phish-directory-web@a phish-directory-web@b
   docker exec phish-directory-db psql -U phish_directory -d postgres \
     -c 'DROP DATABASE phish_directory_production WITH (FORCE);' \
     -c 'CREATE DATABASE phish_directory_production OWNER phish_directory;'
   docker exec -i phish-directory-db pg_restore -U phish_directory -d phish_directory_production \
     --no-owner --no-acl --single-transaction --exit-on-error < ~/restore/phish_directory_production.dump
   ```

   `--single-transaction` restores all or nothing. If it stops on an object that does not
   matter (for example a comment on an extension), drop and create the database again, run
   the restore without `--single-transaction --exit-on-error`, and read every error.

5. Start slot a. Its `db:prepare` runs the migrations that are newer than the dump (the dump
   has 23, the repo has 38 on 2026-12-18):

   ```bash
   sudo systemctl start phish-directory-web@a
   journalctl -u phish-directory-web@a -n 50 --no-pager
   ```

6. Check the data:

   ```bash
   docker exec phish-directory-db psql -U phish_directory -d phish_directory_production -c "
     select (select count(*) from schema_migrations) as migrations,
            (select count(*) from users) as users,
            (select count(*) from phish_domains) as domains,
            (select count(*) from phish_urls) as urls,
            (select count(*) from verdicts) as verdicts,
            (select count(*) from report_cases) as cases,
            (select count(*) from active_storage_blobs) as blobs;"
   sudo find /var/lib/phish-directory/storage -type f | wc -l
   docker exec phish-directory-web-a ./bin/rails runner '
     b = ActiveStorage::Blob.order(:created_at).last
     puts [ActiveStorage::Blob.count, ActiveStorage::Blob.all.count { |x| x.service.exist?(x.key) }].join(" blobs, on disk: ")
     puts "newest blob #{b.filename}: #{b.download.bytesize} bytes" if b'
   ```

   `migrations` must equal the number of files in `db/migrate`. Every blob must be on disk.
   Compare the other counts with what you expect from the old site. Then remove the copy:
   `rm -rf ~/restore`.

## 8. A verified backup

The cutover waits for a backup that restores. On arthur:

```bash
sudo systemctl start phish-directory-db-dump.service
sudo ls -l /var/lib/phish-directory/dumps
sudo systemctl start restic-backups-varlib.service
systemctl status restic-backups-varlib.service --no-pager
R='set -a; . /run/agenix/restic-env; set +a; restic --repository-file /run/agenix/restic-repo --password-file /run/agenix/restic-password'
sudo bash -c "$R snapshots"
sudo bash -c "$R restore latest --target /tmp/restore-check --include /var/lib/phish-directory/dumps"
sudo bash -c 'f=$(ls -1 /tmp/restore-check/var/lib/phish-directory/dumps/*.dump | tail -1); docker exec -i phish-directory-db pg_restore -l < "$f" | grep -c "TABLE DATA"'
sudo rm -rf /tmp/restore-check
```

The snapshot must exist, and the dump restored from it must list its tables.

If a nightly dump fails, the unit writes `/var/lib/phish-directory/dumps/LAST_DUMP_FAILED` with
the time, and an error to the journal (`journalctl -u phish-directory-db-dump`). The next good
dump removes the file. The unit tries three times, 10 minutes apart, before it writes the
marker. No alert reads it yet, so check the age of the newest dump when you look at the host.

The restic snapshot does not hold the live data directory (`/var/lib/phish-directory/db`):
a copy taken while PostgreSQL runs is not consistent. The nightly dump is the backup of the
database.

## 9. alastor

```bash
deploy .#alastor
```

This adds `phish-directory.toml`. Check the route before the DNS change. `--resolve` sends
the request to alastor directly:

```bash
curl -sS -o /dev/null -w '%{http_code}\n' --resolve phish.directory:443:129.213.163.213 https://phish.directory/up
```

Traefik gets the certificate with the Cloudflare DNS challenge, so this works before the DNS
change. If the certificate fails, the token in `cloudflare-credentials.age` may not cover the
`phish.directory` zone: read `journalctl -u traefik` on alastor.

## 10. DNS (the cutover)

1. In Cloudflare, check that the SSL/TLS mode of the `phish.directory` zone is
   **Full (strict)**. With Flexible, Cloudflare connects to alastor over HTTP, Traefik
   redirects to HTTPS, and the site loops. This was not checked when the branch was written.
2. Make the DNS PR. Its one commit points the `phish.directory` apex at alastor
   (129.213.163.213), proxied, in place of the deleted tunnel. Put the commit on a new branch
   from main, so that it applies after a squash merge of the first PR too:

   ```bash
   git fetch origin
   git worktree add --no-track -b phishdirectory-dns ../phishdirectory-dns origin/main
   cd ../phishdirectory-dns
   git cherry-pick "$(cat ~/phishdirectory-dns-commit)"
   (cd dns && bin/dry-run)
   ```

3. Read the order of the changes in the dry run. The apex changes from an ALIAS (a CNAME in
   Cloudflare) to an A record, and Cloudflare refuses an A record next to a CNAME of the
   same name. If octodns creates the A record before it deletes the old record, the sync
   fails. Be ready to delete the old apex record by hand in the Cloudflare dashboard, then
   run the sync again. The site is down between the two.
4. Open the PR and merge it. CI applies the change on merge.

   ```bash
   git push -u origin phishdirectory-dns
   gh pr create --repo jaspermayone/infra --head phishdirectory-dns --base main
   ```

## 11. Checks

```bash
curl -fsS https://phish.directory/up
curl -fsS https://phish.directory/health/all
read -rs PDAT_KEY
curl -fsS -H 'User-Agent: arthur-check/1.0' -H "Authorization: Bearer $PDAT_KEY" \
  'https://phish.directory/api/v1/domain/check?domain=example.com'
unset PDAT_KEY
```

- `/health/all` lists the database, the queue and the migrations. All must pass.
- The domain check needs a user API key. It answers with the stored verdict, or queues a check.
- The client address: open the site, then find your public address in
  `journalctl -u 'phish-directory-web@*'` on arthur. If the log shows a Cloudflare address in
  its place (for example in `104.16.0.0/13` or `172.64.0.0/13`), a hop in the chain is not
  trusted.
- Sign in with a magic link. That proves Postmark delivery.
- Open a report case that has an attachment, and download its PDF. That proves Active Storage
  and wkhtmltopdf.
- Postmark's inbound webhook (`cases.phish.directory` MX) still points at
  `https://phish.directory/rails/action_mailbox/postmark/inbound_emails`, so it needs no change.
  Send a test message to a case address and check that it arrives.

## 12. CI deploys

The Publish image workflow builds the image on every pull request, without a push. On every
green CI run on main it builds and pushes. Its deploy job runs only when the repository
variable `DEPLOY_ENABLED` is `true`, and only if the commit is still the tip of main.

1. Make the deploy key in a private directory. Put its public key in `deployAuthorizedKeys` in
   `nix/hosts/arthur/configuration.nix`, and deploy arthur. The module adds `restrict`, a
   tailnet-only `from=` and a forced command. The key can only send `ping` or an image ref of
   `ghcr.io/phishdirectory/core`.

   ```bash
   K=$(mktemp -d)
   ssh-keygen -q -t ed25519 -N '' -C github-actions-phish-directory-deploy -f "$K/key"
   cat "$K/key.pub"
   ```

2. Let only main deploy to the `production` environment. Required reviewers are optional:

   ```bash
   gh api -X PUT repos/phishdirectory/core/environments/production --input - <<'EOF'
   {"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
   EOF
   gh api -X POST repos/phishdirectory/core/environments/production/deployment-branch-policies \
     -f name=main -f type=branch
   ```

3. In the Tailscale admin console, make a federated identity: issuer GitHub, scope
   `auth_keys`, tag `tag:ci-phish-directory`, subject the `production` environment of
   `phishdirectory/core`. See the Krater workflow in `patchworklabsorg/krater` for the subject
   format.
4. Set the environment secrets and variables, then remove the key directory. `gh secret set`
   reads the value from stdin or from a hidden prompt:

   ```bash
   gh secret set PHISH_DIRECTORY_DEPLOY_KEY --repo phishdirectory/core --env production < "$K/key"
   gh secret set TS_OAUTH_CLIENT_ID --repo phishdirectory/core --env production
   gh secret set TS_AUDIENCE --repo phishdirectory/core --env production
   gh variable set ARTHUR_HOST_KEY --repo phishdirectory/core --env production \
     --body "$(ssh arthur.hogwarts.internal cat /etc/ssh/ssh_host_ed25519_key.pub | cut -d' ' -f1,2)"
   gh variable set DEPLOY_ENABLED --repo phishdirectory/core --body true
   rm -rf "$K"
   ```

5. Run the workflow by hand once, from the Actions tab, and check that it deploys.

## Operations

- Deploy an image by hand: `sudo phish-directory-deploy ghcr.io/phishdirectory/core:<sha>`.
- Roll back: run the same command with the SHA of the earlier image.
- Apply a module or env file change without downtime: `sudo phish-directory-deploy --swap`.
- Logs: `journalctl -u 'phish-directory-web@*' -u 'phish-directory-jobs@*' -u phish-directory-db -u phish-directory-deploy`.
- Console: `docker exec -it phish-directory-web-$(cat /var/lib/phish-directory/active-slot) ./bin/rails console`.
  console1984 records it as `jsp` (`CONSOLE_USER`).
- Images that no container uses and that are older than a week are pruned weekly.
- Restore one nightly dump. The files in `/var/lib/phish-directory/dumps` are `pg_dump -Fc`.
  Restore into a new database and swap the names, so the live database stays until the end:

  ```bash
  F=/var/lib/phish-directory/dumps/<file>.dump
  # A fresh dump of the live database first, and a check that both files open.
  sudo systemctl start phish-directory-db-dump.service
  sudo bash -c "docker exec -i phish-directory-db pg_restore -l < $F" | grep -c 'TABLE DATA'
  sudo bash -c 'f=$(ls -1t /var/lib/phish-directory/dumps/*.dump | head -1); docker exec -i phish-directory-db pg_restore -l < "$f"' | grep -c 'TABLE DATA'
  # Restore into phish_directory_restore while the site still serves.
  docker exec phish-directory-db psql -U phish_directory -d postgres \
    -c 'CREATE DATABASE phish_directory_restore OWNER phish_directory;'
  sudo bash -c "docker exec -i phish-directory-db pg_restore -U phish_directory -d phish_directory_restore \
    --no-owner --no-acl --single-transaction --exit-on-error < $F"
  # Swap the names. This is the outage.
  sudo systemctl stop phish-directory-web@a phish-directory-web@b
  docker exec phish-directory-db psql -U phish_directory -d postgres \
    -c 'ALTER DATABASE phish_directory_production RENAME TO phish_directory_replaced;' \
    -c 'ALTER DATABASE phish_directory_restore RENAME TO phish_directory_production;'
  sudo systemctl start "phish-directory-web@$(cat /var/lib/phish-directory/active-slot)"
  ```

  Both counts must be above zero. Keep `phish_directory_replaced` until the restored data is
  checked, then drop it.
- Restore the whole host from restic (arthur lost). The snapshot has no `db` directory, so the
  database comes back only from a dump. Do the steps in this order, or the site starts on an
  empty database and serves it with no error:
  1. Provision arthur again (steps 3 to 5) and deploy it, so the units exist. Stop the app at
     once, and stop the dump timer so it does not dump the empty database:
     `sudo systemctl stop phish-directory-start phish-directory-web@a phish-directory-web@b phish-directory-db-dump.timer`.
  2. Restore `/var/lib/phish-directory/storage` and `/var/lib/phish-directory/dumps` from the
     newest snapshot (`$R restore latest --target / --include ...`, with `R` from step 8).
  3. Restore the newest dump into `phish_directory_production` as in step 7.4, with
     `sudo bash -c 'cat "$(ls -1 /var/lib/phish-directory/dumps/*.dump | tail -1)"'` piped into
     `docker exec -i phish-directory-db pg_restore ...` in place of `~/restore/...`. Then start one
     slot, check the data as in steps 7.5 and 7.6, and start `phish-directory-db-dump.timer`.
  4. The queue, cache and cable databases start empty. Send the report submissions that were
     still undelivered again, as below.
- Send undelivered report submissions again. Their jobs were in the queue database, so after a
  restore nothing retries them. This also sends submissions that wait for a retry at once:

  ```bash
  docker exec phish-directory-web-$(cat /var/lib/phish-directory/active-slot) ./bin/rails runner '
    Report::Submission.kept.undelivered.find_each { |s| Report::SubmitReportJob.perform_later(s.id) }'
  ```
