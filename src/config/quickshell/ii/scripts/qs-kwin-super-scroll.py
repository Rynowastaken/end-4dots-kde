#!/usr/bin/env python3
"""Global Super + Mouse Wheel virtual desktop switcher for KDE Plasma 6 Wayland.

Reads keyboard/pointer evdev devices (read-only; user must be in 'input' group)
and switches KWin virtual desktops via org.kde.KWin /KWin D-Bus.
"""

import selectors
import signal
import sys
import time
import dbus
import evdev
from evdev import ecodes

SUPER_KEYS = {ecodes.KEY_LEFTMETA, ecodes.KEY_RIGHTMETA}
COOLDOWN_SEC = 0.08
HI_RES_THRESHOLD = 120  # 1 standard wheel detent


def open_devices():
    devs = []
    for path in evdev.list_devices():
        try:
            dev = evdev.InputDevice(path)
            caps = dev.capabilities()
            has_super = any(k in caps.get(ecodes.EV_KEY, []) for k in SUPER_KEYS)
            has_wheel = (
                ecodes.REL_WHEEL in caps.get(ecodes.EV_REL, [])
                or ecodes.REL_WHEEL_HI_RES in caps.get(ecodes.EV_REL, [])
            )
            if has_super or has_wheel:
                devs.append(dev)
            else:
                dev.close()
        except (PermissionError, OSError):
            continue
    return devs


def switch_desktop(bus, direction: int) -> None:
    method = "nextDesktop" if direction > 0 else "previousDesktop"
    try:
        obj = bus.get_object("org.kde.KWin", "/KWin")
        getattr(dbus.Interface(obj, "org.kde.KWin"), method)()
    except Exception as e:
        sys.stderr.write(f"[qs-kwin-super-scroll] D-Bus error: {e}\n")
        sys.stderr.flush()


def main() -> int:
    bus = dbus.SessionBus()
    devices = open_devices()
    if not devices:
        sys.stderr.write(
            "[qs-kwin-super-scroll] No accessible input devices found. "
            "Add your user to the 'input' group and re-login.\n"
        )
        return 1

    sel = selectors.DefaultSelector()
    for d in devices:
        sel.register(d, selectors.EVENT_READ)

    pressed_super = set()
    hi_res_accum = 0
    last_switch = 0.0
    running = True

    def _stop(_sig, _frame):
        nonlocal running
        running = False

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)

    try:
        while running:
            for key, _ in sel.select(timeout=1.0):
                dev = key.fileobj
                try:
                    for ev in dev.read():
                        if ev.type == ecodes.EV_KEY and ev.code in SUPER_KEYS:
                            if ev.value in (1, 2):
                                pressed_super.add((dev.path, ev.code))
                            elif ev.value == 0:
                                pressed_super.discard((dev.path, ev.code))
                                hi_res_accum = 0
                        elif ev.type == ecodes.EV_REL and pressed_super:
                            now = time.monotonic()
                            if ev.code == ecodes.REL_WHEEL_HI_RES:
                                hi_res_accum += ev.value
                                if abs(hi_res_accum) >= HI_RES_THRESHOLD:
                                    # evdev: +value = scroll up (previous), -value = scroll down (next)
                                    direction = -1 if hi_res_accum > 0 else 1
                                    hi_res_accum = 0
                                    if (now - last_switch) >= COOLDOWN_SEC:
                                        last_switch = now
                                        switch_desktop(bus, direction)
                            elif ev.code == ecodes.REL_WHEEL:
                                if ecodes.REL_WHEEL_HI_RES not in dev.capabilities().get(ecodes.EV_REL, []):
                                    direction = -1 if ev.value > 0 else 1
                                    if (now - last_switch) >= COOLDOWN_SEC:
                                        last_switch = now
                                        switch_desktop(bus, direction)
                except OSError:
                    sel.unregister(dev)
                    dev.close()
    finally:
        for key in list(sel.get_map().values()):
            key.fileobj.close()
        sel.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())