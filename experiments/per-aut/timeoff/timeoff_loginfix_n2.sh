#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Validate the LOGIN-LOOP fix (form_success_detector: URL-move override + skip
# success/info alert banners). This kills the false-negative that trapped runs in
# an endless re-login loop (P51 read "Welcome back!" as an error). All fixes on:
#   - login false-negative fix (form_success_detector.py)   <-- the new one
#   - budget floor (EXPLORE_BUDGET_FLOOR_MINUTES=50)
#   - role-cycle disabled (ROLE_CYCLE_DISABLE_OVERRIDE=1)
# n=2 to check STABILITY. Waits for VSCode + idle. Launch: setsid nohup ./timeoff_loginfix_n2.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/timeoff_loginfix_n2.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "timeoff loginfix n=2 up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1

run() { echo ""; echo "########## $1 start $(date -Is) ##########"
    env ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50 \
        "$PY" agent_launcher.py $COMMON --group-id "$1" timeoff
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    login=$(grep -cE '\[P50-Login\]|\[P50-Breakthrough\]|\[P51-Decision\]|\[P51-Login\]' "$L" 2>/dev/null)
    nav=$(grep -cE 'navigating to|BFS dequeue' "$L" 2>/dev/null)
    echo "---- $1 rc=$? | $(grep -E 'Status.*step=' "$L" 2>/dev/null | tail -1 | grep -oE 'step=[0-9]+') | login-loop=$login navigate=$nav"; }

run timeoff_login_r1
run timeoff_login_r2

echo ""; echo "=== timeoff loginfix n=2 RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    return s.get("line_coverage_rate"), s.get("total_explored_pages")
r=[cov(f"timeoff_login_r{i}") for i in (1,2)]
print("timeoff loginfix:", [f"{c[0]}%(pg{c[1]})" if c else "-" for c in r])
v=[c[0] for c in r if c and c[0]]
if v: print(f"mean={round(st.mean(v),2)}  min={min(v)}  max={max(v)}  spread={round(max(v)-min(v),2)}")
print("compare: pre-loginfix n=2 was 54.63 / 64.57 (mean 59.6, spread 9.9)")
PYEOF
echo "==== DONE $(date -Is) ===="
