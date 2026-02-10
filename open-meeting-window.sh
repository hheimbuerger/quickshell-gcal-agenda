#!/bin/bash
set -euo pipefail

# Parse arguments
USE_FLOAT=false
if [[ "${1:-}" == "--float" ]]; then
    USE_FLOAT=true
fi

# Priority order of monitors (where webcam is mounted)
MONITORS=("DP-1" "eDP-1" "DP-2")

# Window dimensions (for floating mode)
WINDOW_WIDTH=1280
WINDOW_HEIGHT=720

# Get the next meeting's conference URL from our script
MEETING_URL=$(python3 /path/to/calendar-agenda-waybar/calendar_agenda.py next-meeting-url 2>/dev/null || true)
# MEETING_URL=https://yahoo.com/

if [[ -z "$MEETING_URL" ]] || [[ "$MEETING_URL" == "None" ]]; then
    echo "No meeting URL found for next meeting" >&2
    exit 1
fi

# Find first available monitor from priority list
ACTIVE_MONITOR=""
for mon in "${MONITORS[@]}"; do
    if hyprctl monitors -j | jq -e ".[] | select(.name == \"$mon\")" >/dev/null 2>&1; then
        ACTIVE_MONITOR="$mon"
        break
    fi
done

if [[ -z "$ACTIVE_MONITOR" ]]; then
    echo "No priority monitors found, using focused monitor" >&2
    ACTIVE_MONITOR=$(hyprctl monitors -j | jq -r '.[] | select(.focused == true) | .name')
fi

# Get monitor info including active workspace
MONITOR_INFO=$(hyprctl monitors -j | jq ".[] | select(.name == \"$ACTIVE_MONITOR\")")
MONITOR_WIDTH=$(echo "$MONITOR_INFO" | jq -r '.width')
MONITOR_X=$(echo "$MONITOR_INFO" | jq -r '.x')
MONITOR_Y=$(echo "$MONITOR_INFO" | jq -r '.y')
ACTIVE_WORKSPACE=$(echo "$MONITOR_INFO" | jq -r '.activeWorkspace.id')

# Calculate right-side position (right edge - window width)
WINDOW_X=$((MONITOR_X + MONITOR_WIDTH - WINDOW_WIDTH))
WINDOW_Y=$MONITOR_Y

# Focus the target monitor's workspace so Chromium opens there
hyprctl dispatch workspace "$ACTIVE_WORKSPACE"

if [[ "$USE_FLOAT" == "false" ]]; then
    # Tiled mode: preselect that the next window should open on the right
    hyprctl dispatch layoutmsg "preselect right"
fi

# Get list of current window addresses before launching
BEFORE_WINDOWS=$(hyprctl clients -j | jq -r '.[].address')

# Launch chromium with the meeting URL
# Use --class to identify this as a meeting window for Hyprland rules
# Note: --class only works with --user-data-dir, so we use a persistent profile
MEETING_PROFILE="$HOME/.config/chromium-meeting-profile"
chromium --user-data-dir="$MEETING_PROFILE" --class=chromium-meeting --new-window "$MEETING_URL" >/dev/null 2>&1 &

# Wait for window to appear
sleep 2

# Find the new window by comparing before/after
AFTER_WINDOWS=$(hyprctl clients -j | jq -r '.[].address')
WINDOW_ADDRESS=$(comm -13 <(echo "$BEFORE_WINDOWS" | sort) <(echo "$AFTER_WINDOWS" | sort) | head -1)

if [[ -z "$WINDOW_ADDRESS" ]]; then
    echo "Warning: Could not find Chromium window" >&2
elif [[ "$USE_FLOAT" == "true" ]]; then
    # Position the floating window on the right side
    # (window is already floating via Hyprland rule)
    hyprctl dispatch movewindowpixel exact $WINDOW_X $WINDOW_Y,address:$WINDOW_ADDRESS
fi
