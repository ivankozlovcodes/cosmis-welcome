#!/usr/bin/env python3
"""ws — workspace manager for COSMIC Desktop via cos-cli

Commands:
  ws list                           list configured workspaces
  ws activate <name>                switch to named workspace
  ws move <name> [--follow] [--all] move focused window to named workspace
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path

CONFIG = Path(__file__).resolve().parent / "workspaces.toml"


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


def cos_info() -> dict:
    result = subprocess.run(["cos-cli", "info", "--json"], capture_output=True, text=True)
    if result.returncode != 0:
        sys.exit(f"error: cos-cli info failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def resolve_ws_index(info: dict, group: int, ui_name: str) -> int:
    """Resolve UI workspace name → internal index (order is not guaranteed by COSMIC)."""
    for g in info["workspace_groups"]:
        if g["index"] == group:
            for ws in g["workspaces"]:
                if ws["name"] == ui_name:
                    return ws["index"]
    sys.exit(f"error: workspace not found — group={group} ui_name={ui_name}")


def focused_app_index(info: dict) -> int:
    for app in info["apps"]:
        if "activated" in app.get("state", []):
            return app["index"]
    sys.exit("error: no focused window found")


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


def cmd_move(config: dict, name: str, follow: bool, all_windows: bool, **_):
    workspaces = config["workspaces"]
    if name not in workspaces:
        sys.exit(f"error: unknown workspace '{name}' — run: ws list")

    ws = workspaces[name]
    info = cos_info()
    ws_idx = resolve_ws_index(info, ws["group"], ws["ui_name"])

    if all_windows:
        app_idx = focused_app_index(info)
        focused_app = next(a for a in info["apps"] if a["index"] == app_idx)
        app_id = focused_app["app_id"]
        targets = [a["index"] for a in info["apps"] if a["app_id"] == app_id]
    else:
        targets = [focused_app_index(info)]

    for t in targets:
        subprocess.run(
            ["cos-cli", "move", "-i", str(t), "-w", str(ws_idx), "-g", str(ws["group"])]
        )

    if follow:
        subprocess.run(
            ["cos-cli", "ws-activate", "-w", str(ws_idx), "-g", str(ws["group"])]
        )


def main():
    parser = argparse.ArgumentParser(prog="ws", add_help=True)
    sub = parser.add_subparsers(dest="cmd", metavar="command")

    sub.add_parser("list", help="list configured workspaces")

    p_activate = sub.add_parser("activate", help="switch to named workspace")
    p_activate.add_argument("name")

    p_move = sub.add_parser("move", help="move focused window to named workspace")
    p_move.add_argument("name")
    p_move.add_argument("--follow", action="store_true", help="also switch to that workspace")
    p_move.add_argument("--all", dest="all_windows", action="store_true",
                        help="move all windows of same app_id")

    args = parser.parse_args()
    if not args.cmd:
        parser.print_help()
        sys.exit(0)

    config = load_config()
    dispatch = {"list": cmd_list, "activate": cmd_activate, "move": cmd_move}
    dispatch[args.cmd](config=config, **vars(args))


if __name__ == "__main__":
    main()
