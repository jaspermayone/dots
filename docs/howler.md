# howler runbook (Asterisk PBX)

howler is the Asterisk VM for the desk phones. The config is `nix/hosts/howler/` and
`nix/modules/services/asterisk/`. The first phone is the Polycom VVX 350, extension 100.

| | |
|---|---|
| VM | pve01, VMID 166, vnet `hserv` (VLAN 20) |
| Address | 10.100.20.70/24, static |
| Name | howler.hogwarts.internal, a static A record on the DCs |
| SIP | UDP 5060 |
| RTP | UDP 10000-10199 |
| Asterisk | 22 LTS, from nixpkgs 26.05 |

VMID 166 was free on pve01 on 2026-11-16. 10.100.20.70 was unused in this repo on the same day,
but check it against the network and NetBox before the first run. If the address changes, change it in `proxmox_vm_specs`, in
`nix/hosts/howler/configuration.nix` and in this table.

## 1. Check the spec

`howler` in `proxmox_vm_specs` (`ansible/inventory/group_vars/all/proxmox.yml`) holds the VMID,
address, size and storage. Confirm 10.100.20.70 is free, and `git add` the new files:
a flake does not see untracked files, and the playbook refuses to run without them.

## 2. Provision and install

From `ansible/` on remus:

```bash
ansible-playbook provision-nixos.yml -e vm_name=howler
```

One run does all of this:

1. Clones template 9000 to VMID 166 on `hserv` at 10.100.20.70 and starts it.
2. Creates `lnx-howler-users` and `lnx-howler-admins` in AD.
3. Creates the A record `howler.hogwarts.internal` and its PTR on the DCs. This record is the
   only source of the name: a static host takes no DHCP lease, and the join does not register it.
4. Installs NixOS over the clone with nixos-anywhere, building on the guest.
5. Prints the new host key.

The install takes about ten minutes and prints nothing while it runs. A second run is safe: it
skips the clone, and it does not reinstall a guest that already runs NixOS. To reinstall, destroy
the VM first. The header of the playbook has the details.

At this point Asterisk runs but no phone can register, because the password secret does not exist
yet.

## 3. Domain join

Add yourself to the admin group on a DC, then join on howler, once:

```powershell
Add-ADGroupMember lnx-howler-admins mayonej
```

```bash
sudo realm join -U svc-lnx-join hogwarts.internal
sudo systemctl restart sssd
```

Check from remus: `dig +short howler.hogwarts.internal` gives 10.100.20.70, and
`ssh mayonej@howler.hogwarts.internal` works with the key in AD. The local `jsp` key stays as the
way in when the DCs are down. To run howler without the join, set `castle.adMember.enable = false`
in the host config. The name does not depend on it.

## 4. Create the phone password

agenix encrypts to the host key, so this step comes after the install. The playbook prints the
key at the end (`ssh-keyscan -t ed25519 10.100.20.70` gives it again).

In `secrets/secrets.nix`, add the key as `howler`. Do not add it to `allHosts`: that gives howler the
shared secrets of `all`. Then add:

```nix
"asterisk-pjsip-auth.age".publicKeys = allUsers ++ [ howler ];
```

Then:

```bash
openssl rand -base64 24            # the phone password
cd secrets && agenix -r -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic
agenix -e asterisk-pjsip-auth.age -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic
```

File contents:

```ini
[100-auth]
type=auth
auth_type=userpass
username=100
password=<the password>
```

`git add secrets/asterisk-pjsip-auth.age`, then `deploy .#howler`. The host config sees the file
and wires it in. Check:

```bash
ssh jsp@howler.hogwarts.internal sudo asterisk -rx '"pjsip show endpoints"'
```

Endpoint 100 shows `Unavailable` with `InAuth: 100-auth/100`. That is correct before the phone
registers.

## 5. Set up the phone

1. Factory reset it. A used phone often carries a provider's config. Menu: Settings > Advanced >
   Administration Settings > Reset to Defaults > Reset to Factory. The default admin password is
   `456`. If that password fails, hold 1, 3 and 5 during boot and give the MAC address (lower
   case, no colons) as the password.
2. Put it on a network that can reach howler. At the dorm that is the dorm Jasper network
   (10.10.0.0/24), the only dorm network in the Site Magic mesh. At home, the Jasper network.
3. Open `https://<phone address>` and sign in as Admin. If nothing answers, turn the web server on
   at the phone: Settings > Advanced > Administration Settings > Web Server Configuration.
4. Point the phone at the provisioning server on howler. Settings > Advanced > Administration
   Settings > Network Configuration > Provisioning Server:

   | Field | Value |
   |---|---|
   | Server Type | HTTP |
   | Server Address | howler.hogwarts.internal |
   | Server User / Password | empty |

   Save. The phone reboots and loads its line, dial plan and speed dials from
   `atelier.services.asterisk.polycom` in the host config. If the phone also gets DHCP option 66
   or 160, that option can win over this field: check the DHCP scope if the phone ignores it.

5. Type the SIP password once in the web UI: Settings > Lines > Line 1 > Auth Password, the
   password from step 4. The provisioning files do not carry it, because anyone who can reach
   port 80 on howler can read them. The phone keeps it as a local override.

   A local override wins over the server files. If you set other line fields by hand before,
   clear them: Settings > Advanced > Administration Settings > Reset to Defaults > Reset Web
   Configuration, and Reset Local Configuration. Then type the password again.

   If the phone shows the line as unregistered, set `sipServer` to 10.100.20.70 for a test: that
   separates a DNS problem from a SIP problem.

6. Check that the phone shows line 100 as registered, and `pjsip show contacts` on howler lists
   it. There is no test number: for an audio test, add an `Echo()` extension through
   `extraDialplan` (see the comment in the module's `extensions.conf`).

## Firewall

No gateway rule is needed for the dorm. `Dorm Jasper || [H] Infra & Admin - all` in
`unifi/rules.py` already lets 10.10.0.0/24 reach VLAN 20. Home to dorm stays Block All: the
endpoint template in the module (no direct media, symmetric RTP, a 30 second OPTIONS ping) makes
Asterisk answer down the flow the phone opened, so it never has to start one.

A phone on a network outside `[H] Infra & Admin` (IoT, for example) needs its own allow to
10.100.20.70 on UDP 5060, UDP 10000-10199 and TCP 80 (provisioning).

## When a phone will not register

On howler:

```bash
sudo sngrep                                # live SIP ladder
sudo asterisk -rx "pjsip set logger on"    # then: journalctl -fu asterisk
sudo asterisk -rx "pjsip show contacts"
```

No REGISTER in sngrep means a network or firewall problem. A REGISTER answered with 401 and
nothing after it means a wrong password or Auth User ID on the phone.

## Add a phone

Add the extension under `atelier.services.asterisk.extensions` in the host config, add a matching
`[<ext>-auth]` section to the secret, and deploy. A rebuild reloads Asterisk and does not drop
calls. A change to the RTP range needs `systemctl restart asterisk`.
