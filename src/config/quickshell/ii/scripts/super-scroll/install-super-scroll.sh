#!/usr/bin/env bash
# Install global Super+scroll virtual desktop switching for Quickshell ii on KDE Plasma 6 Wayland.
# - Installs extended qs-launcher-dbus.py to ~/.local/bin/qs-launcher-dbus.py
# - Installs /etc/udev/rules.d/70-quickshell-evdev.rules (uaccess ACL -> NO relogin required)
# - Installs & starts systemd user service qs-launcher-dbus.service
# - Does NOT touch R11 kglobalshortcutsrc or R12 Plasma hybrid (background.enable=false / plasmashell)

set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
LOCAL_BIN="${HOME}/.local/bin"
SYSTEMD_USER_DIR="${XDG_CONFIG_HOME}/systemd/user"
UDEV_RULE_DST="/etc/udev/rules.d/70-quickshell-evdev.rules"

DAEMON_SRC=""
for candidate in \
    "${LOCAL_BIN}/qs-launcher-dbus.py" \
    "${SCRIPT_DIR}/../../qs-launcher-dbus.py" \
    "${SCRIPT_DIR}/../../../qs-launcher-dbus.py" \
    "${PWD}/qs-launcher-dbus.py"; do
    if [[ -f "$candidate" ]]; then
        DAEMON_SRC="$(realpath "$candidate")"
        break
    fi
done

UDEV_RULE_SRC="${SCRIPT_DIR}/70-quickshell-evdev.rules"
SERVICE_SRC="${SCRIPT_DIR}/qs-launcher-dbus.service"

log() {
    printf '[super-scroll] %s\n' "$*"
}

if [[ -z "$DAEMON_SRC" ]]; then
    echo "[super-scroll] ERROR: qs-launcher-dbus.py not found next to repo root or CWD." >&2
    exit 1
fi

if ! python3 -c 'import evdev, dbus; from gi.repository import GLib' 2>/dev/null; then
    log "Missing Python deps (python-evdev / python-dbus / python-gobject). Installing via pacman..."
    sudo pacman -S --needed --noconfirm python-evdev python-dbus python-gobject
fi

mkdir -p "$LOCAL_BIN" "$SYSTEMD_USER_DIR"
[[ "$DAEMON_SRC" -ef "${LOCAL_BIN}/qs-launcher-dbus.py" ]] || install -m 755 "$DAEMON_SRC" "${LOCAL_BIN}/qs-launcher-dbus.py"
log "Installed ${LOCAL_BIN}/qs-launcher-dbus.py"

if [[ -f "$UDEV_RULE_SRC" ]]; then
    log "Installing udev uaccess rule to ${UDEV_RULE_DST} (no relogin needed)..."
    sudo install -m 644 "$UDEV_RULE_SRC" "$UDEV_RULE_DST"
    sudo udevadm control --reload-rules
    sudo udevadm trigger --subsystem-match=input
    sleep 0.5
else
    echo "[super-scroll] ERROR: Missing ${UDEV_RULE_SRC}" >&2
    exit 1
fi

READABLE_COUNT="$(python3 -c 'import evdev; print(len(evdev.list_devices()))' 2>/dev/null || echo 0)"
if [[ "${READABLE_COUNT}" -eq 0 ]]; then
    log "uaccess did not grant immediate access (possibly non-seat/remote session)."
    if command -v setfacl >/dev/null 2>&1; then
        log "Applying immediate ACL fallback via setfacl (no relogin needed for current boot)..."
        sudo setfacl -m "u:${USER}:r" /dev/input/event* || true
        READABLE_COUNT="$(python3 -c 'import evdev; print(len(evdev.list_devices()))' 2>/dev/null || echo 0)"
    fi
    if [[ "${READABLE_COUNT}" -eq 0 ]]; then
        log "WARN: Still 0 readable /dev/input/event* devices. Add user to input group and relogin:"
        log "  sudo usermod -aG input ${USER}"
    fi
fi
log "Readable evdev input devices: ${READABLE_COUNT}"

if [[ -f "$SERVICE_SRC" ]]; then
    install -m 644 "$SERVICE_SRC" "${SYSTEMD_USER_DIR}/qs-launcher-dbus.service"
    systemctl --user daemon-reload
    systemctl --user stop qs-launcher-dbus.service 2>/dev/null || true
    pkill -f "qs-launcher-dbus\.py" 2>/dev/null || true
    systemctl --user enable --now qs-launcher-dbus.service
    log "Started systemd user service qs-launcher-dbus.service"
    systemctl --user --no-pager --lines=12 status qs-launcher-dbus.service || true
else
    echo "[super-scroll] ERROR: Missing ${SERVICE_SRC}" >&2
    exit 1
fi