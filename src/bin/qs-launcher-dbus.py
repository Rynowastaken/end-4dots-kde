#!/usr/bin/env python3
"""Super-tap launcher, GlobalStates.superDown, and global Super+scroll desktop switcher
for Quickshell ii on KDE Plasma 6 Wayland.

Supports:
1. D-Bus org.kde.kglobalaccel /component/plasmashell globalShortcutPressed
2. Race-safe D-Bus org.kde.plasmashell /PlasmaShell activateLauncherMenu fallback
   (only claimed after a grace period when plasma-plasmashell.service is inactive/failed
    and no plasmashell process is running; proactively yields on systemd start/restart jobs)
3. Read-only evdev KEY_LEFTMETA/KEY_RIGHTMETA tap detection + delayed GlobalStates.superDown IPC sync
4. Global Super+mouse-wheel (and Ctrl+Super+mouse-wheel) KWin virtual desktop switching
   matching end-4 direction (wheel down -> +1 next, wheel up -> -1 prev) and linear clamp
   (set QS_SUPER_SCROLL_WRAP=1 to wrap around ends).
   Works with both real hi-res/low-res mice, combo devices, and synthetic uinput devices.
   Set QS_SUPER_SCROLL_DEBUG=1 (or QS_DEBUG=1) for verbose event/D-Bus diagnostics.
"""

import errno
import fcntl
import glob
import os
import queue
import shutil
import signal
import subprocess
import sys
import threading
import time

import dbus
import dbus.bus
import dbus.mainloop.glib
import dbus.service
from gi.repository import Gio, GLib

try:
    import evdev
    from evdev import ecodes
except ImportError:
    evdev = None
    ecodes = None


def _env_flag(name: str, default: str = "0") -> bool:
    return os.environ.get(name, default).strip().lower() in ("1", "true", "yes", "on")


def _find_binary(*candidates: str) -> str | None:
    for cand in candidates:
        if os.path.isabs(cand):
            if os.path.isfile(cand) and os.access(cand, os.X_OK):
                return cand
        else:
            found = shutil.which(cand)
            if found:
                return found
    return None


QS_BIN = _find_binary("qs", os.path.expanduser("~/.local/bin/qs"), "/usr/bin/qs") or "qs"
QDBUS_BIN = _find_binary(
    "qdbus6",
    "qdbus-qt6",
    "qdbus",
    "/usr/bin/qdbus6",
    "/usr/lib/qt6/bin/qdbus",
)
BUSCTL_BIN = _find_binary("busctl", "/usr/bin/busctl")
GDBUS_BIN = _find_binary("gdbus", "/usr/bin/gdbus")

DEBUG = _env_flag("QS_SUPER_SCROLL_DEBUG") or _env_flag("QS_DEBUG")

DAEMON_BUS_NAME = "org.quickshell.ii.LauncherDaemon"
PLASMA_BUS_NAME = "org.kde.plasmashell"
PLASMA_UNIT_NAME = "plasma-plasmashell.service"

PLASMASHELL_GRACE_SEC = max(0.0, float(os.environ.get("QS_PLASMASHELL_GRACE_SEC", "15.0")))
PLASMASHELL_RETRY_SEC = 5.0
PLASMASHELL_FALLBACK_ENABLED = (
    os.environ.get("QS_PLASMASHELL_FALLBACK", "auto").strip().lower()
    not in ("0", "false", "no", "off", "never")
)

DEDUP_WINDOW_SEC = 0.35
EVDEV_DBUS_SUPPRESS_SEC = 0.60
INTERRUPT_SUPPRESS_SEC = 0.45
MAX_TAP_DURATION_SEC = 0.75
SUPER_HOLD_IPC_DELAY_MS = 120
EVDEV_RESCAN_INTERVAL_SEC = 3
IPC_TIMEOUT_SEC = 2.0

HI_RES_THRESHOLD = int(os.environ.get("QS_SUPER_SCROLL_THRESHOLD", "120"))
SCROLL_COOLDOWN_SEC = float(os.environ.get("QS_SUPER_SCROLL_COOLDOWN", "0.14"))
SCROLL_IDLE_RESET_SEC = 0.25
SCROLL_WRAP = _env_flag("QS_SUPER_SCROLL_WRAP", "0")
SCROLL_INVERT = _env_flag("QS_SUPER_SCROLL_INVERT", "0")

_last_toggle_time = 0.0
_last_interrupted_release_time = 0.0
_last_evdev_release_time = 0.0
_super_ipc_queue: "queue.Queue[tuple[str, ...]]" = queue.Queue()
_stop_event = threading.Event()


def debug_log(msg: str) -> None:
    if DEBUG:
        print(f"[qs-launcher-dbus][DEBUG] {msg}", flush=True)


def _lock_file_path() -> str:
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
    if runtime_dir and os.path.isdir(runtime_dir):
        return os.path.join(runtime_dir, "qs-launcher-dbus.lock")
    return f"/tmp/qs-launcher-dbus-{os.getuid()}.lock"


def _is_plasmashell_process_running() -> bool:
    """Returns True if any process owned by the current UID has comm == 'plasmashell'."""
    my_uid = os.getuid()
    try:
        entries = os.listdir("/proc")
    except OSError:
        return False
    for entry in entries:
        if not entry.isdigit():
            continue
        proc_dir = f"/proc/{entry}"
        try:
            st = os.stat(proc_dir)
            if st.st_uid != my_uid:
                continue
            with open(f"{proc_dir}/comm", "r", encoding="utf-8", errors="ignore") as f:
                if f.read().strip() == "plasmashell":
                    return True
        except OSError:
            continue
    return False


class SingleInstanceGuard:
    """Prevents duplicate daemon processes (e.g. systemd service + autostart .desktop)."""

    def __init__(self, lock_path: str | None = None):
        self.lock_path = lock_path or _lock_file_path()
        self._fp = None
        self._bus: dbus.SessionBus | None = None
        self._owns_bus_name = False

    def acquire_lock(self) -> tuple[bool, str]:
        try:
            fd = os.open(self.lock_path, os.O_CREAT | os.O_RDWR, 0o600)
        except OSError as exc:
            return False, f"Cannot open lockfile {self.lock_path}: {exc}"
        fp = os.fdopen(fd, "r+", encoding="utf-8")
        try:
            fcntl.flock(fp.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            existing_pid = ""
            try:
                fp.seek(0)
                existing_pid = fp.read().strip()
            except OSError:
                pass
            fp.close()
            if exc.errno in (errno.EACCES, errno.EAGAIN):
                pid_info = f"pid={existing_pid}" if existing_pid else "unknown pid"
                return False, f"Another instance is already running ({pid_info}, lock={self.lock_path})"
            return False, f"flock failed on {self.lock_path}: {exc}"

        try:
            fp.seek(0)
            fp.truncate()
            fp.write(f"{os.getpid()}\n")
            fp.flush()
        except OSError:
            pass
        self._fp = fp
        return True, self.lock_path

    def acquire_bus_name(self, bus: dbus.SessionBus) -> tuple[bool, str]:
        try:
            reply = bus.request_name(
                DAEMON_BUS_NAME,
                flags=dbus.bus.NAME_FLAG_DO_NOT_QUEUE,
            )
            if reply in (
                dbus.bus.REQUEST_NAME_REPLY_PRIMARY_OWNER,
                dbus.bus.REQUEST_NAME_REPLY_ALREADY_OWNER,
            ):
                self._bus = bus
                self._owns_bus_name = True
                return True, DAEMON_BUS_NAME
            owner = ""
            try:
                owner = str(bus.get_name_owner(DAEMON_BUS_NAME))
            except Exception:
                pass
            return False, f"D-Bus name {DAEMON_BUS_NAME} already owned by {owner or 'another process'}"
        except Exception as exc:
            return False, f"Failed to claim {DAEMON_BUS_NAME}: {exc}"

    def release(self) -> None:
        if self._owns_bus_name and self._bus is not None:
            try:
                self._bus.release_name(DAEMON_BUS_NAME)
            except Exception:
                pass
            self._owns_bus_name = False
        if self._fp is not None:
            try:
                fcntl.flock(self._fp.fileno(), fcntl.LOCK_UN)
            except OSError:
                pass
            try:
                self._fp.close()
            except OSError:
                pass
            self._fp = None


def _run_qs_ipc_sync(args: tuple[str, ...]) -> None:
    try:
        env = dict(os.environ)
        env.setdefault("WAYLAND_DISPLAY", "wayland-1")
        env.setdefault("XDG_RUNTIME_DIR", f"/run/user/{os.getuid()}")
        res = subprocess.run(
            [QS_BIN, "-c", "ii", "ipc", "call", *args],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=IPC_TIMEOUT_SEC,
        )
        if res.returncode != 0:
            err = (res.stderr or "").strip()
            print(
                f"[qs-launcher-dbus] qs ipc {args} failed (rc={res.returncode}): {err}",
                file=sys.stderr,
                flush=True,
            )
    except Exception as exc:
        print(f"[qs-launcher-dbus] Failed to run qs ipc {args}: {exc}", file=sys.stderr, flush=True)


def _super_ipc_worker() -> None:
    """Executes `super press/interrupt/release` strictly in FIFO order without blocking `search toggle`."""
    while not _stop_event.is_set():
        try:
            args = _super_ipc_queue.get(timeout=0.5)
        except queue.Empty:
            continue
        try:
            _run_qs_ipc_sync(args)
        finally:
            _super_ipc_queue.task_done()


def run_super_ipc(*args: str) -> None:
    _super_ipc_queue.put(args)


def run_search_toggle_async() -> None:
    threading.Thread(
        target=_run_qs_ipc_sync,
        args=(("search", "toggle"),),
        name="qs-search-toggle",
        daemon=True,
    ).start()


def trigger_search_toggle(source: str, from_evdev: bool = False) -> None:
    global _last_toggle_time
    now = time.monotonic()
    if not from_evdev:
        if (now - _last_interrupted_release_time) < INTERRUPT_SUPPRESS_SEC:
            print(f"[qs-launcher-dbus] Suppressed {source} after interrupted/long Super hold", flush=True)
            return
        if (now - _last_evdev_release_time) < EVDEV_DBUS_SUPPRESS_SEC:
            return
    if (now - _last_toggle_time) < DEDUP_WINDOW_SEC:
        return
    _last_toggle_time = now
    print(f"[qs-launcher-dbus] Toggling search via {source}", flush=True)
    run_search_toggle_async()


def on_shortcut_pressed(component, shortcut, timestamp):
    comp = str(component)
    act = str(shortcut)
    if comp == "plasmashell" and (
        act == "activate application launcher"
        or act.startswith("activate widget")
    ):
        trigger_search_toggle(f"kglobalaccel:{act} ({timestamp})", from_evdev=False)


class KWinDesktopSwitcher:
    """Switches KWin 6 virtual desktops directly via SessionBus D-Bus (clamp or wrap).

    Tries in order:
    1. org.kde.KWin /VirtualDesktopManager Properties.Set("current", variant(uuid)) + post-Set verify
    2. org.kde.KWin /KWin setCurrentDesktop(1-based int) / nextDesktop / previousDesktop
    3. CLI fallback (qdbus6 / qdbus / busctl --user / gdbus) with stdout/stderr/rc logging
    """

    VDM_IFACE = "org.kde.KWin.VirtualDesktopManager"
    PROPS_IFACE = "org.freedesktop.DBus.Properties"

    def __init__(self, bus: dbus.SessionBus, wrap: bool = False):
        self.bus = bus
        self.wrap = wrap

    def switch_relative(self, delta: int) -> bool:
        if delta == 0:
            return False
        debug_log(f"switch_relative(delta={delta:+d}, wrap={self.wrap})")
        ok, target_1based = self._switch_via_vdm(delta)
        if ok:
            return True
        if self._switch_via_kwin_legacy(delta, target_1based=target_1based):
            return True
        return self._switch_via_cli(delta, target_1based=target_1based)

    def _switch_via_vdm(self, delta: int) -> tuple[bool, int | None]:
        target_1based: int | None = None
        try:
            vdm_obj = self.bus.get_object("org.kde.KWin", "/VirtualDesktopManager")
            props = dbus.Interface(vdm_obj, self.PROPS_IFACE)
            raw_desktops = props.Get(self.VDM_IFACE, "desktops", timeout=1.0)
            desktops = sorted(
                [(int(item[0]), str(item[1])) for item in raw_desktops],
                key=lambda x: x[0],
            )
            count = len(desktops)
            if count <= 1:
                debug_log(f"VDM: only {count} desktop(s); nothing to switch")
                return True, None
            current_uuid = str(props.Get(self.VDM_IFACE, "current", timeout=1.0))
            ids = [d[1] for d in desktops]
            if current_uuid not in ids:
                debug_log(f"VDM: current_uuid={current_uuid!r} not in desktops={ids!r}")
                return False, None
            idx = ids.index(current_uuid)
            if self.wrap:
                target_idx = (idx + delta) % count
            else:
                target_idx = max(0, min(count - 1, idx + delta))
            target_1based = target_idx + 1
            if target_idx == idx:
                debug_log(
                    f"VDM: clamped at desktop {idx + 1}/{count} (delta={delta:+d}, wrap={self.wrap})"
                )
                return True, target_1based
            target_uuid = ids[target_idx]
            debug_log(
                f"VDM: switching desktop {idx + 1}/{count} ({current_uuid}) -> "
                f"{target_idx + 1}/{count} ({target_uuid})"
            )
            props.Set(
                self.VDM_IFACE,
                "current",
                dbus.String(target_uuid, variant_level=1),
                signature="ssv",
                timeout=1.0,
            )
            after_uuid = str(props.Get(self.VDM_IFACE, "current", timeout=1.0))
            if after_uuid == target_uuid:
                debug_log(f"VDM: switch verified (now desktop {target_idx + 1}/{count})")
                return True, target_1based
            print(
                f"[qs-launcher-dbus] VDM Properties.Set did not change desktop "
                f"(wanted {target_uuid}, still {after_uuid}); falling back to /KWin",
                file=sys.stderr,
                flush=True,
            )
            return False, target_1based
        except Exception as exc:
            print(f"[qs-launcher-dbus] VDM desktop switch failed: {exc}", file=sys.stderr, flush=True)
            return False, target_1based

    def _switch_via_kwin_legacy(self, delta: int, target_1based: int | None = None) -> bool:
        try:
            kwin_obj = self.bus.get_object("org.kde.KWin", "/KWin")
            kwin = dbus.Interface(kwin_obj, "org.kde.KWin")
            cur = int(kwin.currentDesktop(timeout=1.0))
            target = target_1based if target_1based is not None else (cur + delta)
            debug_log(f"KWin legacy: currentDesktop={cur}, target={target}, delta={delta:+d}")
            if not self.wrap and target < 1:
                debug_log("KWin legacy: clamped at desktop 1")
                return True
            if target >= 1:
                if target == cur:
                    debug_log(f"KWin legacy: already at desktop {cur}")
                    return True
                ok = bool(kwin.setCurrentDesktop(dbus.Int32(target), timeout=1.0))
                debug_log(f"KWin legacy: setCurrentDesktop({target}) -> {ok}")
                if ok or not self.wrap:
                    return True
            method = "nextDesktop" if delta > 0 else "previousDesktop"
            debug_log(f"KWin legacy: calling {method}()")
            getattr(kwin, method)(timeout=1.0)
            return True
        except Exception as exc:
            print(f"[qs-launcher-dbus] Legacy KWin desktop switch failed: {exc}", file=sys.stderr, flush=True)
            return False

    def _switch_via_cli(self, delta: int, target_1based: int | None = None) -> bool:
        cmds: list[list[str]] = []
        if QDBUS_BIN:
            if target_1based is not None and target_1based >= 1:
                cmds.append([QDBUS_BIN, "org.kde.KWin", "/KWin", "org.kde.KWin.setCurrentDesktop", str(target_1based)])
            method = "org.kde.KWin.nextDesktop" if delta > 0 else "org.kde.KWin.previousDesktop"
            cmds.append([QDBUS_BIN, "org.kde.KWin", "/KWin", method])
        if BUSCTL_BIN:
            if target_1based is not None and target_1based >= 1:
                cmds.append([
                    BUSCTL_BIN, "--user", "call",
                    "org.kde.KWin", "/KWin", "org.kde.KWin", "setCurrentDesktop", "i", str(target_1based),
                ])
            method = "nextDesktop" if delta > 0 else "previousDesktop"
            cmds.append([BUSCTL_BIN, "--user", "call", "org.kde.KWin", "/KWin", "org.kde.KWin", method])
        if GDBUS_BIN:
            if target_1based is not None and target_1based >= 1:
                cmds.append([
                    GDBUS_BIN, "call", "--session",
                    "--dest", "org.kde.KWin", "--object-path", "/KWin",
                    "--method", "org.kde.KWin.setCurrentDesktop", str(target_1based),
                ])
            method = "org.kde.KWin.nextDesktop" if delta > 0 else "org.kde.KWin.previousDesktop"
            cmds.append([
                GDBUS_BIN, "call", "--session",
                "--dest", "org.kde.KWin", "--object-path", "/KWin",
                "--method", method,
            ])

        if not cmds:
            print(
                "[qs-launcher-dbus] CLI desktop switch fallback unavailable (no qdbus6/qdbus/busctl/gdbus)",
                file=sys.stderr,
                flush=True,
            )
            return False

        for cmd in cmds:
            try:
                res = subprocess.run(
                    cmd,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    timeout=2.0,
                )
                out = (res.stdout or "").strip()
                err = (res.stderr or "").strip()
                debug_log(f"CLI fallback {cmd} -> rc={res.returncode} stdout={out!r} stderr={err!r}")
                if res.returncode == 0:
                    return True
                print(
                    f"[qs-launcher-dbus] CLI fallback {cmd[0]} failed (rc={res.returncode}): {err or out}",
                    file=sys.stderr,
                    flush=True,
                )
            except Exception as exc:
                print(f"[qs-launcher-dbus] CLI fallback {cmd[0]} error: {exc}", file=sys.stderr, flush=True)
        return False


class PlasmaShellFallback(dbus.service.Object):
    """Handles KWin ModifierOnlyShortcuts Meta -> org.kde.PlasmaShell.activateLauncherMenu
    when plasmashell is genuinely absent."""

    def __init__(self, bus):
        super().__init__(bus, "/PlasmaShell")

    @dbus.service.method("org.kde.PlasmaShell", in_signature="", out_signature="")
    def activateLauncherMenu(self):
        trigger_search_toggle("PlasmaShell.activateLauncherMenu", from_evdev=False)


class PlasmaShellFallbackManager:
    """Race-safe manager for the org.kde.plasmashell D-Bus fallback.

    Never claims org.kde.plasmashell while plasmashell is starting, active, or restarting:
    - Waits a grace period (QS_PLASMASHELL_GRACE_SEC) on startup and after owner loss.
    - Queries user systemd (org.freedesktop.systemd1) for plasma-plasmashell.service state & jobs.
    - Checks /proc for any running plasmashell process owned by this UID.
    - Watches systemd JobNew/JobRemoved, unit PropertiesChanged, and D-Bus NameOwnerChanged
      to proactively release org.kde.plasmashell before plasmashell tries to register it.
    """

    SYSTEMD_BUS_NAME = "org.freedesktop.systemd1"
    SYSTEMD_OBJ_PATH = "/org/freedesktop/systemd1"
    SYSTEMD_MGR_IFACE = "org.freedesktop.systemd1.Manager"
    SYSTEMD_UNIT_IFACE = "org.freedesktop.systemd1.Unit"
    PROPS_IFACE = "org.freedesktop.DBus.Properties"

    BUSY_ACTIVE_STATES = {"active", "activating", "reloading", "deactivating"}
    BUSY_SUB_STATES = {"start-pre", "start", "start-post", "auto-restart", "reload", "running"}

    def __init__(
        self,
        bus: dbus.SessionBus,
        enabled: bool = PLASMASHELL_FALLBACK_ENABLED,
        grace_sec: float = PLASMASHELL_GRACE_SEC,
    ):
        self.bus = bus
        self.enabled = enabled
        self.grace_sec = max(0.0, grace_sec)
        self._owns_name = False
        self.obj: PlasmaShellFallback | None = None
        self._claim_timer_id: int | None = None
        self._earliest_claim_time = time.monotonic() + self.grace_sec
        self._systemd_unit_path: str | None = None

        if not self.enabled:
            print(
                "[qs-launcher-dbus] org.kde.plasmashell fallback disabled "
                "(QS_PLASMASHELL_FALLBACK=off)",
                flush=True,
            )
            return

        self.bus.add_signal_receiver(
            self._on_name_owner_changed,
            dbus_interface="org.freedesktop.DBus",
            signal_name="NameOwnerChanged",
            arg0=PLASMA_BUS_NAME,
        )
        self._setup_systemd_watches()

        if self._other_owns_plasmashell():
            print(
                "[qs-launcher-dbus] plasmashell already owns org.kde.plasmashell; fallback standby",
                flush=True,
            )
        else:
            print(
                f"[qs-launcher-dbus] org.kde.plasmashell unowned at startup; "
                f"waiting {self.grace_sec:.0f}s grace period before checking fallback",
                flush=True,
            )
            self._schedule_claim_check(self.grace_sec, "startup grace period")

    def _setup_systemd_watches(self) -> None:
        try:
            mgr_obj = self.bus.get_object(self.SYSTEMD_BUS_NAME, self.SYSTEMD_OBJ_PATH)
            mgr = dbus.Interface(mgr_obj, self.SYSTEMD_MGR_IFACE)
            try:
                mgr.Subscribe(timeout=1.0)
            except Exception as exc:
                debug_log(f"systemd Subscribe() warning: {exc}")

            self.bus.add_signal_receiver(
                self._on_systemd_job_new,
                dbus_interface=self.SYSTEMD_MGR_IFACE,
                signal_name="JobNew",
                bus_name=self.SYSTEMD_BUS_NAME,
                path=self.SYSTEMD_OBJ_PATH,
            )
            self.bus.add_signal_receiver(
                self._on_systemd_job_removed,
                dbus_interface=self.SYSTEMD_MGR_IFACE,
                signal_name="JobRemoved",
                bus_name=self.SYSTEMD_BUS_NAME,
                path=self.SYSTEMD_OBJ_PATH,
            )

            try:
                unit_path = str(mgr.LoadUnit(PLASMA_UNIT_NAME, timeout=1.0))
                self._systemd_unit_path = unit_path
                self.bus.add_signal_receiver(
                    self._on_unit_properties_changed,
                    dbus_interface=self.PROPS_IFACE,
                    signal_name="PropertiesChanged",
                    bus_name=self.SYSTEMD_BUS_NAME,
                    path=unit_path,
                    arg0=self.SYSTEMD_UNIT_IFACE,
                )
                debug_log(f"Watching systemd unit {PLASMA_UNIT_NAME} at {unit_path}")
            except Exception as exc:
                debug_log(f"Could not LoadUnit({PLASMA_UNIT_NAME}): {exc}")
        except Exception as exc:
            debug_log(f"User systemd D-Bus unavailable ({exc}); relying on grace period + /proc")

    def _query_plasma_unit_state(self) -> tuple[bool, str, str, str, bool]:
        """Returns (available, load_state, active_state, sub_state, has_job)."""
        try:
            unit_path = self._systemd_unit_path
            if not unit_path:
                mgr_obj = self.bus.get_object(self.SYSTEMD_BUS_NAME, self.SYSTEMD_OBJ_PATH)
                mgr = dbus.Interface(mgr_obj, self.SYSTEMD_MGR_IFACE)
                unit_path = str(mgr.LoadUnit(PLASMA_UNIT_NAME, timeout=1.0))
                self._systemd_unit_path = unit_path
            unit_obj = self.bus.get_object(self.SYSTEMD_BUS_NAME, unit_path)
            props = dbus.Interface(unit_obj, self.PROPS_IFACE)
            load_state = str(props.Get(self.SYSTEMD_UNIT_IFACE, "LoadState", timeout=1.0))
            active_state = str(props.Get(self.SYSTEMD_UNIT_IFACE, "ActiveState", timeout=1.0))
            sub_state = str(props.Get(self.SYSTEMD_UNIT_IFACE, "SubState", timeout=1.0))
            job = props.Get(self.SYSTEMD_UNIT_IFACE, "Job", timeout=1.0)
            has_job = bool(job and int(job[0]) != 0)
            return True, load_state, active_state, sub_state, has_job
        except Exception as exc:
            debug_log(f"systemd unit query failed: {exc}")
            return False, "", "", "", False

    def _other_owns_plasmashell(self) -> bool:
        try:
            if not self.bus.name_has_owner(PLASMA_BUS_NAME):
                return False
            owner = str(self.bus.get_name_owner(PLASMA_BUS_NAME))
            return owner != str(self.bus.get_unique_name())
        except Exception:
            return False

    def _cancel_claim_timer(self) -> None:
        if self._claim_timer_id is not None:
            try:
                GLib.source_remove(self._claim_timer_id)
            except Exception:
                pass
            self._claim_timer_id = None

    def _schedule_claim_check(self, delay_sec: float, reason: str, respect_earliest: bool = True) -> None:
        if not self.enabled or self._owns_name:
            return
        now = time.monotonic()
        target_time = now + max(0.0, delay_sec)
        if respect_earliest:
            target_time = max(self._earliest_claim_time, target_time)
            self._earliest_claim_time = target_time
        wait_ms = max(100, int((target_time - now) * 1000))
        self._cancel_claim_timer()
        debug_log(
            f"Scheduled org.kde.plasmashell fallback check in {wait_ms / 1000.0:.2f}s ({reason})"
        )
        self._claim_timer_id = GLib.timeout_add(wait_ms, self._on_claim_timer)

    def _on_claim_timer(self) -> bool:
        self._claim_timer_id = None
        self._evaluate_and_claim()
        return False

    def _evaluate_and_claim(self) -> None:
        if not self.enabled or self._owns_name:
            return

        now = time.monotonic()
        remaining = self._earliest_claim_time - now
        if remaining > 0.05:
            self._schedule_claim_check(remaining, "waiting for grace period", respect_earliest=False)
            return

        if self._other_owns_plasmashell():
            debug_log("org.kde.plasmashell owned by plasmashell; fallback standby")
            return

        if _is_plasmashell_process_running():
            debug_log("plasmashell process detected in /proc; deferring fallback claim")
            self._schedule_claim_check(
                PLASMASHELL_RETRY_SEC,
                "plasmashell process still running",
                respect_earliest=False,
            )
            return

        avail, load_state, active_state, sub_state, has_job = self._query_plasma_unit_state()
        if avail and load_state == "loaded":
            if has_job or active_state in self.BUSY_ACTIVE_STATES or sub_state in self.BUSY_SUB_STATES:
                debug_log(
                    f"{PLASMA_UNIT_NAME} is {active_state}/{sub_state} (job={has_job}); "
                    "deferring fallback claim"
                )
                self._schedule_claim_check(
                    PLASMASHELL_RETRY_SEC,
                    f"{PLASMA_UNIT_NAME} {active_state}/{sub_state}",
                    respect_earliest=False,
                )
                return

        # Final re-check immediately before RequestName to minimize race window.
        if self._other_owns_plasmashell() or _is_plasmashell_process_running():
            debug_log("plasmashell appeared right before claim; aborting fallback claim")
            return

        try:
            flags = dbus.bus.NAME_FLAG_ALLOW_REPLACEMENT | dbus.bus.NAME_FLAG_DO_NOT_QUEUE
            reply = self.bus.request_name(PLASMA_BUS_NAME, flags=flags)
            if reply in (
                dbus.bus.REQUEST_NAME_REPLY_PRIMARY_OWNER,
                dbus.bus.REQUEST_NAME_REPLY_ALREADY_OWNER,
            ):
                self._owns_name = True
                if self.obj is None:
                    self.obj = PlasmaShellFallback(self.bus)
                state_desc = (
                    f"{load_state}/{active_state}/{sub_state}" if avail else "systemd-unavailable"
                )
                print(
                    f"[qs-launcher-dbus] Claimed org.kde.plasmashell fallback (/PlasmaShell; "
                    f"{PLASMA_UNIT_NAME}={state_desc})",
                    flush=True,
                )
            else:
                debug_log(f"request_name({PLASMA_BUS_NAME}) returned {reply}; staying in standby")
        except Exception as exc:
            self._owns_name = False
            print(f"[qs-launcher-dbus] Could not claim org.kde.plasmashell fallback: {exc}", flush=True)

    def release(self, reason: str) -> None:
        self._cancel_claim_timer()
        self._earliest_claim_time = max(
            self._earliest_claim_time, time.monotonic() + self.grace_sec
        )
        if not self._owns_name:
            return
        self._owns_name = False
        try:
            self.bus.release_name(PLASMA_BUS_NAME)
        except Exception as exc:
            debug_log(f"release_name({PLASMA_BUS_NAME}) warning: {exc}")
        print(f"[qs-launcher-dbus] Released org.kde.plasmashell fallback ({reason})", flush=True)

    def _on_systemd_job_new(self, job_id, _job_path, unit) -> None:
        if str(unit) != PLASMA_UNIT_NAME:
            return
        debug_log(f"systemd JobNew id={int(job_id)} for {PLASMA_UNIT_NAME}")
        self.release(f"systemd job #{int(job_id)} for {PLASMA_UNIT_NAME}")

    def _on_systemd_job_removed(self, job_id, _job_path, unit, result) -> None:
        if str(unit) != PLASMA_UNIT_NAME:
            return
        res_str = str(result)
        debug_log(f"systemd JobRemoved id={int(job_id)} for {PLASMA_UNIT_NAME} result={res_str}")
        if res_str in ("failed", "canceled", "timeout", "dependency"):
            self._schedule_claim_check(
                self.grace_sec,
                f"{PLASMA_UNIT_NAME} job {res_str}",
            )

    def _on_unit_properties_changed(self, _iface, changed_props, _invalidated) -> None:
        active_state = changed_props.get("ActiveState")
        job = changed_props.get("Job")
        if job is not None and int(job[0]) != 0:
            self.release(f"{PLASMA_UNIT_NAME} queued job #{int(job[0])}")
            return
        if active_state is None:
            return
        state_str = str(active_state)
        debug_log(f"{PLASMA_UNIT_NAME} ActiveState -> {state_str}")
        if state_str in self.BUSY_ACTIVE_STATES:
            self.release(f"{PLASMA_UNIT_NAME} ActiveState={state_str}")
        elif state_str in ("inactive", "failed"):
            self._schedule_claim_check(
                self.grace_sec,
                f"{PLASMA_UNIT_NAME} ActiveState={state_str}",
            )

    def _on_name_owner_changed(self, name, old_owner, new_owner) -> None:
        if str(name) != PLASMA_BUS_NAME:
            return
        my_unique = str(self.bus.get_unique_name())
        old_str = str(old_owner)
        new_str = str(new_owner)
        if not new_str:
            if old_str == my_unique:
                self._owns_name = False
                debug_log("Confirmed self-release of org.kde.plasmashell")
                return
            self._owns_name = False
            debug_log(
                f"org.kde.plasmashell owner {old_str} vanished; waiting {self.grace_sec:.0f}s "
                "before considering fallback"
            )
            self._schedule_claim_check(self.grace_sec, "org.kde.plasmashell owner vanished")
        elif new_str != my_unique:
            was_mine = self._owns_name
            self._owns_name = False
            self._cancel_claim_timer()
            if was_mine:
                print(
                    f"[qs-launcher-dbus] Yielded org.kde.plasmashell to {new_str}",
                    flush=True,
                )
            else:
                debug_log(f"org.kde.plasmashell acquired by {new_str}; fallback standby")


class EvdevSuperMonitor:
    def __init__(self, desktop_switcher: KWinDesktopSwitcher | None = None):
        self.desktop_switcher = desktop_switcher
        self.super_keys = {ecodes.KEY_LEFTMETA, ecodes.KEY_RIGHTMETA}
        self.other_mod_keys = {
            ecodes.KEY_LEFTSHIFT,
            ecodes.KEY_RIGHTSHIFT,
            ecodes.KEY_LEFTALT,
            ecodes.KEY_RIGHTALT,
        }
        self.wheel_codes = {ecodes.REL_WHEEL, ecodes.REL_WHEEL_HI_RES}
        self.mouse_buttons = {
            ecodes.BTN_LEFT,
            ecodes.BTN_RIGHT,
            ecodes.BTN_MIDDLE,
            ecodes.BTN_SIDE,
            ecodes.BTN_EXTRA,
            ecodes.BTN_FORWARD,
            ecodes.BTN_BACK,
        }
        self.pressed_super: set[tuple[str, int]] = set()
        # Super presses seen in the event batch currently being processed by _on_io.
        self._batch_super: set[tuple[str, int]] = set()
        self.pressed_other_mods: set[tuple[str, int]] = set()
        self.super_press_time = 0.0
        self.super_interrupted = False
        self.super_press_ipc_sent = False
        self._press_timer_id: int | None = None
        # Keyed by (device_path, is_hi_res) so low-res and hi-res scales never mix.
        self.wheel_accum: dict[tuple[str, bool], int] = {}
        self.wheel_last_event_time: dict[tuple[str, bool], float] = {}
        # Per-device SYN_REPORT frame buffer: path -> [low_res_sum, hi_res_sum]
        self._frame_wheel: dict[str, list[int]] = {}
        self._last_scroll_switch_time = 0.0
        # path -> (dev, watch_id, has_super, has_wheel, has_hi_res, inode)
        self.devices: dict[str, tuple[object, int, bool, bool, bool, int | None]] = {}
        self._dir_monitor = None

    def _is_interrupting_key(self, code: int) -> bool:
        if code in self.super_keys or code == 0:
            return False
        return (1 <= code <= 248) or (code in self.mouse_buttons)

    def has_super_keyboard(self) -> bool:
        return any(entry[2] for entry in self.devices.values())

    def _cancel_press_timer(self) -> None:
        if self._press_timer_id is not None:
            try:
                GLib.source_remove(self._press_timer_id)
            except Exception:
                pass
            self._press_timer_id = None

    def _on_hold_timer(self) -> bool:
        self._press_timer_id = None
        if self.pressed_super and not self.super_press_ipc_sent:
            self.super_press_ipc_sent = True
            run_super_ipc("super", "press")
            if self.super_interrupted:
                run_super_ipc("super", "interrupt")
        return False

    def _safe_active_keys(self, dev) -> set[int]:
        try:
            active_fn = getattr(dev, "active_keys", None)
            if callable(active_fn):
                return set(active_fn())
        except OSError:
            pass
        return set()

    def _sync_device_active_keys(self, dev, mark_interrupted: bool = True) -> None:
        """Reconcile pressed_super / pressed_other_mods for `dev` from kernel EVIOCGKEY state."""
        path = dev.path
        active = self._safe_active_keys(dev)
        self.pressed_super = {k for k in self.pressed_super if k[0] != path}
        self.pressed_other_mods = {k for k in self.pressed_other_mods if k[0] != path}
        for code in active:
            if code in self.super_keys:
                self.pressed_super.add((path, code))
                if mark_interrupted:
                    self.super_interrupted = True
                debug_log(f"active_keys sync: {path} has Super code={code} already held")
            elif code in self.other_mod_keys:
                self.pressed_other_mods.add((path, code))
                debug_log(f"active_keys sync: {path} has other_mod code={code} held")

    def _prune_stale_super(self) -> None:
        """Drop Super entries that the kernel no longer reports as held.

        keyd grabs input devices, so a key-up can be missed and Super would otherwise
        stay "held" forever, turning plain scrolling into Super+scroll. Presses from
        the batch being processed are kept: a fast synthetic press/scroll/release can
        already be over in the kernel by the time its events are read.
        """
        if not self.pressed_super:
            return
        held: set[tuple[str, int]] = set()
        for path, code in self.pressed_super:
            entry = self.devices.get(path)
            if (path, code) in self._batch_super or (
                entry is not None and code in self._safe_active_keys(entry[0])
            ):
                held.add((path, code))
            else:
                debug_log(f"Cleared stale Super ({path}, code={code}) via active_keys()")
        self.pressed_super = held
        if not held:
            self._cancel_press_timer()
            self.super_interrupted = False
            if self.super_press_ipc_sent:
                self.super_press_ipc_sent = False
                run_super_ipc("super", "release")

    def _is_super_active_for_wheel(self) -> bool:
        self._prune_stale_super()
        if self.pressed_super:
            return True
        for path, entry in list(self.devices.items()):
            dev, _wid, has_super, _has_wheel, _has_hi_res, _ino = entry
            if not has_super:
                continue
            active = self._safe_active_keys(dev)
            held = active & self.super_keys
            if held:
                # Do not record this in pressed_super: a grabbed device never sends the key-up.
                self.super_interrupted = True
                debug_log(f"Fallback active_keys() detected Super held on {path}: {sorted(held)}")
                return True
        return False

    def _reconcile_other_mods(self) -> bool:
        """Returns True if any Shift/Alt modifier is genuinely held; clears stale entries."""
        if not self.pressed_other_mods:
            return False
        still_held: set[tuple[str, int]] = set()
        checked_paths: dict[str, set[int]] = {}
        for path, code in list(self.pressed_other_mods):
            entry = self.devices.get(path)
            if entry is None:
                continue
            if path not in checked_paths:
                checked_paths[path] = self._safe_active_keys(entry[0])
            if code in checked_paths[path]:
                still_held.add((path, code))
            else:
                debug_log(f"Cleared stale other_mod ({path}, code={code}) via active_keys()")
        self.pressed_other_mods = still_held
        return bool(self.pressed_other_mods)

    def _mark_super_interrupted(self) -> None:
        if not self.super_interrupted:
            self.super_interrupted = True
            if self.super_press_ipc_sent:
                run_super_ipc("super", "interrupt")

    def _handle_super_wheel_value(self, path: str, is_hi_res: bool, value: int) -> None:
        if self.desktop_switcher is None or value == 0:
            return
        if self._reconcile_other_mods():
            debug_log(f"Ignoring wheel on {path}: other_mods held={sorted(self.pressed_other_mods)}")
            return

        threshold = HI_RES_THRESHOLD if is_hi_res else 1
        key = (path, is_hi_res)
        now = time.monotonic()
        prev_time = self.wheel_last_event_time.get(key, 0.0)
        accum = self.wheel_accum.get(key, 0)
        if (now - prev_time) > SCROLL_IDLE_RESET_SEC or (accum != 0 and (accum > 0) != (value > 0)):
            accum = 0

        accum += int(value)
        self.wheel_last_event_time[key] = now

        debug_log(
            f"Wheel on {path}: {'HI_RES' if is_hi_res else 'LOW_RES'} "
            f"val={value:+d} accum={accum:+d}/{threshold}"
        )

        if abs(accum) >= threshold:
            # end-4 convention: wheel down (negative REL_WHEEL*) -> +1 (next), wheel up (positive) -> -1 (prev)
            delta = -1 if accum > 0 else 1
            if SCROLL_INVERT:
                delta = -delta
            self.wheel_accum[key] = 0
            since_last = now - self._last_scroll_switch_time
            if since_last >= SCROLL_COOLDOWN_SEC:
                self._last_scroll_switch_time = now
                self.desktop_switcher.switch_relative(delta)
            else:
                debug_log(
                    f"Debounced wheel switch (delta={delta:+d}, "
                    f"since_last={since_last:.3f}s < {SCROLL_COOLDOWN_SEC:.3f}s)"
                )
        else:
            self.wheel_accum[key] = accum

    def _flush_wheel_frame(self, path: str) -> None:
        buf = self._frame_wheel.pop(path, None)
        if not buf:
            return
        low_sum, hi_sum = buf
        if low_sum == 0 and hi_sum == 0:
            return
        if not self._is_super_active_for_wheel():
            debug_log(
                f"Dropped wheel frame on {path} (low={low_sum:+d}, hi={hi_sum:+d}): Super not held"
            )
            return
        self._mark_super_interrupted()
        # Prefer HI_RES when actually emitted in this SYN_REPORT frame so real hi-res mice
        # never double-switch, while low-res-only frames (including uinput) still work immediately.
        if hi_sum != 0:
            self._handle_super_wheel_value(path, True, hi_sum)
        elif low_sum != 0:
            self._handle_super_wheel_value(path, False, low_sum)

    def _path_inode(self, path: str) -> int | None:
        try:
            return os.stat(path).st_ino
        except OSError:
            return None

    def scan_devices(self) -> int:
        added = 0
        paths = sorted(set(evdev.list_devices()) | set(glob.glob("/dev/input/event*")))
        for path in paths:
            cur_ino = self._path_inode(path)
            existing = self.devices.get(path)
            if existing is not None:
                if cur_ino is not None and existing[5] == cur_ino:
                    continue
                debug_log(f"Inode changed on {path} ({existing[5]} -> {cur_ino}); reopening")
                self._close_device(existing[0])
            try:
                dev = evdev.InputDevice(path)
                caps = dev.capabilities()
                keys = caps.get(ecodes.EV_KEY, [])
                rels = caps.get(ecodes.EV_REL, [])
                has_super = any(k in keys for k in self.super_keys)
                has_kbd_keys = any(1 <= k <= 248 for k in keys)
                has_mouse_btn = any(k in self.mouse_buttons for k in keys)
                has_hi_res = ecodes.REL_WHEEL_HI_RES in rels
                has_wheel = has_hi_res or (ecodes.REL_WHEEL in rels)
                if has_super or has_kbd_keys or has_mouse_btn or has_wheel:
                    os.set_blocking(dev.fd, False)
                    watch_id = GLib.io_add_watch(
                        dev.fd, GLib.IO_IN | GLib.IO_ERR | GLib.IO_HUP, self._on_io, dev
                    )
                    self.devices[path] = (dev, watch_id, has_super, has_wheel, has_hi_res, cur_ino)
                    self._sync_device_active_keys(dev, mark_interrupted=True)
                    added += 1
                    debug_log(
                        f"Opened {path} ({dev.name!r}) super={has_super} wheel={has_wheel} "
                        f"hi_res={has_hi_res} ino={cur_ino}"
                    )
                else:
                    debug_log(f"Skipped irrelevant device {path} ({dev.name!r})")
                    dev.close()
            except PermissionError as exc:
                debug_log(f"Permission denied opening {path}: {exc}")
                continue
            except OSError as exc:
                debug_log(f"OSError opening {path}: {exc}")
                continue
        return added

    def _on_dir_changed(self, _monitor, file_obj, _other_file, event_type) -> None:
        name = file_obj.get_basename() if file_obj is not None else ""
        if not name or not name.startswith("event"):
            return
        if event_type in (
            Gio.FileMonitorEvent.CREATED,
            Gio.FileMonitorEvent.ATTRIBUTE_CHANGED,
            Gio.FileMonitorEvent.CHANGES_DONE_HINT,
        ):
            debug_log(f"/dev/input monitor event {event_type} for {name}; scheduling rescan")
            GLib.timeout_add(150, self._rescan_once)
            GLib.timeout_add(500, self._rescan_once)

    def _rescan_once(self) -> bool:
        added = self.scan_devices()
        if added > 0:
            print(
                f"[qs-launcher-dbus] Added {added} hotplugged evdev device(s) "
                f"(total {len(self.devices)}, meta_kbd={self.has_super_keyboard()})",
                flush=True,
            )
        return False

    def start(self) -> int:
        self.scan_devices()
        try:
            gfile = Gio.File.new_for_path("/dev/input")
            self._dir_monitor = gfile.monitor_directory(Gio.FileMonitorFlags.NONE, None)
            self._dir_monitor.connect("changed", self._on_dir_changed)
            debug_log("Started Gio.FileMonitor on /dev/input")
        except Exception as exc:
            debug_log(f"Could not start /dev/input Gio.FileMonitor: {exc}")
        GLib.timeout_add_seconds(EVDEV_RESCAN_INTERVAL_SEC, self._on_rescan_timer)
        return len(self.devices)

    def _on_rescan_timer(self) -> bool:
        added = self.scan_devices()
        if added > 0:
            print(
                f"[qs-launcher-dbus] Added {added} hotplugged evdev device(s) "
                f"(total {len(self.devices)}, meta_kbd={self.has_super_keyboard()})",
                flush=True,
            )
        return True

    def _on_io(self, fd, condition, dev) -> bool:
        global _last_interrupted_release_time, _last_evdev_release_time
        if condition & (GLib.IO_ERR | GLib.IO_HUP):
            debug_log(f"IO_ERR/IO_HUP on {dev.path}; closing")
            self._close_device(dev)
            return False
        path = dev.path
        self._batch_super.clear()
        try:
            for ev in dev.read():
                if ev.type == ecodes.EV_SYN:
                    if ev.code == ecodes.SYN_REPORT:
                        self._flush_wheel_frame(path)
                    elif ev.code == ecodes.SYN_DROPPED:
                        debug_log(f"SYN_DROPPED on {path}; resyncing active_keys()")
                        self._frame_wheel.pop(path, None)
                        self._sync_device_active_keys(dev, mark_interrupted=True)
                    continue

                if ev.type == ecodes.EV_KEY and ev.code in self.other_mod_keys:
                    if ev.value in (1, 2):
                        self.pressed_other_mods.add((path, ev.code))
                    elif ev.value == 0:
                        self.pressed_other_mods.discard((path, ev.code))

                if ev.type == ecodes.EV_KEY and ev.code in self.super_keys:
                    if ev.value in (1, 2):
                        if ev.value == 1:
                            self._prune_stale_super()
                            self._batch_super.add((path, ev.code))
                        was_empty = not self.pressed_super
                        self.pressed_super.add((path, ev.code))
                        debug_log(f"Super DOWN (val={ev.value}) on {path} code={ev.code}")
                        if was_empty:
                            self.super_press_time = time.monotonic()
                            self.super_interrupted = False
                            self.super_press_ipc_sent = False
                            self.wheel_accum.clear()
                            self.wheel_last_event_time.clear()
                            self._cancel_press_timer()
                            self._press_timer_id = GLib.timeout_add(
                                SUPER_HOLD_IPC_DELAY_MS, self._on_hold_timer
                            )
                    elif ev.value == 0:
                        # Flush any wheel events buffered earlier in the same SYN_REPORT frame
                        # before releasing Super (handles single-frame synthetic uinput bursts).
                        self._flush_wheel_frame(path)
                        debug_log(f"Super UP on {path} code={ev.code}")
                        if not self.pressed_super:
                            continue
                        self.pressed_super.discard((path, ev.code))
                        if not self.pressed_super:
                            now = time.monotonic()
                            held_for = now - self.super_press_time
                            interrupted = self.super_interrupted
                            sent_press = self.super_press_ipc_sent
                            self.super_interrupted = False
                            self.super_press_ipc_sent = False
                            self.wheel_accum.clear()
                            self.wheel_last_event_time.clear()
                            self._cancel_press_timer()
                            _last_evdev_release_time = now
                            if sent_press:
                                run_super_ipc("super", "release")
                            if interrupted or held_for > MAX_TAP_DURATION_SEC:
                                _last_interrupted_release_time = now
                            else:
                                trigger_search_toggle("evdev-super-tap", from_evdev=True)
                elif ev.type == ecodes.EV_REL and ev.code in self.wheel_codes and ev.value != 0:
                    buf = self._frame_wheel.setdefault(path, [0, 0])
                    if ev.code == ecodes.REL_WHEEL_HI_RES:
                        buf[1] += int(ev.value)
                    else:
                        buf[0] += int(ev.value)
                elif self.pressed_super:
                    if ev.type == ecodes.EV_KEY and ev.value == 1 and self._is_interrupting_key(ev.code):
                        self._mark_super_interrupted()

            # Flush any trailing wheel events if a synthetic writer omitted SYN_REPORT.
            if path in self._frame_wheel:
                self._flush_wheel_frame(path)
        except BlockingIOError:
            if path in self._frame_wheel:
                self._flush_wheel_frame(path)
        except OSError as exc:
            debug_log(f"OSError reading {path}: {exc}; closing")
            self._close_device(dev)
            return False
        return True

    def _close_device(self, dev) -> None:
        path = dev.path
        was_non_empty = bool(self.pressed_super)
        self.pressed_super = {k for k in self.pressed_super if k[0] != path}
        self.pressed_other_mods = {k for k in self.pressed_other_mods if k[0] != path}
        self._frame_wheel.pop(path, None)
        for key in [k for k in self.wheel_accum if k[0] == path]:
            self.wheel_accum.pop(key, None)
        for key in [k for k in self.wheel_last_event_time if k[0] == path]:
            self.wheel_last_event_time.pop(key, None)
        if was_non_empty and not self.pressed_super:
            self._cancel_press_timer()
            self.super_interrupted = False
            self.wheel_accum.clear()
            self.wheel_last_event_time.clear()
            if self.super_press_ipc_sent:
                self.super_press_ipc_sent = False
                run_super_ipc("super", "release")
        entry = self.devices.pop(path, None)
        if entry is not None:
            try:
                GLib.source_remove(entry[1])
            except Exception:
                pass
        try:
            dev.close()
        except OSError:
            pass


def main() -> int:
    guard = SingleInstanceGuard()
    ok, lock_info = guard.acquire_lock()
    if not ok:
        print(f"[qs-launcher-dbus] {lock_info}; exiting.", flush=True)
        return 0

    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = dbus.SessionBus()

    ok, bus_info = guard.acquire_bus_name(bus)
    if not ok:
        print(f"[qs-launcher-dbus] {bus_info}; exiting.", flush=True)
        guard.release()
        return 0

    worker = threading.Thread(target=_super_ipc_worker, name="qs-super-ipc-worker", daemon=True)
    worker.start()

    bus.add_signal_receiver(
        on_shortcut_pressed,
        dbus_interface="org.kde.kglobalaccel.Component",
        signal_name="globalShortcutPressed",
        bus_name="org.kde.kglobalaccel",
        path="/component/plasmashell",
    )

    fallback_mgr = PlasmaShellFallbackManager(bus)
    desktop_switcher = KWinDesktopSwitcher(bus, wrap=SCROLL_WRAP)

    evdev_monitor = None
    if evdev is not None:
        evdev_monitor = EvdevSuperMonitor(desktop_switcher=desktop_switcher)
        count = evdev_monitor.start()
        if count > 0:
            print(
                f"[qs-launcher-dbus] Watching {count} evdev input device(s) "
                f"(meta_kbd={evdev_monitor.has_super_keyboard()}, "
                f"super_scroll={'wrap' if SCROLL_WRAP else 'clamp'}, "
                f"cooldown={SCROLL_COOLDOWN_SEC:.2f}s, "
                f"debug={DEBUG})",
                flush=True,
            )
        else:
            print(
                "[qs-launcher-dbus] No readable evdev devices "
                "(Super+scroll inactive; install 70-quickshell-evdev.rules for no-relogin uaccess)",
                flush=True,
            )
    else:
        print("[qs-launcher-dbus] python-evdev not installed (Super+scroll inactive)", flush=True)

    print(
        f"[qs-launcher-dbus] Listening for Meta launcher triggers & Super+scroll "
        f"(pid={os.getpid()}, lock={lock_info}, bus={bus_info})...",
        flush=True,
    )
    loop = GLib.MainLoop()

    def _stop(_sig, _frame):
        _stop_event.set()
        loop.quit()

    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGTERM, _stop)
    try:
        loop.run()
    finally:
        _stop_event.set()
        fallback_mgr.release("daemon shutdown")
        guard.release()
    return 0


if __name__ == "__main__":
    sys.exit(main())