#!/usr/bin/env bash
# A manual restart is also how to recover after hitting the automatic start limit.
# Never kill unrelated Quickshell instances or input helpers.
set -euo pipefail
unit=app-quickshell@autostart.service
systemctl --user reset-failed "$unit"
exec systemctl --user restart "$unit"
