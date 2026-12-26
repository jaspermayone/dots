# luna graphics: Intel Iris Plus (Ice Lake) drives the internal panel, and the
# GTX 1650 Ti Max-Q (Turing) is a render-offload GPU. The panel is wired to the
# iGPU and there is no MUX, so the NVIDIA card can never own it.
#
# Default boot: PRIME offload. The desktop runs on Intel, and the NVIDIA card
# sleeps until an app asks for it, with `nvidia-offload <cmd>`, Plasma's
# "Launch using Discrete Graphics Card", or PrefersNonDefaultGPU=true in a
# .desktop file (switcheroo-control, see ../../modules/system/desktop).
#
# "docked" GRUB entry: PRIME sync. NVIDIA renders everything and Intel only
# scans out, for long plugged-in sessions on an external display. The dGPU
# never sleeps in this mode, so it is a separate boot entry, not the default.
# Which GPU wires the USB-C/Thunderbolt display output on this model is not
# confirmed yet: check `cat /sys/class/drm/card*-DP-*/status` per card.
{
  config,
  lib,
  inputs,
  ...
}:

{
  imports = [
    "${inputs.hardware}/common/cpu/intel/ice-lake"
    "${inputs.hardware}/common/gpu/nvidia/prime.nix"
    "${inputs.hardware}/common/gpu/nvidia/turing"
    "${inputs.hardware}/common/pc/laptop"
    "${inputs.hardware}/common/pc/ssd"
  ];

  hardware.graphics.enable = true;

  hardware.nvidia = {
    package = config.boot.kernelPackages.nvidiaPackages.stable;
    # Turing has the GSP the open kernel module needs.
    open = true;
    modesetting.enable = true;
    # Let the dGPU power down between offloaded apps (RTD3). Turing supports
    # it; it is only valid in offload mode, so the docked entry turns it off.
    powerManagement.enable = true;
    powerManagement.finegrained = true;
    nvidiaSettings = true;

    prime = {
      # Read with `lspci -D` from the 26.05 installer on 2026-11-03:
      #   0000:00:02.0 Iris Plus Graphics G7
      #   0000:58:00.0 GeForce GTX 1650 Ti Mobile (TU117M)
      # lspci prints hex; these are decimal "PCI:bus:dev:fn", so 0x58 is 88.
      intelBusId = "PCI:0:2:0";
      nvidiaBusId = "PCI:88:0:0";
      # offload.enable and enableOffloadCmd come from nixos-hardware's
      # prime.nix above.
    };
  };

  specialisation.docked.configuration = {
    system.nixos.tags = [ "docked" ];
    hardware.nvidia = {
      prime.offload.enable = lib.mkForce false;
      prime.offload.enableOffloadCmd = lib.mkForce false;
      prime.sync.enable = lib.mkForce true;
      # Fine-grained power management requires offload mode.
      powerManagement.finegrained = lib.mkForce false;
    };
  };
}
