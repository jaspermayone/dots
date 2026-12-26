# luna - NixOS side of the Razer Blade Stealth 13 (Early 2020, RZ09-0310).
#
# The laptop dual boots. Windows 11 on the same disk is "lovegood" and is
# configured from ansible/, not from here. Named after Luna Lovegood.
#
# Disk: one ~477 GB NVMe, GPT. Partitions 1-4 belong to Windows (200 MB ESP,
# 16 MB MSR, ~150 GB NTFS, 0.7 GB recovery). luna lives in the free space
# after them: a 1 GiB ext4 /boot and a LUKS2 partition with btrfs inside. It
# SHARES the Windows ESP, mounted at /boot/efi. Never point disko or
# nixos-anywhere at this machine: both take the whole disk and would wipe
# Windows. The install is by hand, see docs/luna-install.md.
{
  config,
  pkgs,
  lib,
  inputs,
  hostname,
  ...
}:

{
  imports = [
    ./hardware-configuration.nix
    ./graphics.nix
    ./theme.nix
    ../../modules/system/age-identity
    ../../modules/system/desktop
  ];

  networking.hostName = hostname;
  networking.networkmanager.enable = true;

  # Wi-Fi. The secrets are in secrets/wifi-luna.age, made on 2026-11-03 from
  # the profiles first set up by hand. The higher autoconnect-priority wins
  # when both networks are in range. JasperDorm does not broadcast its name,
  # so it needs hidden = true, or luna never looks for it.
  #
  # eduroam does not check the server certificate (no CA, no domain match),
  # the same as the hand-made profile. The server sent CN=eduroam.wit.edu on
  # 2026-11-03; adding domain-suffix-match is a follow-up, to test on campus.
  age.secrets.wifi.file = ../../../secrets/wifi-luna.age;
  networking.networkmanager.ensureProfiles = {
    environmentFiles = [ config.age.secrets.wifi.path ];
    profiles = {
      JasperDorm = {
        connection = {
          id = "JasperDorm";
          type = "wifi";
          autoconnect-priority = 10;
        };
        wifi = {
          ssid = "JasperDorm";
          mode = "infrastructure";
          hidden = true;
        };
        wifi-security = {
          key-mgmt = "wpa-psk";
          psk = "$DORM_PSK";
        };
        ipv4.method = "auto";
        ipv6.method = "auto";
      };
      eduroam = {
        connection = {
          id = "eduroam";
          type = "wifi";
          autoconnect-priority = 1;
        };
        wifi = {
          ssid = "eduroam";
          mode = "infrastructure";
        };
        wifi-security.key-mgmt = "wpa-eap";
        "802-1x" = {
          eap = "peap";
          phase2-auth = "mschapv2";
          identity = "$EDUROAM_IDENTITY";
          password = "$EDUROAM_PASSWORD";
        };
        ipv4.method = "auto";
        ipv6.method = "auto";
      };
    };
  };

  time.timeZone = "America/New_York";
  i18n.defaultLocale = "en_US.UTF-8";

  # Windows keeps the hardware clock in local time unless it is told
  # otherwise. ansible/ sets RealTimeIsUniversal=1 on lovegood, so both OSes
  # read the RTC as UTC and this stays at the NixOS default.
  time.hardwareClockInLocalTime = false;

  # ---------------------------------------------------------------------------
  # Boot: GRUB, with a fixed entry for Windows Boot Manager (below).
  #
  # The ESP is the 200 MB one Windows made. It is mounted at /boot/efi, not
  # /boot, so the per-generation kernels and initrds go to luna's own 1 GiB
  # /boot partition and only grubx64.efi lands on the small shared ESP. /boot
  # is not encrypted, so the menu (and Windows) needs no password; the LUKS
  # prompt comes after "NixOS" is picked. Secure Boot is off in the firmware.
  # ---------------------------------------------------------------------------
  boot.loader = {
    efi = {
      canTouchEfiVariables = true;
      efiSysMountPoint = "/boot/efi";
    };
    grub = {
      enable = true;
      efiSupport = true;
      device = "nodev";
      configurationLimit = 10;
      # Windows by a fixed entry, not os-prober. Inside the installer
      # os-prober found nothing (2026-11-03: "cannot find a GRUB drive for
      # /dev/sda1", the USB stick), and it scans every disk on each rebuild.
      # This chainloads Windows Boot Manager from the shared ESP by its UUID.
      extraEntries = ''
        menuentry "Windows 11 (lovegood)" --class windows {
          insmod part_gpt
          insmod fat
          search --no-floppy --fs-uuid --set=root 92B0-36FE
          chainloader /EFI/Microsoft/Boot/bootmgfw.efi
        }
      '';
    };
    timeout = 3;
  };

  # The default kernel (6.18 LTS on 26.05), not linuxPackages_latest. On
  # 2026-11-03, _latest was 7.3.1 and nvidia-open 595.71.05 failed to build
  # against it ("implicit declaration of function 'strncpy'" in
  # os-interface.c). Move to _latest again once an NVIDIA release supports
  # that kernel line.
  boot.kernelPackages = pkgs.linuxPackages;

  # Interrupt remapping off. The firmware forces VT-d on ("Intel-IOMMU force
  # enabled due to platform opt in"), and with interrupt remapping on, the
  # iGPU's MSI never arrives: /proc/interrupts showed i915 at 0 after 15
  # minutes, while NVMe, Wi-Fi and USB counted normally under remapping. Every
  # display commit then hit "flip_done timed out" and "vblank wait timed out"
  # every 10 s, from 12 s into boot, and SDDM and Hyprland showed a black or
  # grey screen. With intremap=off the i915 count rises and the timeouts are
  # 0 (2026-11-03, kernel 6.18.60). The IOMMU itself stays on, so Thunderbolt
  # DMA protection stays. Remove this when a kernel counts i915 interrupts
  # with remapping on; check with `grep i915 /proc/interrupts`.
  #
  # GuC off. It was added while this was misread as a GuC fault: the GuC
  # errors under nixos-hardware's i915.enable_guc=3 were the same missing
  # interrupt. It stays until a boot without it shows no timeouts. i915 takes
  # the last value of a repeated parameter, so mkAfter puts it after
  # nixos-hardware's. i915.enable_psr=0 was here for the same reason and was
  # removed on 2026-11-03, after two boots without it showed 0 timeouts.
  boot.kernelParams = lib.mkAfter [
    "intremap=off"
    "i915.enable_guc=0"
    "button.lid_init_state=open" # see the lid comment below
  ];

  # Errors (level 3) stay off the screen. Every resume from sleep prints six
  # "ACPI Error ... \_WAK" lines: the Razer firmware's wake method reads an RTC
  # region that Linux has no handler for. They are harmless, but they showed
  # on the text console behind the lock screen. They are still in the journal.
  boot.consoleLogLevel = 3;

  # The lid reads "closed" while it is open. On 2026-11-03 the firmware's _LID
  # said closed from boot, logind's LidClosed was true with the lid up, and
  # logind suspended every 30 s (28 times in one boot): luna locked, dropped
  # Wi-Fi and woke 2 s later, again and again. The \_WAK errors above are the
  # likely cause, as the wake method aborts before it updates the lid. With
  # lid_init_state=open the button driver reports open at boot and at every
  # resume and trusts _LID only on a lid event (kernel docs, acpi/lid.rst).
  # Check with `cat /proc/acpi/button/lid/*/state` with the lid up. The
  # parameter is in the boot.kernelParams list above.

  # systemd in the initrd asks for the LUKS passphrase (and can take a TPM2
  # or FIDO2 key later with systemd-cryptenroll).
  boot.initrd.systemd.enable = true;

  # Build aarch64-linux here, under QEMU, so alastor never compiles its own
  # closure. Until 2026-12-03 deploy.nodes.alastor set remoteBuild = true, and
  # on 2026-11-29 a phial version bump therefore put a large Go build on
  # alastor's 2 Ampere
  # cores while it was already in swap: it stopped answering anything for
  # about 40 minutes and took Authentik and the n8n proxy down with it.
  #
  # remus is the fast path for this (nix.linux-builder there runs aarch64-linux
  # natively on Apple silicon), but it is not always to hand. Emulation is slow
  # and that is fine: the point is that the slowness lands on a laptop with 8
  # cores and 15 GB instead of on the box serving production.
  #
  # This builds the native aarch64-linux derivation, not a cross one. A
  # pkgsCross build would produce a different store path and alastor's closure
  # would not match it, so it would rebuild anyway.
  #
  # Usage, before `deploy .#alastor`:
  #   nix build .#nixosConfigurations.alastor.pkgs.phial
  #   nix copy --to ssh-ng://alastor --no-check-sigs ./result
  boot.binfmt.emulatedSystems = [ "aarch64-linux" ];

  # Laptop hardware.
  hardware.enableRedistributableFirmware = true;
  services.fwupd.enable = true;
  services.thermald.enable = true;
  # One power daemon. Plasma and the waybar module both talk to
  # power-profiles-daemon, and nixos-hardware's laptop profile turns TLP on
  # only when this is off.
  services.power-profiles-daemon.enable = true;
  services.upower.enable = true;

  # AirPods: DO NOT claim Apple's vendor ID 004C in the adapter's SDP DeviceID
  # record. It makes pairing impossible.
  #
  # This line was here from 2026-11-25 to 2026-11-29 as
  # hardware.bluetooth.settings.General.DeviceID = "bluetooth:004C:0000:0000",
  # on upstream's advice: librepods documents it for the hearing aid features
  # and reports AirPods dropping the link without it. The cost was never
  # measured, and it is total. The AirPods never connected once while it was
  # set, and the bond was gone from bluetoothd entirely.
  #
  # Measured on 2026-11-29, one pair attempt every 6 s at -57 dBm:
  #   bluetoothd pid 905, DeviceID set:   7 attempts, 7 failures
  #   bluetoothd pid 472379, line removed: paired on the 1st attempt
  # Nothing else changed between the two: same adapter, same agent, same
  # setup-mode window. Every failure was org.bluez.Error.AuthenticationFailed
  # after reaching "Connected: yes", and bt-agent logged no request at all, so
  # it failed at the link key and not at agent authorization.
  #
  # The reading: if luna claims to be Apple hardware, the AirPods expect
  # Apple's proprietary pairing flow and refuse standard Just Works SSP.
  # Upstream's note that AirPods "cache this info" and need a re-pair fits a
  # record that is read at pairing time.
  #
  # The trade-off, decided 2026-11-29: the hearing aid features are not worth
  # a device that cannot pair. Battery and the listening modes are verified
  # working without it (see the librepods comment below), which is what
  # upstream predicts. If you ever restore it, expect to re-pair in setup mode
  # with it off FIRST, and expect the new bond to break when you turn it on.

  # Razer keyboard lighting and fan/power modes (openrazer-daemon). Polychromatic
  # is the GUI for it.
  hardware.openrazer = {
    enable = true;
    users = [ "jsp" ];
  };

  # keyd remaps the built-in keyboard (USB 1532:0252) below the compositor, so
  # it works in Hyprland, Plasma, SDDM and the text console.
  #
  # Caps Lock held is Hyper (Ctrl+Alt+Super+Shift), as Hyperkey.app makes it
  # on the Macs; a tap alone does nothing, also as there.
  #
  # The top row is swapped: the keys do what their icons show, and Fn gives
  # F1-F12. The firmware does the Fn layer and sends the media codes itself
  # (read from /dev/input on 2026-11-03: Fn+F2/F3 = volumedown/up, Fn+F8/F9 =
  # brightnessdown/up), so keyd swaps each pair of codes. F1 and F5-F7 follow
  # the keycap icons; their Fn codes were not read yet. F4 (display mode) and
  # F10-F11 stay F-keys. F12 is swapped: the cap gives PrtSc.
  services.keyd = {
    enable = true;
    keyboards.razer = {
      ids = [ "1532:0252" ];
      settings = {
        main = {
          capslock = "layer(hyper)";

          f1 = "mute";
          f2 = "volumedown";
          f3 = "volumeup";
          f5 = "previoussong";
          f6 = "playpause";
          f7 = "nextsong";
          f8 = "brightnessdown";
          f9 = "brightnessup";

          # F12 carries the PrtSc legend. Read on 2026-11-24 with Hyprland
          # keycode probes: bare F12 sends KEY_F12, Fn+F12 sends KEY_SYSRQ.
          f12 = "sysrq";

          mute = "f1";
          volumedown = "f2";
          volumeup = "f3";
          previoussong = "f5";
          playpause = "f6";
          nextsong = "f7";
          brightnessdown = "f8";
          brightnessup = "f9";
          sysrq = "f12";
        };
        # A layer named with modifiers holds those modifiers while active.
        "hyper:C-A-M-S" = { };
      };
    };
  };

  # Lid: suspend on battery and on power, ignore it when docked to a display.
  services.logind.settings.Login = {
    HandleLidSwitch = "suspend";
    HandleLidSwitchExternalPower = "suspend";
    HandleLidSwitchDocked = "ignore";
  };

  castle.desktop.enable = true;

  # The first screen after boot is hyprlock, the same lock screen as after a
  # lock, not the SDDM login. SDDM logs jsp in, and Hyprland locks at once
  # (exec-once below). The disk already needs the TPM2 PIN to boot, so the
  # password is still needed twice: PIN at boot, password at the lock screen.
  # Logging out goes to SDDM, which still offers the Plasma session. To go
  # back to the SDDM login after boot, remove this and the exec-once line.
  services.displayManager.autoLogin = {
    enable = true;
    user = "jsp";
  };

  # The Secret Service is gnome-keyring, not kwallet.
  #
  # kwallet cannot work on this host, for two reasons that no setting fixes:
  # sddm autologin above authenticates with pam_permit, so PAM never learns
  # the password that pam_kwallet needs, and kwalletd6 is a Qt GUI client of
  # the compositor, so it dies with Hyprland ("The Wayland connection broke",
  # 2026-11-27 20:54) and comes back locked. Every client then sees the
  # first-use wizard instead of a secret ("Using kwallet without parent
  # window!", ksecretd, at every login).
  #
  # gnome-keyring has neither problem: gnome-keyring-daemon is D-Bus
  # activated with no Wayland connection, and the unlock below gives it the
  # password instead of PAM.
  #
  # kwallet stays installed, because services.desktopManager.plasma6 lists it
  # in requiredPackages. It is unused: this host has no org.freedesktop.secrets
  # activation file at all until gnome-keyring adds one, and the portal
  # preference below takes the other route away from it.
  services.gnome.gnome-keyring.enable = true;

  # Chrome 156 asks the Secret portal for its Safe Storage key, not libsecret,
  # so --password-store= never reaches that path. The portal picked kwallet,
  # because kwallet.portal was the only implementation of
  # org.freedesktop.impl.portal.Secret installed and the Hyprland config below
  # stated no preference. ksecretd (the kwallet portal binary) was what the
  # wizard came from. Name gnome-keyring, which ships gnome-keyring.portal.
  xdg.portal.config.hyprland."org.freedesktop.impl.portal.Secret" = [ "gnome-keyring" ];

  # gnome-keyring pulls in gcr, whose gcr-ssh-agent.socket is
  # WantedBy=sockets.target and whose ExecStartPost runs `systemctl --user
  # set-environment SSH_AUTH_SOCK=%t/gcr/ssh`. That points every client in the
  # session at an agent holding no keys. 1Password serves the agent here. ssh
  # itself is safe, because jsp.ssh.hosts sets IdentityAgent to
  # ~/.1password/agent.sock, but anything reading SSH_AUTH_SOCK is not.
  systemd.user.sockets.gcr-ssh-agent.enable = false;
  systemd.user.services.gcr-ssh-agent.enable = false;

  # hyprlock unlocks the keyring. It is the first screen after boot and the
  # screen after every lock, and it checks the password through PAM already
  # (modules/system/desktop sets security.pam.services.hyprlock). This adds
  # pam_gnome_keyring to that stack, so the password jsp types there also
  # unlocks the keyring. The login password and the keyring password are
  # therefore the same password, and `passwd` keeps them that way: the module
  # also lands in the password stack with use_authtok.
  #
  # Autologin is why this is the only place it can happen: sddm-autologin
  # authenticates with pam_permit, so the SDDM stack never sees a password.
  security.pam.services.hyprlock.enableGnomeKeyring = true;

  # The daemon has to be running before hyprlock's PAM stack asks it to
  # unlock. The auth phase of pam_gnome_keyring talks to the control socket in
  # $XDG_RUNTIME_DIR/keyring and does nothing if no daemon holds it, and the
  # session phase, which is the one with auto_start, may not run at all: a
  # screen locker authenticates without opening a PAM session. The D-Bus
  # activation file is not enough either, because nothing asks for a secret
  # that early.
  #
  # No password here. This unit only starts the daemon; PAM supplies the
  # password. Only the secrets component: pkcs11 and ssh stay off, because
  # 1Password serves the SSH agent here and two agents would race for it.
  systemd.user.services.gnome-keyring = {
    description = "gnome-keyring secrets daemon, for hyprlock to unlock";
    partOf = [ "graphical-session.target" ];
    wantedBy = [ "graphical-session.target" ];
    serviceConfig = {
      Type = "forking";
      ExecStart = "${config.security.wrapperDir}/gnome-keyring-daemon --daemonize --components=secrets";
    };
  };

  # Desktop config for jsp that only luna gets. The shared ../../home is
  # imported by flake.nix for every NixOS host; this adds to it.
  home-manager.users.jsp = {
    imports = [
      ../../modules/home/desktop
      ../../modules/home/quickshell
    ];
    jsp.desktop.enable = true;
    # The panel is 1920x1080 (eDP-1 modes, read 2026-11-03) on 13.3 inches.
    jsp.desktop.monitorScale = "1.25";
    # Next event from Google Calendar, beside the clock. Needs `gcalcli-init`
    # run once on this machine: see modules/home/desktop/calendar.nix.
    jsp.desktop.calendar = "gcalcli";
    # Day-one shell: waybar. Quickshell is installed beside it with its own
    # bar, started by hand (`qs`) until it replaces waybar.
    jsp.quickshell.enable = true;

    # Lock at login; see the autoLogin comment above. 1Password starts in the
    # tray, because its SSH agent answers only while the app runs: after a
    # reboot, git pull failed with "Connection refused" on the agent socket
    # until the app was opened by hand (2026-11-03).
    wayland.windowManager.hyprland.settings.exec-once = [
      "pidof hyprlock || hyprlock"
      "1password --silent"
    ];

    # Internal speakers. luna is a Razer Blade Stealth 13 with a Realtek
    # ALC298 behind Intel SOF. The kernel loads the generic topology
    # sof-hda-generic-2ch.tplg, which applies no processing, while Windows
    # runs Realtek's Smart Amp DSP in front of the same two small drivers.
    # The signal path itself is clean (48 kHz, correct pin, zero xruns
    # measured): the sound is thin because nothing shapes it. EasyEffects
    # rebuilds that chain in PipeWire. Tuned by ear on 2026-11-25.
    #
    # The order matters more than the numbers:
    #
    #   bass_enhancer -> filter -> equalizer -> multiband -> stereo -> limiter
    #
    # The enhancer runs FIRST, on the full-range signal, and makes harmonics
    # of the sub-140 Hz content. The high-pass then removes those
    # fundamentals, which the drivers cannot move anyway, and the harmonics
    # survive to imply the bass. Putting the high-pass first (the obvious
    # order) deletes the material the enhancer needs and gives no bass at all.
    #
    # Settings and the symptom each one answers:
    #   bass_enhancer  5 dB, scope 140 Hz   perceived bass, no excursion
    #   high-pass      140 Hz, 24 dB/oct    "clipping on the drop". 140 is the
    #                                       floor: below it the drop breaks up
    #   equalizer      +1.5@180 0@450       "recessed". A scooped curve (bass
    #                  +2@1200 -2@3000      and treble up, mids down) always
    #                  +1@6500 +0.5@11k     reads as hollow. Mids sit forward.
    #                                       3 kHz is the harshness peak: -2 is
    #                                       enough, -5 guts vocal presence
    #   multiband      b0 -30 dB 6:1 20 ms  holds the drop. An 80 ms attack
    #                                       lets the whole transient through
    #   stereo_tools   base 0 (off)         widening hollowed the centre and
    #                                       sounded like added reverb
    #   limiter        -3 dB, ALR on        ALR smooths gain reduction; without
    #                                       it heavy limiting sounds choppy
    #
    # Gain staging is the thing to not break: keep per-band moves within about
    # 5 dB and do not stack makeup, output gain and limiter drive. Stacking
    # roughly 12 dB into the limiter made it pump so hard it sounded like the
    # audio was cutting out.
    #
    # Three EasyEffects 8 traps, all of which cost real time here:
    #   1. A multiband_compressor block must define all 8 bands and an
    #      equalizer must define a band per num-bands (we write all 32).
    #      Both loaders use .at(), so a missing band throws, the loader
    #      returns early, and the rest of the chain silently keeps old values.
    #   2. The db under ~/.config/easyeffects/db only flushes reliably when
    #      the service STOPS. Reading it while running shows stale values, so
    #      verify with `systemctl --user stop easyeffects` first.
    #   3. The unit starts with --load-preset laptop-speakers, and that wins
    #      over anything loaded later with `easyeffects -l`. To retune, edit
    #      easyeffects/laptop-speakers.json and restart the service.
    #
    # The deployed presets are store symlinks, so the GUI cannot save over
    # them: tune in the GUI, save under a new name, then copy the values back
    # into easyeffects/laptop-speakers.json.
    services.easyeffects = {
      enable = true;
      preset = "laptop-speakers";
      extraPresets = {
        laptop-speakers = builtins.fromJSON (builtins.readFile ./easyeffects/laptop-speakers.json);
        # Same chain, voiced for film and TV instead of music: less bass
        # enhancement, +3 dB at 1.2 kHz for dialogue, and real compression on
        # the two speech bands (4:1 from -28 dB, +3 dB makeup) so quiet
        # dialogue comes up without the effects taking the roof off. Switch
        # to it in the GUI, or by pointing the service at it and restarting.
        laptop-speakers-video = builtins.fromJSON (
          builtins.readFile ./easyeffects/laptop-speakers-video.json
        );
        flat = builtins.fromJSON (builtins.readFile ./easyeffects/flat.json);
      };
    };

    # EasyEffects captures every output stream, so without this the speaker
    # EQ would also apply to headphones and AirPods. The file binds the
    # preset to the speaker route alone; its name is
    # "<sink node name>:<route description>.json", which is the key
    # EasyEffects looks up on a device or route change.
    #
    # Everything else needs the fallback, which is GUI state in
    # ~/.config/easyeffects/db/easyeffectsrc (EasyEffects rewrites that file,
    # so Nix cannot own it). Under [Window]:
    #   outputAutoloadingUsesFallback=true
    #   outputAutoloadingFallbackPreset=flat
    xdg.dataFile."easyeffects/autoload/output/alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink:Speaker.json".text =
      builtins.toJSON {
        device = "alsa_output.pci-0000_00_1f.3-platform-skl_hda_dsp_generic.HiFi__Speaker__sink";
        "device-description" = "Ice Lake-LP Smart Sound Technology Audio Controller Speaker";
        "device-profile" = "Speaker";
        "preset-name" = "laptop-speakers";
      };

    # AirPods: battery, listening mode and ear detection, which the BlueZ
    # A2DP profile alone does not expose. librepods speaks Apple's AAP
    # protocol over the existing Bluetooth link, so the AirPods still pair
    # and play as a normal headset.
    #
    # The tap gestures need an AVRCP player on our side, or the AirPods have
    # nothing to send play and pause to. Do not add mpris-proxy as well: with
    # WirePlumber the two fight and media control stops working.
    #
    # Do NOT set the adapter's DeviceID to Apple's vendor ID to go with this.
    # It stops the AirPods pairing at all; the measurements are above, at
    # hardware.bluetooth.settings.General.DeviceID.
    #
    # Verified working on 2026-11-29 with the DeviceID line removed:
    #   librepods-ctl noise:transparency   audible, confirmed by ear
    #   battery                            "Left: 79%, Right: 0%, Case: 0%"
    #   A2DP sink                          bluez_output.34_0E_22_01_B4_0E.1, AAC
    #
    # librepods-ctl only does the four noise:* commands. There is no battery
    # or status subcommand, so battery, ear detection and the mode display are
    # tray-only, and the battery line above was read from the journal. Do not
    # plan a waybar battery module around librepods-ctl.
    xdg.configFile."wireplumber/wireplumber.conf.d/51-bluez-avrcp.conf".text = ''
      monitor.bluez.properties = {
        bluez5.dummy-avrcp-player = true
      }
    '';

    # librepods segfaults, so it needs a supervisor rather than an exec-once.
    # Two SIGSEGV coredumps on 2026-11-29 (pids 474502 and 481050), both while
    # the AirPods were going out of range or back in the case, and both with an
    # empty stdout log. The cause is not pinned down. Both core files are now
    # gone: the drkonqi coredump flood later the same day evicted every dump
    # older than 20:20, so `coredumpctl list` still shows the two entries but
    # reports COREFILE missing. Only the journal metadata is left. Without
    # Restart the tray app is simply gone after the first disconnect of the day,
    # which is how this looked like "librepods does not work" to begin with.
    #
    # It is a tray app, so it needs the tray up first: graphical-session, not
    # bluetooth. It handles the AirPods coming and going by itself.
    systemd.user.services.librepods = {
      Unit = {
        Description = "LibrePods: AirPods battery, listening modes and ear detection";
        After = [ "graphical-session.target" ];
        PartOf = [ "graphical-session.target" ];
        # RestartSec below silently disabled systemd's default limiter and made
        # the loop unbounded: 5 restarts at 5 s apart take 25 s, which never
        # fits the default 10 s StartLimitIntervalSec, so the burst of 5 could
        # not be reached and the unit retried forever. On 2026-11-29 it did
        # exactly that for hours against a stale WAYLAND_DISPLAY, and each abort
        # fed the drkonqi coredump amplifier (see ../../modules/system/desktop).
        # Widen the window past 5 * RestartSec so the limiter can actually trip.
        StartLimitIntervalSec = 300;
        StartLimitBurst = 5;
      };
      Service = {
        Type = "simple";
        ExecStart = "${pkgs.librepods}/bin/librepods";
        Restart = "always";
        # 5 s, not the default 100 ms: a crash loop against absent AirPods
        # should idle, not spin.
        RestartSec = 5;
      };
      Install.WantedBy = [ "graphical-session.target" ];
    };

    home.packages = with pkgs; [
      # No --password-store=basic here. It was added on 2026-11-27 to keep
      # Chrome's Safe Storage key out of kwallet, and it did nothing: Chrome
      # 156 asks the Secret portal for that key, which the flag does not
      # cover, and the portal answered with kwallet. The fix is the Secret
      # Service above, which this now uses through the portal.
      google-chrome
      obsidian
      spotify
      vscode
      whatsapp-electron
      discord
      slack
      signal-desktop
      claude-code
      wireshark
      librepods
      ngrok # HTTPS tunnel for the wespta till on the Stripe reader
      stripe-cli # stripe listen, for the wespta till webhooks
    ];
  };

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  nixpkgs.config.allowUnfree = true;

  # nh reads this. Same repo the Macs build from; a local checkout, because
  # luna is a workstation and the work happens on it.
  programs.nh.flake = "/home/jsp/dev/dots";

  users.users.jsp = {
    isNormalUser = true;
    description = "Jasper Mayone"; # display name; matches lovegood
    extraGroups = [
      "networkmanager"
      "wheel"
      "video"
    ];
    shell = pkgs.zsh;
    openssh.authorizedKeys.keys = import ../jsp-authorized-keys.nix;
  };
  programs.zsh.enable = true;

  # A laptop that leaves the house: keep the sudo password, unlike the servers.
  security.sudo.wheelNeedsPassword = true;

  services.openssh = {
    enable = true;
    # Reachable over the tailnet only.
    openFirewall = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
    };
  };
  networking.firewall.trustedInterfaces = [ "tailscale0" ];

  services.tailscale = {
    enable = true;
    useRoutingFeatures = "client";
    # Accept the lab subnet route, so the split DNS below is reachable away
    # from the LANs that already carry VLAN 20. resolved sends
    # hogwarts.internal to 10.100.20.10 and .11, and without this route luna
    # can only reach those from the home or dorm LAN.
    #
    # --accept-routes takes EVERY approved route, not only this one, and an
    # approved route stays approved after its node dies. That is what broke
    # remus on 2026-08-23: it accepted 10.100.20.0/24 from dobby, which was
    # offline, so lab traffic died in the tunnel while the same address
    # answered in about 5 ms over the LAN.
    #
    # Checked 2026-11-25 with `tailscale status --json`: exactly one peer
    # advertises a non-tailnet prefix, ollivander with 10.100.20.0/24, and it
    # is online. dobby is no longer in the tailnet. No peer offers 0.0.0.0/0
    # or ::/0. Re-run that check before a new prefix is approved on the
    # tailnet, because this flag will take it without asking.
    #
    # Note the side effect on the dorm LAN: lab traffic now goes through
    # ollivander on the tailnet instead of Site Magic. remus already behaves
    # this way. Escape hatch: `tailscale set --accept-routes=false`.
    extraSetFlags = [ "--accept-routes" ];
  };

  # ---------------------------------------------------------------------------
  # hogwarts.internal: split DNS and short names
  # ---------------------------------------------------------------------------
  # systemd-resolved sends hogwarts.internal to the forest DCs and appends the
  # suffix to short names. That is the NixOS counterpart of the
  # /etc/resolver/hogwarts.internal file nix-darwin writes on remus
  # (nix/hosts/remus/default.nix), which macOS reads and NixOS has no
  # equivalent for.
  #
  # Before this, luna resolved *.hogwarts.internal by chance alone. The tailnet
  # pushes no resolver and carries split DNS for ts.net only (checked
  # 2026-11-24 with `tailscale dns status`), so queries fell through to the
  # DHCP resolvers 10.100.55.53 and .54, which forward the forest zones. That
  # works on the home LAN and nowhere else. Short names never worked at all:
  # Tailscale owned /etc/resolv.conf and left one search domain,
  # wildebeest-stargazer.ts.net, so `portkey` never became
  # portkey.hogwarts.internal, and a bare `prongs` answered with the tailnet
  # address instead of the VLAN address. NetworkManager now feeds resolved
  # instead of writing resolv.conf, so Tailscale cannot clobber the suffix.
  #
  # This is resolved's GLOBAL scope on purpose, and the choice is load-bearing.
  # Three arrangements were measured on 2026-11-24:
  #
  #   1. The suffix on a per-forest dummy link: FQDNs resolve, short names do
  #      not. A single-label name is only expanded with search domains from
  #      links in the default route set, and NetworkManager marks a dummy link
  #      `default route setting: no`. It will not promote one, even with
  #      ipv4.never-default=no.
  #   2. The suffix on the wifi connection: short names work, but
  #      NetworkManager allows ONE link to own a domain, so it then withdraws
  #      the dummy link's servers and domain outright. Both behaviours cannot
  #      coexist under NetworkManager.
  #   3. Global Domains= with global DNS= (this block): both work.
  #
  # Domains= alone does nothing: a global search domain is inert without
  # global DNS= servers to attach it to. ResolveUnicastSingleLabel does not
  # help either, and is not needed here.
  #
  # Because Domains= holds a routing domain and not `~.`, the global scope
  # answers for hogwarts.internal only. Public and tailnet names keep their
  # own paths; both were checked to still resolve over wlo1 and tailscale0.
  #
  # The cost of the global scope is that it holds ONE server list, so it fits
  # one forest. singlefeather.internal and patchwork.internal get no split DNS
  # here. They resolve on the home LAN through the DHCP resolvers, as before.
  # To give them their own DCs, add a NetworkManager dummy link per forest
  # carrying `~<forest>.internal` with that forest's DCs: a route-only domain
  # no other link claims does survive, and those forests need no short names.
  #
  # The forest answers only while luna can route to VLAN 20. The
  # --accept-routes flag on services.tailscale above provides that route from
  # ollivander, so this works away from the home and dorm LANs too. Read the
  # warning there before approving a new prefix on the tailnet. Without that
  # route, only a LAN that already carries VLAN 20 can reach these servers.
  #
  # Also do NOT add hogwarts.internal as a tailnet search domain. It outranks
  # /etc/resolver/hogwarts.internal on remus and was the other half of the
  # 2026-08-23 failure described on services.tailscale above. A tailnet split-DNS ROUTE is fine; a tailnet search domain
  # is not. The suffix here is local to luna.
  services.resolved = {
    enable = true;
    settings.Resolve = {
      # The hogwarts DCs, PDC emulator first, as in the Ansible group_vars
      # (ad_dcs): prongs then padfoot.
      # 10.100.20.10/.11 before the renumber (2026-12-16).
      DNS = [
        "10.20.3.10"
        "10.20.3.11"
      ];
      # A plain domain both routes queries to DNS= and acts as a search
      # suffix, which is what makes `ssh portkey` work.
      Domains = [ "hogwarts.internal" ];
      # No public fallback. resolved ships 1.1.1.1 and friends as FallbackDNS
      # and was seen using them on 2026-11-24. A lab laptop should fail a
      # lookup rather than send lab names to a public resolver; remus runs a
      # DNS leak monitor for the same reason.
      FallbackDNS = [ ];
      # DNSSEC stays off, the default here. The forest zone is unsigned and
      # has no delegation from the public root, so validation has nothing to
      # check it against.
      DNSSEC = false;
    };
  };
  networking.networkmanager.dns = "systemd-resolved";

  # 1Password: the SSH agent and the CLI, same as on the Macs.
  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ "jsp" ];
  };

  # GitHub through the 1Password agent, not the read-only nh deploy key. The
  # nh module (../../modules/system/nh.nix) pins github.com for jsp to
  # ~/.ssh/infra_deploy with IdentitiesOnly, which keeps the agent's keys out:
  # luna has no such key, so every fetch and push failed with "Permission
  # denied (publickey)" (2026-11-03). luna is a workstation that pushes, so it
  # uses jsp's own key. That block is the only ssh_config extra on this host.
  programs.ssh.extraConfig = lib.mkForce "";

  environment.systemPackages = with pkgs; [
    git
    vim
    curl
    pciutils # lspci, for the PRIME bus IDs
    usbutils
    # adb for the Stripe Reader S710 DevKit, which runs the WES PTA till in a
    # WebView app (wespta/docs/reader-app.md). systemd 258 handles the uaccess
    # rules, so a logged-in user needs no adbusers group: programs.adb was
    # removed in 26.05 for that reason.
    android-tools
    polychromatic
    # Claude Code's Bash sandbox (sandbox.enabled in configs/claude/settings.json,
    # 2026-12-11) needs bwrap and socat on PATH. Without them it runs every
    # command unsandboxed and shows no error.
    bubblewrap
    socat
    inputs.agenix.packages.${pkgs.stdenv.hostPlatform.system}.default
  ];

  programs.firefox.enable = true;

  # agenix decrypts bore-token and atuin-key with the host key (recipient
  # `luna` in secrets/secrets.nix, added 2026-11-03), and wifi-luna, oci-key
  # and espanso-secrets with the PQ key below (luna-pq, since 2026-12-10).
  # Without the PQ key luna has no Wi-Fi. NixOS fills /run/agenix during activation, before any
  # login, so these stay symlinks; the darwin hosts need symlink = false only
  # because macOS clears /run at boot.
  # Post-quantum age identity, made on first activation (see
  # ../../modules/system/age-identity). The module sets age.identityPaths: the
  # PQ key, plus the SSH ed25519 host key until every secret has post-quantum
  # recipients only (castle.ageIdentity.keepSshIdentities).
  castle.ageIdentity.enable = true;

  age.secrets.bore-token = {
    file = ../../../secrets/bore-token.age;
    path = "/home/jsp/.config/bore/token";
    owner = "jsp";
    mode = "400";
  };

  # Oracle Cloud API signing key, for the oci CLI. It stays at the agenix
  # default, /run/agenix/oci-key, which is what ~/.oci/config points at.
  #
  # It must not live inside ~/.oci: agenix would create that directory as
  # root to put the key there, and Home Manager then cannot write its own
  # config beside it. That broke a luna switch on 2026-11-29 with
  # "ln: failed to create symbolic link ./home/jsp/.oci/config.: Permission
  # denied".
  #
  # With this, rebooting alastor when it stops answering ssh is:
  #   oci compute instance action --action SOFTRESET --instance-id <ocid>
  age.secrets.oci-key = {
    file = ../../../secrets/oci-key.age;
    owner = "jsp";
    mode = "400";
  };

  # Atuin sync key. It replaces the random key atuin made on first start.
  age.secrets.atuin-key = {
    file = ../../../secrets/atuin-key.age;
    path = "/home/jsp/.local/share/atuin/key";
    owner = "jsp";
    mode = "400";
  };

  # Espanso secret matches (emails, EINs, addresses). espanso loads every
  # .yml in the match directory, so this sits next to the public match files
  # from nix/modules/home/configs.nix.
  #
  # symlink = false is required, as it is on remus. espanso resolves a match
  # file through its symlink and then checks the extension of the real path,
  # so a link to /run/agenix.d/N/espanso-secrets fails to load with "missing
  # extension in match group file" and espanso reports a config error. The
  # decrypted file has to sit at this path with the .yml name on it.
  age.secrets.espanso-secrets = {
    file = ../../../secrets/espanso-secrets.age;
    path = "/home/jsp/.config/espanso/match/secrets.yml";
    symlink = false;
    owner = "jsp";
    mode = "400";
  };

  system.stateVersion = "26.05";
}
