# Arch Linux Package Installer Script

A Bash script that sets up a fresh Arch Linux install for **gaming**, **workstation** use, or **both**. Package lists live in plain text files, so you can change what gets installed without touching the script.

## Features

- Three profiles: Gaming, Workstation, or Both
- Installs from the official repos, the AUR (via `paru` or `yay`) and Flathub
- Enables the `multilib` repo for Steam and 32-bit games
- Adds the right Vulkan driver for AMD and Intel graphics before installing Steam
- Optionally adds the [Chaotic-AUR](https://aur.chaotic.cx/) repo for ready-built AUR packages
- Ranks the fastest HTTPS mirrors with `reflector`
- Installs packages in batches; if a batch fails, it retries one by one and lists exactly what failed at the end
- Shows the full plan and asks before changing anything
- `--dry-run` to preview, `--yes` to run without questions
- Backs up `/etc/pacman.conf` and the mirror list before editing them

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
- **Gaming:** Steam, GameMode, Gamescope, MangoHud, Wine with its optional libraries, DXVK, Heroic, ProtonPlus and emulators.
- **Workstation:** compilers and developer tools, Docker, QEMU/virt-manager, LibreOffice, printing (CUPS) and a firewall (ufw).

### Customising

Edit the files in `profiles/`: put one package per line, and anything after `#` is ignored. You don't need to say where a package comes from. The script installs anything found in the enabled repos with pacman and builds the rest from the AUR. Flatpak files take Flathub app IDs such as `org.gimp.GIMP`.

Packages listed in more than one file are only installed once.

## After installing

- Reboot so new drivers and services take effect.
- The workstation profile installs some services without starting them. Turn on the ones you want, for example:
  ```bash
  sudo systemctl enable --now docker libvirtd cups ufw
  sudo usermod -aG docker,libvirt "$USER"   # then log out and back in
  ```
- **NVIDIA users:** install the NVIDIA driver first ([Arch Wiki](https://wiki.archlinux.org/title/NVIDIA)), then run the gaming profile. The script adds the 32-bit NVIDIA libraries for Steam if the driver is already installed.

## Logs

Each run writes a full log to `~/.local/state/arch-package-installer/install-<date>-<time>.log`.

## Notes

- Needs an internet connection and at least 10 GB free on `/`.
- `update-grub` is only installed if the system uses GRUB.
- Review the profile files before running so the package choices suit you.
