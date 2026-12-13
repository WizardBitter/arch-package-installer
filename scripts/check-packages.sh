#!/usr/bin/env bash
#
# Checks that every package named in profiles/ still exists: in the official
# repos (including multilib), the AUR, or Flathub. Arch renames and drops
# packages from time to time; this catches that before a real install does.
#
# Needs an Arch system (or the archlinux container) with multilib enabled and
# synced, plus curl and jq. Used by .github/workflows/checks.yml.

set -euo pipefail

cd "$(dirname "$0")/.."

# Packages the installer adds by itself, outside the profile files.
EXTRA_PACKAGES=(base-devel git reflector paru yay paru-bin yay-bin update-grub nvidia-open nvidia-open-dkms linux-headers
                grub-btrfs inotify-tools)

read_list() {
    sed -e 's/#.*//' -e 's/[[:space:]]//g' "$@" | grep -v '^$' || true
}

mapfile -t native_files < <(find profiles -name '*.txt' ! -name '*-flatpak.txt' | sort)
mapfile -t native < <(
    {
        read_list "${native_files[@]}"
        printf '%s\n' "${EXTRA_PACKAGES[@]}"
    } | sort -u
)
mapfile -t flatpaks < <(read_list profiles/*-flatpak.txt | sort -u)

if ! pacman -Slq multilib >/dev/null 2>&1; then
    echo "The multilib repo isn't enabled and synced, so gaming packages can't be checked." >&2
    exit 2
fi

missing=()

# --- Official repos, then the AUR for whatever is left -------------------
mapfile -t not_in_repos < <(comm -23 <(printf '%s\n' "${native[@]}") <(pacman -Slq | sort -u))
echo "${#native[@]} system packages: $(( ${#native[@]} - ${#not_in_repos[@]} )) in the official repos, checking ${#not_in_repos[@]} in the AUR"

if (( ${#not_in_repos[@]} )); then
    args=()
    for pkg in "${not_in_repos[@]}"; do
        args+=(--data-urlencode "arg[]=$pkg")
    done
    if ! aur_json=$(curl -fsSG --retry 3 https://aur.archlinux.org/rpc/v5/info "${args[@]}"); then
        echo "Couldn't reach the AUR, so AUR packages weren't checked." >&2
        exit 2
    fi
    mapfile -t in_aur < <(jq -r '.results[].Name' <<<"$aur_json" | sort -u)
    mapfile -t not_found < <(comm -23 <(printf '%s\n' "${not_in_repos[@]}") <(printf '%s\n' "${in_aur[@]}"))
    for pkg in "${not_found[@]}"; do
        if [[ -n $pkg ]]; then
            missing+=("$pkg (not in the repos or the AUR)")
        fi
    done
fi

# --- Flathub ------------------------------------------------------------
echo "${#flatpaks[@]} Flatpak apps: checking Flathub"
for app in "${flatpaks[@]}"; do
    status=$(curl -sS --retry 3 -o /dev/null -w '%{http_code}' "https://flathub.org/api/v2/appstream/$app")
    if [[ $status != 200 ]]; then
        missing+=("$app (Flathub returned HTTP $status)")
    fi
done

if (( ${#missing[@]} )); then
    echo
    echo "These packages couldn't be found:"
    printf '  %s\n' "${missing[@]}"
    exit 1
fi
echo "All packages found."
