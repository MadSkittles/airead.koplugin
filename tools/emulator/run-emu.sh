#!/usr/bin/env bash
# Launch the prebuilt KOReader in "Emulator" device mode (same as `./kodev run`) for plugin development.
#
# Usage: run-emu.sh [-W width] [-H height] [-D dpi] [-p plugin_dir] [-n name] [-k ko_home] [-q] [-m] [book_or_dir ...]
#   -W/-H/-D  screen size and DPI (default 600x800 @ 167; closed-source screenshots use 1072x1448 @ 300)
#   -p        plugin source dir to symlink as $KO_HOME/plugins/<name>.koplugin
#   -n        plugin name (default: basename of -p without .koplugin)
#   -k        KO_HOME profile dir (default: $KOREADER_DEV_HOME/profile)
#   -q        quiet: no debug logging (default is `reader.lua -d`)
#   -m        manual session for a person: no safety guard. Without -m (automated tests) the guard
#             loads $KOREADER_DEV_HOME/safety/airead-safety.lua when it exists; ko-run.sh refuses to
#             drive a manual session.
# Environment: KOREADER_DEV_HOME (default ~/koreader-dev) holds koreader/ (runtime), profile/, logs/, books/.
# Dev hooks (2-devtools.lua): KO_DEV_WATCH (default 1, dev-inbox), KO_DEV_SCRIPT, KO_DEVSHOT_AT, KO_DEVSHOT_EXIT.
# Other useful env: EMULATE_READER_FLASH=1 (visualize e-ink refreshes), DISABLE_TOUCH=1 (keys-only device).
set -euo pipefail

DEV_HOME="${KOREADER_DEV_HOME:-$HOME/koreader-dev}"
RUNTIME="${KOREADER_RUNTIME:-$DEV_HOME/koreader/lib/koreader}"
KO_HOME="${KO_HOME:-$DEV_HOME/profile}"
W=600 H=800 DPI=167 PLUGIN="" NAME="" DEBUG="-d" MANUAL=0

while getopts "W:H:D:p:n:k:qmh" opt; do
    case $opt in
        W) W=$OPTARG ;;
        H) H=$OPTARG ;;
        D) DPI=$OPTARG ;;
        p) PLUGIN=$OPTARG ;;
        n) NAME=$OPTARG ;;
        k) KO_HOME=$OPTARG ;;
        q) DEBUG="" ;;
        m) MANUAL=1 ;;
        *) sed -n '2,17p' "$0"; exit 2 ;;
    esac
done
shift $((OPTIND - 1))

if [[ ! -x "$RUNTIME/reader.lua" ]]; then
    echo "error: KOReader runtime not found at $RUNTIME (see tools/emulator/README.md)" >&2
    exit 1
fi

if [[ -n "$PLUGIN" ]]; then
    PLUGIN="$(cd "$PLUGIN" && pwd)"
    if [[ ! -f "$PLUGIN/main.lua" || ! -f "$PLUGIN/_meta.lua" ]]; then
        echo "error: not a KOReader plugin dir (needs main.lua and _meta.lua): $PLUGIN" >&2
        exit 1
    fi
    NAME="${NAME:-$(basename "$PLUGIN" .koplugin)}"
    mkdir -p "$KO_HOME/plugins"
    target="$KO_HOME/plugins/$NAME.koplugin"
    if [[ -e "$target" && ! -L "$target" ]]; then
        echo "error: refusing to replace non-symlink $target" >&2
        exit 1
    fi
    ln -sfn "$PLUGIN" "$target"
    echo "plugin: $target -> $PLUGIN"
fi

mkdir -p "$DEV_HOME/logs" "$DEV_HOME/books"
LOG="$DEV_HOME/logs/emu-$(date +%Y%m%d-%H%M%S).log"
export KO_HOME EMULATE_READER_W="$W" EMULATE_READER_H="$H" EMULATE_READER_DPI="$DPI"
export KO_DEV_WATCH="${KO_DEV_WATCH:-1}"
# WSLg: a remote-desktop display change made SDL3's XRandR query abort KOReader with
# "BadRROutput (RRGetOutputInfo)". The emulator window has a fixed size; skip XRandR.
export SDL_VIDEO_X11_XRANDR="${SDL_VIDEO_X11_XRANDR:-0}"
# Real-account safety guard (airead/lib/safety_guard.lua): automated runs load the development
# safety file; a manual session runs like a normal install. A safety file inside the profile
# would apply to both, so it is not used here.
SAFETY_FILE="$DEV_HOME/safety/airead-safety.lua"
unset AIREAD_SAFETY_FILE WEREAD_SAFETY_FILE
for profile_file in "$KO_HOME/airead-safety.lua" "$KO_HOME/weread-safety.lua"; do
    if [[ -e "$profile_file" ]]; then
        echo "error: move $profile_file to $SAFETY_FILE (the profile copy would also guard manual sessions)" >&2
        exit 1
    fi
done
if [[ $MANUAL -eq 1 ]]; then
    mkdir -p "$KO_HOME"
    touch "$KO_HOME/.manual-session"
    echo "manual session: no safety guard"
else
    rm -f "$KO_HOME/.manual-session"
    if [[ -f "$SAFETY_FILE" ]]; then
        export AIREAD_SAFETY_FILE="$SAFETY_FILE"
        echo "automated session: safety guard $SAFETY_FILE"
    fi
fi
# Any of these would make KOReader pick the "Desktop" device and ~/.config/koreader instead.
unset KO_MULTIUSER APPIMAGE FLATPAK

args=("$@")
[[ ${#args[@]} -eq 0 ]] && args=("$DEV_HOME/books")

cd "$RUNTIME"
echo "KO_HOME=$KO_HOME  screen=${W}x${H}@${DPI}dpi  log=$LOG"
rc=85
while [[ $rc -eq 85 ]]; do # 85 = "Restart KOReader": reload plugin code without retyping
    set +e
    stdbuf -oL -eL ./reader.lua $DEBUG "${args[@]}" 2>&1 | tee -a "$LOG"
    rc=${PIPESTATUS[0]}
    set -e
    args=() # like bin/koreader: on restart, reopen the last document/folder instead
done
echo "KOReader exited with code $rc (log: $LOG)"
exit "$rc"
