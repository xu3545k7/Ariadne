#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# gadael PREVENTIVE session fix: role-cycle WITHIN one user (account,manager -> both are
# seed.user) instead of across users (account,admin -> seed.user vs vector). No cross-user
# switch -> no cookie clear -> account session never collapses -> NO re-login churn, and one
# stable session can create a leave (account) AND approve it (manager). ROLE_SCOPE_REAUTH off.
# Stacks with in-process domain bootstrap + networkidle speed + clean measurement.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_prevent.log
COMMON="--launch-mode sequential --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
GENV="ROLE_CYCLE_ROLES=account,manager ROLE_SCOPE_REAUTH=0 ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael PREVENT n=2 up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
run() { echo ""; echo "## $1 start $(date -Is) ##"
    env $GENV "$PY" agent_launcher.py $COMMON --group-id "$1" gadael
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    rd=$(grep -aoE "Log file: [^ ]+/logs/run_python.log" "$L"|head -1|sed 's/Log file: //;s|/logs/run_python.log||')
    start=$(python3 -c "import json;print(json.load(open('$rd/logs/coverage_history.json'))[0]['line_pct'])" 2>/dev/null)
    collapse=$(grep -aic 'Recovered protected form as LOGIN_FORM' "$L")
    switch=$(grep -aic 'Role switch succeeded\|Switching to role' "$L")
    post=$(grep -acE 'POST http://localhost:3201/rest/[a-z/]*request' "$L")
    echo "-- $1 起始=${start}% 終=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) collapse=$collapse role-switch=$switch leavePOST=$post"; }
run gp_gadael_r1
run gp_gadael_r2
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
r=[cov(f'gp_gadael_r{i}') for i in (1,2)]
print('gadael prevent:',[(c[0],f'pg{c[1]}',f'srv{round(c[2],1) if c[2] else 0}') for c in r if c])
v=[c[0] for c in r if c]
if v: print(f'mean={round(st.mean(v),2)} | 修前(session崩塌)~44')
PYEOF
echo "==== DONE $(date -Is) ===="
