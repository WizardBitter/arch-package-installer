#!/usr/bin/env bash
#
# Checks that every package named in profiles/ still exists, and comes from
# where we expect:
#   - official repos (including multilib), under its real name; a name that
#     the repos only *provide* (e.g. opencl-icd-loader, provided by ocl-icd)
#     fails, so the profiles use the real package name;
#   - the AUR, only for packages listed in scripts/aur-packages.txt; anything
#     else that has left the repos fails instead of quietly becoming an AUR
#     build;
#   - Flathub, for the *-flatpak.txt lists.
# AUR packages that are orphaned or flagged out of date are reported as
# warnings.
#
# Needs an Arch system (or the archlinux container) with multilib enabled and
# synced, plus curl and jq. Used by .github/workflows/checks.yml.

set -euo pipefail

cd "$(dirname "$0")/.."

# Packages the installer adds by itself, outside the profile files.
EXTRA_PACKAGES=(base-devel git reflector paru yay update-grub nvidia-open nvidia-open-dkms linux-headers
                grub-btrfs inotify-tools sddm)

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
mapfile -t expected_aur < <(read_list scripts/aur-packages.txt | sort -u)

if ! pacman -Slq multilib >/dev/null 2>&1; then
    echo "The multilib repo isn't enabled and synced, so gaming packages can't be checked." >&2
    exit 2
fi

missing=()

# --- Official repos, then the AUR for whatever is left -------------------
mapfile -t not_in_repos < <(comm -23 <(printf '%s\n' "${native[@]}") <(pacman -Slq | sort -u))
echo "${#native[@]} system packages: $(( ${#native[@]} - ${#not_in_repos[@]} )) in the official repos, checking ${#not_in_repos[@]} more"

aur_candidates=()
for pkg in "${not_in_repos[@]}"; do
    [[ -n $pkg ]] || continue
    if provider=$(pacman -Sp --print-format '%n' "$pkg" 2>/dev/null | head -n1) && [[ -n $provider ]]; then
        missing+=("$pkg (the repos only provide it as '$provider'; list '$provider' instead)")
    elif [[ " ${expected_aur[*]} " != *" $pkg "* ]]; then
        missing+=("$pkg (not in the official repos; if the AUR version is intended, add it to scripts/aur-packages.txt)")
    else
        aur_candidates+=("$pkg")
    fi
done

for pkg in "${expected_aur[@]}"; do
    if [[ " ${native[*]} " != *" $pkg "* ]]; then
        echo "Note: $pkg is in scripts/aur-packages.txt but not used anywhere"
    elif pacman -Si "$pkg" >/dev/null 2>&1; then
        echo "Note: $pkg is now in the official repos; it can come off scripts/aur-packages.txt"
    fi
done

if (( ${#aur_candidates[@]} )); then
    args=()
    for pkg in "${aur_candidates[@]}"; do
        args+=(--data-urlencode "arg[]=$pkg")
    done
    if ! aur_json=$(curl -fsSG --retry 3 https://aur.archlinux.org/rpc/v5/info "${args[@]}"); then
        echo "Couldn't reach the AUR, so AUR packages weren't checked." >&2
        exit 2
    fi
    mapfile -t in_aur < <(jq -r '.results[].Name' <<<"$aur_json" | sort -u)
    mapfile -t not_found < <(comm -23 <(printf '%s\n' "${aur_candidates[@]}" | sort -u) <(printf '%s\n' "${in_aur[@]}"))
    for pkg in "${not_found[@]}"; do
        if [[ -n $pkg ]]; then
            missing+=("$pkg (not in the repos or the AUR)")
        fi
    done
    while IFS=$'\t' read -r name problem; do
        [[ -n $name ]] && echo "Warning: AUR package $name $problem"
    done < <(jq -r '.results[] |
        (if .Maintainer == null then [.Name, "has no maintainer (orphaned)"] else empty end),
        (if .OutOfDate then [.Name, "is flagged out of date"] else empty end) | @tsv' <<<"$aur_json")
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
