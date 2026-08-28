#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# RQ3 re-run: the stochastically-stalled rounds. timeoff r2/r3 got stuck (~17 pages);
# realworld r1/r3 exhausted BFS at ~2 pages. Keep the good rounds (timeoff r1=64.34,
# realworld r2=85.05) and add two clean rounds each -> n=3. A round that stalls again
# (pages very low) is flagged in the verdict for a further re-run decision.
# Launch detached:  setsid nohup ./rq3_rerun.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/rq3_rerun.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "RQ3 re-run up $(date -Is) pid=$$ — waiting for VSCode"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
echo "VSCode gone $(date -Is) — 45s grace"; sleep 45; cd "$BASE" || exit 1

report() {
    local group="$1" f
    f=$(ls -td output_runs/${group}_run* 2>/dev/null | head -1)/coverage.json
    echo "---- $group done $(date -Is) ----"
    [ -f "$f" ] || { echo "  no coverage.json"; return; }
    "$PY" - "$f" <<'PYEOF'
import json,sys
s=json.load(open(sys.argv[1])).get("summary",{})
pg=s.get("total_explored_pages") or 0
flag=" <-- STALLED? low pages" if pg<40 else ""
print(f"  line={s.get('line_coverage_rate')}% pages={pg}{flag}")
PYEOF
}
run() { echo ""; echo "########## $1 start $(date -Is) ##########"; env $2 "$PY" agent_launcher.py $COMMON --group-id "$1" "$3"; echo "---- rc=$? ----"; report "$1"; }

run rq3_timeoff_rr2   "" timeoff
run rq3_timeoff_rr3   "" timeoff
run rq3_realworld_rr1 "ENABLE_AUTH_BOOTSTRAP=1" realworld
run rq3_realworld_rr3 "ENABLE_AUTH_BOOTSTRAP=1" realworld

echo ""; echo "==== RQ3 RE-RUN COMPLETE $(date -Is) ===="
