# Arch Linux Package Installer Script

A Bash script that sets up a fresh Arch Linux install for **gaming**, **workstation** use, or **both**. It installs drivers for your hardware, your chosen packages, and recommended system settings. Package lists live in plain text files, so you can change what gets installed without touching the script.

[![Checks](https://github.com/WizardBitter/arch-package-installer/actions/workflows/checks.yml/badge.svg)](https://github.com/WizardBitter/arch-package-installer/actions/workflows/checks.yml)

## Features

- Three profiles: Gaming, Workstation, or Both
- Installs from the official repos, the AUR (via `paru` or `yay`) and Flathub
- Enables the `multilib` repo for Steam and 32-bit games
- Detects your hardware and installs what it needs (see [Hardware](#hardware))
- Applies recommended system settings (see [System tweaks](#system-tweaks))
- Optionally adds the [Chaotic-AUR](https://aur.chaotic.cx/) repo for ready-built AUR packages
- Ranks the fastest HTTPS mirrors with `reflector`
- Installs packages in batches; if a batch fails, it retries one by one and lists exactly what failed at the end
- Shows the full plan and asks before changing anything
- `--dry-run` to preview, `--yes` to run without questions
- Backs up every system config file before changing it

## Usage

```bash
git clone https://github.com/WizardBitter/arch-package-installer.git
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
| `-y`, `--yes` | No questions; use the defaults (needs `--profile`) |
| `-n`, `--dry-run` | Show what would happen without changing anything |
| `-h`, `--help` | Show help |

Examples:

```bash
./installpacks.sh --profile gaming --dry-run
./installpacks.sh --profile both --country US --yes
```

## Profiles

Each profile is a set of text files in `profiles/`:

| File | Used by |
| --- | --- |
| `base.txt`, `base-flatpak.txt` | every profile |
| `gaming.txt`, `gaming-flatpak.txt` | Gaming and Both |
| `workstation.txt`, `workstation-flatpak.txt` | Workstation and Both |

- **Base:** everyday tools, Firefox, VLC, terminal, fonts, Timeshift, Flatpak, plus apps like Spotify, Obsidian and Vesktop.
- **Gaming:** Steam, Lutris, GameMode, Gamescope, MangoHud, Wine with its optional libraries, DXVK, controller support, Heroic, ProtonPlus and emulators.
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
  - turns on the ufw firewall: incoming blocked, outgoing allowed, with SSH allowed if it's running and libvirt's VM network let through

The script backs up every config file it changes as `<file>.bak-<date>-<time>`.

### Customising

Edit the files in `profiles/`: put one package per line, and anything after `#` is ignored. You don't need to say where a package comes from. The script installs anything found in the enabled repos with pacman and builds the rest from the AUR. Flatpak files take Flathub app IDs such as `org.gimp.GIMP`.

Packages listed in more than one file are only installed once.

## After installing

- Reboot so new drivers, microcode, group memberships and settings take effect.
- Being in the `docker` group is equivalent to root access. Remove yourself with `sudo gpasswd -d "$USER" docker` if you'd rather run Docker with sudo.

## Logs

Each run writes a full log to `~/.local/state/arch-package-installer/install-<date>-<time>.log`.

## Checks

GitHub Actions (`.github/workflows/checks.yml`) runs on every push and once a week:

- **ShellCheck** on the scripts
- **Package names:** `scripts/check-packages.sh` confirms every package in `profiles/` still exists in the official repos, the AUR or Flathub. Arch renames and drops packages from time to time, so this catches broken names before a real install does.
- **Dry run** of the installer for each profile in an Arch container

## Notes

- Run it on the installed system after booting into it, not from the install media's `arch-chroot`.
- Needs an internet connection and at least 10 GB free on `/`.
- `update-grub` is only installed if the system uses GRUB.
- Review the profile files before running so the package choices suit you.
