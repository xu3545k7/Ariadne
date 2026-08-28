#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# parabank reuse-break fix: a reference <select> (#fromAccountId) exposes real account
# numbers only via DynSelect coercion (option value 'ag4y88sj' -> real '13677'). The
# producer-in-situ pool seed used the opaque option value, so the ACCOUNT pool never held a
# real account -> billpay payee.accountNumber/verifyAccount reused nothing -> "Account is
# required" -> transactions failed -> 35..43 variance. Fix seeds the COERCED real value into
# the pool at select-fill time; the existing reuse consumer (form_ops:1670) then swaps the
# synthetic billpay account for the real one. n=3.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/parabank_dynseed.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== parabank dynseed n=3 up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; cd "$BASE"||exit 1
run() { echo ""; echo "## $1 start $(date -Is) ##"
    "$PY" agent_launcher.py $COMMON --group-id "$1" parabank
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    echo "-- $1 line=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) reuse=$(grep -aic 'ResourceReuse' "$L") reuse-ACCOUNT=$(grep -aic 'reuse real ACCOUNT' "$L") is-required=$(grep -aic 'is required' "$L")"; }
run pb_seed_r1
run pb_seed_r2
run pb_seed_r3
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
r=[cov(f'pb_seed_r{i}') for i in (1,2,3)]
print('parabank+dynseed:',[(c[0],f'pg{c[1]}',f'{c[2]}L') for c in r if c])
v=[c[0] for c in r if c]
if v: print(f'mean={round(st.mean(v),2)} STD={round(st.pstdev(v),2)} min={min(v)} max={max(v)} | 修前 ~37.7 STD2.6 (35-43)')
PYEOF
echo "==== DONE $(date -Is) ===="
