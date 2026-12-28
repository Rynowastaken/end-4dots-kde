#!/usr/bin/env bash
# Installs KDE-Rounded-Corners and a pacman hook that rebuilds it when KWin updates.
#   sudo ./install.sh              install
#   sudo ./install.sh --uninstall  remove everything again
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
base=/usr/local/lib/kwin-rounded-corners
hook=/etc/pacman.d/hooks/kwin-rounded-corners.hook

(( EUID == 0 )) || { echo "Run this with sudo." >&2; exit 1; }

if [[ ${1:-} == --uninstall ]]; then
    if [[ -f $base/manifest ]]; then
        while IFS= read -r file; do rm -f -- "$file"; done < "$base/manifest"
    fi
    rm -f "$hook"
    rm -rf "$base"
    echo "Removed. It stays loaded until you log out."
    exit 0
fi

if pacman -Qq kwin-effect-rounded-corners &> /dev/null; then
    echo "The kwin-effect-rounded-corners package is installed; remove it first." >&2
    exit 1
fi

install -d -m 755 "$base"
rm -rf "$base/source"
tar -xzf "$here"/KDE-Rounded-Corners-*.tar.gz -C "$base" --no-same-owner
install -m 755 "$here/rebuild.sh" "$base/rebuild.sh"
"$base/rebuild.sh"
install -D -m 644 "$here/kwin-rounded-corners.hook" "$hook"
echo "Update hook installed: $hook"
