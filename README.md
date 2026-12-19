# Arch Linux Package Installer Script

A Bash script that sets up a fresh Arch Linux install for **gaming**, **workstation** use, or **both**. It installs drivers for your hardware, your chosen packages, and recommended system settings. Package lists live in plain text files, so you can change what gets installed without touching the script.

[![Checks](https://github.com/waarmachine/arch-package-installer/actions/workflows/checks.yml/badge.svg)](https://github.com/waarmachine/arch-package-installer/actions/workflows/checks.yml)

## Features

- Three profiles: Gaming, Workstation, or Both
- Installs from the official repos, the AUR (via `paru` or `yay`) and Flathub
- Enables the `multilib` repo for Steam and 32-bit games
- Detects your hardware and installs what it needs (see [Hardware](#hardware))
- Applies recommended system settings (see [System tweaks](#system-tweaks))
- Optional [snapper snapshots](#snapshots-snapper) on btrfs, so you can roll back a bad update
- Optional [linux-zen kernel](#linux-zen-kernel), made the default boot entry
- Optional [niri + DMS desktop](#niri--dms-desktop): a scrolling tiling Wayland compositor with a ready-made bar, launcher and wallpaper-based colours
- Optionally adds the [Chaotic-AUR](https://aur.chaotic.cx/) repo for ready-built AUR packages
- Ranks the fastest HTTPS mirrors with `reflector`
- Installs packages in batches; if a batch fails, it retries one by one and lists exactly what failed at the end
- Shows the full plan and asks before changing anything, with AUR packages listed separately (votes, maintainer, last update) and warnings for orphaned, out-of-date or little-used ones
- `--review` to read each AUR build script before it's built
- `--dry-run` to preview, `--yes` to run without questions
- Backs up every system config file before changing it

## Usage

```bash
git clone https://github.com/waarmachine/arch-package-installer.git
cd arch-package-installer
./installpacks.sh
```

Run it as your **normal user**, not as root or with `sudo`. It asks for your sudo password once and keeps it active while it runs. AUR packages can't be built as root.

The script asks which profile to use, which AUR helper to install, which country to take mirrors from, and whether to add Chaotic-AUR. It then shows everything it's about to install and waits for you to confirm.

### Options

| Option | What it does |
| --- | --- |
| `-p`, `--profile NAME` | `gaming`, `workstation` or `both` |
| `-a`, `--aur-helper NAME` | `paru` or `yay` |
| `-c`, `--country CODES` | Mirror countries, e.g. `US` or `US,CA` |
| `--no-mirrors` | Leave the mirror list alone |
| `--chaotic` / `--no-chaotic` | Add or skip Chaotic-AUR without asking |
| `--no-hardware` | Don't install drivers or microcode for detected hardware |
| `--no-tweaks` | Don't change pacman/makepkg settings, zram, services or groups |
| `--snapper` / `--no-snapper` | Set up snapper snapshots, or don't, without asking (btrfs only) |
| `--zen` / `--no-zen` | Install the linux-zen kernel, or don't, without asking |
| `--niri` / `--no-niri` | Install the niri + DMS desktop, or don't, without asking |
| `--review` | Show each AUR build script and ask before building it (can't be used with `--yes`) |
| `-y`, `--yes` | No questions; use the defaults (needs `--profile`) |
| `-n`, `--dry-run` | Show what would happen without changing anything |
| `-h`, `--help` | Show help |

Examples:

```bash
./installpacks.sh --profile gaming --dry-run
./installpacks.sh --profile both --country US --yes
./installpacks.sh --profile gaming --niri
```

## Profiles

Each profile is a set of text files in `profiles/`:

| File | Used by |
| --- | --- |
| `base.txt`, `base-flatpak.txt` | every profile |
| `gaming.txt`, `gaming-flatpak.txt` | Gaming and Both |
| `workstation.txt`, `workstation-flatpak.txt` | Workstation and Both |
| `hardware/*.txt` | Matching hardware (see [Hardware](#hardware)) |
| `optional/snapper.txt`, `optional/zen-kernel.txt` | When you choose snapshots or linux-zen |
| `optional/niri-dms.txt` | When you choose the niri + DMS desktop |

- **Base:** everyday tools, Brave Origin, VLC, terminal, fonts, Timeshift, Flatpak, plus apps like Spotify and Obsidian.
- **Gaming:** Steam, Lutris, GameMode, Gamescope, MangoHud, Wine with its optional libraries, DXVK, controller support, Heroic, ProtonPlus, RetroArch (with its menu icons, shaders and a PlayStation core) and emulators.
- **Workstation:** compilers and developer tools, Docker, QEMU/virt-manager, LibreOffice, printing (CUPS) and a firewall (ufw).

### Hardware

The script checks the machine and adds packages from `profiles/hardware/`:

| Found | Installed |
| --- | --- |
| AMD or Intel CPU | CPU microcode (`amd-ucode` / `intel-ucode`) |
| AMD graphics | Mesa and the Vulkan driver |
| Intel graphics | Mesa, the Vulkan driver and hardware video decoding |
| NVIDIA graphics (GTX 16xx / RTX 20xx or newer) | The NVIDIA driver. `nvidia-open` on the standard kernel, or `nvidia-open-dkms` plus headers if you have other kernels (e.g. `linux-zen`). It also removes `kms` from the mkinitcpio hooks, as the Arch Wiki recommends. |
| Older NVIDIA card | Nothing. You get a warning with a link to the legacy driver instead. |
| Battery (laptop) | `power-profiles-daemon` |
| Bluetooth adapter | `bluez` and `bluez-utils` |

32-bit (`lib32-*`) driver libraries are only installed with the gaming profile.

### System tweaks

Unless you pass `--no-tweaks`, the script also:

- **pacman:** turns on colour, 10 parallel downloads and detailed package lists
- **AUR builds:** uses all CPU cores and skips debug packages (via `/etc/makepkg.conf.d/`)
- **zram:** sets up compressed swap in RAM (half of RAM, up to 8 GB) with the Arch Wiki's recommended settings, unless zram is already configured
- **Timers:** turns on weekly SSD trim (`fstrim.timer`), package cache cleanup (`paccache.timer`), weekly mirror refresh (`reflector.timer`) and `cronie`
- **Hardware services:** Bluetooth, and power profiles on laptops
- **Gaming:** adds you to the `gamemode` group
- **Workstation:**
  - turns on Docker, libvirt and CUPS, and adds you to the `docker` and `libvirt` groups
  - turns on the ufw firewall: incoming blocked, outgoing allowed, with SSH allowed if it's running, libvirt's VM network let through, and port 53317 (UDP and TCP) open for LocalSend on local networks only (private IPv4 ranges and local IPv6), not public Wi-Fi or the internet

The script backs up every config file it changes as `<file>.bak-<date>-<time>`.

### Snapshots (snapper)

If `/` is btrfs, the script offers to set up [snapper](https://wiki.archlinux.org/title/Snapper) (default: yes):

- `snap-pac` takes a snapshot before and after every pacman run, so any update or install can be undone
- Snapshots are also taken hourly (5 kept) and daily (7 kept); pacman snapshots are capped at 10
- On GRUB, `grub-btrfs` adds the snapshots to the boot menu, so you can boot one if an update breaks the system
- A snapshot named "arch-package-installer: before installing packages" is taken before the profile packages go in. Snapper can only be installed after the first system upgrade, so this snapshot is the state *after* that upgrade
- Only `/` is snapshotted, not `/home`
- Timeshift is left out, since it would also manage btrfs snapshots

If `/.snapshots` is already a separate subvolume (archinstall's btrfs layout does this), the script uses it, following the [Arch Wiki steps](https://wiki.archlinux.org/title/Snapper#Configuration_of_snapper_and_mount_point). If snapper already has a config for `/`, its settings are left alone.

List snapshots with `snapper -c root list`. See the Arch Wiki for [restoring a snapshot](https://wiki.archlinux.org/title/Snapper#Restoring_/_to_its_previous_snapshot).

### linux-zen kernel

The script can install [linux-zen](https://wiki.archlinux.org/title/Kernel#Officially_supported_kernels), a kernel tuned for desktop responsiveness and gaming. It asks with a default of yes for the gaming profile and no for workstation.

- The standard `linux` kernel stays installed as a fallback in the boot menu
- **GRUB:** sets `GRUB_TOP_LEVEL` so linux-zen is first in the menu, then regenerates `grub.cfg`
- **systemd-boot:** copies your standard kernel's entry to `arch-zen.conf` (same kernel options) and makes it the `default` in `loader.conf`
- **Other boot loaders** (or unified kernel images): the kernel is installed, but you need to add its boot entry yourself
- With an NVIDIA card, the driver switches to `nvidia-open-dkms` so it's built for both kernels

### niri + DMS desktop

The script can install [niri](https://github.com/YaLTeR/niri), a scrolling tiling Wayland compositor, with [DMS](https://duxlabs.dev/docs/dms) (Dux Modular Shell) on top: a bar, app launcher, notifications, lock screen, control centre and colours that follow your wallpaper. It asks with a default of no. Your current desktop stays installed, and you choose between them at the login screen.

- Installs niri, DMS (`dux-shell`), the portals, keyring and PipeWire it needs, and `dux-qt-runtime` from the AUR. DMS 2.2 and later won't start without `dux-qt-runtime`, and the `dux-shell` package doesn't pull it in
- Runs `dms setup` to write a niri config that starts DMS, plus a themed ghostty config. **If you already have a niri config, it's left alone**; the summary shows the command to switch it to DMS's
- If no login screen is set up yet, installs **SDDM** and turns it on for the next boot (not straight away, so it doesn't replace the screen you're running the script on)
- **Gaming profile:** adds `~/.config/niri/gaming.kdl`, which gives Steam games and gamescope variable refresh rate (FreeSync / G-Sync) while they're on screen. For it to work, set your monitor's VRR to "on demand" in DMS Settings → Displays, and turn on FreeSync / Adaptive Sync in the monitor's own menu. The summary reminds you
- Checks the finished config with `niri validate`

After rebooting, pick the **niri** session at the login screen. Useful keys: Super+Space (apps), Super+Shift+/ (all shortcuts), Super+, (DMS settings), Super+Y (wallpapers).

### Customising

Edit the files in `profiles/`: put one package per line, and anything after `#` is ignored. You don't need to say where a package comes from. The script installs anything found in the enabled repos with pacman and builds the rest from the AUR. Flatpak files take Flathub app IDs such as `org.gimp.GIMP`.

Packages listed in more than one file are only installed once.

Use each package's real name. If you list a name that a repo package only *provides* (for example `opencl-icd-loader`, which `ocl-icd` provides), the script still installs it from the repos, but the package check asks you to use the real name.

If you add an AUR package on purpose, also add it to `scripts/aur-packages.txt`. The package check fails for any other package that isn't in the official repos.

## After installing

- Reboot so new drivers, microcode, group memberships and settings take effect.
- Being in the `docker` group is equivalent to root access. Remove yourself with `sudo gpasswd -d "$USER" docker` if you'd rather run Docker with sudo.

## Logs

Each run writes a full log to `~/.local/state/arch-package-installer/install-<date>-<time>.log`.

## Checks

GitHub Actions (`.github/workflows/checks.yml`) runs on every push and once a week:

- **ShellCheck** on the scripts
- **Package names:** `scripts/check-packages.sh` confirms every package in `profiles/` still exists and comes from where it should: the official repos under its real name, the AUR only if it's listed in `scripts/aur-packages.txt`, or Flathub. Arch renames packages and drops them from its repos from time to time; without this, a dropped package would quietly turn into an AUR build. Orphaned or out-of-date AUR packages show up as warnings.
- **Dry run** of the installer for each profile in an Arch container

## Notes

- Run it on the installed system after booting into it, not from the install media's `arch-chroot`.
- Needs an internet connection and at least 10 GB free on `/`.
- `update-grub` is only installed if the system uses GRUB.
- Review the profile files before running so the package choices suit you.
