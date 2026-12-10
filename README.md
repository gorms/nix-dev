# NixOS dev VM on Arch

Run NixOS apps as individual Wayland windows on the Arch desktop. crosvm and
`wl-cross-domain-proxy` use virtio-gpu to carry Wayland messages and share
compatible buffers with the host compositor. The AMD DRM native context lets
guest Mesa render on the host Radeon without taking the GPU away from Arch.
Guest graphics traffic stays on the virtual GPU device. [crosvm][crosvm] · [Wayland proxy][proxy]

## Setup

On x86-64 Arch with an AMD GPU, use a Wayland session and run with access to
`/dev/kvm`, the GPU render node (default `/dev/dri/renderD128`), and `/dev/udmabuf`.
If `/dev/udmabuf` is missing, load the `udmabuf` kernel module. On a fresh host,
install these packages from the official Arch repositories.

```sh
sudo pacman -Syu --needed bubblewrap docker qemu-base virtiofsd
```

With Docker available and the daemon running, build the guest and run it from
your Wayland session.

```sh
./build
./vm
```

The build uses a digest-pinned Nix container and the Nixpkgs and proxy revisions
in `flake.lock`. It exports the bootable disk, the guest boot files, and the
pinned crosvm and Mesa runtime into `.vm/`. It caches build dependencies in the
Docker volume `nix-dev-store`. Arch only needs Docker during the build.

`./vm` opens a **Nix dev VM** Foot terminal on your desktop. Launch additional
Wayland apps from that terminal. You can also launch apps from the host terminal
that ran `./vm` once it shows the guest's serial prompt. Run `sudo poweroff`
inside the guest to shut down. To reopen Foot after closing the last window,
run `sudo systemctl start nix-dev-window.service` at the guest serial prompt.
On the original Arch host, **Nix dev VM** is also available in the GNOME app
launcher. Its local desktop entry runs `vm` in a terminal so the serial console
is available during startup and recovery. To add the same entry on another
GNOME host, use `kgx -- /absolute/path/to/nix-dev/vm` as its `Exec` command.

## Development workspace and app shortcuts

When you've chosen a dedicated project directory, put its absolute host path
on a single line in `~/.config/nix-dev/dev-dir`. Create the config directory
first if it doesn't exist. The persistent Wayland guest mounts that directory
read-write at `/work` each time it starts. Shut down the guest before changing
the path. Leaving the config file absent leaves `/work` unmounted. On the
original host, the configured directory is `~/dev/`.

Everything you place in the shared directory is available to guest apps,
including untracked files. Keep host keys and agent sockets outside it. Writes
to `/work` go directly to the host directory. The disposable and serial modes
omit the share.

| GNOME shortcut | Host command | Guest build |
| --- | --- | --- |
| BetterSPICE (Nix dev VM) | `./app betterspice` | [BetterSPICE 1.1.0 app-only][betterspice] |
| ElmerGUI (Nix dev VM) | `./app elmergui` | [Elmer FEM 26.2.1][elmer] with Qt 6, MPI, and OpenMP |
| SolidCraft (Nix dev VM) | `./app solidcraft` | [SolidCraft 0.55.0][solidcraft] |

The shortcuts start the persistent guest when needed and send the app name
over virtio-vsock. The app starts in `/work` when the share is mounted and
otherwise starts in the guest home directory. The guest pins the upstream
artifacts by SHA-256.

ElmerGUI uses Qt's Wayland text-input-v2 setting for compatibility with the
pinned Wayland proxy. The graphics backend uses Wayland EGL.

To shut down a VM started by an app shortcut, run `./app foot` and then
`sudo poweroff` in the guest terminal. From GNOME, a shortcut on another host
can use an absolute path to `app` followed by the app name as its `Exec`
command.

Registered command-line tools accept pipes and return their guest exit code.
For example, `printf 'input\n' | ./app run sha256sum` hashes the input inside the
guest. See [AGENTS.md](AGENTS.md) for adding GUI apps and command-line tools.

```sh
./app run ElmerGrid 1 2 /work/mesh.grd
./app run ElmerSolver /work/case.sif
./app run solidcraft-cli run - --out /work/bracket.step < ~/dev/bracket.json
```

CLI commands also start in `/work` when mounted. Use guest paths for
arguments. The original host also provides `vm-elmergrid`,
`vm-elmersolver`, and `vm-solidcraft-cli` in `~/.local/bin`.
An MCP client can start a headless SolidCraft session with
`./app run solidcraft-cli mcp --headless` as its stdio command. To connect
to a particular guest window, start `solidcraft --control 7878` in the
guest terminal and use `./app run solidcraft-cli mcp --connect 127.0.0.1:7878`
as the host command. The control port is on the guest loopback interface.
The online Workshop requires network access.

## Guest state and isolation

| Command | Behavior |
| --- | --- |
| `./vm` | Accelerated Wayland windows and a persistent disk overlay. |
| `./vm --disposable` | Accelerated Wayland windows and temporary disk changes. |
| `./vm --console --disposable` | QEMU serial console and temporary disk changes. The VM has no virtual GPU or Wayland connection. |
| `./vm --console --network` | QEMU serial console with user-mode networking and the same persistent overlay. Shut it down before opening the guest in Wayland mode. |

The default guest has no network interface or forwarded SSH agent. In Wayland
mode, Bubblewrap gives crosvm a separate filesystem and
network namespace with the guest disk, its runtime, the render devices, and
the Wayland socket. This launcher uses that outer sandbox because crosvm's
built-in GPU jail cannot find the pinned graphics libraries on Arch. The
Wayland socket still exposes host compositor protocols to the guest. Use
console mode for software you actively distrust. You can set `WAYLAND_DISPLAY`
to a nested compositor's socket to keep its windows on that compositor.

Add recurring apps to `environment.systemPackages` in `guest.nix` and run
`./build` again. Each new base image starts with a fresh overlay. The earlier
base and its overlay remain in `.vm` so you can recover any guest data before
removing them. Keep backing files while their overlays are in use.

## Check the graphics path

From inside the guest, `wayland-info` checks the Wayland connection. Run
`vulkaninfo --summary` and `vkcube --wsi wayland --c 30` to check Vulkan device
selection and presentation. The tested Radeon 680M appeared as
`AMD Ryzen 7 6800HS Creator Edition (RADV REMBRANDT)`. crosvm passed DMA-BUF
file descriptors for the cube's buffers to GNOME's Wayland socket. The list
may also include Mesa's software renderer. Apps select their own rendering path.

Set `NIX_DEV_RENDER_NODE` if the AMD render node has a different number. QEMU
with Rutabaga also forwarded ordinary Wayland windows on this host, but the
Arch Gfxstream 0.1.2 backend crashed during Vulkan initialization with the
pinned guest Mesa. The graphical launcher uses crosvm and virglrenderer.

[crosvm]: https://crosvm.dev/book/devices/wayland.html
[proxy]: https://codeberg.org/drakulix/wl-cross-domain-proxy
[betterspice]: https://github.com/arwidcool/BetterSPICE/releases/tag/betterspice-v1.1.0
[elmer]: https://github.com/ElmerCSC/elmerfem/releases/tag/release-26.2.1
[solidcraft]: https://github.com/tangency-labs/solidcraft/releases/tag/v0.55.0
