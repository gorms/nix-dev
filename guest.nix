{ config, lib, modulesPath, pkgs, proxySource, ... }:

let
  proxy = pkgs.rustPlatform.buildRustPackage {
    pname = "wl-cross-domain-proxy";
    version = "0.1.0-unstable-2026-01-29";
    src = proxySource;
    cargoLock.lockFile = "${proxySource}/Cargo.lock";
    meta.mainProgram = "wl-cross-domain-proxy";
  };
  waylandSocket = "/run/nix-dev-wayland/wayland-0";
in
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  boot.loader.grub.device = "/dev/vda";
  boot.loader.timeout = 0;
  boot.kernelParams = [ "console=ttyS0,115200" ];
  boot.kernelModules = [ "virtio_gpu" ];
  boot.initrd.availableKernelModules = [ "virtio_pci" "virtio_blk" ];

  fileSystems."/" = {
    device = "/dev/disk/by-label/nixos";
    fsType = "ext4";
  };

  hardware.graphics.enable = true;
  fonts.fontconfig.enable = true;
  fonts.packages = [ pkgs.dejavu_fonts ];

  networking.hostName = "nix-dev";
  users.users.dev = {
    isNormalUser = true;
    extraGroups = [ "video" "render" "wheel" ];
  };
  services.getty.autologinUser = "dev";
  security.sudo.wheelNeedsPassword = false;

  environment.systemPackages = with pkgs; [
    foot
    mesa-demos
    vulkan-tools
    wayland-utils
  ];
  environment.sessionVariables.WAYLAND_DISPLAY = waylandSocket;

  # The headless console mode has no render node, so it doesn't start this app.
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="renderD*", TAG+="systemd", ENV{SYSTEMD_WANTS}+="nix-dev-window.service"
  '';
  systemd.sockets.nix-dev-wayland.socketConfig = {
    ListenStream = waylandSocket;
    SocketUser = "dev";
    SocketMode = "0600";
  };
  systemd.services.nix-dev-wayland = {
    description = "Forward Wayland connections over virtio-gpu";
    serviceConfig = {
      User = "dev";
      ExecStart = "${lib.getExe proxy} --listen-fd";
    };
  };
  systemd.services.nix-dev-window = {
    description = "Forward the guest terminal to the host Wayland compositor";
    requires = [ "nix-dev-wayland.socket" ];
    after = [ "nix-dev-wayland.socket" "systemd-user-sessions.service" ];
    environment.WAYLAND_DISPLAY = waylandSocket;
    serviceConfig = {
      User = "dev";
      PAMName = "login";
      WorkingDirectory = "/home/dev";
      ExecStart = "${lib.getExe pkgs.foot} --title='Nix dev VM'";
    };
  };

  system.stateVersion = "26.11";
  system.build.devDisk = import (modulesPath + "/../lib/make-disk-image.nix") {
    inherit config lib pkgs;
    name = "nix-dev";
    format = "qcow2";
    diskSize = 8192;
    partitionTableType = "legacy";
  };
}
