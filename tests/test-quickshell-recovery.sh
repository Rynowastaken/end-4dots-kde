#!/usr/bin/env bash
# Run from any directory. No changes to the real home, user manager or desktop.
set -euo pipefail
REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
export SYSTEMCTL_LOG="$TMP/systemctl.log"
export PATH="$TMP/bin:$PATH"
export PYTHONDONTWRITEBYTECODE=1
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CONFIG_DIRS="$TMP/empty-config"
mkdir -p "$TMP/bin" "$XDG_CONFIG_HOME/autostart" "$XDG_CONFIG_DIRS"
cat > "$TMP/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$SYSTEMCTL_LOG"
if [[ "${FAIL_RESET:-0}" == 1 && "$2" == reset-failed ]]; then exit 17; fi
if [[ "${FAIL_RESTART:-0}" == 1 && "$2" == restart ]]; then exit 19; fi
exit 0
EOF
chmod +x "$TMP/bin/systemctl"

# Model an update from the legacy backgrounded autostart. Other entries survive.
echo "Exec=bash -c 'sleep 2 && qs -c ii &'" > "$XDG_CONFIG_HOME/autostart/quickshell.desktop"
echo 'Other startup app' > "$XDG_CONFIG_HOME/autostart/unrelated.desktop"
echo 'My custom drop-in' > "$TMP/custom"
unit=app-quickshell@autostart.service
dropin="$XDG_CONFIG_HOME/systemd/user/$unit.d/10-recovery.conf"
mkdir -p "$(dirname "$dropin")"
cp "$TMP/custom" "$(dirname "$dropin")/90-custom.conf"

for _ in 1 2; do
    bash "$REPO/scripts/install-quickshell-recovery.sh"
    grep -Fxq 'Exec=qs -c ii' "$XDG_CONFIG_HOME/autostart/quickshell.desktop"
    cmp "$REPO/src/systemd/$unit.d/10-recovery.conf" "$dropin"
    cmp "$REPO/src/bin/qs-restart.sh" "$HOME/.local/bin/qs-restart.sh"
    [[ -x "$HOME/.local/bin/qs-restart.sh" ]]
    grep -Fxq 'Other startup app' "$XDG_CONFIG_HOME/autostart/unrelated.desktop"
    cmp "$TMP/custom" "$(dirname "$dropin")/90-custom.conf"
done
printf '%s\n' '--user daemon-reload' '--user daemon-reload' > "$TMP/expected"
cmp "$TMP/expected" "$SYSTEMCTL_LOG" # installing never starts or stops the live shell

# The full installer's autostart step calls the same focused installer.
: > "$SYSTEMCTL_LOG"
bash "$REPO/scripts/06-autostart.sh"
grep -Fxq -- '--user daemon-reload' "$SYSTEMCTL_LOG"
grep -Fxq 'Exec=qs -c ii' "$XDG_CONFIG_HOME/autostart/quickshell.desktop"
cmp "$REPO/src/systemd/$unit.d/10-recovery.conf" "$dropin"
! grep -E "start.+$unit" "$SYSTEMCTL_LOG"

# The manual restart route clears the circuit breaker, then restarts only ii.
: > "$SYSTEMCTL_LOG"
"$HOME/.local/bin/qs-restart.sh"
printf '%s\n' "--user reset-failed $unit" "--user restart $unit" > "$TMP/expected"
cmp "$TMP/expected" "$SYSTEMCTL_LOG"
: > "$SYSTEMCTL_LOG"
rc=0
FAIL_RESET=1 "$HOME/.local/bin/qs-restart.sh" || rc=$?
[[ "$rc" == 17 ]]
printf '%s\n' "--user reset-failed $unit" > "$TMP/expected"
cmp "$TMP/expected" "$SYSTEMCTL_LOG"
: > "$SYSTEMCTL_LOG"
rc=0
FAIL_RESTART=1 "$HOME/.local/bin/qs-restart.sh" || rc=$?
[[ "$rc" == 19 ]]
printf '%s\n' "--user reset-failed $unit" "--user restart $unit" > "$TMP/expected"
cmp "$TMP/expected" "$SYSTEMCTL_LOG"

# Both installer shortcut backends select the same supervised restart.
python3 - "$REPO" <<'PYCODE'
from pathlib import Path
import importlib.util
import sys
root = Path(sys.argv[1])
kde = root / 'src/config/quickshell/ii/scripts/kde-keybinds'
spec = importlib.util.spec_from_file_location("keybinds", kde / 'install-kde-keybinds.py')
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
binding = next(b for b in module.load_manifest(kde / 'keybinds-manifest.json') if b.id == 'restart-shell')
assert binding.shortcuts == ['Ctrl+Meta+R']
assert 'Exec=/home/example/.local/bin/qs-restart.sh\n' in module.render_desktop_file(binding, Path('/home/example'))
config = (root / 'src/keyd/quickshell.conf').read_text()
assert 'r = command(/usr/local/bin/keyd-session-exec @HOME@/.local/bin/qs-restart.sh)' in config
assert 'killall ydotool qs quickshell' not in config
PYCODE

# When available, generate the real unit from the actual installed .desktop file.
# Verify the combined unit syntax with systemd-analyze, still without starting it.
if [[ -x /usr/lib/systemd/user-generators/systemd-xdg-autostart-generator ]] && command -v systemd-analyze >/dev/null; then
    mkdir -p "$TMP/normal" "$TMP/early" "$TMP/late"
    /usr/lib/systemd/user-generators/systemd-xdg-autostart-generator "$TMP/normal" "$TMP/early" "$TMP/late"
    generated="$TMP/late/$unit"
    [[ -f "$generated" ]]
    grep -Fxq 'PartOf=graphical-session.target' "$generated"
    grep -Fq 'qs -c ii' "$generated"
    grep -Fxq 'Restart=on-failure' "$dropin"
    grep -Fxq 'OOMPolicy=kill' "$dropin"
    grep -Fxq 'StartLimitBurst=3' "$dropin"
    # Only our own installed drop-in participates in the syntax test.
    mv "$(dirname "$dropin")/90-custom.conf" "$TMP/"
    SYSTEMD_UNIT_PATH="$TMP/late:$XDG_CONFIG_HOME/systemd/user:" systemd-analyze --user --generators=no verify "$generated"
else
    echo "SKIP: systemd generator/analyze unavailable"
fi
echo "PASS: Quickshell recovery installation, shortcuts, manual restart and unit checks"
