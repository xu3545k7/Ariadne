#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# gadael memory fix v2: CDP in-place JS-heap purge (Memory.forciblyPurgeJavaScriptMemory)
# tried BEFORE the disruptive close/reopen rebuild; rebuild (when still needed) now lands
# back on the pre-rebuild page instead of the root. Goal: fewer/zero rebuilds + no re-tread.
# Also re-runs parabank with the completeness-sweep-scope fix. n=2 each.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_cdp.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael CDP + parabank sweep n=2 up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; cd "$BASE"||exit 1
GAD="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
rung() { echo ""; echo "## $1 (gadael) start $(date -Is) ##"
    env $GAD "$PY" agent_launcher.py $COMMON --group-id "$1" gadael
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    echo "-- $1 line=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) step=$(grep -aoE 'step=[0-9]+' "$L"|tail -1) purge=$(grep -aic 'CDP JS-memory purge' "$L") rebuild=$(grep -aic 'rebuilding browser session' "$L") memkill=$(grep -aic 'Stopping run at step' "$L")"; }
runp() { echo ""; echo "## $1 (parabank) start $(date -Is) ##"
    "$PY" agent_launcher.py $COMMON --group-id "$1" parabank
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    echo "-- $1 line=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) is-required=$(grep -aic 'is required' "$L") payee-req=$(grep -aic 'Payee name is required' "$L")"; }
rung gcdp_gadael_r1
rung gcdp_gadael_r2
runp gcdp_parabank_r1
runp gcdp_parabank_r2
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
for name,gs in [('gadael',['gcdp_gadael_r1','gcdp_gadael_r2']),('parabank',['gcdp_parabank_r1','gcdp_parabank_r2'])]:
    r=[cov(g) for g in gs]; v=[c[0] for c in r if c]
    print(name, [(c[0],f'pg{c[1]}') for c in r if c], 'mean', round(st.mean(v),2) if v else '-')
print('gadael 修前 43.15/STD1.21/121步/4rebuild | parabank 修前 ~37.7')
PYEOF
echo "==== DONE $(date -Is) ===="
