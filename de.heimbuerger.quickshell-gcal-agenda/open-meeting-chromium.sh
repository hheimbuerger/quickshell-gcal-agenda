#!/usr/bin/env bash
# Default meeting-launch script for the quickshell-gcal-agenda plugin.
# Called as: open-meeting-chromium.sh <url>
#
# Override via the plugin's "meetingLaunchScript" setting to use your own —
# this is deliberately a standalone script rather than plugin code, since
# how you actually want a meeting opened (browser, profile, window class,
# monitor placement) is personal/system-specific, not something the plugin
# should own an opinion on beyond a working default.
#
# --class only takes effect together with --user-data-dir, hence the
# persistent profile. This script doesn't pick a monitor or position the
# window itself — that's owned entirely by a Hyprland window rule matching
# the chromium-meeting class (see windows.lua in an Omarchy/Hyprland setup).
set -euo pipefail

url="${1:?Usage: $0 <url>}"
profile_dir="${CHROMIUM_MEETING_PROFILE_DIR:-$HOME/.config/chromium-meeting-profile}"

exec chromium \
  "--user-data-dir=${profile_dir}" \
  --class=chromium-meeting \
  --new-window \
  "$url"
