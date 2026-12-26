# luna's hardware config. Generated with `nixos-generate-config --root /mnt
# --show-hardware-config` from the 26.05 installer on 2026-11-03, then given
# back the mount options and comments below. Regenerate it the same way if the
# disk layout changes.
#
#   nvme0n1p1  200 MiB  vfat  Windows ESP, shared, /boot/efi   92B0-36FE
#   nvme0n1p5  1 GiB    ext4  luna-boot, /boot, not encrypted   2b514293-...
#   nvme0n1p6  326 GiB  LUKS2 luna-crypt, opened as cryptluna   a7efd256-...
#                       btrfs "luna": @ / @home @nix @swap
# p2 (MSR), p3 (Windows C:) and p4 (Windows Recovery) belong to lovegood.
{
  config,
  lib,
  modulesPath,
  ...
}:

let
  btrfsOpts = [
    "compress=zstd"
    "noatime"
  ];
in
{
  imports = [ (modulesPath + "/installer/scan/not-detected.nix") ];

  # usbhid so the keyboard works at the LUKS prompt; thunderbolt for a dock.
  boot.initrd.availableKernelModules = [
    "xhci_pci"
    "thunderbolt"
    "nvme"
    "usbhid"
    "usb_storage"
    "sd_mod"
  ];
  boot.initrd.kernelModules = [ ];
  boot.kernelModules = [ "kvm-intel" ];
  boot.extraModulePackages = [ ];

  boot.initrd.luks.devices."cryptluna" = {
    device = "/dev/disk/by-uuid/a7efd256-c1d1-4c7e-8a74-b92a95009f9d";
    allowDiscards = true; # TRIM through LUKS on the SSD
    # Lets the systemd initrd unlock with the TPM once a TPM2 key slot is
    # enrolled (systemd-cryptenroll). With no TPM slot it asks for the
    # passphrase, which is in 1Password as "luna LUKS passphrase".
    crypttabExtraOpts = [ "tpm2-device=auto" ];
  };

  fileSystems."/" = {
    device = "/dev/mapper/cryptluna";
    fsType = "btrfs";
    options = [ "subvol=@" ] ++ btrfsOpts;
  };
  fileSystems."/home" = {
    device = "/dev/mapper/cryptluna";
    fsType = "btrfs";
    options = [ "subvol=@home" ] ++ btrfsOpts;
  };
  fileSystems."/nix" = {
    device = "/dev/mapper/cryptluna";
    fsType = "btrfs";
    options = [ "subvol=@nix" ] ++ btrfsOpts;
  };
  fileSystems."/swap" = {
    device = "/dev/mapper/cryptluna";
    fsType = "btrfs";
    options = [
      "subvol=@swap"
      "noatime"
    ];
  };

  # Kernels and initrds, outside LUKS so GRUB reads them with no key.
  fileSystems."/boot" = {
    device = "/dev/disk/by-uuid/2b514293-48cf-4469-86b1-15f9c79e6420";
    fsType = "ext4";
  };

  # The Windows ESP, shared. Never formatted from here.
  fileSystems."/boot/efi" = {
    device = "/dev/disk/by-uuid/92B0-36FE";
    fsType = "vfat";
    options = [
      "fmask=0077"
      "dmask=0077"
    ];
  };

  # 16 GiB, made with `btrfs filesystem mkswapfile` on its own subvolume.
  # It is inside LUKS, so swap is encrypted.
  swapDevices = [ { device = "/swap/swapfile"; } ];

  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  hardware.cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
}
