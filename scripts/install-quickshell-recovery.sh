#!/usr/bin/env bash
# Install supervision for KDE's existing generated XDG autostart unit.
# No immediate restart: keep the current desktop intact until logout/login.
set -euo pipefail

BUNDLE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$BUNDLE_DIR/src"
UNIT=app-quickshell@autostart.service
CONFIG_DIR="$HOME/.config"

install -d "$CONFIG_DIR/autostart"
cat > "$CONFIG_DIR/autostart/quickshell.desktop" << 'EOF'
[Desktop Entry]
Type=Application
Name=Quickshell
Comment=Start Quickshell (end-4 KDE port - ii config)
Exec=qs -c ii
Icon=quickshell
Hidden=false
NoDisplay=false
X-GNOME-Autostart-enabled=true
X-KDE-AutostartPhase=2
EOF

install -Dm644 "$SRC_DIR/systemd/$UNIT.d/10-recovery.conf" \
    "$CONFIG_DIR/systemd/user/$UNIT.d/10-recovery.conf"
install -Dm755 "$SRC_DIR/bin/qs-restart.sh" "$HOME/.local/bin/qs-restart.sh"
systemctl --user daemon-reload
echo "  [OK] Quickshell recovery configured. Log out and back in to apply."
