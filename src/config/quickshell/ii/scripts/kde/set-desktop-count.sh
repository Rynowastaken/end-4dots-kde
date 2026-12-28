#!/usr/bin/env bash
# Set the number of KDE virtual desktops through KWin's D-Bus interface.
# Desktops are added and removed at the end; KWin moves windows off removed ones.
# Usage: set-desktop-count.sh <count>
set -euo pipefail

target=${1:?usage: set-desktop-count.sh <count>}
[[ $target =~ ^[0-9]+$ ]] && (( target >= 1 )) || { echo "invalid count: $target" >&2; exit 1; }
(( target <= 25 )) || target=25 # KWin's limit

# Only one instance at a time, so that quick changes don't race each other
exec 9>"${XDG_RUNTIME_DIR:-/tmp}/ii-set-desktop-count.lock"
flock 9

kwin=(org.kde.KWin /VirtualDesktopManager org.kde.KWin.VirtualDesktopManager)
mapfile -t ids < <(busctl --user --json=short get-property "${kwin[@]}" desktops | jq -r '.data | sort_by(.[0]) | .[][1]')
count=${#ids[@]}
(( count > 0 )) || { echo "could not read KWin's desktops" >&2; exit 1; }

for (( i = count; i < target; i++ )); do
    busctl --user call "${kwin[@]}" createDesktop us "$i" "Desktop $((i + 1))"
done
for (( i = count - 1; i >= target; i-- )); do
    busctl --user call "${kwin[@]}" removeDesktop s "${ids[i]}"
done
