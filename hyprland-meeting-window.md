# Hyprland Meeting Window

Opens the next calendar meeting URL in a floating Chromium window positioned on the right side of a specific monitor.

## How it works

1. **Script**: `open-meeting-window.sh` fetches the next meeting URL via `calendar_agenda.py next-meeting-url`
2. **Monitor selection**: Checks monitors in priority order: `DP-1` (webcam monitor), `eDP-1` (laptop), `DP-2` (fallback)
3. **Chromium launch**: Opens with custom class `chromium-meeting` using a persistent profile at `~/.config/chromium-meeting-profile`
4. **Window positioning**: Hyprland window rule floats the window and positions it dynamically on the right side

## Hyprland window rule

In `~/.config/hypr/apps.conf` using the new block-based syntax:

```conf
windowrule {
  name = floating-chromium-meeting
  float = on
  size = (1200) (800)
  move = (monitor_w-window_w-50) (50)
  match:class = ^(chromium-meeting)$
}
```

- **`size`**: 1200×800 window
- **`move`**: Positioned 50px from right edge, 50px from top
  - `(monitor_w-window_w-50)` = monitor width - window width - 50px
  - `(50)` = 50px from top
- **`match:class`**: Matches windows with class `chromium-meeting`

## Chromium `--class` limitation

The `--class` flag only works when combined with `--user-data-dir`. We use a persistent profile directory at `~/.config/chromium-meeting-profile` so that login state and cookies persist across meeting windows.

## Script usage

```bash
# Float mode (default): uses Hyprland window rule for positioning
./open-meeting-window.sh

# Tile mode: opens in tiled layout, preselecting right split
./open-meeting-window.sh --float
```

The script:
1. Queries available monitors via `hyprctl monitors -j`
2. Selects the first available from the priority list
3. Switches to that monitor's active workspace
4. Launches Chromium with the meeting URL
5. In float mode (default), the window rule handles positioning automatically

## Monitor priority

Defined in `open-meeting-window.sh`:

```bash
MONITORS=("DP-1" "eDP-1" "DP-2")
```

If none are available, falls back to the currently focused monitor.

## Integration

The script is called from your waybar calendar module or keybinding to open the next scheduled meeting.
