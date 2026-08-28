#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Login bounce is fixed (1 login/run, verified) and timeoff is now stable, but runs hit
# --max-steps 3000 at only ~33min because cheap steps burn the budget early. Re-run with
# max-steps 8000 so the run is TIME-bounded at 60min again (like the historical 62-65 runs)
# to see the true coverage ceiling now that login no longer wastes the budget. All fixes on.
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/timeoff_maxstep_validation.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "timeoff max-steps=8000 validation up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1
run() { echo ""; echo "########## $1 start $(date -Is) ##########"
    env ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50 \
        "$PY" agent_launcher.py $COMMON --group-id "$1" timeoff
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    login=$(grep -cE 'Judgment: success=(True|False)' "$L" 2>/dev/null)
    term=$(grep -oE 'max_steps|Watchdog.*Timeout' "$L" 2>/dev/null | tail -1)
    echo "---- $1 | $(grep -oE 'step=[0-9]+' "$L"|tail -1) login-submits=$login term=$term"; }
run timeoff_ms2_r1
run timeoff_ms2_r2
echo ""; echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    return s.get("line_coverage_rate"), s.get("total_explored_pages")
r=[cov(f"timeoff_ms2_r{i}") for i in (1,2)]
print("timeoff max-steps=8000:", [f"{c[0]}%(pg{c[1]})" if c else "-" for c in r])
v=[c[0] for c in r if c and c[0]]
if v: print(f"mean={round(st.mean(v),2)} min={min(v)} max={max(v)} spread={round(max(v)-min(v),2)}")
print("vs step-capped 3000: 57.23/59.41 (m58.32, cut at 33min)")
PYEOF
echo "==== DONE $(date -Is) ===="
