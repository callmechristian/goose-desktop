#!/usr/bin/env bash
# Dense two-output frame-building benchmark for AsciiNativeGrid (a 2560x1440 and a
# 1920x1080 window, frames alternating every 84 ms for 11 s): geometry build p95
# per output and the process's CPU. Offscreen only: no window on a monitor, no
# session bus. For the full wallpaper (scene engine included) at rest and
# animating, use stress/idle.py; for crash checks, stress/run.py.
set -euo pipefail

cd -- "$(dirname -- "$0")"
bash build.sh

# The offscreen platform renders with Qt's software scene graph here: frames are
# built (updatePaintNode) but the custom material is not drawn, so this measures
# the plugin's per-frame CPU work, not GPU cost.
log=$(mktemp)
# env execs qmlscene6, so $! is the benchmark's own pid (the only process this script stops).
env -u WAYLAND_DISPLAY -u DISPLAY -u QT_QPA_PLATFORMTHEME -u HYPRLAND_INSTANCE_SIGNATURE \
    QT_QPA_PLATFORM=offscreen DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent \
    QT_LOGGING_RULES='qml.debug=true' QT_FORCE_STDERR_LOGGING=1 \
    qmlscene6 benchmark.qml >"$log" 2>&1 &
bench_pid=$!
trap 'kill "$bench_pid" 2>/dev/null || true; rm -f "$log"' EXIT
python3 ../measure_process.py "$bench_pid" 8
wait "$bench_pid"
grep -E '^qml: BENCHMARK|rror' "$log" || cat "$log"
