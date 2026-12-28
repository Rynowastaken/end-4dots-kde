#!/bin/bash
export XDG_RUNTIME_DIR=/run/user/$(id -u)
export WAYLAND_DISPLAY=${WAYLAND_DISPLAY:-wayland-1}
pkill -x qs; pkill -x quickshell; sleep 0.5
setsid nohup qs -c ii > /tmp/qs.log 2>&1 < /dev/null &
