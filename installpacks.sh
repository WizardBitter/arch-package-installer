#!/usr/bin/env bash
#
# Arch Linux package installer with Gaming, Workstation and Both profiles.
#
# Package lists live in ./profiles/*.txt. Run this as your normal user (not
# root); it asks for sudo when it needs it.
#
# Run ./installpacks.sh --help for options.

set -Eeuo pipefail

# --------------------------------------------------------------------------
# Configuration
# --------------------------------------------------------------------------

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROFILE_DIR="$SCRIPT_DIR/profiles"
RUN_STAMP="$(date '+%Y%m%d-%H%M%S')"
LOG_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/arch-package-installer"
LOG_FILE="$LOG_DIR/install-$RUN_STAMP.log"
MIN_FREE_GB=10
USER_NAME="$(id -un)"

# For testing only: point the script at a fake /etc or fake hardware.
ETC_DIR="${ETC_DIR:-/etc}"
HW_ROOT="${HW_ROOT:-}"

PACMAN_CONF="$ETC_DIR/pacman.conf"
MIRRORLIST="$ETC_DIR/pacman.d/mirrorlist"

# Options, set by flags or by prompts
PROFILE=""
AUR_HELPER=""
ASSUME_YES=0
DRY_RUN=0
SKIP_MIRRORS=0
USE_CHAOTIC=""        # "" = ask, 1 = yes, 0 = no
MIRROR_COUNTRY=""
COUNTRY_GIVEN=0
APPLY_TWEAKS=1
DETECT_HARDWARE=1
USE_SNAPPER=""       # "" = ask, 1 = yes, 0 = no (only offered on btrfs)
USE_ZEN=""           # "" = ask, 1 = yes, 0 = no
USE_NIRI=""          # "" = ask, 1 = yes, 0 = no (niri + DMS desktop)
AUR_REVIEW=0         # 1 = show each AUR build script before building it

# Hardware, filled in by detect_hardware
CPU_VENDOR=""         # amd or intel
GPU_VENDORS=()        # any of: amd intel nvidia
NVIDIA_SUPPORTED=1    # 0 = card too old for the current NVIDIA driver
IS_LAPTOP=0
HAS_BLUETOOTH=0
KERNELS=()            # installed kernel packages, e.g. linux linux-lts
BOOTLOADER=""         # grub, systemd-boot or other
ROOT_FS=""            # filesystem type of /

# Filled in while running
NATIVE_PACKAGES=()
FLATPAK_PACKAGES=()
REPO_PACKAGES=()
AUR_PACKAGES=()
FAILED=()
TEMP_DIR=""
SUDO_KEEPALIVE_PID=""
NEED_RELOGIN=0
CHANGED_MKINITCPIO=0
NEED_GRUB_MKCONFIG=0
ZEN_IS_DEFAULT=0
NEED_LOGIN_SCREEN=0   # 1 = no display manager yet; SDDM is installed for niri
MANUAL_STEPS=()       # things the script couldn't do and you need to do by hand

# Colours
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
BLUE=$'\033[0;34m'
MAGENTA=$'\033[0;35m'
CYAN=$'\033[0;36m'
BOLD=$'\033[1m'
NC=$'\033[0m'

# --------------------------------------------------------------------------
# Output helpers
# --------------------------------------------------------------------------

print_header() {
    echo "${CYAN}"
    echo "╔════════════════════════════════════════════════════════════════════════════╗"
    echo "║                                                                            ║"
    echo "║        ██╗███╗   ██╗███████╗████████╗ █████╗ ██╗     ██╗                   ║"
    echo "║        ██║████╗  ██║██╔════╝╚══██╔══╝██╔══██╗██║     ██║                   ║"
    echo "║        ██║██╔██╗ ██║███████╗   ██║   ███████║██║     ██║                   ║"
    echo "║        ██║██║╚██╗██║╚════██║   ██║   ██╔══██║██║     ██║                   ║"
    echo "║        ██║██║ ╚████║███████║   ██║   ██║  ██║███████╗███████╗              ║"
    echo "║        ╚═╝╚═╝  ╚═══╝╚══════╝   ╚═╝   ╚═╝  ╚═╝╚══════╝╚══════╝              ║"
    echo "║                                                                            ║"
    echo "║                      Package Installation Script                           ║"
    echo "║                            Arch Linux                                      ║"
    echo "║                                                                            ║"
    echo "╚════════════════════════════════════════════════════════════════════════════╝"
    echo "${NC}"
}

log()      { echo "${GREEN}[${BOLD}✓${NC}${GREEN}] $*${NC}"; }
progress() { echo "${YELLOW}[${BOLD}⟳${NC}${YELLOW}] $*${NC}"; }
warn()     { echo "${YELLOW}[${BOLD}!${NC}${YELLOW}] $*${NC}"; }
error_log(){ echo "${RED}[${BOLD}✗${NC}${RED}] ERROR: $*${NC}" >&2; }

die() {
    error_log "$*"
    echo "${RED}${BOLD}Installation stopped. Full log: $LOG_FILE${NC}" >&2
    exit 1
}

section_header() {
    echo
    echo "${MAGENTA}${BOLD}════════════════════════════════════════════════════════════════════════════${NC}"
    echo "${MAGENTA}${BOLD}  $1${NC}"
    echo "${MAGENTA}${BOLD}════════════════════════════════════════════════════════════════════════════${NC}"
    echo
}

usage() {
    cat <<EOF
Usage: ./installpacks.sh [options]

Sets up a new Arch Linux system: drivers for your hardware, packages from the
lists in profiles/, and recommended system settings.

Options:
  -p, --profile NAME      gaming, workstation or both (asked if not given)
  -a, --aur-helper NAME   paru or yay (default: the one already installed,
                          otherwise asked; paru with --yes)
  -c, --country CODES     countries for the mirror list, e.g. US or US,CA
                          (default: asked; worldwide with --yes)
      --no-mirrors        don't update the mirror list with reflector
      --chaotic           add the Chaotic-AUR repository without asking
      --no-chaotic        don't add the Chaotic-AUR repository
      --no-hardware       don't install drivers/microcode for detected hardware
      --no-tweaks         don't change pacman/makepkg settings, zram or services
      --snapper           set up snapper snapshots without asking (btrfs only)
      --no-snapper        don't set up snapper snapshots
      --zen               install the linux-zen kernel without asking
      --no-zen            don't install the linux-zen kernel
      --niri              install the niri + DMS desktop without asking
      --no-niri           don't install the niri + DMS desktop
      --review            show each AUR build script and ask before building it
  -y, --yes               don't ask anything; use defaults (needs --profile)
  -n, --dry-run           show what would be done, change nothing
  -h, --help              show this help

Examples:
  ./installpacks.sh
  ./installpacks.sh --profile both --country US --yes
  ./installpacks.sh --profile gaming --dry-run
EOF
}

# --------------------------------------------------------------------------
# General helpers
# --------------------------------------------------------------------------

command_exists() { command -v "$1" >/dev/null 2>&1; }

is_installed() { pacman -Qq "$1" >/dev/null 2>&1; }

# Run a command, or only print it in dry-run mode.
run() {
    if (( DRY_RUN )); then
        echo "${BLUE}[dry-run]${NC} $*"
        return 0
    fi
    "$@"
}

# ask_yes_no "Question?" y|n   -> returns 0 for yes. Uses the default with --yes.
ask_yes_no() {
    local question=$1 default=$2 hint reply
    if (( ASSUME_YES )); then
        [[ $default == y ]]
        return
    fi
    if [[ $default == y ]]; then hint="[Y/n]"; else hint="[y/N]"; fi
    read -rp "${CYAN}${question} ${hint} ${NC}" reply
    reply=${reply:-$default}
    [[ $reply =~ ^[Yy] ]]
}

# Copy a system file to <file>.bak-<timestamp> before changing it.
backup_file() {
    local file=$1 backup="$1.bak-$RUN_STAMP"
    if ! root_test -e "$file" || root_test -e "$backup"; then
        return 0   # nothing to back up, or already backed up during this run
    fi
    run sudo cp -a "$file" "$backup"
    log "Backed up $file to $backup"
}

# test(1) as root, because some files (e.g. on the EFI partition) are only
# readable by root. Dry runs never use sudo, so they test as the user.
root_test() {
    if (( DRY_RUN )); then
        test "$@"
    else
        sudo test "$@"
    fi
}

# write_root_file PATH < content
# Writes a root-owned config file, backing up any different existing file.
write_root_file() {
    local path=$1 content
    content=$(cat)
    if (( DRY_RUN )); then
        echo "${BLUE}[dry-run]${NC} write $path:"
        local line
        while IFS= read -r line; do
            echo "      $line"
        done <<<"$content"
        return 0
    fi
    if root_test -f "$path" && [[ "$(sudo cat "$path")" == "$content" ]]; then
        return 0
    fi
    backup_file "$path"
    sudo mkdir -p "$(dirname "$path")"
    printf '%s\n' "$content" | sudo tee "$path" >/dev/null
    log "Wrote $path"
}

# Print the package names in a list file: comments and blank lines removed.
read_list() {
    local file=$1
    [[ -f $file ]] || return 0
    sed -e 's/#.*//' -e 's/[[:space:]]//g' "$file" | grep -v '^$' || true
}

cleanup() {
    if [[ -n $SUDO_KEEPALIVE_PID ]]; then
        kill "$SUDO_KEEPALIVE_PID" 2>/dev/null || true
    fi
    if [[ -n $TEMP_DIR ]]; then
        rm -rf "$TEMP_DIR"
    fi
}

on_error() {
    error_log "Command failed (line $1): $2"
}

# Ask for the sudo password once and keep it fresh until the script ends.
start_sudo_keepalive() {
    if (( DRY_RUN )); then
        return 0
    fi
    sudo -v || die "sudo authentication failed"
    (
        while kill -0 "$$" 2>/dev/null; do
            sudo -n true
            sleep 50
        done
    ) >/dev/null 2>&1 &
    SUDO_KEEPALIVE_PID=$!
}

# --------------------------------------------------------------------------
# Option parsing
# --------------------------------------------------------------------------

parse_args() {
    while (( $# )); do
        case $1 in
            -p|--profile)    PROFILE=${2:-}; shift ;;
            -a|--aur-helper) AUR_HELPER=${2:-}; shift ;;
            -c|--country)    MIRROR_COUNTRY=${2:-}; COUNTRY_GIVEN=1; shift ;;
            --no-mirrors)    SKIP_MIRRORS=1 ;;
            --chaotic)       USE_CHAOTIC=1 ;;
            --no-chaotic)    USE_CHAOTIC=0 ;;
            --no-hardware)   DETECT_HARDWARE=0 ;;
            --no-tweaks)     APPLY_TWEAKS=0 ;;
            --snapper)       USE_SNAPPER=1 ;;
            --no-snapper)    USE_SNAPPER=0 ;;
            --zen)           USE_ZEN=1 ;;
            --no-zen)        USE_ZEN=0 ;;
            --niri)          USE_NIRI=1 ;;
            --no-niri)       USE_NIRI=0 ;;
            --review)        AUR_REVIEW=1 ;;
            -y|--yes)        ASSUME_YES=1 ;;
            -n|--dry-run)    DRY_RUN=1 ;;
            -h|--help)       usage; exit 0 ;;
            *)               usage; echo; echo "Unknown option: $1" >&2; exit 2 ;;
        esac
        shift
    done

    if [[ -n $PROFILE && ! $PROFILE =~ ^(gaming|workstation|both)$ ]]; then
        echo "Unknown profile '$PROFILE'. Use gaming, workstation or both." >&2
        exit 2
    fi
    if [[ -n $AUR_HELPER && ! $AUR_HELPER =~ ^(paru|yay)$ ]]; then
        echo "Unknown AUR helper '$AUR_HELPER'. Use paru or yay." >&2
        exit 2
    fi
    if (( ASSUME_YES && AUR_REVIEW )); then
        echo "--review needs you at the keyboard, so it can't be combined with --yes." >&2
        exit 2
    fi
    if (( ASSUME_YES )) && [[ -z $PROFILE ]]; then
        echo "--yes needs --profile so the script knows what to install." >&2
        exit 2
    fi
}

# --------------------------------------------------------------------------
# Checks and choices
# --------------------------------------------------------------------------

check_system_requirements() {
    if (( EUID == 0 )); then
        die "Run this script as your normal user, not as root or with sudo. It asks for sudo itself; AUR packages can't be built as root."
    fi
    command_exists pacman || die "This script needs Arch Linux or an Arch-based distribution (pacman not found)"
    command_exists sudo   || die "sudo is required but not installed"
    command_exists curl   || die "curl is required but not installed"
    [[ -d $PROFILE_DIR ]] || die "Profile folder not found: $PROFILE_DIR"

    if command_exists systemd-detect-virt && systemd-detect-virt --quiet --chroot; then
        die "This looks like a chroot. Boot into the installed system and run the script there, so services can be started."
    fi

    local free_gb
    free_gb=$(df -BG --output=avail / | tail -n 1 | tr -dc '0-9')
    if (( free_gb < MIN_FREE_GB )); then
        die "Not enough disk space: ${free_gb}GB free on /, at least ${MIN_FREE_GB}GB needed"
    fi
    log "Disk space: ${free_gb}GB free"

    if ! curl -fsS --max-time 15 -o /dev/null https://archlinux.org; then
        die "No internet connection (couldn't reach archlinux.org)"
    fi
    log "Internet connection OK"
}

choose_profile() {
    if [[ -z $PROFILE ]]; then
        echo "${CYAN}${BOLD}What will this computer be used for?${NC}"
        echo "${YELLOW}  1) Gaming${NC}       Steam, Wine, Lutris, Proton tools, emulators"
        echo "${YELLOW}  2) Workstation${NC}  development tools, containers, virtual machines, office"
        echo "${YELLOW}  3) Both${NC}"
        local choice
        while true; do
            read -rp "${BLUE}Enter 1, 2 or 3: ${NC}" choice
            case $choice in
                1) PROFILE=gaming; break ;;
                2) PROFILE=workstation; break ;;
                3) PROFILE=both; break ;;
                *) warn "Please enter 1, 2 or 3." ;;
            esac
        done
    fi
    log "Profile: $PROFILE"
}

profile_includes_gaming()      { [[ $PROFILE == gaming || $PROFILE == both ]]; }
profile_includes_workstation() { [[ $PROFILE == workstation || $PROFILE == both ]]; }

profile_parts() {
    case $PROFILE in
        gaming)      echo "base gaming" ;;
        workstation) echo "base workstation" ;;
        both)        echo "base gaming workstation" ;;
    esac
}

choose_aur_helper() {
    if [[ -z $AUR_HELPER ]]; then
        if command_exists paru; then
            AUR_HELPER=paru
        elif command_exists yay; then
            AUR_HELPER=yay
        elif (( ASSUME_YES )); then
            AUR_HELPER=paru
        else
            echo "${CYAN}${BOLD}Which AUR helper would you like to use?${NC}"
            echo "${YELLOW}  1) paru${NC}"
            echo "${YELLOW}  2) yay${NC}"
            local choice
            while true; do
                read -rp "${BLUE}Enter 1 or 2: ${NC}" choice
                case $choice in
                    1) AUR_HELPER=paru; break ;;
                    2) AUR_HELPER=yay; break ;;
                    *) warn "Please enter 1 or 2." ;;
                esac
            done
        fi
    fi
    log "AUR helper: $AUR_HELPER"
}

choose_mirror_country() {
    if (( SKIP_MIRRORS )); then
        return 0
    fi
    if (( ! COUNTRY_GIVEN && ! ASSUME_YES )); then
        echo "${CYAN}Which country (or countries) should mirrors come from?${NC}"
        echo "Use country codes such as US or US,CA. Leave blank to pick the fastest mirrors worldwide."
        read -rp "${BLUE}Country: ${NC}" MIRROR_COUNTRY
    fi
    MIRROR_COUNTRY=${MIRROR_COUNTRY//[[:space:]]/}
}

choose_snapper() {
    ROOT_FS=$(findmnt -no FSTYPE / 2>/dev/null || true)
    if [[ $ROOT_FS != btrfs ]]; then
        if [[ $USE_SNAPPER == 1 ]]; then
            warn "Snapper needs a btrfs root filesystem; / is ${ROOT_FS:-unknown}. Skipping snapshots."
        fi
        USE_SNAPPER=0
        return 0
    fi
    if [[ -z $USE_SNAPPER ]]; then
        if ask_yes_no "Your system uses btrfs. Set up automatic snapshots with snapper, so you can roll back a bad update?" y; then
            USE_SNAPPER=1
        else
            USE_SNAPPER=0
        fi
    fi
}

choose_zen() {
    if is_installed linux-zen; then
        log "linux-zen is already installed"
        USE_ZEN=0
        return 0
    fi
    if [[ -z $USE_ZEN ]]; then
        local default=n
        if profile_includes_gaming; then
            default=y
        fi
        if ask_yes_no "Install the linux-zen kernel (tuned for desktop responsiveness and gaming; the standard kernel stays as a fallback)?" "$default"; then
            USE_ZEN=1
        else
            USE_ZEN=0
        fi
    fi
}

choose_niri() {
    if [[ -z $USE_NIRI ]]; then
        if ask_yes_no "Install the niri + DMS desktop (scrolling tiling Wayland compositor with a bar, launcher and wallpaper-based colours; your current desktop stays available at login)?" n; then
            USE_NIRI=1
        else
            USE_NIRI=0
        fi
    fi
    if (( USE_NIRI )) && [[ ! -e $ETC_DIR/systemd/system/display-manager.service ]]; then
        NEED_LOGIN_SCREEN=1
    fi
}

choose_chaotic() {
    if [[ -z $USE_CHAOTIC ]]; then
        if ask_yes_no "Add the Chaotic-AUR repository (ready-built AUR packages, so less compiling)?" y; then
            USE_CHAOTIC=1
        else
            USE_CHAOTIC=0
        fi
    fi
}

# --------------------------------------------------------------------------
# Hardware detection
# --------------------------------------------------------------------------

detect_hardware() {
    if (( ! DETECT_HARDWARE )); then
        return 0
    fi

    local cpu
    cpu=$(awk -F': *' '/^vendor_id/ {print $2; exit}' "$HW_ROOT/proc/cpuinfo" 2>/dev/null || true)
    case $cpu in
        AuthenticAMD) CPU_VENDOR=amd ;;
        GenuineIntel) CPU_VENDOR=intel ;;
    esac

    # Graphics cards: PCI display controllers (class 0x03xxxx). Read from
    # /sys so it works without pciutils and before any driver is loaded.
    local dev class vendor device amd=0 intel=0 nvidia=0
    for dev in "$HW_ROOT"/sys/bus/pci/devices/*; do
        [[ -r $dev/class ]] || continue
        class=$(<"$dev/class")
        [[ $class == 0x03* ]] || continue
        vendor=$(<"$dev/vendor")
        device=$(<"$dev/device")
        case $vendor in
            0x1002) amd=1 ;;
            0x8086) intel=1 ;;
            0x10de)
                nvidia=1
                # The current driver supports Turing (GTX 16xx / RTX 20xx,
                # PCI IDs from 0x1e00) and newer.
                if (( device < 0x1e00 )); then
                    NVIDIA_SUPPORTED=0
                fi
                ;;
        esac
    done
    GPU_VENDORS=()
    if (( amd ));    then GPU_VENDORS+=(amd); fi
    if (( intel ));  then GPU_VENDORS+=(intel); fi
    if (( nvidia )); then GPU_VENDORS+=(nvidia); fi

    if compgen -G "$HW_ROOT/sys/class/power_supply/BAT*" >/dev/null; then
        IS_LAPTOP=1
    fi
    if compgen -G "$HW_ROOT/sys/class/bluetooth/hci*" >/dev/null; then
        HAS_BLUETOOTH=1
    fi

    local f
    KERNELS=()
    for f in "$HW_ROOT"/usr/lib/modules/*/pkgbase; do
        if [[ -r $f ]]; then
            KERNELS+=("$(<"$f")")
        fi
    done
    if (( ${#KERNELS[@]} == 0 )); then
        KERNELS=(linux)
    fi
    if (( USE_ZEN )); then
        KERNELS+=(linux-zen)
    fi
    mapfile -t KERNELS < <(printf '%s\n' "${KERNELS[@]}" | sort -u)
}

has_gpu() { [[ " ${GPU_VENDORS[*]} " == *" $1 "* ]]; }

nvidia_driver_wanted() { has_gpu nvidia && (( NVIDIA_SUPPORTED )); }

# NVIDIA kernel module: the prebuilt one only matches the standard kernel.
nvidia_module_packages() {
    if [[ ${KERNELS[*]} == linux ]]; then
        echo nvidia-open
    else
        echo nvidia-open-dkms
        local k
        for k in "${KERNELS[@]}"; do
            echo "$k-headers"
        done
    fi
}

hardware_packages() {
    local vendor
    if [[ -n $CPU_VENDOR ]]; then
        read_list "$PROFILE_DIR/hardware/cpu-$CPU_VENDOR.txt"
    fi
    for vendor in "${GPU_VENDORS[@]}"; do
        if [[ $vendor == nvidia ]]; then
            if ! nvidia_driver_wanted; then
                continue
            fi
            nvidia_module_packages
        fi
        read_list "$PROFILE_DIR/hardware/gpu-$vendor.txt"
    done
    if (( IS_LAPTOP )); then
        read_list "$PROFILE_DIR/hardware/laptop.txt"
    fi
    if (( HAS_BLUETOOTH )); then
        read_list "$PROFILE_DIR/hardware/bluetooth.txt"
    fi
}

# --------------------------------------------------------------------------
# Package lists
# --------------------------------------------------------------------------

detect_bootloader() {
    # systemd-boot reports itself in the LoaderInfo EFI variable.
    local loader_info="$HW_ROOT/sys/firmware/efi/efivars/LoaderInfo-4a67b082-0a4c-41cf-b6c7-440b29bb8c4f"
    if [[ -f $HW_ROOT/boot/grub/grub.cfg ]] || is_installed grub; then
        BOOTLOADER=grub
    elif [[ -r $loader_info ]] && tr -d '\0' <"$loader_info" | grep -q systemd-boot; then
        BOOTLOADER=systemd-boot
    else
        BOOTLOADER=other
    fi
}

load_packages() {
    local part
    local -a native=() flat=() tmp=()

    if (( USE_ZEN )); then
        mapfile -t tmp < <(read_list "$PROFILE_DIR/optional/zen-kernel.txt")
        native+=("${tmp[@]}")
    fi

    # Hardware packages go first so pacman uses the right Vulkan driver to
    # satisfy Steam's lib32-vulkan-driver dependency instead of guessing.
    mapfile -t tmp < <(hardware_packages)
    if ! profile_includes_gaming; then
        # 32-bit libraries need multilib, which only the gaming profile enables.
        mapfile -t tmp < <(printf '%s\n' "${tmp[@]}" | grep -v '^lib32-' || true)
    fi
    native+=("${tmp[@]}")

    for part in $(profile_parts); do
        mapfile -t tmp < <(read_list "$PROFILE_DIR/$part.txt")
        native+=("${tmp[@]}")
        mapfile -t tmp < <(read_list "$PROFILE_DIR/$part-flatpak.txt")
        flat+=("${tmp[@]}")
    done

    if [[ $BOOTLOADER == grub ]]; then
        native+=(update-grub)
    fi

    if (( USE_NIRI )); then
        mapfile -t tmp < <(read_list "$PROFILE_DIR/optional/niri-dms.txt")
        native+=("${tmp[@]}")
        if (( NEED_LOGIN_SCREEN )); then
            native+=(sddm)
        fi
    fi

    if (( USE_SNAPPER )); then
        # Timeshift and snapper would both manage btrfs snapshots; use one.
        mapfile -t native < <(printf '%s\n' "${native[@]}" | grep -vx timeshift || true)
    fi

    mapfile -t NATIVE_PACKAGES  < <(printf '%s\n' "${native[@]}" | awk 'NF && !seen[$0]++')
    mapfile -t FLATPAK_PACKAGES < <(printf '%s\n' "${flat[@]}"   | awk 'NF && !seen[$0]++')
}

# Split NATIVE_PACKAGES into ones pacman can install and ones from the AUR.
split_packages() {
    local -A in_repo=()
    local pkg
    while read -r pkg; do
        in_repo[$pkg]=1
    done < <(pacman -Slq)

    REPO_PACKAGES=()
    AUR_PACKAGES=()
    for pkg in "${NATIVE_PACKAGES[@]}"; do
        if [[ -n ${in_repo[$pkg]:-} ]] || repo_provides "$pkg"; then
            REPO_PACKAGES+=("$pkg")
        else
            AUR_PACKAGES+=("$pkg")
        fi
    done
}

# True if a repo package provides this name under another name (for example
# ocl-icd provides opencl-icd-loader). Without this check, such names would be
# built from the AUR instead of installed from the official repos.
repo_provides() {
    pacman -Sp --print-format '%n' "$1" >/dev/null 2>&1
}

# Packages that are only in the repos once this script has enabled them
# (multilib and Chaotic-AUR), so the plan doesn't list them as AUR builds.
will_be_in_repo() {
    local pkg=$1
    if [[ $pkg == lib32-* ]] && profile_includes_gaming && ! grep -q '^\[multilib\]' "$PACMAN_CONF"; then
        return 0
    fi
    return 1
}

show_hardware() {
    if (( ! DETECT_HARDWARE )); then
        echo "${BOLD}Hardware:${NC}      detection skipped (--no-hardware)"
        return 0
    fi
    local gpus=() v
    for v in "${GPU_VENDORS[@]}"; do
        case $v in
            amd) gpus+=(AMD) ;;
            intel) gpus+=(Intel) ;;
            nvidia) gpus+=(NVIDIA) ;;
        esac
    done
    echo "${BOLD}CPU:${NC}           ${CPU_VENDOR:-unknown}"
    echo "${BOLD}Graphics:${NC}      ${gpus[*]:-none found}"
    echo "${BOLD}Laptop:${NC}        $( (( IS_LAPTOP )) && echo yes || echo no )"
    echo "${BOLD}Bluetooth:${NC}     $( (( HAS_BLUETOOTH )) && echo yes || echo no )"
    echo "${BOLD}Kernels:${NC}       ${KERNELS[*]}"
    echo "${BOLD}Boot loader:${NC}   $BOOTLOADER"
    if has_gpu nvidia && (( ! NVIDIA_SUPPORTED )); then
        warn "Your NVIDIA card is older than GTX 16xx / RTX 20xx, which the current NVIDIA driver no longer supports. No NVIDIA driver will be installed; see https://wiki.archlinux.org/title/NVIDIA for the legacy driver."
    fi
}

show_tweaks() {
    if (( ! APPLY_TWEAKS )); then
        echo "${BOLD}System tweaks:${NC} skipped (--no-tweaks)"
        return 0
    fi
    echo "${BOLD}System tweaks:${NC}"
    echo "  • pacman: colour, 10 parallel downloads, detailed package lists"
    echo "  • AUR builds use all CPU cores and skip debug packages"
    echo "  • zram compressed swap (half of RAM, up to 8 GB)"
    echo "  • weekly SSD trim and package cache cleanup; cron service"
    (( SKIP_MIRRORS )) || echo "  • weekly mirror list refresh"
    (( HAS_BLUETOOTH )) && echo "  • Bluetooth service"
    (( IS_LAPTOP )) && echo "  • power profiles service (battery saving)"
    profile_includes_gaming && echo "  • you join the gamemode group"
    if profile_includes_workstation; then
        echo "  • Docker, libvirt (virtual machines) and printing services"
        echo "  • you join the docker and libvirt groups"
        echo "  • ufw firewall on: block incoming, allow outgoing, LocalSend port 53317 open to local networks"
    fi
    return 0
}

# Print "name votes maintainer outofdate lastmodified" per AUR package found,
# from the AUR's web API. Uses jq or python3, whichever is available.
aur_info() {
    local json args=() pkg
    for pkg in "$@"; do
        args+=(--data-urlencode "arg[]=$pkg")
    done
    json=$(curl -fsSG --max-time 20 --retry 2 https://aur.archlinux.org/rpc/v5/info "${args[@]}") || return 1
    if command_exists jq; then
        jq -r '.results[] | [.Name, .NumVotes, (.Maintainer // "-"), (if .OutOfDate then "yes" else "no" end),
               (.LastModified | strftime("%Y-%m-%d"))] | @tsv' <<<"$json"
    elif command_exists python3; then
        python3 -c '
import json, sys, time
for r in json.load(sys.stdin)["results"]:
    print("\t".join([r["Name"], str(r["NumVotes"]), r["Maintainer"] or "-",
                     "yes" if r["OutOfDate"] else "no",
                     time.strftime("%Y-%m-%d", time.gmtime(r["LastModified"]))]))' <<<"$json"
    else
        return 1
    fi
}

# List the packages that will be built from the AUR, with the AUR's own trust
# signals, so you know what gets compiled from user-submitted build scripts.
show_aur_plan() {
    split_packages
    local -a aur=() pkg
    for pkg in "${AUR_PACKAGES[@]}"; do
        will_be_in_repo "$pkg" || aur+=("$pkg")
    done
    (( ${#aur[@]} )) || return 0

    echo "${BOLD}${#aur[@]} of them are built from the AUR${NC} (build scripts written by AUR users, not Arch):"
    if (( USE_CHAOTIC )); then
        echo "  (Chaotic-AUR will supply ready-built copies of many of these)"
    fi
    local info name votes maint outdated modified
    local -A seen=()
    local -a warnings=()
    if info=$(aur_info "${aur[@]}"); then
        printf '  %-28s %6s  %-20s %s\n' "PACKAGE" "VOTES" "MAINTAINER" "UPDATED"
        while IFS=$'\t' read -r name votes maint outdated modified; do
            [[ -n $name ]] || continue
            seen[$name]=1
            printf '  %-28s %6s  %-20s %s\n' "$name" "$votes" "$maint" "$modified"
            if [[ $maint == - ]]; then
                warnings+=("$name has no maintainer (orphaned)")
            fi
            if [[ $outdated == yes ]]; then
                warnings+=("$name is flagged out of date")
            fi
            if (( votes < 10 )); then
                warnings+=("$name has only $votes votes; check it before trusting it")
            fi
        done <<<"$info"
        for pkg in "${aur[@]}"; do
            [[ -n ${seen[$pkg]:-} ]] || warnings+=("$pkg isn't in the repos or the AUR, so it can't be installed")
        done
    else
        printf '%s ' "${aur[@]}" | fmt -w 76 | sed 's/^/  /'
        warnings+=("Couldn't fetch AUR details (needs internet, and jq or python3)")
    fi
    for pkg in "${warnings[@]}"; do
        warn "$pkg"
    done
    if (( ! AUR_REVIEW )); then
        echo "  Use --review to read each AUR build script before it runs."
    fi
    echo
}

show_plan() {
    section_header "Installation Plan"
    echo "${BOLD}Profile:${NC}       $PROFILE"
    show_hardware
    echo "${BOLD}AUR helper:${NC}    $AUR_HELPER"
    if (( SKIP_MIRRORS )); then
        echo "${BOLD}Mirrors:${NC}       leave as they are"
    else
        echo "${BOLD}Mirrors:${NC}       fastest HTTPS mirrors in ${MIRROR_COUNTRY:-any country}"
    fi
    echo "${BOLD}Chaotic-AUR:${NC}   $( (( USE_CHAOTIC )) && echo yes || echo no )"
    if (( USE_ZEN )); then
        echo "${BOLD}linux-zen:${NC}     install and make it the default boot entry (standard kernel kept as a fallback)"
        if [[ $BOOTLOADER == other ]]; then
            warn "Your boot loader wasn't recognised, so you'll need to add the linux-zen boot entry yourself."
        fi
    else
        echo "${BOLD}linux-zen:${NC}     no"
    fi
    if (( USE_SNAPPER )); then
        echo "${BOLD}Snapshots:${NC}     snapper on / before and after every pacman run, plus hourly (keep 5) and daily (keep 7)"
        [[ $BOOTLOADER == grub ]] && echo "               snapshots appear in the GRUB menu (grub-btrfs)"
        echo "               Timeshift is left out, since snapper manages snapshots"
    elif [[ $ROOT_FS == btrfs ]]; then
        echo "${BOLD}Snapshots:${NC}     no"
    else
        echo "${BOLD}Snapshots:${NC}     not available (/ is ${ROOT_FS:-unknown}, snapper needs btrfs)"
    fi
    if (( USE_NIRI )); then
        echo "${BOLD}niri + DMS:${NC}    install the desktop and set it up for you (an existing niri config is left alone)"
        if (( NEED_LOGIN_SCREEN )); then
            echo "               no login screen found, so SDDM is installed and turned on for the next boot"
        fi
        if profile_includes_gaming; then
            echo "               Steam games and gamescope get FreeSync/VRR while on screen"
        fi
    else
        echo "${BOLD}niri + DMS:${NC}    no"
    fi
    if profile_includes_gaming; then
        echo "${BOLD}multilib:${NC}      enabled (needed for Steam and 32-bit games)"
    fi
    echo
    show_tweaks
    echo
    echo "${BOLD}${#NATIVE_PACKAGES[@]} system packages:${NC}"
    printf '%s ' "${NATIVE_PACKAGES[@]}" | fmt -w 76 | sed 's/^/  /'
    echo
    echo "${BOLD}${#FLATPAK_PACKAGES[@]} Flatpak apps:${NC}"
    if (( ${#FLATPAK_PACKAGES[@]} )); then
        printf '%s ' "${FLATPAK_PACKAGES[@]}" | fmt -w 76 | sed 's/^/  /'
    fi
    echo
    show_aur_plan

    if ! ask_yes_no "Start the installation?" y; then
        echo "Nothing was changed."
        exit 0
    fi
}

# --------------------------------------------------------------------------
# System setup (before installing packages)
# --------------------------------------------------------------------------

enable_multilib() {
    if ! profile_includes_gaming; then
        return 0
    fi
    if grep -q '^\[multilib\]' "$PACMAN_CONF"; then
        log "multilib is already enabled"
        return 0
    fi
    backup_file "$PACMAN_CONF"
    if grep -q '^#\[multilib\]' "$PACMAN_CONF"; then
        run sudo sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' "$PACMAN_CONF"
    elif (( DRY_RUN )); then
        run sudo tee -a "$PACMAN_CONF" "<<< [multilib] Include = /etc/pacman.d/mirrorlist"
    else
        # No commented-out section to enable (e.g. a trimmed pacman.conf): add one.
        printf '\n[multilib]\nInclude = /etc/pacman.d/mirrorlist\n' | sudo tee -a "$PACMAN_CONF" >/dev/null
    fi
    log "multilib enabled"
}

tune_pacman() {
    if (( ! APPLY_TWEAKS )); then
        return 0
    fi
    backup_file "$PACMAN_CONF"
    run sudo sed -i -E \
        -e 's/^#(Color)[[:space:]]*$/\1/' \
        -e 's/^#(VerbosePkgLists)[[:space:]]*$/\1/' \
        -e 's/^#?ParallelDownloads.*/ParallelDownloads = 10/' \
        "$PACMAN_CONF"

    # Add any setting that wasn't in the file at all, under [options].
    local line
    if (( ! DRY_RUN )); then
        for line in "Color" "VerbosePkgLists" "ParallelDownloads = 10"; do
            if ! grep -q "^${line%% *}" "$PACMAN_CONF"; then
                sudo sed -i "/^\[options\]/a $line" "$PACMAN_CONF"
            fi
        done
    fi
    log "pacman: colour, 10 parallel downloads, detailed package lists"
}

configure_pacman() {
    section_header "Configuring pacman"
    enable_multilib
    tune_pacman
}

configure_makepkg() {
    if (( ! APPLY_TWEAKS )); then
        return 0
    fi
    # Drop-in file: read after /etc/makepkg.conf, so updates to that file
    # never conflict with these settings.
    write_root_file "$ETC_DIR/makepkg.conf.d/50-arch-package-installer.conf" <<'EOF'
# Written by arch-package-installer.
# Build AUR packages on all CPU cores and don't make separate debug packages.
MAKEFLAGS="-j$(nproc)"
OPTIONS=("${OPTIONS[@]/#debug/!debug}")
EOF
    log "AUR builds will use all CPU cores"
}

# Keep the nouveau driver out of the initramfs so it can't grab the card
# before the NVIDIA driver loads (Arch Wiki: NVIDIA, "Installation").
prepare_nvidia() {
    if ! nvidia_driver_wanted; then
        return 0
    fi
    local conf="$ETC_DIR/mkinitcpio.conf"
    if [[ -f $conf ]] && grep -qE '^HOOKS=.*[( ]kms[ )]' "$conf"; then
        section_header "Preparing for the NVIDIA Driver"
        backup_file "$conf"
        run sudo sed -i -E '/^HOOKS=/ s/ kms([ )])/\1/' "$conf"
        CHANGED_MKINITCPIO=1
        log "Removed the kms hook from $conf"
    fi
}

setup_mirrors() {
    if (( SKIP_MIRRORS )); then
        return 0
    fi
    section_header "Updating Package Mirrors"

    if ! command_exists reflector; then
        progress "Installing reflector (this also updates the system)..."
        # -Syu rather than -Sy: installing after only syncing risks a partial upgrade.
        if ! run sudo pacman -Syu --needed --noconfirm reflector; then
            error_log "Couldn't install reflector; keeping the current mirror list"
            return 0
        fi
    fi

    backup_file "$MIRRORLIST"

    local -a args
    mapfile -t args < <(reflector_args)
    progress "Ranking mirrors (${MIRROR_COUNTRY:-worldwide}); this can take a minute..."
    if run sudo reflector "${args[@]}" && { (( DRY_RUN )) || [[ -s "$MIRRORLIST" ]]; }; then
        log "Mirror list updated"
    else
        error_log "reflector failed; restoring the previous mirror list"
        run sudo cp -a "$MIRRORLIST.bak-$RUN_STAMP" "$MIRRORLIST"
    fi
}

# One argument per line, shared by the first run and the weekly timer.
reflector_args() {
    if [[ -n $MIRROR_COUNTRY ]]; then
        printf '%s\n' --country "$MIRROR_COUNTRY"
    fi
    printf '%s\n' --protocol https --age 12 --latest 20 --sort rate --save "$MIRRORLIST"
}

setup_chaotic_aur() {
    if (( ! USE_CHAOTIC )); then
        return 0
    fi
    section_header "Setting up the Chaotic-AUR Repository"

    if grep -q '^\[chaotic-aur\]' "$PACMAN_CONF"; then
        log "Chaotic-AUR is already configured"
        return 0
    fi

    # Full fingerprint, not the short key ID, so a look-alike key can't be
    # substituted. (Checked against keyserver.ubuntu.com: Pedro Henrique Lara
    # Campos, the Chaotic-AUR maintainer.)
    local key=EF925EA60F33D0CB85C44AD13056513887B78AEB
    local cdn=https://cdn-mirror.chaotic.cx/chaotic-aur

    progress "Importing the Chaotic-AUR signing key..."
    if ! run sudo pacman-key --recv-key "$key" --keyserver keyserver.ubuntu.com ||
       ! run sudo pacman-key --finger "$key" ||
       ! run sudo pacman-key --lsign-key "$key"; then
        error_log "Couldn't import the Chaotic-AUR key; continuing without Chaotic-AUR"
        USE_CHAOTIC=0
        return 0
    fi

    progress "Installing the Chaotic-AUR keyring and mirror list..."
    if ! run sudo pacman -U --noconfirm "$cdn/chaotic-keyring.pkg.tar.zst" "$cdn/chaotic-mirrorlist.pkg.tar.zst"; then
        error_log "Couldn't install the Chaotic-AUR keyring; continuing without Chaotic-AUR"
        USE_CHAOTIC=0
        return 0
    fi

    backup_file "$PACMAN_CONF"
    if (( DRY_RUN )); then
        run sudo tee -a "$PACMAN_CONF" "<<< [chaotic-aur] Include = /etc/pacman.d/chaotic-mirrorlist"
    else
        printf '\n[chaotic-aur]\nInclude = /etc/pacman.d/chaotic-mirrorlist\n' | sudo tee -a "$PACMAN_CONF" >/dev/null
    fi
    log "Chaotic-AUR added to $PACMAN_CONF"
}

system_upgrade() {
    section_header "Updating the System"
    progress "Syncing package databases and upgrading..."
    run sudo pacman -Syu --noconfirm || die "System upgrade failed"
    log "System is up to date"
}

install_aur_helper() {
    section_header "Installing the AUR Helper"

    run sudo pacman -S --needed --noconfirm base-devel git ||
        die "Couldn't install base-devel and git (needed to build AUR packages)"

    configure_makepkg

    if command_exists "$AUR_HELPER"; then
        log "$AUR_HELPER is already installed"
        return 0
    fi

    # Chaotic-AUR ships ready-built paru and yay.
    if pacman -Si "$AUR_HELPER" >/dev/null 2>&1; then
        progress "Installing $AUR_HELPER from the repositories..."
        run sudo pacman -S --needed --noconfirm "$AUR_HELPER" || die "Failed to install $AUR_HELPER"
    else
        progress "Building $AUR_HELPER from the AUR..."
        TEMP_DIR=$(mktemp -d)
        run git clone --depth 1 "https://aur.archlinux.org/$AUR_HELPER.git" "$TEMP_DIR/$AUR_HELPER" ||
            die "Failed to download $AUR_HELPER from the AUR"
        run env -C "$TEMP_DIR/$AUR_HELPER" makepkg -si --noconfirm ||
            die "Failed to build $AUR_HELPER"
    fi

    if (( ! DRY_RUN )) && ! command_exists "$AUR_HELPER"; then
        die "$AUR_HELPER was installed but can't be found on PATH"
    fi
    log "$AUR_HELPER installed"
}

# --------------------------------------------------------------------------
# Installing packages
# --------------------------------------------------------------------------

pacman_install() {
    run sudo pacman -S --needed --noconfirm "$@"
}

aur_install() {
    if (( AUR_REVIEW )); then
        # The helper shows each build script and asks before building it.
        case $AUR_HELPER in
            paru) run paru -S --needed "$@" ;;
            yay)  run yay -S --needed --answerdiff All --answerclean None --answeredit None "$@" ;;
        esac
        return
    fi
    case $AUR_HELPER in
        paru) run paru -S --needed --noconfirm --skipreview "$@" ;;
        yay)  run yay -S --needed --noconfirm --answerdiff None --answerclean None --answeredit None "$@" ;;
    esac
}

flatpak_install() {
    run sudo flatpak install -y --noninteractive flathub "$@"
}

# install_all LABEL INSTALLER PACKAGES...
# Installs everything in one go. If that fails, retries one package at a time
# so a single bad package doesn't stop the rest, and records what failed.
install_all() {
    local label=$1 installer=$2 pkg
    shift 2

    if (( $# == 0 )); then
        log "No $label packages to install"
        return 0
    fi

    progress "Installing $# $label package(s)..."
    if "$installer" "$@"; then
        log "$label packages installed"
        return 0
    fi

    warn "Installing all $label packages at once failed; retrying one at a time to find the problem"
    for pkg in "$@"; do
        if ! "$installer" "$pkg"; then
            FAILED+=("$pkg ($label)")
            error_log "Failed to install $pkg"
        fi
    done
}

install_native_packages() {
    section_header "Installing System Packages"
    split_packages
    if (( DRY_RUN )); then
        warn "Dry run: repos this script would enable (multilib, Chaotic-AUR) aren't active yet, so some of their packages show up as AUR here"
    fi
    install_all "repository" pacman_install "${REPO_PACKAGES[@]}"
    install_all "AUR" aur_install "${AUR_PACKAGES[@]}"

    if (( CHANGED_MKINITCPIO )); then
        progress "Rebuilding the initramfs..."
        if ! run sudo mkinitcpio -P; then
            FAILED+=("initramfs rebuild (run: sudo mkinitcpio -P)")
        fi
    fi
}

install_flatpaks() {
    if (( ${#FLATPAK_PACKAGES[@]} == 0 )); then
        return 0
    fi
    section_header "Installing Flatpak Apps"

    if (( ! DRY_RUN )) && ! command_exists flatpak; then
        error_log "flatpak isn't installed, so no Flatpak apps were installed"
        FAILED+=("all Flatpak apps (flatpak missing)")
        return 0
    fi

    if ! run sudo flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo; then
        error_log "Couldn't add the Flathub remote, so no Flatpak apps were installed"
        FAILED+=("all Flatpak apps (Flathub unavailable)")
        return 0
    fi

    install_all "Flatpak" flatpak_install "${FLATPAK_PACKAGES[@]}"
}

# --------------------------------------------------------------------------
# Snapshots (snapper)
# --------------------------------------------------------------------------

# Create snapper's "root" config. Many installs (archinstall's btrfs layout,
# for example) already mount a separate @snapshots subvolume at /.snapshots,
# which stops snapper from creating its own. The Arch Wiki's fix: unmount it,
# let snapper create the config, delete snapper's nested subvolume, and mount
# the original back. (Arch Wiki: Snapper, "Configuration of snapper and mount
# point".)
create_root_snapper_config() {
    if mountpoint -q /.snapshots; then
        progress "/.snapshots is a separate subvolume; following the Arch Wiki steps to hand it to snapper..."
        run sudo umount /.snapshots || return 1
        if ! run sudo rmdir /.snapshots; then
            run sudo mount /.snapshots
            return 1
        fi
        if ! run sudo snapper -c root create-config /; then
            run sudo mkdir -p /.snapshots
            run sudo mount /.snapshots
            return 1
        fi
        run sudo btrfs subvolume delete /.snapshots || return 1
        run sudo mkdir /.snapshots || return 1
        run sudo mount /.snapshots || return 1
    elif [[ -e /.snapshots ]]; then
        warn "/.snapshots already exists but isn't a mounted subvolume. Set snapper up by hand: https://wiki.archlinux.org/title/Snapper"
        return 1
    else
        run sudo snapper -c root create-config / || return 1
    fi
    run sudo chmod 750 /.snapshots
}

setup_snapshots() {
    if (( ! USE_SNAPPER )); then
        return 0
    fi
    section_header "Setting up Snapshots (snapper)"

    local -a pkgs
    mapfile -t pkgs < <(read_list "$PROFILE_DIR/optional/snapper.txt")
    if [[ $BOOTLOADER == grub ]]; then
        pkgs+=(grub-btrfs inotify-tools)
    fi
    install_all "snapshot" pacman_install "${pkgs[@]}"
    if (( ! DRY_RUN )) && ! is_installed snapper; then
        error_log "snapper didn't install, so snapshots weren't set up"
        return 0
    fi

    if root_test -f "$ETC_DIR/snapper/configs/root"; then
        log "snapper already has a config for /; leaving its settings as they are"
    else
        if ! create_root_snapper_config; then
            FAILED+=("snapper setup (see https://wiki.archlinux.org/title/Snapper)")
            error_log "Couldn't create the snapper config for /"
            return 0
        fi
        # Keep a bounded number of snapshots so they don't fill the disk.
        run sudo snapper -c root set-config \
            TIMELINE_CREATE=yes TIMELINE_CLEANUP=yes \
            TIMELINE_LIMIT_HOURLY=5 TIMELINE_LIMIT_DAILY=7 TIMELINE_LIMIT_WEEKLY=0 \
            TIMELINE_LIMIT_MONTHLY=0 TIMELINE_LIMIT_YEARLY=0 \
            NUMBER_CLEANUP=yes NUMBER_LIMIT=10 NUMBER_LIMIT_IMPORTANT=10 \
            "ALLOW_USERS=$USER_NAME" SYNC_ACL=yes
        log "snapper config created for /"
        enable_unit snapper-timeline.timer snapper
        enable_unit snapper-cleanup.timer snapper
    fi

    if [[ $BOOTLOADER == grub ]]; then
        enable_unit grub-btrfsd.service grub-btrfs
        NEED_GRUB_MKCONFIG=1
    fi

    # Snapper can only be installed after the first system upgrade, so this
    # snapshot is the state after that upgrade, before the profile packages.
    if run sudo snapper -c root create --cleanup-algorithm number --description "arch-package-installer: before installing packages"; then
        log "Took a snapshot of the system before installing packages (after the system upgrade)"
    fi
}

# --------------------------------------------------------------------------
# linux-zen boot entry
# --------------------------------------------------------------------------

set_grub_default_zen() {
    local conf="$ETC_DIR/default/grub"
    local line='GRUB_TOP_LEVEL="/boot/vmlinuz-linux-zen"'
    if ! root_test -f "$conf"; then
        warn "$conf not found; linux-zen will still be in the GRUB menu, but not first"
        NEED_GRUB_MKCONFIG=1
        return 0
    fi
    backup_file "$conf"
    # GRUB_TOP_LEVEL puts this kernel first in the menu, making it the default.
    if grep -qE '^#?GRUB_TOP_LEVEL=' "$conf"; then
        run sudo sed -i -E "s|^#?GRUB_TOP_LEVEL=.*|$line|" "$conf"
    elif (( DRY_RUN )); then
        run sudo tee -a "$conf" "<<< $line"
    else
        printf '\n%s\n' "$line" | sudo tee -a "$conf" >/dev/null
    fi
    NEED_GRUB_MKCONFIG=1
    ZEN_IS_DEFAULT=1
    log "linux-zen will be the default GRUB entry"
}

add_systemd_boot_zen_entry() {
    if (( DRY_RUN )); then
        echo "${BLUE}[dry-run]${NC} copy the standard kernel's systemd-boot entry to arch-zen.conf (pointing at linux-zen) and make it the default"
        return 0
    fi

    local boot entries src content loader
    boot=$(sudo bootctl --print-boot-path 2>/dev/null || true)
    entries="$boot/loader/entries"
    if [[ -z $boot ]] || ! sudo test -d "$entries"; then
        warn "Couldn't find systemd-boot's entries folder"
        MANUAL_STEPS+=("Add a systemd-boot entry for linux-zen (/vmlinuz-linux-zen, /initramfs-linux-zen.img)")
        return 0
    fi

    if ! sudo test -f "$entries/arch-zen.conf"; then
        # Copy the standard kernel's entry so the kernel options (root=,
        # microcode, etc.) stay the same.
        src=$(sudo find "$entries" -maxdepth 1 -name '*.conf' \
                -exec grep -lE '^linux[[:space:]]+/vmlinuz-linux[[:space:]]*$' {} + 2>/dev/null |
              grep -v fallback | head -n 1 || true)
        if [[ -z $src ]]; then
            warn "No systemd-boot entry for the standard kernel found (maybe you use unified kernel images)"
            MANUAL_STEPS+=("Add a systemd-boot entry for linux-zen (/vmlinuz-linux-zen, /initramfs-linux-zen.img)")
            return 0
        fi
        content=$(sudo sed -E \
            -e 's/^title.*/title   Arch Linux (linux-zen)/' \
            -e 's#/vmlinuz-linux([[:space:]]*)$#/vmlinuz-linux-zen\1#' \
            -e 's#/initramfs-linux\.img#/initramfs-linux-zen.img#' \
            "$src")
        write_root_file "$entries/arch-zen.conf" <<<"$content"
    fi

    loader="$boot/loader/loader.conf"
    backup_file "$loader"
    if sudo grep -qE '^default[[:space:]]' "$loader" 2>/dev/null; then
        sudo sed -i -E 's/^default[[:space:]].*/default arch-zen.conf/' "$loader"
    else
        printf 'default arch-zen.conf\n' | sudo tee -a "$loader" >/dev/null
    fi
    ZEN_IS_DEFAULT=1
    log "linux-zen is the default systemd-boot entry (the standard kernel is still in the menu)"
}

configure_zen_boot() {
    if (( ! USE_ZEN )); then
        return 0
    fi
    if (( ! DRY_RUN )) && ! is_installed linux-zen; then
        warn "linux-zen didn't install; boot entries left unchanged"
        return 0
    fi
    section_header "Making linux-zen the Default Kernel"
    case $BOOTLOADER in
        grub)         set_grub_default_zen ;;
        systemd-boot) add_systemd_boot_zen_entry ;;
        *)
            warn "Your boot loader wasn't recognised, so no linux-zen boot entry was added"
            MANUAL_STEPS+=("Add a boot entry for linux-zen: kernel /boot/vmlinuz-linux-zen, initramfs /boot/initramfs-linux-zen.img")
            ;;
    esac
}

update_grub_config() {
    if (( ! NEED_GRUB_MKCONFIG )); then
        return 0
    fi
    progress "Updating the GRUB menu..."
    if run sudo grub-mkconfig -o /boot/grub/grub.cfg; then
        log "GRUB menu updated"
    else
        FAILED+=("GRUB menu update (run: sudo grub-mkconfig -o /boot/grub/grub.cfg)")
    fi
}

# --------------------------------------------------------------------------
# niri + DMS desktop
# --------------------------------------------------------------------------

# write_user_file PATH < content: like write_root_file, for files in your home.
write_user_file() {
    local path=$1 content
    content=$(cat)
    if (( DRY_RUN )); then
        echo "${BLUE}[dry-run]${NC} write $path:"
        local line
        while IFS= read -r line; do
            echo "      $line"
        done <<<"$content"
        return 0
    fi
    if [[ -f $path && "$(cat "$path")" == "$content" ]]; then
        return 0
    fi
    if [[ -f $path ]]; then
        cp -a "$path" "$path.bak-$RUN_STAMP"
        log "Backed up $path to $path.bak-$RUN_STAMP"
    fi
    mkdir -p "$(dirname "$path")"
    printf '%s\n' "$content" >"$path"
    log "Wrote $path"
}

# Steam games and gamescope get variable refresh rate (FreeSync / G-Sync) while
# they're on screen; the desktop keeps a steady refresh rate. This only takes
# effect on outputs with VRR set to "on demand", which is left to you, since
# the script can't know which monitor supports it.
setup_niri_gaming() {
    local niri_dir=$1
    write_user_file "$niri_dir/gaming.kdl" <<'EOF'
// Written by arch-package-installer. Safe to edit.
// Steam games and gamescope get variable refresh rate while they're on screen.
// Needs "variable-refresh-rate on-demand=true" on the output (DMS Settings > Displays).
window-rule {
    match app-id=r#"^steam_app_"#
    match app-id="gamescope"
    variable-refresh-rate true
}
EOF
    if [[ -f $niri_dir/config.kdl ]] && grep -q '"gaming.kdl"' "$niri_dir/config.kdl"; then
        :   # already included
    elif (( DRY_RUN )); then
        echo "${BLUE}[dry-run]${NC} add 'include optional=true \"gaming.kdl\"' to $niri_dir/config.kdl"
    elif [[ -f $niri_dir/config.kdl ]]; then
        printf '\n// Gaming tweaks (arch-package-installer)\ninclude optional=true "gaming.kdl"\n' >>"$niri_dir/config.kdl"
        log "niri config now includes gaming.kdl"
    fi
    MANUAL_STEPS+=("For FreeSync/VRR in games on niri: DMS Settings (Super+,) > Displays, set variable refresh rate to \"on demand\" for your monitor, and turn on FreeSync/Adaptive Sync in the monitor's own menu")
}

setup_niri_dms() {
    if (( ! USE_NIRI )); then
        return 0
    fi
    section_header "Setting Up niri and DMS"

    if (( ! DRY_RUN )) && ! { command_exists niri && command_exists dms; }; then
        error_log "niri or DMS didn't install, so the desktop wasn't set up"
        FAILED+=("niri + DMS setup (niri or dux-shell missing)")
        return 0
    fi
    if (( ! DRY_RUN )) && ! is_installed dux-qt-runtime; then
        warn "dux-qt-runtime didn't install; DMS won't start without it (install it from the AUR: $AUR_HELPER -S dux-qt-runtime)"
    fi

    local niri_dir="$HOME/.config/niri"
    if [[ -f $niri_dir/config.kdl ]] && grep -q 'dms/' "$niri_dir/config.kdl"; then
        log "niri is already set up for DMS; leaving its config as it is"
    elif [[ -f $niri_dir/config.kdl ]]; then
        warn "You already have a niri config without DMS, so it was left alone"
        MANUAL_STEPS+=("To switch your niri config to DMS's: dms setup headless --compositor niri --terminal ghostty --force (it backs up your current config first)")
    else
        # Writes ~/.config/niri/config.kdl and dms/*.kdl, a themed ghostty
        # config, and makes niri start DMS through systemd.
        progress "Writing the niri and DMS configuration..."
        if run dms setup headless --compositor niri --terminal ghostty --skip-existing; then
            log "niri is set up for DMS"
        else
            error_log "DMS couldn't write its niri configuration"
            FAILED+=("niri + DMS configuration (run: dms setup)")
            return 0
        fi
    fi

    if profile_includes_gaming; then
        setup_niri_gaming "$niri_dir"
    fi

    if (( ! DRY_RUN )) && [[ -f $niri_dir/config.kdl ]]; then
        if niri validate -c "$niri_dir/config.kdl" >/dev/null 2>&1; then
            log "niri config is valid"
        else
            error_log "niri reports an error in $niri_dir/config.kdl (check with: niri validate)"
            FAILED+=("niri config check (run: niri validate)")
        fi
    fi

    if (( NEED_LOGIN_SCREEN )); then
        # Enabled but not started: starting it now would replace the screen
        # you're running this script on.
        if (( ! DRY_RUN )) && ! is_installed sddm; then
            warn "SDDM didn't install; you'll need a login screen to start niri"
        elif run sudo systemctl enable sddm.service; then
            log "SDDM login screen will start on the next boot"
        else
            FAILED+=("sddm.service (login screen)")
        fi
    fi
}

# --------------------------------------------------------------------------
# System tweaks (after installing packages)
# --------------------------------------------------------------------------

# enable_unit UNIT PACKAGE: enable and start a service if its package is installed.
enable_unit() {
    local unit=$1 pkg=$2
    if (( ! DRY_RUN )) && ! is_installed "$pkg"; then
        warn "Skipping $unit: $pkg isn't installed"
        return 0
    fi
    if run sudo systemctl enable --now "$unit"; then
        log "Enabled $unit"
    else
        FAILED+=("$unit (service)")
        error_log "Couldn't enable $unit"
    fi
}

add_to_group() {
    local group=$1
    if (( ! DRY_RUN )) && ! getent group "$group" >/dev/null; then
        warn "Group $group doesn't exist; skipping"
        return 0
    fi
    if id -nG "$USER_NAME" | tr ' ' '\n' | grep -qx "$group"; then
        return 0
    fi
    if run sudo usermod -aG "$group" "$USER_NAME"; then
        log "Added $USER_NAME to the $group group"
        NEED_RELOGIN=1
    else
        FAILED+=("adding you to the $group group")
    fi
}

setup_zram() {
    if (( ! DRY_RUN )) && ! is_installed zram-generator; then
        warn "zram-generator isn't installed; skipping zram"
        return 0
    fi
    local conf="$ETC_DIR/systemd/zram-generator.conf"
    if [[ -f $conf ]]; then
        log "zram is already configured ($conf); leaving it as is"
        return 0
    fi
    write_root_file "$conf" <<'EOF'
# Compressed swap in RAM. See https://wiki.archlinux.org/title/Zram
[zram0]
zram-size = min(ram / 2, 8192)
compression-algorithm = zstd
EOF
    # Recommended for swap on zram (Arch Wiki: Zram, "Optimizing swap on zram").
    write_root_file "$ETC_DIR/sysctl.d/99-vm-zram-parameters.conf" <<'EOF'
vm.swappiness = 180
vm.watermark_boost_factor = 0
vm.watermark_scale_factor = 125
vm.page-cluster = 0
EOF
    run sudo systemctl daemon-reload
    if run sudo systemctl start systemd-zram-setup@zram0.service; then
        log "zram swap is on"
    else
        warn "zram will start after a reboot"
    fi
    run sudo sysctl --system >/dev/null
}

setup_mirror_timer() {
    if (( SKIP_MIRRORS )); then
        return 0
    fi
    # Same options as the first run, written as "--flag value" pairs.
    reflector_args | paste -d ' ' - - | write_root_file "$ETC_DIR/xdg/reflector/reflector.conf"
    enable_unit reflector.timer reflector
}

setup_firewall() {
    if (( ! DRY_RUN )) && ! is_installed ufw; then
        warn "ufw isn't installed; skipping the firewall"
        return 0
    fi
    # Keep remote access working if this machine is reached over SSH.
    if systemctl is-active --quiet sshd 2>/dev/null; then
        run sudo ufw allow ssh
    fi
    run sudo ufw default deny incoming
    run sudo ufw default allow outgoing
    # Let virtual machines on libvirt's default network reach DHCP, DNS
    # and the internet.
    run sudo ufw allow in on virbr0
    run sudo ufw route allow in on virbr0
    run sudo ufw route allow out on virbr0
    # LocalSend (in the base Flatpak list) finds and talks to other devices
    # on port 53317, over both UDP and TCP. Only open it to local networks
    # (private IPv4 ranges, IPv6 link-local and unique-local), not to anyone
    # on a public Wi-Fi or the internet.
    local net proto
    for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16 fe80::/10 fc00::/7; do
        for proto in udp tcp; do
            run sudo ufw allow from "$net" to any port 53317 proto "$proto" comment LocalSend
        done
    done
    if run sudo ufw --force enable; then
        log "Firewall on: incoming connections blocked, outgoing allowed"
    else
        FAILED+=("enabling the ufw firewall")
    fi
    enable_unit ufw.service ufw
}

apply_system_tweaks() {
    if (( ! APPLY_TWEAKS )); then
        return 0
    fi
    section_header "Applying System Tweaks"

    setup_zram
    enable_unit fstrim.timer util-linux
    enable_unit paccache.timer pacman-contrib
    enable_unit cronie.service cronie
    setup_mirror_timer

    if (( HAS_BLUETOOTH )); then
        enable_unit bluetooth.service bluez
    fi
    if (( IS_LAPTOP )); then
        enable_unit power-profiles-daemon.service power-profiles-daemon
    fi

    if profile_includes_gaming; then
        add_to_group gamemode
    fi

    if profile_includes_workstation; then
        enable_unit docker.service docker
        add_to_group docker
        enable_unit libvirtd.service libvirt
        add_to_group libvirt
        if (( DRY_RUN )) || is_installed libvirt; then
            run sudo virsh net-autostart default || warn "Couldn't set libvirt's default network to start automatically"
        fi
        enable_unit cups.service cups
        setup_firewall
    fi
}

# --------------------------------------------------------------------------
# Summary
# --------------------------------------------------------------------------

show_summary() {
    section_header "Summary"

    if (( ${#FAILED[@]} )); then
        echo "${YELLOW}${BOLD}Finished, but ${#FAILED[@]} item(s) failed:${NC}"
        printf '  %s\n' "${FAILED[@]}"
        echo
        echo "Search the log for the error messages: $LOG_FILE"
    else
        echo "${GREEN}${BOLD}✨ Everything installed successfully! ✨${NC}"
    fi

    if (( ${#MANUAL_STEPS[@]} )); then
        echo
        echo "${YELLOW}${BOLD}Please do these by hand:${NC}"
        printf '  • %s\n' "${MANUAL_STEPS[@]}"
    fi

    echo
    echo "${BOLD}Next steps:${NC}"
    echo "  • Reboot so new drivers, microcode and settings take effect."
    if (( NEED_RELOGIN )); then
        echo "  • You were added to new groups; they apply after you log in again (a reboot does this)."
    fi
    if (( ! APPLY_TWEAKS )) && profile_includes_workstation; then
        echo "  • Services are installed but not turned on. For example:"
        echo "      sudo systemctl enable --now docker libvirtd cups ufw"
    fi
    if profile_includes_workstation && (( APPLY_TWEAKS )); then
        echo "  • Note: the docker group gives root-level access. Remove yourself with"
        echo "      sudo gpasswd -d $USER_NAME docker   if you'd rather use sudo for Docker."
    fi
    if has_gpu nvidia && (( ! NVIDIA_SUPPORTED )); then
        echo "  • Your NVIDIA card needs the legacy driver: https://wiki.archlinux.org/title/NVIDIA"
    fi
    if (( USE_NIRI )); then
        echo "  • niri + DMS: pick the \"niri\" session at the login screen. Start with"
        echo "    Super+Space (apps), Super+Shift+/ (all shortcuts), Super+, (DMS settings)"
        echo "    and Super+Y (wallpapers; colours follow the wallpaper)."
    fi
    if (( ZEN_IS_DEFAULT )); then
        echo "  • linux-zen is the default kernel. If it ever won't boot, pick the standard"
        echo "    \"Arch Linux\" entry in the boot menu. Check which is running with: uname -r"
    fi
    if (( USE_SNAPPER )); then
        echo "  • Snapshots: list them with  snapper -c root list"
        if [[ $BOOTLOADER == grub ]]; then
            echo "    To undo a bad update, boot a snapshot from the GRUB menu, then see"
        else
            echo "    To undo a bad update, see"
        fi
        echo "    https://wiki.archlinux.org/title/Snapper#Restoring_/_to_its_previous_snapshot"
    fi
    echo "  • Log: $LOG_FILE"

    if (( ${#FAILED[@]} )); then
        return 1
    fi
}

# --------------------------------------------------------------------------
# Main
# --------------------------------------------------------------------------

main() {
    parse_args "$@"

    mkdir -p "$LOG_DIR"
    exec > >(tee -a "$LOG_FILE") 2>&1
    trap cleanup EXIT
    trap 'on_error "$LINENO" "$BASH_COMMAND"' ERR

    print_header
    if (( DRY_RUN )); then
        warn "Dry run: nothing will be changed"
    fi

    section_header "Checking System Requirements"
    check_system_requirements

    section_header "Choosing What to Install"
    choose_profile
    choose_aur_helper
    choose_mirror_country
    choose_chaotic
    choose_snapper
    choose_zen
    choose_niri
    detect_bootloader
    detect_hardware
    load_packages
    show_plan

    start_sudo_keepalive
    configure_pacman
    prepare_nvidia
    setup_mirrors
    setup_chaotic_aur
    system_upgrade
    install_aur_helper
    setup_snapshots
    install_native_packages
    install_flatpaks
    setup_niri_dms
    configure_zen_boot
    update_grub_config
    apply_system_tweaks

    if ! show_summary; then
        exit 1
    fi
}

main "$@"
