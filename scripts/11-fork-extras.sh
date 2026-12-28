#!/usr/bin/env bash
# 11-fork-extras.sh — What this fork adds on top of end-4dots-kde.
#   - Packages for the helper services
#   - Super key helper (tap: app menu, hold: workspace numbers, scroll: switch workspace)
#   - KWin settings: blur, workspaces on the main screen only, rounded corners
#   - Shortcuts: KDE's own plus a keyd config that runs commands in your session
#   - Optionally removes the default Plasma panels
# Can also be run on its own, after setup.sh: bash scripts/11-fork-extras.sh

set -uo pipefail

BUNDLE_DIR="${BUNDLE_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
SRC_DIR="$BUNDLE_DIR/src"
II_SCRIPTS="$HOME/.config/quickshell/ii/scripts"
if [[ -z "${BASE_DISTRO:-}" ]]; then
    if command -v pacman >/dev/null 2>&1; then BASE_DISTRO=arch; else BASE_DISTRO=fedora; fi
fi

failed=0
fail() { echo -e "  \033[0;31m[WARN] $*\033[0m"; failed=1; }

# ── Packages ──────────────────────────────────────────────────────────────────
echo "  Installing packages..."
if [[ "$BASE_DISTRO" == "arch" ]]; then
    sudo pacman -S --needed --noconfirm \
        python-evdev python-dbus python-gobject python-pillow \
        kpipewire kdeplasma-addons ydotool flameshot spectacle keyd \
        base-devel cmake extra-cmake-modules qt6-tools vulkan-headers \
        || fail "Some packages could not be installed."
else
    sudo dnf install -y \
        python3-evdev python3-dbus python3-gobject python3-pillow \
        kpipewire kdeplasma-addons ydotool flameshot spectacle \
        || fail "Some packages could not be installed."
fi

# ── Super key helper ──────────────────────────────────────────────────────────
echo "  Starting the Super key helper..."
systemctl --user daemon-reload
systemctl --user enable qs-launcher-dbus.service || fail "Could not enable qs-launcher-dbus."
systemctl --user restart qs-launcher-dbus.service || fail "Could not start qs-launcher-dbus."

# ── KWin ──────────────────────────────────────────────────────────────────────
echo "  Applying KWin settings..."
kwin() { kwriteconfig6 --file kwinrc --group "$1" --key "$2" -- "$3"; }
kwin Plugins blurEnabled true
kwin Plugins contrastEnabled true
kwin Plugins virtualdesktopsonlyonprimaryEnabled true
kwin org.kde.kdecoration2 BorderSizeAuto false
kwin org.kde.kdecoration2 BorderSize None

# ── Rounded corners (also when maximized) ─────────────────────────────────────
kwin Round-Corners Size 18
kwin Round-Corners InactiveCornerRadius 18
for key in OutlineThickness SecondOutlineThickness InactiveOutlineThickness InactiveSecondOutlineThickness; do
    kwin Round-Corners "$key" 0
done
kwin Round-Corners UseSquircleShape false
kwin Round-Corners DisableRoundMaximize false
kwin Round-Corners IncludeNormalWindows true
kwin Round-Corners IncludeDialogs true
kwin Round-Corners Exclusions "quickshell quickshell" # The shell rounds its own panels
if [[ "$BASE_DISTRO" != "arch" ]]; then
    echo "  [SKIP] The rounded corners installer uses a pacman hook. Install KDE-Rounded-Corners yourself:"
    echo "         https://github.com/matinlotfali/KDE-Rounded-Corners"
elif sudo bash "$II_SCRIPTS/kde/rounded-corners/install.sh"; then
    kwin Plugins kwin4_effect_shapecornersEnabled true
else
    fail "Rounded corners were not installed. Everything else still works."
fi

# ── Shortcuts ─────────────────────────────────────────────────────────────────
echo "  Installing shortcuts..."
python3 "$II_SCRIPTS/kde-keybinds/install-kde-keybinds.py" --no-reload || fail "Could not install the KDE shortcuts."
# Super+L locks with the shell's lock screen rather than Plasma's
kwriteconfig6 --file kglobalshortcutsrc --group ksmserver --key "Lock Session" $'none,Screensaver\tMeta+L,Lock Session'
kwriteconfig6 --file kglobalshortcutsrc --group services --group qs-lock.desktop --key _launch "Meta+L"

tmp="$(mktemp -d)"
sed "s|@HOME@|$HOME|g" "$SRC_DIR/keyd/quickshell.conf" > "$tmp/quickshell.conf"
sed "s|@HOME@|$HOME|g; s|@USER@|$(id -un)|g" "$SRC_DIR/keyd/keyd-session-exec" > "$tmp/keyd-session-exec"
if sudo install -D -m 755 "$tmp/keyd-session-exec" /usr/local/bin/keyd-session-exec &&
    sudo install -D -m 644 "$tmp/quickshell.conf" /etc/keyd/quickshell.conf; then
    sudo systemctl enable keyd && sudo systemctl restart keyd || fail "Could not start keyd."
else
    fail "Could not install the keyd config."
fi
rm -rf "$tmp"

# ── Plasma panels ─────────────────────────────────────────────────────────────
echo
echo "  The shell replaces Plasma's panels. Remove every Plasma panel now?"
echo "  Panels you customized would have to be set up again to get them back. [y/N]: "
read -r -t 30 answer || answer="n"
case "${answer,,}" in
    y|yes) bash "$II_SCRIPTS/plasma-hybrid/setup-plasma-hybrid.sh" || fail "Could not remove the Plasma panels." ;;
    *) echo "  → Kept. Remove them later with: bash $II_SCRIPTS/plasma-hybrid/setup-plasma-hybrid.sh" ;;
esac
# The step above binds Super+D to Show Desktop; here it maximizes
kwriteconfig6 --file kglobalshortcutsrc --group kwin --key "Show Desktop" "none,Meta+D,Peek at Desktop"

echo "  Reloading KWin and shortcuts..."
qdbus6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
systemctl --user restart plasma-kglobalaccel.service 2>/dev/null || true

if (( failed )); then
    echo "[WARN] Fork extras finished with problems, listed above."
    exit 1
fi
echo "[OK]  Fork extras installed."
