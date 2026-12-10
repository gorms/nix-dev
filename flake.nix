{
  description = "NixOS dev guest with virtio-gpu Wayland forwarding";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    wayland-proxy = {
      url = "git+https://codeberg.org/drakulix/wl-cross-domain-proxy.git?rev=c6ce1ca89fb4d6f4f18d3aaf88324d40d4589177";
      flake = false;
    };
  };

  outputs = { nixpkgs, wayland-proxy, ... }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      guest = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs.proxySource = wayland-proxy;
        modules = [ ./guest.nix ];
      };
      toplevel = guest.config.system.build.toplevel;
    in
    {
      nixosConfigurations.nix-dev = guest;
      packages.${system} = {
        default = guest.config.system.build.devDisk;
        guest-boot = pkgs.linkFarm "nix-dev-boot" {
          kernel = "${toplevel}/kernel";
          initrd = "${toplevel}/initrd";
          params = pkgs.writeText "nix-dev-kernel-params" ''
            init=${toplevel}/init console=ttyS0,115200
          '';
        };
        host-runtime = pkgs.linkFarm "nix-dev-host" {
          crosvm = pkgs.crosvm;
          mesa = pkgs.mesa;
          qemu = pkgs.qemu-utils;
        };
      };
    };
}
