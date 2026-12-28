#!/usr/bin/env bash

QUICKSHELL_CONFIG_NAME="ii"
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
XDG_STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
CONFIG_DIR="$XDG_CONFIG_HOME/quickshell/$QUICKSHELL_CONFIG_NAME"
CACHE_DIR="$XDG_CACHE_HOME/quickshell"
STATE_DIR="$XDG_STATE_HOME/quickshell"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MODE_ARG="auto"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --mode)
      MODE_ARG="${2:-auto}"
      shift 2
      ;;
    *)
      shift
      ;;
  esac
done

term_alpha=100 # Set this to < 100 to make terminals transparent
if [ ! -d "$STATE_DIR"/user/generated ]; then
  mkdir -p "$STATE_DIR"/user/generated
fi
cd "$CONFIG_DIR" || exit

colornames=''
colorstrings=''
colorlist=()
colorvalues=()

if [ -f "$STATE_DIR/user/generated/material_colors.scss" ]; then
  colornames=$(cut -d: -f1 "$STATE_DIR/user/generated/material_colors.scss")
  colorstrings=$(cut -d: -f2 "$STATE_DIR/user/generated/material_colors.scss" | cut -d ' ' -f2 | cut -d ";" -f1)
  IFS=$'\n'
  colorlist=($colornames)
  colorvalues=($colorstrings)
fi

apply_kitty() {
  if [ ! -f "$SCRIPT_DIR/terminal/kitty-theme.conf" ] || [ ${#colorlist[@]} -eq 0 ]; then
    return
  fi
  mkdir -p "$STATE_DIR"/user/generated/terminal
  cp "$SCRIPT_DIR/terminal/kitty-theme.conf" "$STATE_DIR"/user/generated/terminal/kitty-theme.conf
  for i in "${!colorlist[@]}"; do
    sed -i "s/${colorlist[$i]} #/${colorvalues[$i]#\#}/g" "$STATE_DIR"/user/generated/terminal/kitty-theme.conf
  done

  if ! pgrep -f kitty >/dev/null; then
    return
  fi
  kill -SIGUSR1 $(pidof kitty) 2>/dev/null || true
}

apply_anyterm() {
  if [ ! -f "$SCRIPT_DIR/terminal/sequences.txt" ] || [ ${#colorlist[@]} -eq 0 ]; then
    return
  fi
  mkdir -p "$STATE_DIR"/user/generated/terminal
  cp "$SCRIPT_DIR/terminal/sequences.txt" "$STATE_DIR"/user/generated/terminal/sequences.txt
  for i in "${!colorlist[@]}"; do
    sed -i "s/${colorlist[$i]} #/${colorvalues[$i]#\#}/g" "$STATE_DIR"/user/generated/terminal/sequences.txt
  done

  sed -i "s/\$alpha/$term_alpha/g" "$STATE_DIR/user/generated/terminal/sequences.txt"

  for file in /dev/pts/*; do
    if [[ $file =~ ^/dev/pts/[0-9]+$ ]]; then
      local pts_num="${file#/dev/pts/}"
      if ps -t "$pts_num" -o comm= 2>/dev/null | grep -qE '^(bash|zsh|fish|sh|dash|mksh|tcsh|csh|ksh)$'; then
        {
          cat "$STATE_DIR"/user/generated/terminal/sequences.txt >"$file"
        } & disown || true
      fi
    fi
  done
}

apply_konsole() {
  if [ ! -f "$SCRIPT_DIR/terminal/konsole-theme.colorscheme" ] || [ ${#colorlist[@]} -eq 0 ]; then
    return
  fi

  local target_dir="$HOME/.local/share/konsole"
  mkdir -p "$target_dir"
  local target_file="$target_dir/MaterialYou.colorscheme"
  cp "$SCRIPT_DIR/terminal/konsole-theme.colorscheme" "$target_file"

  for i in "${!colorlist[@]}"; do
    local hex="${colorvalues[$i]#\#}"
    local r=$((16#${hex:0:2}))
    local g=$((16#${hex:2:2}))
    local b=$((16#${hex:4:2}))
    sed -i "s/{{\\${colorlist[$i]}}}/$r,$g,$b/g" "$target_file"
  done
}

apply_term() {
  apply_anyterm &
  apply_kitty &
  apply_konsole &
}

apply_system_theme() {
  if [ ! -f "$SCRIPT_DIR/sync_system_theme.py" ]; then
    return
  fi
  local extra_args=(--mode "$MODE_ARG")
  if [ -f "$CONFIG_FILE" ]; then
    local enable_qt_apps
    enable_qt_apps=$(jq -r '.appearance.wallpaperTheming.enableQtApps' "$CONFIG_FILE" 2>/dev/null)
    if [ "$enable_qt_apps" = "false" ]; then
      extra_args+=(--skip-kde --skip-kvantum --skip-qtct)
    fi
  fi
  python3 "$SCRIPT_DIR/sync_system_theme.py" "${extra_args[@]}"
}

CONFIG_FILE="$XDG_CONFIG_HOME/illogical-impulse/config.json"
if [ -f "$CONFIG_FILE" ]; then
  enable_terminal=$(jq -r '.appearance.wallpaperTheming.enableTerminal' "$CONFIG_FILE" 2>/dev/null)
  if [ "$enable_terminal" = "true" ]; then
    apply_term &
  fi
else
  apply_term &
fi

apply_system_theme &