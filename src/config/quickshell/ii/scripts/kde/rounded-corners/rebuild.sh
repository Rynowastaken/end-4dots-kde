#!/usr/bin/env bash
# Builds KDE-Rounded-Corners for the installed KWin and installs it.
# KWin only loads effects built for its exact version, so the pacman hook runs
# this after every KWin update. It never downloads anything.
# Installed as /usr/local/lib/kwin-rounded-corners/rebuild.sh
set -euo pipefail

base=/usr/local/lib/kwin-rounded-corners
manifest=$base/manifest
log=/var/log/kwin-rounded-corners.log

(( EUID == 0 )) || { echo "Run this with sudo." >&2; exit 1; }

work=$(mktemp -d /var/tmp/kwin-rounded-corners.XXXXXX)
trap 'rm -rf "$work"' EXIT
chown nobody: "$work"

# Compile as an unprivileged user; only copying the result needs root
as_nobody() { setpriv --reuid=nobody --regid=nobody --clear-groups env -i PATH=/usr/bin HOME="$work" "$@"; }

echo "Building KDE-Rounded-Corners for KWin..."
if ! {
    as_nobody cmake -S "$base/source" -B "$work/build" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_INSTALL_PREFIX=/usr -DBUILD_TESTING=OFF &&
    as_nobody cmake --build "$work/build" -j "$(nproc)" &&
    as_nobody DESTDIR="$work/stage" cmake --install "$work/build"
} > "$log" 2>&1; then
    echo "Could not build KDE-Rounded-Corners for this KWin version." >&2
    echo "Windows will have square corners until its source is updated. Log: $log" >&2
    exit 1
fi

# Put files in place by renaming: KWin may be using the old ones right now, and
# overwriting a loaded plugin in place would crash it.
new_manifest=$(mktemp "$base/manifest.XXXXXX")
while IFS= read -r -d '' file; do
    target=/${file#"$work/stage/"}
    case $target in
        /usr/lib/qt6/plugins/kwin/effects/*.so) mode=755 ;;
        /usr/share/kwin/shaders/shapecorners* | /usr/share/locale/*.mo) mode=644 ;;
        *) echo "Skipping unexpected file $target" >&2; continue ;;
    esac
    install -D -o root -g root -m "$mode" "$file" "$target.new"
    mv -f "$target.new" "$target"
    echo "$target" >> "$new_manifest"
done < <(find "$work/stage" -type f -print0)
mv -f "$new_manifest" "$manifest"
chmod 644 "$manifest"
echo "Installed. It takes effect the next time KWin starts."
