#!/bin/sh
# The wizard must start in --test mode and stay up; it runs until killed, so 124 means "stayed up".
# Skipped (77) without a display.
[ -n "$DISPLAY$WAYLAND_DISPLAY" ] || exit 77
timeout 20 "$1" --test
status=$?
[ "$status" -eq 124 ] || { echo "installer --test exited early with $status"; exit 1; }
