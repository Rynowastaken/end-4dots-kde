#!/usr/bin/env bash
# Configure KDE Plasma 6 + Quickshell ii hybrid desktop:
# - Keeps plasmashell running for the desktop containment (wallpaper, icons, widgets, right-click menu)
# - Removes redundant Plasma panels (taskbars) so Quickshell Bar + Dock are the only panels
# - Disables Quickshell's background/desktop layer (.background.enable = false)
# - Ensures Super+D (Meta+D) is bound to KWin's "Show Desktop" (Peek at Desktop)
# - Optionally syncs Quickshell's Material You theme with the current Plasma wallpaper (--sync-wallpaper)

set -euo pipefail

XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
SHELL_CONFIG_FILE="$XDG_CONFIG_HOME/illogical-impulse/config.json"
SWITCHWALL_SCRIPT="$XDG_CONFIG_HOME/quickshell/ii/scripts/colors/switchwall.sh"
APPLETSRC="$XDG_CONFIG_HOME/plasma-org.kde.plasma.desktop-appletsrc"
KGLOBALRC="$XDG_CONFIG_HOME/kglobalshortcutsrc"

CHECK_ONLY=0
KEEP_PANELS=0
SYNC_WALLPAPER=0

usage() {
    cat <<'EOF'
Usage: setup-plasma-hybrid.sh [OPTIONS]

Options:
  --check           Inspect current Plasma/Quickshell hybrid state without modifying anything
  --keep-panels     Keep existing Plasma panels instead of removing them
  --sync-wallpaper  Read current Plasma desktop wallpaper and run switchwall.sh to sync Quickshell colors
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --check)
            CHECK_ONLY=1
            shift
            ;;
        --keep-panels)
            KEEP_PANELS=1
            shift
            ;;
        --sync-wallpaper)
            SYNC_WALLPAPER=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

log() {
    printf '[plasma-hybrid] %s\n' "$*"
}

warn() {
    printf '[plasma-hybrid] WARN: %s\n' "$*" >&2
}

ensure_plasmashell_running() {
    local unit="plasma-plasmashell.service"
    local load_state=""
    if command -v systemctl &>/dev/null; then
        load_state="$(systemctl --user show -p LoadState --value "$unit" 2>/dev/null || true)"
        if [[ "$load_state" == "masked" ]]; then
            if [[ "$CHECK_ONLY" -eq 1 ]]; then
                warn "$unit is masked (plasmashell will not auto-start)"
            else
                log "Unmasking $unit..."
                systemctl --user unmask "$unit"
            fi
        fi
    fi

    if pgrep -x plasmashell >/dev/null 2>&1; then
        log "plasmashell is running (PID: $(pgrep -x plasmashell | tr '\n' ' ' | xargs))."
        return 0
    fi

    if [[ "$CHECK_ONLY" -eq 1 ]]; then
        warn "plasmashell is NOT running."
        return 0
    fi

    log "Starting plasmashell..."
    if command -v systemctl &>/dev/null && systemctl --user list-unit-files "$unit" >/dev/null 2>&1; then
        systemctl --user start "$unit" || true
    fi
    if ! pgrep -x plasmashell >/dev/null 2>&1; then
        if command -v kstart &>/dev/null; then
            kstart -- plasmashell >/dev/null 2>&1 &
        else
            nohup plasmashell >/dev/null 2>&1 &
        fi
    fi

    # Wait up to 10s for org.kde.plasmashell on D-Bus
    if command -v qdbus6 &>/dev/null; then
        for _ in $(seq 1 20); do
            if qdbus6 org.kde.plasmashell /PlasmaShell >/dev/null 2>&1; then
                log "plasmashell D-Bus interface is ready."
                return 0
            fi
            sleep 0.5
        done
        warn "Timed out waiting for org.kde.plasmashell on D-Bus."
    fi
}

remove_plasma_panels() {
    if ! command -v qdbus6 &>/dev/null; then
        warn "qdbus6 not found; cannot inspect or remove Plasma panels."
        return 0
    fi
    if ! qdbus6 org.kde.plasmashell /PlasmaShell >/dev/null 2>&1; then
        warn "org.kde.plasmashell is not reachable on D-Bus; skipping panel check."
        return 0
    fi

    local counts
    counts="$(qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
        print('PANELS=' + panels().length + ' DESKTOPS=' + desktops().length);
    " 2>/dev/null | tr -d '\r' || true)"
    log "Plasma containments: ${counts:-unknown}"

    if [[ "$CHECK_ONLY" -eq 1 || "$KEEP_PANELS" -eq 1 ]]; then
        return 0
    fi

    log "Removing redundant Plasma panels (preserving desktop containments, icons, widgets, and wallpaper)..."
    qdbus6 org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript "
        var ps = panels();
        for (var i = 0; i < ps.length; i++) {
            ps[i].remove();
        }
    " >/dev/null
    log "Plasma panels removed."
}

configure_super_d_shortcut() {
    local current_binding=""
    if command -v kreadconfig6 &>/dev/null; then
        current_binding="$(kreadconfig6 --file kglobalshortcutsrc --group kwin --key "Show Desktop" 2>/dev/null || true)"
    fi
    log "Current [kwin] Show Desktop binding: ${current_binding:-<unset>}"

    if [[ -f "$KGLOBALRC" ]]; then
        local conflicts
        conflicts="$(grep -nE 'Meta\+D' "$KGLOBALRC" | grep -v '^.*Show Desktop=' || true)"
        if [[ -n "$conflicts" ]]; then
            warn "Other Meta+D entries found in $KGLOBALRC (verify they do not steal Super+D):"
            printf '%s\n' "$conflicts" >&2
        fi
    fi

    if [[ "$CHECK_ONLY" -eq 1 ]]; then
        return 0
    fi

    if ! command -v kwriteconfig6 &>/dev/null; then
        warn "kwriteconfig6 not found; cannot set [kwin] Show Desktop=Meta+D."
        return 0
    fi

    log "Ensuring [kwin] Show Desktop is bound to Meta+D..."
    kwriteconfig6 --file kglobalshortcutsrc --group kwin --key "Show Desktop" "Meta+D,Meta+D,Peek at Desktop"

    if command -v qdbus6 &>/dev/null; then
        qdbus6 org.kde.KWin /KWin reconfigure >/dev/null 2>&1 || true
    fi
    log "KWin Show Desktop shortcut updated."
}

disable_quickshell_background() {
    if [[ ! -f "$SHELL_CONFIG_FILE" ]]; then
        log "$SHELL_CONFIG_FILE does not exist yet (Config.qml default background.enable=false will apply)."
        return 0
    fi

    if ! command -v jq &>/dev/null; then
        warn "jq not found; cannot inspect/update $SHELL_CONFIG_FILE."
        return 0
    fi

    local cur
    cur="$(jq -r '.background.enable // "unset (defaults to false)"' "$SHELL_CONFIG_FILE" 2>/dev/null || echo "error")"
    log "Quickshell config.json .background.enable = $cur"

    if [[ "$CHECK_ONLY" -eq 1 ]]; then
        return 0
    fi

    jq '.background = (.background // {}) | .background.enable = false' "$SHELL_CONFIG_FILE" > "${SHELL_CONFIG_FILE}.tmp"
    mv "${SHELL_CONFIG_FILE}.tmp" "$SHELL_CONFIG_FILE"
    log "Set .background.enable = false in $SHELL_CONFIG_FILE."
}

sync_wallpaper_from_plasma() {
    if [[ "$SYNC_WALLPAPER" -ne 1 ]]; then
        return 0
    fi
    if [[ ! -f "$APPLETSRC" ]]; then
        warn "$APPLETSRC not found; cannot detect current Plasma wallpaper."
        return 0
    fi

    local raw_img
    raw_img="$(awk -F= '/^Image=/{val=$2} END{print val}' "$APPLETSRC" | sed 's|^file://||')"
    if [[ -z "$raw_img" || ! -f "$raw_img" ]]; then
        warn "Could not resolve an existing image file from $APPLETSRC (got: '${raw_img:-empty}')."
        return 0
    fi

    log "Detected Plasma wallpaper: $raw_img"
    if [[ "$CHECK_ONLY" -eq 1 ]]; then
        return 0
    fi

    if [[ -x "$SWITCHWALL_SCRIPT" ]]; then
        log "Syncing Quickshell Material You colors with Plasma wallpaper..."
        "$SWITCHWALL_SCRIPT" --image "$raw_img"
    else
        warn "$SWITCHWALL_SCRIPT not found or not executable."
    fi
}

ensure_plasmashell_running
remove_plasma_panels
configure_super_d_shortcut
disable_quickshell_background
sync_wallpaper_from_plasma

log "Done. Restart Quickshell if needed: ~/.local/bin/qs-restart.sh"