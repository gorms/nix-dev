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
  betterspice = pkgs.appimageTools.wrapType2 {
    pname = "betterspice";
    version = "1.1.0";
    src = pkgs.fetchurl {
      url = "https://github.com/arwidcool/BetterSPICE/releases/download/betterspice-v1.1.0/BetterSPICE-1.1.0-Linux-x86_64.AppImage";
      sha256 = "7375330c0b69f5a926ceebcebf10a9f63f3f8319518a5efbde9361ee00e3de4c";
    };
    extraPkgs = p: [ p.webkitgtk_4_1 p.gtk3 p.glib-networking ];
  };
  elmerPackage = pkgs.elmerfem.overrideAttrs (old: {
    version = "26.2.1";
    src = pkgs.fetchurl {
      url = "https://github.com/ElmerCSC/elmerfem/releases/download/release-26.2.1/elmerfem-release-26.2.1.tar.gz";
      sha256 = "729809851d07b0ee8d7aff636bc21745d65b35c94d90027f39958fb759ec1d31";
    };
    buildInputs = lib.subtractLists [ pkgs.opencascade-occt pkgs.onetbb pkgs.vtkWithQt6 ] old.buildInputs ++ [
      pkgs.qt6Packages.qtdeclarative
      pkgs.qt6Packages.qtsvg
      pkgs.qt6Packages.qtwayland
    ];
    cmakeFlags = lib.subtractLists [
      (lib.cmakeBool "WITH_OCC" true)
      (lib.cmakeBool "WITH_VTK" true)
      (lib.cmakeFeature "ELMER_INSTALL_LIB_DIR" "${builtins.placeholder "out"}/lib")
    ] old.cmakeFlags;
  });
  elmer = pkgs.symlinkJoin {
    name = "elmerfem-26.2.1-wayland";
    paths = [ elmerPackage ];
    nativeBuildInputs = [ pkgs.makeWrapper ];
    postBuild = ''
      # Qt's text-input-v3 requests are newer than the Wayland proxy.
      wrapProgram "$out/bin/ElmerGUI" \
        --set-default QT_WAYLAND_TEXT_INPUT_PROTOCOL zwp_text_input_v2 \
        --prefix PATH : ${lib.makeBinPath [ elmerPackage pkgs.mpi ]}
    '';
  };
  solidcraftRelease = {
    pname = "solidcraft";
    version = "0.55.0";
    src = pkgs.fetchurl {
      url = "https://github.com/tangency-labs/solidcraft/releases/download/v0.55.0/solidcraft-0.55.0-linux-x86_64.AppImage";
      sha256 = "4cc1730380ef238b53f91cabfa125a10d3deeed9721ebdac9bb08e39682ba5d2";
    };
  };
  solidcraftImage = pkgs.appimageTools.extract solidcraftRelease;
  solidcraft = pkgs.stdenv.mkDerivation {
    inherit (solidcraftRelease) pname version;
    dontUnpack = true;
    dontStrip = true;
    nativeBuildInputs = [ pkgs.autoPatchelfHook pkgs.makeWrapper ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib ];
    installPhase = ''
      runHook preInstall
      install -Dm755 ${solidcraftImage}/usr/bin/solidcraft "$out/bin/solidcraft"
      install -Dm755 ${solidcraftImage}/usr/bin/solidcraft-cli "$out/bin/solidcraft-cli"
      wrapProgram "$out/bin/solidcraft" \
        --prefix LD_LIBRARY_PATH : ${lib.makeLibraryPath (with pkgs; [
          libGL libxkbcommon vulkan-loader wayland
        ])} \
        --prefix PATH : ${lib.makeBinPath [ pkgs.xdg-utils ]}
      runHook postInstall
    '';
  };
  launchApp = pkgs.writeShellScript "nix-dev-launch-app" ''
    IFS= read -r -n 32 -t 5 app || exit 1
    case "$app" in
      betterspice) app=${betterspice}/bin/betterspice ;;
      elmergui) app=${elmer}/bin/ElmerGUI ;;
      foot) app=${lib.getExe pkgs.foot} ;;
      solidcraft) app=${solidcraft}/bin/solidcraft ;;
      *) printf 'Unknown guest app\n'; exit 1 ;;
    esac
    if ${lib.getExe' pkgs.util-linux "mountpoint"} -q /work; then
      cd /work
    fi
    printf 'OK\n'
    exec "$app" </dev/null >&2
  '';
  cliApps = {
    ElmerGrid = lib.getExe' elmer "ElmerGrid";
    ElmerSolver = lib.getExe' elmer "ElmerSolver";
    sha256sum = lib.getExe' pkgs.coreutils "sha256sum";
    solidcraft-cli = lib.getExe' solidcraft "solidcraft-cli";
  };
  cliRegistry = pkgs.writeText "nix-dev-cli.json" (builtins.toJSON cliApps);
in
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];

  boot.loader.grub.device = "/dev/vda";
  boot.loader.timeout = 0;
  boot.kernelParams = [ "console=ttyS0,115200" ];
  boot.kernelModules = [ "virtio_gpu" "virtiofs" "vmw_vsock_virtio_transport" ];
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
    betterspice
    elmer
    foot
    mesa-demos
    solidcraft
    vulkan-tools
    wayland-utils
  ];
  environment.sessionVariables.WAYLAND_DISPLAY = waylandSocket;

  # The headless console mode has no render node, so it doesn't start this app.
  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNEL=="renderD*", TAG+="systemd", ENV{SYSTEMD_WANTS}+="nix-dev-window.service"
  '';
  systemd.mounts = [ {
    what = "nix-dev-work";
    where = "/work";
    type = "virtiofs";
    options = "nodev,nosuid";
    wantedBy = [ "multi-user.target" ];
    unitConfig.ConditionKernelCommandLine = "nixdev.share=1";
  } ];
  systemd.sockets.nix-dev-wayland = {
    wantedBy = [ "sockets.target" ];
    unitConfig.ConditionKernelCommandLine = "nixdev.wayland=1";
    socketConfig = {
      ListenStream = waylandSocket;
      SocketUser = "dev";
      SocketMode = "0600";
    };
  };
  systemd.sockets.nix-dev-launch = {
    wantedBy = [ "sockets.target" ];
    unitConfig.ConditionKernelCommandLine = "nixdev.launch=1";
    socketConfig = {
      ListenStream = "vsock::31317";
      Accept = true;
    };
  };
  systemd.sockets.nix-dev-cli = {
    wantedBy = [ "sockets.target" ];
    unitConfig.ConditionKernelCommandLine = "nixdev.launch=1";
    socketConfig = {
      ListenStream = "vsock::31318";
      Accept = true;
    };
  };
  systemd.services."nix-dev-cli@" = {
    description = "Stream a registered development CLI";
    after = [ "work.mount" ];
    serviceConfig = {
      User = "dev";
      WorkingDirectory = "/home/dev";
      StandardInput = "socket";
      StandardOutput = "null";
      StandardError = "journal";
      ExecStart = "${lib.getExe pkgs.python3} ${./cli_rpc.py} ${cliRegistry}";
    };
  };
  systemd.services."nix-dev-launch@" = {
    description = "Start a requested development app";
    requires = [ "nix-dev-wayland.socket" ];
    after = [ "nix-dev-wayland.socket" "systemd-user-sessions.service" "work.mount" ];
    environment = {
      WAYLAND_DISPLAY = waylandSocket;
      XDG_SESSION_TYPE = "wayland";
      GDK_BACKEND = "wayland";
      WEBKIT_DISABLE_DMABUF_RENDERER = "1";
    };
    serviceConfig = {
      User = "dev";
      PAMName = "login";
      WorkingDirectory = "/home/dev";
      StandardInput = "socket";
      StandardOutput = "socket";
      StandardError = "journal";
      ExecStart = launchApp;
    };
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
    unitConfig.ConditionKernelCommandLine = "!nixdev.apps-only=1";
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
    format = "qcow2-compressed";
    diskSize = 8192;
    partitionTableType = "legacy";
  };
}
