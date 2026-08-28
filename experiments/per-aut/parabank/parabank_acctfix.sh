#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Validate the parabank ACCOUNT-harvest fix: parabank's account numbers live only in generic
# ?id= params (activity.htm?id=<accountNo>) which the noun-prefixed harvester couldn't key,
# so the ACCOUNT pool stayed empty -> billpay/transfer reference fields got "Account is
# required" -> transactions never completed -> run-to-run variance (35-43). Fix scrapes those
# account numbers into the ACCOUNT pool. Expect: reuse up, "is required" down, coverage stable
# nearer the high end. n=3.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/parabank_acctfix.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== parabank acctfix n=3 up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; cd "$BASE"||exit 1
run() { echo ""; echo "## $1 start $(date -Is) ##"
    "$PY" agent_launcher.py $COMMON --group-id "$1" parabank
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    echo "-- $1 line=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) harvest=$(grep -aic ResourceHarvest "$L") reuse=$(grep -aic ResourceReuse "$L") swept_ACCOUNT=$(grep -aic 'swept empty field.*pool:ACCOUNT\|pool:account' "$L") is_required=$(grep -aic 'is required' "$L")"; }
run pb_acct_r1
run pb_acct_r2
run pb_acct_r3
echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json,glob,os,statistics as st
def cov(p):
    d=[x for x in glob.glob(f'output_runs/{p}_run*') if os.path.isdir(x)]
    if not d: return None
    f=os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json')
    if not os.path.exists(f): return None
    s=json.load(open(f)).get('summary',{})
    return s.get('line_coverage_rate'),s.get('total_explored_pages'),s.get('covered_lines')
r=[cov(f'pb_acct_r{i}') for i in (1,2,3)]
print('parabank+acctfix:',[(c[0],f'pg{c[1]}',f'{c[2]}L') for c in r if c])
v=[c[0] for c in r if c]
if v: print(f'mean={round(st.mean(v),2)} STD={round(st.pstdev(v),2)} min={min(v)} max={max(v)}')
print('對照: 修前 6輪合計 37.70 STD2.6 (35-43亂跳)')
PYEOF
echo "==== DONE $(date -Is) ===="
