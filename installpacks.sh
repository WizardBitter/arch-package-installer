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
PACMAN_CONF="${PACMAN_CONF:-/etc/pacman.conf}"
MIRRORLIST="${MIRRORLIST:-/etc/pacman.d/mirrorlist}"

# Options, set by flags or by prompts
PROFILE=""
AUR_HELPER=""
ASSUME_YES=0
DRY_RUN=0
SKIP_MIRRORS=0
USE_CHAOTIC=""        # "" = ask, 1 = yes, 0 = no
MIRROR_COUNTRY=""
COUNTRY_GIVEN=0

# Filled in while running
NATIVE_PACKAGES=()
FLATPAK_PACKAGES=()
REPO_PACKAGES=()
AUR_PACKAGES=()
FAILED=()
TEMP_DIR=""
SUDO_KEEPALIVE_PID=""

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

Installs packages for a new Arch Linux system from the lists in profiles/.

Options:
  -p, --profile NAME      gaming, workstation or both (asked if not given)
  -a, --aur-helper NAME   paru or yay (default: the one already installed,
                          otherwise asked; paru with --yes)
  -c, --country CODES     countries for the mirror list, e.g. US or US,CA
                          (default: asked; worldwide with --yes)
      --no-mirrors        don't update the mirror list with reflector
      --chaotic           add the Chaotic-AUR repository without asking
      --no-chaotic        don't add the Chaotic-AUR repository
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
    if [[ -e $backup ]]; then
        return 0   # already backed up during this run
    fi
    run sudo cp -a "$file" "$backup"
    log "Backed up $file to $backup"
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
    (( DRY_RUN )) && return 0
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
        echo "${YELLOW}  1) Gaming${NC}       Steam, Wine, Proton tools, emulators"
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

profile_includes_gaming() { [[ $PROFILE == gaming || $PROFILE == both ]]; }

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
    (( SKIP_MIRRORS )) && return 0
    if (( ! COUNTRY_GIVEN && ! ASSUME_YES )); then
        echo "${CYAN}Which country (or countries) should mirrors come from?${NC}"
        echo "Use country codes such as US or US,CA. Leave blank to pick the fastest mirrors worldwide."
        read -rp "${BLUE}Country: ${NC}" MIRROR_COUNTRY
    fi
    MIRROR_COUNTRY=${MIRROR_COUNTRY//[[:space:]]/}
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
# Package lists
# --------------------------------------------------------------------------

uses_grub() {
    [[ -f /boot/grub/grub.cfg ]] || pacman -Qq grub >/dev/null 2>&1
}

# Vulkan drivers for the graphics cards in this machine. Read from /sys so it
# works before pciutils (lspci) is installed.
gpu_packages() {
    local vendor_file vendor
    local amd=0 intel=0 nvidia=0
    for vendor_file in /sys/class/drm/card*/device/vendor; do
        [[ -r $vendor_file ]] || continue
        vendor=$(<"$vendor_file")
        case $vendor in
            0x1002) amd=1 ;;
            0x8086) intel=1 ;;
            0x10de) nvidia=1 ;;
        esac
    done
    if (( amd )); then
        echo vulkan-radeon
        echo lib32-vulkan-radeon
    fi
    if (( intel )); then
        echo vulkan-intel
        echo lib32-vulkan-intel
    fi
    if (( nvidia )); then
        if pacman -Qq nvidia-utils >/dev/null 2>&1; then
            echo lib32-nvidia-utils
        else
            warn "NVIDIA card found, but the NVIDIA driver isn't installed. Install it first (see https://wiki.archlinux.org/title/NVIDIA), then run this script again so Steam uses the right Vulkan driver." >&2
        fi
    fi
}

load_packages() {
    local part
    local -a native=() flat=() tmp=()

    for part in $(profile_parts); do
        mapfile -t tmp < <(read_list "$PROFILE_DIR/$part.txt")
        native+=("${tmp[@]}")
        mapfile -t tmp < <(read_list "$PROFILE_DIR/$part-flatpak.txt")
        flat+=("${tmp[@]}")
    done

    if profile_includes_gaming; then
        # Listed before Steam so pacman uses these to satisfy Steam's
        # lib32-vulkan-driver dependency instead of picking one at random.
        mapfile -t tmp < <(gpu_packages)
        native=("${tmp[@]}" "${native[@]}")
    fi

    if uses_grub; then
        native+=(update-grub)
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
        if [[ -n ${in_repo[$pkg]:-} ]]; then
            REPO_PACKAGES+=("$pkg")
        else
            AUR_PACKAGES+=("$pkg")
        fi
    done
}

show_plan() {
    section_header "Installation Plan"
    echo "${BOLD}Profile:${NC}       $PROFILE"
    echo "${BOLD}AUR helper:${NC}    $AUR_HELPER"
    if (( SKIP_MIRRORS )); then
        echo "${BOLD}Mirrors:${NC}       leave as they are"
    else
        echo "${BOLD}Mirrors:${NC}       fastest HTTPS mirrors in ${MIRROR_COUNTRY:-any country}"
    fi
    echo "${BOLD}Chaotic-AUR:${NC}   $( (( USE_CHAOTIC )) && echo yes || echo no )"
    profile_includes_gaming && echo "${BOLD}multilib:${NC}      enabled (needed for Steam and 32-bit games)"
    echo
    echo "${BOLD}${#NATIVE_PACKAGES[@]} system packages:${NC}"
    printf '%s ' "${NATIVE_PACKAGES[@]}" | fmt -w 76 | sed 's/^/  /'
    echo
    echo "${BOLD}${#FLATPAK_PACKAGES[@]} Flatpak apps:${NC}"
    if (( ${#FLATPAK_PACKAGES[@]} )); then
        printf '%s ' "${FLATPAK_PACKAGES[@]}" | fmt -w 76 | sed 's/^/  /'
    fi
    echo

    if ! ask_yes_no "Start the installation?" y; then
        echo "Nothing was changed."
        exit 0
    fi
}

# --------------------------------------------------------------------------
# System setup
# --------------------------------------------------------------------------

enable_multilib() {
    profile_includes_gaming || return 0
    section_header "Enabling the multilib Repository"

    if grep -q '^\[multilib\]' "$PACMAN_CONF"; then
        log "multilib is already enabled"
        return 0
    fi
    if ! grep -q '^#\[multilib\]' "$PACMAN_CONF"; then
        die "Couldn't find the [multilib] section in $PACMAN_CONF. Enable it by hand (https://wiki.archlinux.org/title/Official_repositories#multilib) and run again."
    fi

    backup_file "$PACMAN_CONF"
    run sudo sed -i '/^#\[multilib\]/,/^#Include/ s/^#//' "$PACMAN_CONF"
    log "multilib enabled"
}

setup_mirrors() {
    (( SKIP_MIRRORS )) && return 0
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

    local -a args=(--protocol https --age 12 --latest 20 --sort rate --save "$MIRRORLIST")
    if [[ -n $MIRROR_COUNTRY ]]; then
        args=(--country "$MIRROR_COUNTRY" "${args[@]}")
    fi

    progress "Ranking mirrors (${MIRROR_COUNTRY:-worldwide}); this can take a minute..."
    if run sudo reflector "${args[@]}" && { (( DRY_RUN )) || [[ -s "$MIRRORLIST" ]]; }; then
        log "Mirror list updated"
    else
        error_log "reflector failed; restoring the previous mirror list"
        run sudo cp -a "$MIRRORLIST.bak-$RUN_STAMP" "$MIRRORLIST"
    fi
}

setup_chaotic_aur() {
    (( USE_CHAOTIC )) || return 0
    section_header "Setting up the Chaotic-AUR Repository"

    if grep -q '^\[chaotic-aur\]' "$PACMAN_CONF"; then
        log "Chaotic-AUR is already configured"
        return 0
    fi

    local key=3056513887B78AEB
    local cdn=https://cdn-mirror.chaotic.cx/chaotic-aur

    progress "Importing the Chaotic-AUR signing key..."
    if ! run sudo pacman-key --recv-key "$key" --keyserver keyserver.ubuntu.com ||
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
}

install_flatpaks() {
    (( ${#FLATPAK_PACKAGES[@]} )) || return 0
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

    echo
    echo "${BOLD}Next steps:${NC}"
    echo "  • Reboot so new drivers and services take effect."
    if [[ $PROFILE == workstation || $PROFILE == both ]]; then
        echo "  • Services are installed but not turned on. For example:"
        echo "      sudo systemctl enable --now docker libvirtd cups ufw"
        echo "      sudo usermod -aG docker,libvirt \"\$USER\"   (then log out and back in)"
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
    (( DRY_RUN )) && warn "Dry run: nothing will be changed"

    section_header "Checking System Requirements"
    check_system_requirements

    section_header "Choosing What to Install"
    choose_profile
    choose_aur_helper
    choose_mirror_country
    choose_chaotic
    load_packages
    show_plan

    start_sudo_keepalive
    enable_multilib
    setup_mirrors
    setup_chaotic_aur
    system_upgrade
    install_aur_helper
    install_native_packages
    install_flatpaks

    if ! show_summary; then
        exit 1
    fi
}

main "$@"
