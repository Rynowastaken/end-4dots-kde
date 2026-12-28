#!/usr/bin/env python3
"""Install, audit, or uninstall full end-4 (illogical-impulse) keybinds on KDE Plasma 6 Wayland.

Supports two binding types in keybinds-manifest.json (schema_version 2):
  1. type="native": Writes directly to native KDE component sections in ~/.config/kglobalshortcutsrc
     (e.g. [kwin], [ksmserver], [org_kde_powerdevil], [kmix], [mediacontrol]) while preserving
     each entry's default shortcut and friendly name.
  2. type="desktop": Generates ~/.local/share/applications/qs-ii-*.desktop
     (NoDisplay=true, X-KDE-GlobalAccel-CommandShortcut=true) and registers
     [services][qs-ii-*.desktop] -> _launch=<shortcuts> in ~/.config/kglobalshortcutsrc.

Safety & Round 15 behavior:
  - Always backs up ~/.config/kglobalshortcutsrc and ~/.config/kwinrc before any write.
  - Detects live shortcut conflicts across ALL sections of kglobalshortcutsrc.
  - Forces conflicts to end-4 behavior by default (pass --keep-conflicts to preserve KDE defaults).
  - Cleans up stale qs-ii-*.desktop entries/sections when migrating from earlier rounds (e.g. R11).
"""

from __future__ import annotations

import argparse
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
DEFAULT_MANIFEST = SCRIPT_DIR / "keybinds-manifest.json"
DESKTOP_PREFIX = "qs-ii-"

MODIFIER_ORDER = ("Ctrl", "Alt", "Meta", "Shift")
MODIFIER_ALIASES = {
    "ctrl": "Ctrl",
    "control": "Ctrl",
    "alt": "Alt",
    "meta": "Meta",
    "super": "Meta",
    "win": "Meta",
    "shift": "Shift",
}
KEY_ALIASES = {
    "delete": "Del",
    "del": "Del",
    "return": "Return",
    "enter": "Return",
    "esc": "Esc",
    "escape": "Esc",
    "period": ".",
    "slash": "/",
    "question": "?",
    "pgup": "PgUp",
    "pageup": "PgUp",
    "page_up": "PgUp",
    "pgdown": "PgDown",
    "pagedown": "PgDown",
    "page_down": "PgDown",
    "bracketleft": "[",
    "bracketright": "]",
    "backslash": "\\\\",
    "\\": "\\\\",
    "space": "Space",
    "print": "Print",
    "minus": "-",
    "equal": "=",
}


@dataclass
class Binding:
    id: str
    binding_type: str  # "desktop" or "native"
    shortcuts: list[str]
    category: str
    opt_in: bool
    kde_conflict: str | None
    # desktop fields
    desktop_id: str = ""
    name: str = ""
    comment: str = ""
    exec_cmd: str = ""
    # native fields
    component: str = ""
    action: str = ""
    default_shortcut: str = ""
    friendly_name: str = ""

    @property
    def target_section(self) -> str:
        if self.binding_type == "native":
            return f"[{self.component}]"
        return f"[services][{self.desktop_id}]"

    @property
    def target_key(self) -> str:
        if self.binding_type == "native":
            return self.action
        return "_launch"

    @property
    def display_target(self) -> str:
        if self.binding_type == "native":
            return f"{self.component}: {self.action}"
        return self.exec_cmd


@dataclass
class ConflictMatch:
    section: str
    key: str
    raw_value: str
    matched_token: str
    friendly_name: str
    shortcut: str


def split_unescaped(text: str, sep: str, maxsplit: int = -1) -> list[str]:
    """Split text by `sep` ignoring backslash-escaped separators (KConfig format)."""
    parts: list[str] = []
    buf: list[str] = []
    escaped = False
    splits = 0
    for ch in text:
        if escaped:
            buf.append("\\" + ch)
            escaped = False
            continue
        if ch == "\\":
            escaped = True
            continue
        if ch == sep and (maxsplit < 0 or splits < maxsplit):
            parts.append("".join(buf))
            buf = []
            splits += 1
        else:
            buf.append(ch)
    if escaped:
        buf.append("\\")
    parts.append("".join(buf))
    return parts


def split_shortcut_list(active_field: str) -> list[str]:
    """Split KGlobalAccel active shortcut field into individual shortcut tokens.

    KConfig stores multiple shortcuts separated by literal '\\t' (backslash + t) or tab.
    """
    if not active_field:
        return []
    raw = active_field.replace("\\t", "\t")
    tokens = [t.strip() for t in raw.split("\t") if t.strip()]
    return [t for t in tokens if t.lower() != "none"]


def join_shortcut_list(tokens: list[str]) -> str:
    cleaned = [t.strip() for t in tokens if t.strip() and t.strip().lower() != "none"]
    if not cleaned:
        return "none"
    return "\\t".join(cleaned)


def normalize_shortcut(shortcut: str) -> str:
    """Canonicalize a Qt/KGlobalAccel key sequence for reliable conflict comparison."""
    s = shortcut.strip()
    if not s or s.lower() == "none":
        return ""
    s = s.replace("\\\\", "\\")
    if "+" not in s:
        return KEY_ALIASES.get(s.lower(), s).lower()

    # Split on '+' while preserving a trailing '+' key (e.g. "Meta++" or "Meta+Num++")
    parts: list[str] = []
    cur = ""
    i = 0
    while i < len(s):
        if s[i] == "+" and cur:
            parts.append(cur)
            cur = ""
        else:
            cur += s[i]
        i += 1
    if cur:
        parts.append(cur)

    mods: set[str] = set()
    keys: list[str] = []
    for idx, p in enumerate(parts):
        pl = p.strip().lower()
        if idx < len(parts) - 1 and pl in MODIFIER_ALIASES:
            mods.add(MODIFIER_ALIASES[pl])
        else:
            keys.append(KEY_ALIASES.get(pl, p.strip()))

    ordered_mods = [m for m in MODIFIER_ORDER if m in mods]
    return "+".join([*ordered_mods, *keys]).lower()


class KConfigDocument:
    """Lossless line-preserving reader/writer for KDE KConfig files (kglobalshortcutsrc)."""

    SECTION_RE = re.compile(r"^\s*(\[.+])\s*$")

    def __init__(self, lines: list[str] | None = None):
        self.lines: list[str] = list(lines) if lines is not None else []

    @classmethod
    def load(cls, path: Path) -> "KConfigDocument":
        if not path.exists():
            return cls([])
        return cls(path.read_text(encoding="utf-8", errors="replace").splitlines())

    def dump(self) -> str:
        if not self.lines:
            return ""
        return "\n".join(self.lines).rstrip("\n") + "\n"

    def _iter_entries(self):
        """Yield (line_index, section_header, key, value) for every key=value line."""
        current_section = ""
        for idx, line in enumerate(self.lines):
            m = self.SECTION_RE.match(line)
            if m:
                current_section = m.group(1)
                continue
            stripped = line.strip()
            if not stripped or stripped.startswith("#") or stripped.startswith(";"):
                continue
            if "=" in line:
                key, value = line.split("=", 1)
                yield idx, current_section, key.strip(), value.strip()

    def _find_section_bounds(self, target_sec: str) -> tuple[int | None, int]:
        sec_start = None
        sec_end = len(self.lines)
        for idx, line in enumerate(self.lines):
            m = self.SECTION_RE.match(line)
            if m:
                if sec_start is not None:
                    sec_end = idx
                    break
                if m.group(1) == target_sec:
                    sec_start = idx
        return sec_start, sec_end

    def find_shortcut_conflicts(
        self,
        target_shortcut: str,
        ignore_section: str | None = None,
        ignore_key: str | None = None,
    ) -> list[ConflictMatch]:
        norm_target = normalize_shortcut(target_shortcut)
        if not norm_target:
            return []

        matches: list[ConflictMatch] = []
        for _, section, key, value in self._iter_entries():
            if not section or key == "_k_friendly_name":
                continue
            if ignore_section and section == ignore_section:
                if ignore_key is None or key == ignore_key:
                    continue

            is_service = section.startswith("[services][")
            if is_service and key == "_launch":
                active_field = value
                friendly = section
            else:
                parts = split_unescaped(value, ",", maxsplit=2)
                active_field = parts[0]
                friendly = parts[2] if len(parts) >= 3 else key

            for tok in split_shortcut_list(active_field):
                if normalize_shortcut(tok) == norm_target:
                    matches.append(
                        ConflictMatch(
                            section=section,
                            key=key,
                            raw_value=value,
                            matched_token=tok,
                            friendly_name=friendly,
                            shortcut=target_shortcut,
                        )
                    )
        return matches

    def unbind_shortcut_in_entry(self, section: str, key: str, target_shortcut: str) -> bool:
        """Remove `target_shortcut` from a specific section/key while preserving other bindings/defaults."""
        norm_target = normalize_shortcut(target_shortcut)
        for idx, sec, k, value in self._iter_entries():
            if sec != section or k != key:
                continue
            is_service = sec.startswith("[services][")
            if is_service and k == "_launch":
                tokens = [t for t in split_shortcut_list(value) if normalize_shortcut(t) != norm_target]
                new_val = join_shortcut_list(tokens)
                self.lines[idx] = f"{k}={new_val}"
                return True
            else:
                parts = split_unescaped(value, ",", maxsplit=2)
                tokens = [t for t in split_shortcut_list(parts[0]) if normalize_shortcut(t) != norm_target]
                parts[0] = join_shortcut_list(tokens)
                self.lines[idx] = f"{k}=" + ",".join(parts)
                return True
        return False

    def set_service_launch(self, desktop_id: str, shortcuts: list[str]) -> None:
        """Set or create [services][<desktop_id>] -> _launch=<shortcuts>."""
        target_sec = f"[services][{desktop_id}]"
        joined = join_shortcut_list(shortcuts)
        sec_start, sec_end = self._find_section_bounds(target_sec)

        if sec_start is None:
            if self.lines and self.lines[-1].strip() != "":
                self.lines.append("")
            self.lines.append(target_sec)
            self.lines.append(f"_launch={joined}")
            return

        for idx in range(sec_start + 1, sec_end):
            line = self.lines[idx]
            if "=" in line and line.split("=", 1)[0].strip() == "_launch":
                self.lines[idx] = f"_launch={joined}"
                return

        self.lines.insert(sec_start + 1, f"_launch={joined}")

    def set_native_shortcut(
        self,
        component: str,
        action: str,
        shortcuts: list[str],
        default_shortcut: str = "",
        friendly_name: str = "",
    ) -> None:
        """Set or create [<component>] -> <action>=<active>,<default>,<friendly>."""
        target_sec = f"[{component}]"
        joined = join_shortcut_list(shortcuts)
        sec_start, sec_end = self._find_section_bounds(target_sec)

        if sec_start is None:
            if self.lines and self.lines[-1].strip() != "":
                self.lines.append("")
            self.lines.append(target_sec)
            self.lines.append(f"{action}={joined},{default_shortcut},{friendly_name or action}")
            return

        for idx in range(sec_start + 1, sec_end):
            line = self.lines[idx]
            if "=" in line and line.split("=", 1)[0].strip() == action:
                _, raw_val = line.split("=", 1)
                parts = split_unescaped(raw_val.strip(), ",", maxsplit=2)
                existing_default = parts[1] if len(parts) >= 2 else default_shortcut
                existing_friendly = parts[2] if len(parts) >= 3 else (friendly_name or action)
                self.lines[idx] = f"{action}={joined},{existing_default},{existing_friendly}"
                return

        insert_at = sec_end
        while insert_at > sec_start + 1 and self.lines[insert_at - 1].strip() == "":
            insert_at -= 1
        self.lines.insert(insert_at, f"{action}={joined},{default_shortcut},{friendly_name or action}")

    def remove_qs_service_sections(self, keep_desktop_ids: set[str] | None = None) -> list[str]:
        """Remove [services][qs-ii-*.desktop] sections (all, or those not in keep_desktop_ids)."""
        keep_secs = {f"[services][{d}]" for d in (keep_desktop_ids or set())}
        removed: list[str] = []
        new_lines: list[str] = []
        skipping = False
        for line in self.lines:
            m = self.SECTION_RE.match(line)
            if m:
                sec = m.group(1)
                if (
                    sec.startswith(f"[services][{DESKTOP_PREFIX}")
                    and sec.endswith(".desktop]")
                    and sec not in keep_secs
                ):
                    skipping = True
                    removed.append(sec)
                    continue
                else:
                    skipping = False
            if not skipping:
                new_lines.append(line)

        while len(new_lines) >= 2 and new_lines[-1].strip() == "" and new_lines[-2].strip() == "":
            new_lines.pop()
        self.lines = new_lines
        return removed


def _fmt_template(val: str, n: int | None) -> str:
    if n is None or not val:
        return val
    return val.replace("{n}", str(n)).replace("{key}", str(n % 10))


def load_manifest(path: Path) -> list[Binding]:
    data = json.loads(path.read_text(encoding="utf-8"))
    bindings: list[Binding] = []
    for item in data.get("bindings", []):
        btype = item.get("type", "desktop")
        if "shortcuts" in item:
            raw_shortcuts = [str(s) for s in item["shortcuts"] if str(s).strip()]
        elif "shortcut" in item:
            raw_shortcuts = [str(item["shortcut"])]
        else:
            raw_shortcuts = []

        rng = item.get("range")
        numbers = list(range(int(rng[0]), int(rng[1]) + 1)) if isinstance(rng, list) and len(rng) == 2 else [None]
        for n in numbers:
            bindings.append(
                Binding(
                    id=_fmt_template(item["id"], n),
                    binding_type=btype,
                    shortcuts=[_fmt_template(s, n) for s in raw_shortcuts],
                    category=item.get("category", "shell"),
                    opt_in=bool(item.get("opt_in", False)),
                    kde_conflict=item.get("kde_conflict"),
                    desktop_id=_fmt_template(item.get("desktop_id", ""), n),
                    name=_fmt_template(item.get("name", ""), n),
                    comment=_fmt_template(item.get("comment", ""), n),
                    exec_cmd=_fmt_template(item.get("exec", ""), n),
                    component=_fmt_template(item.get("component", ""), n),
                    action=_fmt_template(item.get("action", ""), n),
                    default_shortcut=_fmt_template(item.get("default_shortcut", ""), n),
                    friendly_name=_fmt_template(item.get("friendly_name", ""), n),
                )
            )
    return bindings


def render_desktop_file(binding: Binding, home_dir: Path) -> str:
    exec_resolved = binding.exec_cmd.replace("$HOME", str(home_dir))
    return (
        "[Desktop Entry]\n"
        "Type=Application\n"
        f"Name={binding.name}\n"
        f"Comment={binding.comment}\n"
        f"Exec={exec_resolved}\n"
        "Icon=preferences-desktop-keyboard-shortcuts\n"
        "NoDisplay=true\n"
        "StartupNotify=false\n"
        "X-KDE-GlobalAccel-CommandShortcut=true\n"
    )


def backup_configs(config_dir: Path, state_dir: Path) -> Path:
    ts = datetime.datetime.now().strftime("%Y%m%d-%H%M%S")
    backup_dir = state_dir / "backups" / ts
    backup_dir.mkdir(parents=True, exist_ok=True)
    for name in ("kglobalshortcutsrc", "kwinrc"):
        src = config_dir / name
        if src.exists():
            shutil.copy2(src, backup_dir / name)
    return backup_dir


def inspect_super_tap_status(config_dir: Path) -> list[str]:
    notes: list[str] = []
    kwinrc = config_dir / "kwinrc"
    meta_val = None
    if kwinrc.exists():
        in_mod_section = False
        for line in kwinrc.read_text(encoding="utf-8", errors="replace").splitlines():
            s = line.strip()
            if s.startswith("[") and s.endswith("]"):
                in_mod_section = s == "[ModifierOnlyShortcuts]"
                continue
            if in_mod_section and s.startswith("Meta="):
                meta_val = s.split("=", 1)[1].strip()
                break

    if meta_val is None:
        notes.append("kwinrc [ModifierOnlyShortcuts] Meta: <default Plasma launcher> (compatible with qs-launcher-dbus.py)")
    elif meta_val == "":
        notes.append("kwinrc [ModifierOnlyShortcuts] Meta=: <disabled in KWin> (relies on qs-launcher-dbus.py evdev monitor)")
    else:
        notes.append(f"kwinrc [ModifierOnlyShortcuts] Meta={meta_val}")

    try:
        res = subprocess.run(
            ["pgrep", "-f", "qs-launcher-dbus.py"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=False,
        )
        if res.returncode == 0:
            notes.append("qs-launcher-dbus.py: running (handles Super tap, Super hold, and Super+scroll)")
        else:
            notes.append("qs-launcher-dbus.py: NOT detected running (start it for Super tap / Super+scroll)")
    except FileNotFoundError:
        pass
    return notes


def reload_kde_shortcuts() -> None:
    for cmd in (
        ["kbuildsycoca6"],
        ["systemctl", "--user", "restart", "plasma-kglobalaccel.service"],
        ["qdbus6", "org.kde.KWin", "/KWin", "reconfigure"],
    ):
        exe = shutil.which(cmd[0])
        if not exe:
            print(f"[warn] {cmd[0]} not found; skipping reload step.")
            continue
        res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, check=False)
        if res.returncode == 0:
            print(f"[ok] Ran: {' '.join(cmd)}")
        else:
            err = (res.stderr or res.stdout or "").strip()
            print(f"[warn] {' '.join(cmd)} exited {res.returncode}: {err}")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Install, audit, or uninstall full end-4 (ii) keybinds on KDE Plasma 6."
    )
    parser.add_argument(
        "--manifest",
        type=Path,
        default=DEFAULT_MANIFEST,
        help="Path to keybinds-manifest.json",
    )
    parser.add_argument(
        "--config-dir",
        type=Path,
        default=Path(os.environ.get("XDG_CONFIG_HOME", Path.home() / ".config")),
        help="KDE config directory (default: ~/.config)",
    )
    parser.add_argument(
        "--apps-dir",
        type=Path,
        default=Path(os.environ.get("XDG_DATA_HOME", Path.home() / ".local/share")) / "applications",
        help="Desktop entries directory (default: ~/.local/share/applications)",
    )
    parser.add_argument(
        "--state-dir",
        type=Path,
        default=Path(os.environ.get("XDG_STATE_HOME", Path.home() / ".local/state")) / "qs-ii-kde-keybinds",
        help="Backup & state directory (default: ~/.local/state/qs-ii-kde-keybinds)",
    )
    parser.add_argument("--dry-run", action="store_true", help="Preview changes without modifying any files")
    parser.add_argument("--list-conflicts", action="store_true", help="Audit live KDE conflicts and exit")
    conflict_group = parser.add_mutually_exclusive_group()
    conflict_group.add_argument(
        "--force-conflicts",
        dest="force_conflicts",
        action="store_true",
        default=True,
        help="Force conflicts to end-4 behavior by unbinding colliding KDE shortcuts (default in Round 15; backs up first)",
    )
    conflict_group.add_argument(
        "--keep-conflicts",
        dest="force_conflicts",
        action="store_false",
        help="Preserve conflicting KDE shortcuts and skip colliding end-4 bindings",
    )
    parser.add_argument(
        "--only",
        type=str,
        default="",
        help="Comma-separated list of binding IDs to process exclusively",
    )
    parser.add_argument(
        "--skip",
        type=str,
        default="",
        help="Comma-separated list of binding IDs to skip",
    )
    parser.add_argument(
        "--category",
        type=str,
        default="",
        help="Comma-separated list of categories to process (shell,utilities,screen,media,window,workspace,session,apps)",
    )
    parser.add_argument(
        "--keep-stale-desktop",
        action="store_true",
        help="Do not delete obsolete qs-ii-*.desktop files that are no longer in the manifest",
    )
    parser.add_argument("--uninstall", action="store_true", help="Remove all qs-ii-*.desktop entries and shortcuts")
    parser.add_argument(
        "--restore",
        type=Path,
        default=None,
        help="Restore kglobalshortcutsrc and kwinrc from a backup directory",
    )
    parser.add_argument("--no-reload", action="store_true", help="Do not run kbuildsycoca6 / restart plasma-kglobalaccel")
    args = parser.parse_args()

    kglobal_path = args.config_dir / "kglobalshortcutsrc"

    if args.restore is not None:
        if not args.restore.is_dir():
            print(f"[error] Backup directory not found: {args.restore}", file=sys.stderr)
            return 1
        for name in ("kglobalshortcutsrc", "kwinrc"):
            src = args.restore / name
            dst = args.config_dir / name
            if src.exists():
                if args.dry_run:
                    print(f"[dry-run] Would restore {src} -> {dst}")
                else:
                    shutil.copy2(src, dst)
                    print(f"[ok] Restored {dst} from {src}")
        if not args.dry_run and not args.no_reload:
            reload_kde_shortcuts()
        return 0

    if args.uninstall:
        doc = KConfigDocument.load(kglobal_path)
        desktop_files = sorted(args.apps_dir.glob(f"{DESKTOP_PREFIX}*.desktop")) if args.apps_dir.exists() else []
        if args.dry_run:
            print(f"[dry-run] Would remove {len(desktop_files)} desktop file(s) from {args.apps_dir}")
            removed = doc.remove_qs_service_sections()
            print(f"[dry-run] Would remove {len(removed)} section(s) from {kglobal_path}")
            print("[dry-run] Note: to revert native [kwin]/[ksmserver]/[kmix] edits, use --restore <backup_dir>")
            return 0

        backup_dir = backup_configs(args.config_dir, args.state_dir)
        print(f"[backup] Saved configs to {backup_dir}")
        for df in desktop_files:
            df.unlink()
        removed = doc.remove_qs_service_sections()
        args.config_dir.mkdir(parents=True, exist_ok=True)
        kglobal_path.write_text(doc.dump(), encoding="utf-8")
        print(f"[ok] Removed {len(desktop_files)} desktop file(s) and {len(removed)} kglobalshortcutsrc section(s).")
        print("[info] To revert native KWin/KDE component shortcuts, run --restore <backup_dir>.")
        if not args.no_reload:
            reload_kde_shortcuts()
        return 0

    all_bindings = load_manifest(args.manifest)
    only_ids = {x.strip() for x in args.only.split(",") if x.strip()}
    skip_ids = {x.strip() for x in args.skip.split(",") if x.strip()}
    categories = {x.strip() for x in args.category.split(",") if x.strip()}

    selected: list[Binding] = []
    for b in all_bindings:
        if only_ids and b.id not in only_ids:
            continue
        if categories and b.category not in categories:
            continue
        if b.id in skip_ids:
            continue
        selected.append(b)

    doc = KConfigDocument.load(kglobal_path)

    is_full_run = not only_ids and not skip_ids and not categories
    manifest_desktop_ids = {b.desktop_id for b in all_bindings if b.binding_type == "desktop" and b.desktop_id}

    managed_targets = {(b.target_section, b.target_key) for b in selected}
    conflict_map: dict[str, list[ConflictMatch]] = {}
    for b in selected:
        b_conflicts: list[ConflictMatch] = []
        for sc in b.shortcuts:
            matches = doc.find_shortcut_conflicts(
                sc,
                ignore_section=b.target_section,
                ignore_key=b.target_key,
            )
            for m in matches:
                if (
                    is_full_run
                    and not args.keep_stale_desktop
                    and m.section.startswith(f"[services][{DESKTOP_PREFIX}")
                    and m.section[len("[services][") : -1] not in manifest_desktop_ids
                ):
                    continue
                b_conflicts.append(m)
        if b_conflicts:
            conflict_map[b.id] = b_conflicts

    native_count = sum(1 for b in selected if b.binding_type == "native")
    desktop_count = sum(1 for b in selected if b.binding_type == "desktop")
    print("=== Full end-4 -> KDE Plasma 6 Keybinds (Round 15) ===")
    for note in inspect_super_tap_status(args.config_dir):
        print(f"  * {note}")
    print(
        f"  * Selected bindings: {len(selected)} ({native_count} native KDE, {desktop_count} qs-ii-*.desktop) "
        f"| Live conflicts detected: {len(conflict_map)}"
    )
    print(f"  * Conflict policy: {'FORCE end-4 (backup first)' if args.force_conflicts else 'KEEP KDE defaults'}")
    print()

    if args.list_conflicts:
        if not conflict_map:
            print("No live conflicts detected in kglobalshortcutsrc for selected bindings.")
        else:
            print(f"{'ID':<26} {'TYPE':<8} {'SHORTCUTS':<28} {'CURRENT KDE OWNER'}")
            print("-" * 100)
            for b in selected:
                if b.id in conflict_map:
                    owners = "; ".join(f"{c.section} {c.key} ({c.matched_token})" for c in conflict_map[b.id])
                    sc_str = ", ".join(b.shortcuts)
                    print(f"{b.id:<26} {b.binding_type:<8} {sc_str:<28} {owners}")
        return 0

    to_install: list[Binding] = []
    skipped_conflicts: list[tuple[Binding, list[ConflictMatch]]] = []
    overridden_conflicts: list[tuple[Binding, list[ConflictMatch]]] = []

    for b in selected:
        conflicts = conflict_map.get(b.id, [])
        if conflicts and not args.force_conflicts:
            skipped_conflicts.append((b, conflicts))
            continue
        if conflicts and args.force_conflicts:
            overridden_conflicts.append((b, conflicts))
        to_install.append(b)

    for b in to_install:
        tag = "OVERRIDE" if any(x[0].id == b.id for x in overridden_conflicts) else "INSTALL "
        kind = "NATIVE " if b.binding_type == "native" else "DESKTOP"
        sc_str = ", ".join(b.shortcuts)
        print(f"  [{tag}|{kind}] {sc_str:<34} -> {b.id:<24} ({b.display_target})")
    for b, conflicts in skipped_conflicts:
        owners = "; ".join(f"{c.section} {c.key}" for c in conflicts)
        sc_str = ", ".join(b.shortcuts)
        print(f"  [SKIP    ] {sc_str:<34} -> {b.id:<24} (conflict: {owners})")

    stale_desktop_files: list[Path] = []
    if is_full_run and not args.keep_stale_desktop and args.apps_dir.exists():
        for df in sorted(args.apps_dir.glob(f"{DESKTOP_PREFIX}*.desktop")):
            if df.name not in manifest_desktop_ids:
                stale_desktop_files.append(df)

    if args.dry_run:
        if stale_desktop_files:
            print(f"\n[dry-run] Would prune {len(stale_desktop_files)} stale qs-ii-*.desktop file(s).")
        print("\n[dry-run] No files were modified.")
        return 0

    backup_dir = backup_configs(args.config_dir, args.state_dir)
    print(f"\n[backup] Saved existing configs to: {backup_dir}")

    pruned_sections: list[str] = []
    if is_full_run and not args.keep_stale_desktop:
        for df in stale_desktop_files:
            df.unlink()
        pruned_sections = doc.remove_qs_service_sections(keep_desktop_ids=manifest_desktop_ids)
        if stale_desktop_files or pruned_sections:
            print(
                f"[clean] Pruned {len(stale_desktop_files)} stale .desktop file(s) "
                f"and {len(pruned_sections)} stale kglobalshortcutsrc section(s)."
            )

    for b, conflicts in overridden_conflicts:
        for c in conflicts:
            if (c.section, c.key) in managed_targets:
                continue
            doc.unbind_shortcut_in_entry(c.section, c.key, c.shortcut)

    args.apps_dir.mkdir(parents=True, exist_ok=True)
    args.config_dir.mkdir(parents=True, exist_ok=True)
    home_dir = Path.home()

    for b in to_install:
        if b.binding_type == "native":
            doc.set_native_shortcut(
                component=b.component,
                action=b.action,
                shortcuts=b.shortcuts,
                default_shortcut=b.default_shortcut,
                friendly_name=b.friendly_name,
            )
        else:
            desktop_path = args.apps_dir / b.desktop_id
            desktop_path.write_text(render_desktop_file(b, home_dir), encoding="utf-8")
            doc.set_service_launch(b.desktop_id, b.shortcuts)

    kglobal_path.write_text(doc.dump(), encoding="utf-8")

    meta = {
        "schema_version": 2,
        "installed_ids": [b.id for b in to_install],
        "overridden_ids": [b.id for b, _ in overridden_conflicts],
        "skipped_conflict_ids": [b.id for b, _ in skipped_conflicts],
        "pruned_desktop_files": [df.name for df in stale_desktop_files],
        "pruned_sections": pruned_sections,
        "backup_dir": str(backup_dir),
    }
    (backup_dir / "install-meta.json").write_text(json.dumps(meta, indent=2) + "\n", encoding="utf-8")

    print(
        f"[ok] Installed {len(to_install)} binding(s) "
        f"({len(overridden_conflicts)} conflicts forced to end-4, {len(skipped_conflicts)} skipped)."
    )
    print(f"[info] Restore anytime with: python3 {Path(__file__).name} --restore {backup_dir}")

    if not args.no_reload:
        reload_kde_shortcuts()

    return 0


if __name__ == "__main__":
    sys.exit(main())