#!/usr/bin/env python3
"""ws — workspace manager for COSMIC Desktop via cos-cli

Commands:
  ws list                             list configured workspaces
  ws activate <name>                  switch to named workspace
  ws move <name> [--follow] [--all]   move focused window to named workspace
  ws profile-save <name>              snapshot current layout
  ws profile-load <name>              restore layout, launching missing apps
  ws profile-list                     list saved profiles
  ws profile-show <name>              display profile contents
  ws profile-delete <name>            remove profile
"""

import argparse
import json
import subprocess
import sys
import time
from collections import defaultdict
from datetime import datetime
from pathlib import Path

ROOT         = Path(__file__).resolve().parent
CONFIG       = ROOT / "workspaces.toml"
PROFILES_DIR = ROOT / "profiles"

DESKTOP_DIRS = [
    Path.home() / ".local/share/applications",
    Path("/usr/share/applications"),
    Path("/var/lib/flatpak/exports/share/applications"),
    Path.home() / ".local/share/flatpak/exports/share/applications",
]


# ── Config / TOML ─────────────────────────────────────────────────────────────

def load_config() -> dict:
    try:
        import tomllib
    except ImportError:
        try:
            import tomli as tomllib
        except ImportError:
            sys.exit("error: Python 3.11+ required (tomllib) or install tomli")
    with open(CONFIG, "rb") as f:
        return tomllib.load(f)


def load_toml(path: Path) -> dict:
    try:
        import tomllib
    except ImportError:
        import tomli as tomllib
    with open(path, "rb") as f:
        return tomllib.load(f)


# ── cos-cli wrappers ───────────────────────────────────────────────────────────

def cos_info() -> dict:
    result = subprocess.run(["cos-cli", "info", "--json"], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"error: cos-cli info failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def resolve_ws_index(info: dict, group: int, ui_name: str) -> int:
    """Resolve UI workspace name → internal index (order not guaranteed by COSMIC)."""
    for g in info["workspace_groups"]:
        if g["index"] == group:
            for ws in g["workspaces"]:
                if ws["name"] == ui_name:
                    return ws["index"]
    sys.exit(f"error: workspace not found — group={group} ui_name={ui_name}")


def find_running_matches(info: dict, app_id: str) -> list[dict]:
    """Exact match first, then case-insensitive partial."""
    exact = [a for a in info["apps"] if a["app_id"] == app_id]
    if exact:
        return exact
    return [a for a in info["apps"] if app_id.lower() in a["app_id"].lower()]


# ── Desktop entry detection ────────────────────────────────────────────────────

def find_desktop_id(app_id: str) -> str:
    """Find gtk-launch desktop ID for an app_id. Returns '' if not found.

    Pass 1: basename match  (<app_id>.desktop, lowercased variant)
    Pass 2: StartupWMClass= scan across all .desktop files
    """
    candidates = [f"{app_id}.desktop", f"{app_id.lower()}.desktop"]

    for d in DESKTOP_DIRS:
        for name in candidates:
            if (d / name).exists():
                return (d / name).stem

    for d in DESKTOP_DIRS:
        if not d.exists():
            continue
        for p in sorted(d.glob("*.desktop")):
            try:
                for line in p.read_text(errors="ignore").splitlines():
                    if line.startswith("StartupWMClass="):
                        wm_class = line.split("=", 1)[1].strip()
                        if wm_class.lower() == app_id.lower():
                            return p.stem
            except OSError:
                continue

    return ""


# ── Launch + wait ──────────────────────────────────────────────────────────────

def launch_and_wait(launch_id: str, app_id: str, timeout: int = 30) -> list[dict]:
    """gtk-launch <launch_id>, poll until app_id appears. Returns matches or []."""
    subprocess.Popen(
        ["gtk-launch", launch_id],
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    for _ in range(timeout * 2):
        time.sleep(0.5)
        info = cos_info()
        matches = find_running_matches(info, app_id)
        if matches:
            return matches
    return []


# ── Workspace helpers ──────────────────────────────────────────────────────────

def ws_alias_for(config: dict, group: int, ui_name: str) -> str | None:
    for alias, ws in config["workspaces"].items():
        if ws["group"] == group and ws["ui_name"] == ui_name:
            return alias
    return None


def focused_app_index(info: dict) -> int:
    for app in info["apps"]:
        if "activated" in app.get("state", []):
            return app["index"]
    sys.exit("error: no focused window found")


# ── Profile I/O ───────────────────────────────────────────────────────────────

def profile_path(name: str) -> Path:
    return PROFILES_DIR / f"{name}.toml"


def write_profile(path: Path, entries: list[dict]) -> None:
    lines = [f'saved_at = "{datetime.now().strftime("%Y-%m-%dT%H:%M:%S")}"\n\n']
    for e in entries:
        lines.append("[[apps]]\n")
        lines.append(f'app_id    = "{e["app_id"]}"\n')
        lines.append(f'launch    = "{e.get("launch", "")}"\n')
        if e.get("workspace"):
            lines.append(f'workspace = "{e["workspace"]}"\n')
        lines.append(f'group     = {e["group"]}\n')
        lines.append(f'ui_name   = "{e["ui_name"]}"\n')
        states_str = ", ".join(f'"{s}"' for s in e["states"])
        lines.append(f'states    = [{states_str}]\n')
        lines.append("\n")
    path.write_text("".join(lines))


# ── Commands ──────────────────────────────────────────────────────────────────

def cmd_list(config: dict, **_):
    print("Workspaces:")
    for name, ws in config["workspaces"].items():
        print(f"  {name:<12} group={ws['group']}  ui_ws={ws['ui_name']}")


def cmd_activate(config: dict, name: str, **_):
    workspaces = config["workspaces"]
    if name not in workspaces:
        sys.exit(f"error: unknown workspace '{name}' — run: ws list")
    ws = workspaces[name]
    info = cos_info()
    idx = resolve_ws_index(info, ws["group"], ws["ui_name"])
    result = subprocess.run(
        ["cos-cli", "ws-activate", "-w", str(idx), "-g", str(ws["group"])]
    )
    sys.exit(result.returncode)


def cmd_move(config: dict, name: str, follow: bool, all_windows: bool, app_index: int | None = None, **_):
    workspaces = config["workspaces"]
    if name not in workspaces:
        sys.exit(f"error: unknown workspace '{name}' — run: ws list")
    ws = workspaces[name]
    info = cos_info()
    ws_idx = resolve_ws_index(info, ws["group"], ws["ui_name"])

    if all_windows:
        base_idx = app_index if app_index is not None else focused_app_index(info)
        focused_app = next((a for a in info["apps"] if a["index"] == base_idx), None)
        if not focused_app:
            sys.exit(f"error: no app at index {base_idx}")
        targets = [a["index"] for a in info["apps"] if a["app_id"] == focused_app["app_id"]]
    else:
        targets = [app_index if app_index is not None else focused_app_index(info)]

    for t in targets:
        subprocess.run(
            ["cos-cli", "move", "-i", str(t), "-w", str(ws_idx), "-g", str(ws["group"])]
        )
    if follow:
        subprocess.run(
            ["cos-cli", "ws-activate", "-w", str(ws_idx), "-g", str(ws["group"])]
        )


KITTY_BIN = "/home/kozy/.local/kitty.app/bin/kitty"
WS_PICKER_CLASS = "ws-picker"


def cmd_pick(config: dict, **_):
    """Toggle kitty+fzf picker to move the currently focused window."""
    # Toggle: if picker already open, close it
    check = subprocess.run(
        ["pgrep", "-f", f"kitty --class {WS_PICKER_CLASS}"],
        capture_output=True,
    )
    if check.returncode == 0:
        subprocess.run(["pkill", "-f", f"kitty --class {WS_PICKER_CLASS}"])
        return

    info = cos_info()
    idx  = focused_app_index(info)

    names = list(config["workspaces"].keys())
    ws_list = "\n".join(names)

    inner = (
        f"printf '{ws_list}\\n' | "
        f"fzf --height=100% --prompt='move to → ' --no-info | "
        f"read -l name; and test -n \"$name\"; and ws move --index {idx} $name"
    )
    subprocess.Popen(
        [
            KITTY_BIN,
            "--class",    WS_PICKER_CLASS,
            "-o", "remember_window_size=no",
            "-o", "initial_window_width=400",
            "-o", "initial_window_height=250",
            "-o", "window_padding_width=8",
            "fish", "-c", inner,
        ],
        start_new_session=True,
    )


def cmd_profile_save(config: dict, name: str, **_):
    info = cos_info()
    entries = []
    for app in info["apps"]:
        if not app.get("workspaces"):
            continue
        primary = app["workspaces"][0]
        group   = primary["group_index"]
        ui_name = primary["workspace"]
        alias   = ws_alias_for(config, group, ui_name)
        launch  = find_desktop_id(app["app_id"])
        entries.append({
            "app_id":    app["app_id"],
            "launch":    launch,
            "workspace": alias or "",
            "group":     group,
            "ui_name":   ui_name,
            "states":    app.get("state", []),
        })

    PROFILES_DIR.mkdir(exist_ok=True)
    path = profile_path(name)
    write_profile(path, entries)
    detected   = sum(1 for e in entries if e["launch"])
    undetected = len(entries) - detected
    note = f"  ({undetected} apps need manual launch= in profile)" if undetected else ""
    print(f"Saved profile '{name}' ({len(entries)} apps, {detected} auto-launch){note}")
    print(f"→ {path}")


def cmd_profile_load(config: dict, name: str, **_):
    path = profile_path(name)
    if not path.exists():
        sys.exit(f"error: profile '{name}' not found — run: ws profile-list")

    profile  = load_toml(path)
    info     = cos_info()
    settable = {"fullscreen", "maximized", "minimized", "sticky"}

    entries_by_id: dict[str, list] = defaultdict(list)
    for entry in profile.get("apps", []):
        entries_by_id[entry["app_id"]].append(entry)

    def running_map(current_info: dict) -> dict[str, list]:
        m: dict[str, list] = defaultdict(list)
        for app in current_info["apps"]:
            m[app["app_id"]].append(app)
        return m

    for app_id, entries in entries_by_id.items():
        rmap = running_map(info)
        running = rmap.get(app_id) or [
            a for aid, apps in rmap.items()
            if app_id.lower() in aid.lower()
            for a in apps
        ]

        if not running:
            launch_id = entries[0].get("launch", "")
            if launch_id:
                print(f"  launching: {app_id} (gtk-launch {launch_id})...")
                running = launch_and_wait(launch_id, app_id)
                if not running:
                    print(f"  warn: '{app_id}' didn't appear within 30s, skipping")
                    continue
                info = cos_info()  # refresh indices after new window appears
            else:
                print(f"  skip: '{app_id}' not running (set launch= in profile to auto-launch)")
                continue

        for entry, app in zip(entries, running):
            alias = entry.get("workspace")
            if alias and alias in config["workspaces"]:
                ws_cfg  = config["workspaces"][alias]
                group   = ws_cfg["group"]
                ui_name = ws_cfg["ui_name"]
            else:
                group   = entry["group"]
                ui_name = entry["ui_name"]

            ws_idx = resolve_ws_index(info, group, ui_name)
            subprocess.run(
                ["cos-cli", "move", "-i", str(app["index"]),
                 "-w", str(ws_idx), "-g", str(group)],
                capture_output=True,
            )
            for state in entry.get("states", []):
                if state in settable:
                    subprocess.run(
                        ["cos-cli", "state", "-i", str(app["index"]), f"--{state}"],
                        capture_output=True,
                    )
            display_ws = alias or f"group={group} ws={ui_name}"
            print(f"  restored: {app['app_id']} → {display_ws}")


def cmd_profile_list(**_):
    if not PROFILES_DIR.exists() or not list(PROFILES_DIR.glob("*.toml")):
        print("No profiles saved.")
        return
    print("Profiles:")
    for p in sorted(PROFILES_DIR.glob("*.toml")):
        data   = load_toml(p)
        n_apps = len(data.get("apps", []))
        has_launch = sum(1 for a in data.get("apps", []) if a.get("launch"))
        print(f"  {p.stem:<20} {n_apps} apps  {has_launch} auto-launch  saved={data.get('saved_at', '?')}")


def cmd_profile_show(name: str, **_):
    path = profile_path(name)
    if not path.exists():
        sys.exit(f"error: profile '{name}' not found — run: ws profile-list")
    data = load_toml(path)
    print(f"Profile: {name}  (saved {data.get('saved_at', '?')})")
    print(f"  {'app_id':<35} {'workspace':<12} {'launch':<30} states")
    print(f"  {'-'*35} {'-'*12} {'-'*30} ------")
    for app in data.get("apps", []):
        ws_label = app.get("workspace") or f"group={app['group']} ws={app['ui_name']}"
        states   = ", ".join(app.get("states", [])) or "—"
        launch   = app.get("launch") or "(none)"
        print(f"  {app['app_id']:<35} {ws_label:<12} {launch:<30} {states}")


def cmd_profile_delete(name: str, **_):
    path = profile_path(name)
    if not path.exists():
        sys.exit(f"error: profile '{name}' not found")
    path.unlink()
    print(f"Deleted profile '{name}'")


# ── CLI ───────────────────────────────────────────────────────────────────────

def main():
    parser = argparse.ArgumentParser(prog="ws", add_help=True)
    sub = parser.add_subparsers(dest="cmd", metavar="command")

    sub.add_parser("list", help="list configured workspaces")

    p_act = sub.add_parser("activate", help="switch to named workspace")
    p_act.add_argument("name")

    p_mv = sub.add_parser("move", help="move focused window to named workspace")
    p_mv.add_argument("name")
    p_mv.add_argument("--follow", action="store_true", help="also switch to that workspace")
    p_mv.add_argument("--all", dest="all_windows", action="store_true",
                      help="move all windows of same app_id")
    p_mv.add_argument("--index", type=int, default=None, dest="app_index",
                      help="move app at this index instead of focused window")

    sub.add_parser("pick", help="kitty+fzf picker to move focused window")

    p_ps = sub.add_parser("profile-save", help="snapshot current layout")
    p_ps.add_argument("name")

    p_pl = sub.add_parser("profile-load", help="restore layout, launching missing apps")
    p_pl.add_argument("name")

    sub.add_parser("profile-list", help="list saved profiles")

    p_ph = sub.add_parser("profile-show", help="display profile contents")
    p_ph.add_argument("name")

    p_pd = sub.add_parser("profile-delete", help="remove a profile")
    p_pd.add_argument("name")

    args = parser.parse_args()
    if not args.cmd:
        parser.print_help()
        sys.exit(0)

    no_config_cmds = {"profile-list", "profile-show", "profile-delete"}

    config = {} if args.cmd in no_config_cmds else load_config()

    dispatch = {
        "list":           cmd_list,
        "activate":       cmd_activate,
        "move":           cmd_move,
        "pick":           cmd_pick,
        "profile-save":   cmd_profile_save,
        "profile-load":   cmd_profile_load,
        "profile-list":   cmd_profile_list,
        "profile-show":   cmd_profile_show,
        "profile-delete": cmd_profile_delete,
    }
    dispatch[args.cmd](config=config, **vars(args))


if __name__ == "__main__":
    main()
