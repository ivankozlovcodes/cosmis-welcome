# welcome-cosmic

Workspace management CLI for [COSMIC Desktop](https://github.com/pop-os/cosmic-epoch) built on top of [cos-cli](https://github.com/estin/cos-cli).

## Requirements

- Python 3.11+
- [`cos-cli`](https://github.com/estin/cos-cli)
- `kitty` + `fzf` — for `ws pick`
- `gtk-launch` — for `profile-load` auto-launch

## Install

```sh
ln -sf $(pwd)/ws ~/.local/bin/ws
```

## Configuration

### `workspaces.toml`

Maps human-readable names to COSMIC workspace group + UI number. Order controls `ws pick` list order.

```toml
[workspaces.dev]
group   = 1      # 0 = HDMI-A-4, 1 = DP-3
ui_name = "2"    # workspace number shown in COSMIC UI
```

> **Note:** `ui_name` is the displayed workspace number, not the internal index (which COSMIC assigns non-sequentially). The tool resolves internal indices at runtime.

---

## Commands

### `ws list`
Show all configured workspaces.

```
ws list
```

---

### `ws activate <name>`
Switch to a named workspace.

```
ws activate dev
ws activate comms
```

---

### `ws move <name>`
Move the focused window to a named workspace.

```
ws move dev
ws move comms --follow        # also switch to that workspace
ws move dev --all             # move all windows of the same app
ws move dev --index 3         # move app at index 3 (from ws info)
```

---

### `ws pick`
Open a `kitty` + `fzf` picker to move the focused window. Designed for keybind use — captures the focused window before the picker opens, so picker focus-steal doesn't affect the target.

Toggles: pressing the keybind again closes the picker.

```
ws pick
```

**Recommended keybind:** `Super+Shift+M` → `ws pick`

**COSMIC window rule** (for floating centered picker):
Add to `~/.config/cosmic/com.system76.CosmicSettings.WindowRules/v1/tiling_exception_custom`:
```
(
    appid: "ws-picker",
    title: ".*",
    enabled: true
)
```

---

### `ws profile-save <name>`
Snapshot all running apps — workspace position, window states, and auto-detected launch commands.

```
ws profile-save work
```

Profiles are saved to `profiles/<name>.toml`. Each app entry includes a `launch` field (desktop entry ID for `gtk-launch`) detected via `.desktop` file scanning (`Name` match then `StartupWMClass` match). Set `launch = ""` to prevent auto-launch for that app.

---

### `ws profile-load <name>`
Restore a saved layout. For each app in the profile:
- If running → move to saved workspace, re-apply states
- If not running and `launch` is set → `gtk-launch <launch>`, wait up to 30s for app to appear, then move
- If not running and no `launch` → print skip message

Multiple windows of the same app are assigned round-robin to their saved positions.

```
ws profile-load work
```

---

### `ws profile-list`
List all saved profiles.

```
ws profile-list
```

---

### `ws profile-show <name>`
Display profile contents — app IDs, target workspaces, launch commands, and saved states.

```
ws profile-show work
```

---

### `ws profile-delete <name>`
Remove a saved profile.

```
ws profile-delete work
```

---

## Suggested Keybinds

| Shortcut | Command | Action |
|----------|---------|--------|
| `Super+Shift+M` | `ws pick` | Move focused window (picker) |
| `Super+Ctrl+S` | `ws profile-save default` | Save current layout |
| `Super+Ctrl+L` | `ws profile-load default` | Restore saved layout |

Set via **COSMIC Settings → Keyboard → Keyboard Shortcuts → Custom Shortcuts**.

---

## Known Limitations

- `profile-load` restores position only for already-running apps (or apps with a `launch` command). Window geometry and split layouts cannot be restored — COSMIC's protocol does not expose this.
- Multiple windows of the same app restore in COSMIC's reported order, which may not match the original order across reboots.
- `ws pick` is designed for keybind use. When run from a terminal, the terminal itself is the "focused window" and will be moved.
