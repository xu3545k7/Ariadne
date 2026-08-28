#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# gadael step-speed fix: the ~30s/step was 100% the networkidle wait (5000ms timeout hit
# every snapshot because the Angular SPA never reaches networkidle). Cut it to 1000ms via
# WAIT_READY_NETWORKIDLE_MS. domcontentloaded has already fired, so we still capture the
# settled DOM. Expect steps/hour to jump (was 121); coverage should hold or rise. n=2, 60min.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_nowait.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
MEM="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael no-networkidle-stall n=2 up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
run() { echo ""; echo "## $1 start $(date -Is) ##"
    env WAIT_READY_NETWORKIDLE_MS=1000 STEP_TIMING=1 $MEM "$PY" agent_launcher.py $COMMON --group-id "$1" gadael
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    wmed=$(grep -aoE 'wait=[0-9]+ms' "$L"|grep -oE '[0-9]+'|sort -n|awk '{a[NR]=$1}END{print a[int(NR/2)]}')
    echo "-- $1 line=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) step=$(grep -aoE 'step=[0-9]+' "$L"|tail -1) wait中位=${wmed}ms rebuild=$(grep -aic 'rebuilding browser' "$L")"; }
run gnw_gadael_r1
run gnw_gadael_r2
echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json,glob,os,statistics as st
def cov(p):
    d=[x for x in glob.glob(f'output_runs/{p}_run*') if os.path.isdir(x)]
    if not d: return None
    f=os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json')
    if not os.path.exists(f): return None
    s=json.load(open(f)).get('summary',{}); ss=s.get('server_source_scope') or {}
    return s.get('line_coverage_rate'),s.get('total_explored_pages'),ss.get('line_coverage_rate')
r=[cov(f'gnw_gadael_r{i}') for i in (1,2)]
print('gadael no-stall:',[(c[0],f'pg{c[1]}',f'srv{round(c[2],1) if c[2] else 0}') for c in r if c])
v=[c[0] for c in r if c]
if v: print(f'mean={round(st.mean(v),2)} | 修前 43.15/121步/30s per step')
PYEOF
echo "==== DONE $(date -Is) ===="
