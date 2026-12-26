# luna install runbook (NixOS beside Windows 11)

This runbook installs NixOS as `luna` on the Razer Blade Stealth 13 (RZ09-0310). Windows 11
(`lovegood`) is already on the same disk. The NixOS config is `nix/hosts/luna/` in this repo.

**Rules for the whole runbook:**

- Do not use disko or nixos-anywhere. Both take the whole disk and erase Windows.
- Do not format, resize or delete partitions 1 to 4. On lovegood, p4 is the 0.7 GB Windows Recovery
  partition, after the NTFS partition.
- Do not format the EFI System Partition (ESP). NixOS shares it with Windows.

## Disk plan

```mermaid
flowchart LR
  subgraph nvme0n1["nvme0n1, ~477 GB, GPT"]
    p1["p1: 200 MB ESP (vfat)<br/>shared, mounted at /boot/efi"]
    p2["p2: 16 MB MSR"]
    p3["p3: ~150 GB Windows (NTFS)"]
    rec["p4: 0.7 GB Windows Recovery"]
    pB["new: 1 GiB ext4, label luna-boot<br/>/boot, not encrypted"]
    pC["new: ~325 GB LUKS2, partlabel luna-crypt"]
  end
  pC --> m["/dev/mapper/cryptluna<br/>btrfs, label luna"]
  m --> s1["@ → /"]
  m --> s2["@home → /home"]
  m --> s3["@nix → /nix"]
  m --> s4["@swap → /swap (swapfile)"]
```

Boot order: the firmware starts GRUB from the shared ESP. GRUB reads its menu and the kernels from
`luna-boot`, so you can pick Windows with no password. When you pick NixOS, the initrd asks for the
LUKS passphrase.

## 1. Prepare Windows (lovegood)

Do these steps in Windows before you boot the NixOS ISO.

1. Open an administrator PowerShell.
2. Check BitLocker and device encryption:

   ```powershell
   manage-bde -status C:
   ```

3. lovegood showed "Protection Off" with "Fully Encrypted" on 2026-11-02. That is Windows device
   encryption with no protector yet: Windows can turn protection on later, for example when a
   Microsoft account signs in, and then GRUB in the boot chain can ask for a recovery key. So add a
   recovery password now, even with protection off: `manage-bde -protectors -add C: -RecoveryPassword`.
   If "Protection Status" is "Protection On", save the recovery key. Run this command, then store
   the key in 1Password:

   ```powershell
   manage-bde -protectors -get C:
   ```

4. If protection is on, suspend it until NixOS boots. The count is in reboots:

   ```powershell
   manage-bde -protectors -disable C: -RebootCount 5
   ```

5. Turn off Fast Startup and hibernation. A hibernated Windows locks the NTFS partition and can
   damage files that Linux writes to it:

   ```powershell
   powercfg /h off
   ```

6. Tell Windows that the hardware clock is in UTC. Then both systems show the same time:

   ```powershell
   reg add "HKLM\SYSTEM\CurrentControlSet\Control\TimeZoneInformation" /v RealTimeIsUniversal /t REG_DWORD /d 1 /f
   ```

   The Ansible role for lovegood sets steps 5 and 6 again later, so they stay set.

7. In Disk Management, make sure that the space after the Windows partition is "Unallocated".
   Write down all partitions, including any Recovery partition.

## 2. Firmware

1. Restart and open the firmware setup (press F1 or Del at the Razer logo).
2. Turn off Secure Boot. Do this only after step 1.4.
3. Keep the boot mode UEFI. Do not turn on CSM or legacy boot.

## 3. Boot the NixOS ISO

1. Write the NixOS 26.05 ISO (graphical or minimal) to a USB drive.
2. Boot it from the firmware boot menu (F12).
3. Connect to Wi-Fi. On the minimal ISO:

   ```sh
   sudo systemctl start NetworkManager
   nmcli device wifi connect "<SSID>" --ask
   ```

4. Become root for the rest of the runbook:

   ```sh
   sudo -i
   ```

## 4. Find the free space

1. Print the partition table with the free space:

   ```sh
   lsblk -o NAME,SIZE,FSTYPE,LABEL,PARTLABEL /dev/nvme0n1
   parted /dev/nvme0n1 unit MiB print free
   ```

2. Make sure that you see the 200 MB vfat ESP, the 16 MB MSR, the ~150 GB NTFS partition, the
   0.7 GB recovery partition (p4) and a ~326 GB "Free Space" block. The new partitions become p5
   and p6. If the layout is different, stop and check it before you continue.
3. Write down the ESP device. It is usually `/dev/nvme0n1p1`.

## 5. Read the GPU bus IDs

1. List the GPUs:

   ```sh
   lspci -D | grep -Ei 'vga|3d|display'
   ```

2. lspci prints hexadecimal addresses, for example `0000:01:00.0`. NixOS needs decimal
   `PCI:bus:device:function`. For example, `0000:00:02.0` is `PCI:0:2:0`.
3. Compare them with `intelBusId` and `nvidiaBusId` in `nix/hosts/luna/graphics.nix`. You fix
   them in step 8 if they are different.

## 6. Make the NixOS partitions and filesystems

1. Make two partitions in the largest free block: a 1 GiB `/boot`, then the rest for LUKS. The
   start `0` means "the start of the largest free block". The number `0` means "the next free
   number". The end `0` means "the end of that block":

   ```sh
   sgdisk -n 0:0:+1G -t 0:8300 -c 0:luna-boot /dev/nvme0n1
   sgdisk -n 0:0:0   -t 0:8309 -c 0:luna-crypt /dev/nvme0n1
   partprobe /dev/nvme0n1
   lsblk -o NAME,SIZE,PARTLABEL /dev/nvme0n1
   ```

2. Find the two new partitions by their PARTLABEL. The rest of this runbook calls them
   `/dev/nvme0n1pB` (`luna-boot`, 1 GiB) and `/dev/nvme0n1pC` (`luna-crypt`, about 325 GB). Make
   sure that neither one is p1, p2 or p3.
3. Encrypt the big partition. Choose a long passphrase and store it in 1Password before you type
   it here:

   ```sh
   cryptsetup luksFormat --type luks2 /dev/disk/by-partlabel/luna-crypt
   cryptsetup open --allow-discards /dev/disk/by-partlabel/luna-crypt cryptluna
   ```

4. Make the filesystems and the btrfs subvolumes:

   ```sh
   mkfs.ext4 -L luna-boot /dev/disk/by-partlabel/luna-boot
   mkfs.btrfs -L luna /dev/mapper/cryptluna
   mount /dev/mapper/cryptluna /mnt
   btrfs subvolume create /mnt/@
   btrfs subvolume create /mnt/@home
   btrfs subvolume create /mnt/@nix
   btrfs subvolume create /mnt/@swap
   umount /mnt
   ```

5. Mount everything. `/boot/efi` is mounted after `/boot`, because it sits inside it:

   ```sh
   mount -o subvol=@,compress=zstd,noatime /dev/mapper/cryptluna /mnt
   mkdir -p /mnt/{home,nix,swap,boot}
   mount -o subvol=@home,compress=zstd,noatime /dev/mapper/cryptluna /mnt/home
   mount -o subvol=@nix,compress=zstd,noatime /dev/mapper/cryptluna /mnt/nix
   mount -o subvol=@swap,noatime /dev/mapper/cryptluna /mnt/swap
   mount /dev/disk/by-partlabel/luna-boot /mnt/boot
   mkdir -p /mnt/boot/efi
   ```

6. Make a 16 GB swap file. It is inside LUKS, so swap is encrypted. `mkswapfile` sets the No_COW attribute that btrfs needs for swap:

   ```sh
   btrfs filesystem mkswapfile --size 16g /mnt/swap/swapfile
   swapon /mnt/swap/swapfile
   ```

7. Mount the existing ESP. **Do not format it.**

   ```sh
   mount /dev/nvme0n1p1 /mnt/boot/efi
   ls /mnt/boot/efi/EFI   # must show Microsoft
   df -h /mnt/boot/efi    # GRUB needs about 5 MB free
   ```

## 7. Get the repo

1. The repo is private. Log in to GitHub with a device code:

   ```sh
   nix --extra-experimental-features 'nix-command flakes' shell nixpkgs#gh nixpkgs#git
   gh auth login --git-protocol https --web
   ```

2. Clone it to the place that `programs.nh.flake` expects:

   ```sh
   mkdir -p /mnt/home/jsp/dev
   git clone https://github.com/jaspermayone/dots /mnt/home/jsp/dev/dots
   cd /mnt/home/jsp/dev/dots
   ```

## 8. Put the real hardware config in

1. Write the generated hardware config over the placeholder:

   ```sh
   nixos-generate-config --root /mnt --show-hardware-config > nix/hosts/luna/hardware-configuration.nix
   ```

2. Open the file. Make sure that it has these entries:
   - `/`, `/home`, `/nix` and `/swap` on the luna partition, with the `subvol=` options. Add
     `compress=zstd` and `noatime` back if they are missing.
   - `/boot` on the `luna-boot` UUID, as `ext4`.
   - `/boot/efi` on the ESP UUID, as `vfat`.
   - One `boot.initrd.luks.devices."luks-<uuid>"` entry for the LUKS partition. Add
     `allowDiscards = true;` to it.
   - `swapDevices = [ { device = "/swap/swapfile"; } ];`. Add it if it is missing.
3. If the bus IDs from step 5 are different, fix them in `nix/hosts/luna/graphics.nix`.
4. Stage the changes. A flake ignores files that git does not track:

   ```sh
   git add -A
   ```

## 9. Install

1. Install from the flake:

   ```sh
   nixos-install --flake /mnt/home/jsp/dev/dots#luna
   ```

   It asks for a root password at the end. Set one.
2. Set the password for jsp. sudo on luna asks for it:

   ```sh
   nixos-enter --root /mnt -c 'passwd jsp'
   ```

3. Give the checkout to jsp:

   ```sh
   nixos-enter --root /mnt -c 'chown -R jsp:users /home/jsp/dev'
   ```

4. Unmount and restart:

   ```sh
   cd / && swapoff /mnt/swap/swapfile && umount -R /mnt
   cryptsetup close cryptluna
   reboot
   ```

## 10. Checks after the first boot

| Check | Command or place | Pass when |
|---|---|---|
| GRUB menu | the boot screen | It shows NixOS, the "docked" entry and "Windows 11 (lovegood)", in the Stylix colors. |
| LUKS | pick NixOS in GRUB | The initrd asks for the passphrase, and the right one unlocks it. Windows asks for nothing. |
| UEFI boot order | `efibootmgr` | `NixOS-boot-efi` (the name comes from the /boot/efi mount point) is first in `BootOrder`. If not, run `sudo efibootmgr -o <nixos>,<windows>`. |
| Windows still boots | pick "Windows 11 (lovegood)" | Windows starts. If it asks for a BitLocker recovery key, use the key from step 1.3. |
| The clock | both systems | Both show the correct local time. |
| Intel drives the desktop | `nix shell nixpkgs#mesa-demos -c glxinfo -B` | The renderer is Mesa Intel. |
| PRIME offload | `nvidia-offload nix shell nixpkgs#mesa-demos -c glxinfo -B` | The renderer is the NVIDIA GTX 1650 Ti. |
| The dGPU sleeps | `cat /sys/bus/pci/devices/<NVIDIA address from step 5>/power/runtime_status` | It shows `suspended` when no app uses the GPU. |
| switcheroo | `switcherooctl list` | It lists two GPUs. |
| docked entry | boot "docked", then run `nvidia-smi` | Hyprland or Xwayland shows as an NVIDIA process. |
| Razer | `polychromatic-cli --list-devices` | It lists the keyboard. |

The Windows entry is fixed in `configuration.nix` (`boot.loader.grub.extraEntries`). It chainloads
`/EFI/Microsoft/Boot/bootmgfw.efi` from the ESP by its UUID, so it does not need os-prober.

## 10a. Unlock with the TPM and a PIN

The LUKS passphrase is long. After the first boot, add a TPM2 key slot with a short PIN:

```sh
sudo systemd-cryptenroll --tpm2-device=auto --tpm2-with-pin=yes --tpm2-pcrs=0+7 /dev/disk/by-partlabel/luna-crypt
```

It asks for the passphrase once (1Password: "luna LUKS passphrase"), then the new PIN twice. The
initrd then asks for the PIN. PCRs 0 and 7 measure the firmware and the Secure Boot state, so a
firmware update or a Secure Boot change makes the PIN fail and the initrd falls back to the
passphrase. Then run the same command again. Keep the passphrase slot.

Then turn BitLocker back on in Windows, if you suspended it:

```powershell
manage-bde -protectors -enable C:
```

## 11. Commit the hardware config

1. On luna, commit the files that changed in step 8 and push them to `main`:

   ```sh
   cd ~/dev/dots
   git add nix/hosts/luna
   git commit -m "feat(luna): add the generated hardware config"
   git push origin main
   ```

## 12. Add luna's keys to agenix

luna cannot open its secrets yet, because its keys did not exist before the install. It has two:
the SSH host key opens the classic secrets (`bore-token`, `atuin-key`), and the post-quantum key
opens the rest (`wifi-luna`, `oci-key`, `espanso-secrets`).

1. On luna, print the public host key:

   ```sh
   cat /etc/ssh/ssh_host_ed25519_key.pub
   ```

2. On remus, add it to `secrets/secrets.nix` as `luna`, and add `luna` to `allHosts`.
3. On luna, copy the post-quantum public key where you can read it. The first activation made it:

   ```sh
   sudo install -m 644 /var/lib/agenix/identity.pq.pub /tmp/luna.pq
   ```

4. On remus, copy `/tmp/luna.pq` from luna to `secrets/recipients/luna.pq`.
5. On remus, re-key:

   ```sh
   cd secrets && agenix -r -i ~/.config/age/identity.pq -i ~/.config/age/identity.classic
   ```

6. Commit, push, and run `nrs` on luna.

## 13. Tailscale

1. Log luna in to the tailnet:

   ```sh
   sudo tailscale up
   ```

2. luna's SSH server listens on the tailnet only. `networking.firewall.trustedInterfaces` holds
   `tailscale0`.

## Later

- **Panel scale:** the panel is 1080p and `jsp.desktop.monitorScale` is 1.25. Change it in
  `nix/hosts/luna/configuration.nix` if text looks too big or too small.
- **Theme:** set a wallpaper or a scheme in `nix/hosts/luna/theme.nix`.
- **Windows side:** see `ansible/inventory/host_vars/lovegood.yml` for the proposed role list.
