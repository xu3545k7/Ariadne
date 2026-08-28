#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Validate the stability fix on timeoff:
#   Fix 1 (budget floor): EXPLORE_BUDGET_FLOOR_MINUTES=50 — reject the rule-based
#         BFS "DONE" while <50min elapsed and graph non-trivial; re-seed frontier.
#   Fix 3 (anti-fixation): URL step-budget guard (baked into main.py).
#   + role-cycle disabled (avoids the dead-end admin switch).
# n=2 so we can see whether it is STABLE (not a one-off). Waits for VSCode to close
# and the machine to be idle, then runs. Launch: setsid nohup ./timeoff_floorfix_n2.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/timeoff_floorfix_n2.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "timeoff floorfix n=2 up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1

run() { echo ""; echo "########## $1 start $(date -Is) ##########"
    env ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50 \
        "$PY" agent_launcher.py $COMMON --group-id "$1" timeoff
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    bf=$(grep -c "budget_floor" "$L" 2>/dev/null)
    fd=$(grep -c "FalseDone" "$L" 2>/dev/null)
    echo "---- $1 rc=$? | $(grep -E 'Status.*step=' "$L" 2>/dev/null | tail -1 | grep -oE 'step=[0-9]+|line=[0-9.]+%') | budget_floor=$bf FalseDone=$fd"; }

run timeoff_floor_r1
run timeoff_floor_r2

echo ""; echo "=== timeoff floorfix n=2 RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    return s.get("line_coverage_rate"), s.get("total_explored_pages")
r=[cov(f"timeoff_floor_r{i}") for i in (1,2)]
print("timeoff floorfix:", [f"{c[0]}%(pg{c[1]})" if c else "-" for c in r])
v=[c[0] for c in r if c and c[0]]
if v: print(f"mean={round(st.mean(v),2)}  min={min(v)}  max={max(v)}  (baseline early-stop ~43, fixation ~55, target 60+)")
PYEOF
echo "==== DONE $(date -Is) ===="
