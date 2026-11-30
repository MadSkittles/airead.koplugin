#!/usr/bin/env bash
# Run a dev scenario inside the RUNNING emulator (via $KO_HOME/dev-inbox) and print its output.
# Usage: ko-run.sh <scenario.lua | name in tools/emulator/scenarios or .local/tools/emulator/scenarios> [timeout_s=60] [done_regex=SCENARIO_DONE]
#   Prints DEVLOG lines, guard blocks and errors logged after the drop; exits 1 on timeout/failure.
#   Scenarios should call dev.done() when their last step finishes.
#   Special: `ko-run.sh restart` reloads plugin code and waits for the new instance to be ready.
set -uo pipefail
DEV_HOME="${KOREADER_DEV_HOME:-$HOME/koreader-dev}"
KO_HOME="${KO_HOME:-$DEV_HOME/profile}"
SCENARIOS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/scenarios"
# Personal scenarios (checks on a real account) stay untracked in .local/ of the repository.
LOCAL_SCENARIOS="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/.local/tools/emulator/scenarios"
INBOX="$KO_HOME/dev-inbox"
# The newest log of this profile's instance (another profile may have an emulator running too).
LOG=""
for candidate in $(ls -t "$DEV_HOME"/logs/emu-*.log 2>/dev/null | head -5); do
    if head -c 2000000 "$candidate" | grep -aq "$KO_HOME/"; then LOG="$candidate"; break; fi
done
[[ -n "$LOG" ]] || LOG="$(ls -t "$DEV_HOME"/logs/emu-*.log 2>/dev/null | head -1)"
scenario="${1:?scenario required}"
timeout="${2:-60}"
done_re="${3:-SCENARIO_DONE}"
[[ -f "$scenario" ]] || { [[ -f "$SCENARIOS/${scenario%.lua}.lua" ]] && scenario="$SCENARIOS/${scenario%.lua}.lua"; }
[[ -f "$scenario" ]] || scenario="$LOCAL_SCENARIOS/${scenario%.lua}.lua"
[[ -f "$scenario" ]] || { echo "no such scenario: $1" >&2; exit 2; }
pgrep -f "^./luajit ./reader.lua" >/dev/null || { echo "emulator is not running" >&2; exit 2; }
# A person is testing without the safety guard (run-emu.sh -m): only a restart may be sent.
if [[ -f "$KO_HOME/.manual-session" && "$(basename "$scenario")" != "restart.lua" ]]; then
    echo "refusing: $KO_HOME is a manual session without the safety guard (relaunch run-emu.sh without -m)" >&2
    exit 2
fi
[[ -n "$LOG" ]] || { echo "no emulator log found" >&2; exit 2; }
mkdir -p "$INBOX"

name="$(date +%s%N)-$(basename "$scenario")"
start_line=$(( $(wc -l < "$LOG") + 1 ))
if [[ "$(basename "$scenario")" == "restart.lua" ]]; then
    done_re="DEVINBOX watching"
    timeout=$(( timeout > 40 ? timeout : 40 ))
fi
cp "$scenario" "$INBOX/$name"
status=1
for _ in $(seq 1 $(( timeout * 2 ))); do
    new="$(tail -n +"$start_line" "$LOG")"
    if grep -aqE "DEVINBOX failed|DEVSCRIPT step .* failed" <<<"$new"; then status=1; break; fi
    if grep -aqE "$done_re" <<<"$new"; then status=0; break; fi
    sleep 0.5
done
tail -n +"$start_line" "$LOG" \
    | grep -aE "DEVLOG|DEVSHOT|DEVINBOX failed|DEVSCRIPT step|SAFETY GUARD blocked|ERROR|stack traceback|^\s+\S+\.lua:[0-9]+:" \
    | grep -aviE "cookie|wr_skey|api_key|apikey|Bearer|accessToken|refreshToken" \
    | sed -E 's/^[0-9\/: -]+(INFO|WARN|ERROR|DEBUG) +//' | cut -c1-1500
[[ $status -eq 0 ]] || echo "!! scenario did not finish (timeout ${timeout}s or failure)"
[[ -f "$INBOX/$name.err" ]] && { echo "--- error:"; cat "$INBOX/$name.err"; }
exit $status
