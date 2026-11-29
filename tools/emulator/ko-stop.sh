#!/usr/bin/env bash
# Stop the running emulator. Killing KOReader is enough: run-emu.sh only loops on exit
# code 85, so the launcher exits by itself. (Do not pkill by script name: the pattern
# would also match the shell that runs this command.)
set -u
pids=$(pgrep -f "^./luajit ./reader.lua" || true)
[[ -z "$pids" ]] && { echo "emulator is not running"; exit 0; }
kill -9 $pids
for _ in $(seq 1 20); do
    pgrep -f "^./luajit ./reader.lua" >/dev/null || { echo "emulator stopped"; exit 0; }
    sleep 0.25
done
echo "emulator still running" >&2
exit 1
