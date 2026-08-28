#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# gadael ADMIN-ONLY test: disable role-cycling (ROLE_CYCLE_DISABLE_OVERRIDE=1) so the agent
# stays as the admin user (vector) the whole run. No cross-scope switching -> no session
# collapse, no desync. Question: does admin-only hold ~44 coverage stably, and can admin
# create a leave request via the admin interface (POST > 0 -> covers the leave server code)?
# Stacks with in-process domain bootstrap + networkidle speed + clean measure. 1 run.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_adminonly.log
COMMON="--launch-mode sequential --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
GENV="ROLE_CYCLE_DISABLE_OVERRIDE=1 ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael ADMIN-ONLY up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
echo ""; echo "## gadael admin-only start $(date -Is) ##"
env $GENV "$PY" agent_launcher.py $COMMON --group-id gao_gadael gadael
L=$(ls -t tmp_run_logs/gao_gadael_*/run_python.log 2>/dev/null|head -1)
rd=$(grep -aoE "Log file: [^ ]+/logs/run_python.log" "$L"|head -1|sed 's/Log file: //;s|/logs/run_python.log||')
start=$(python3 -c "import json;print(json.load(open('$rd/logs/coverage_history.json'))[0]['line_pct'])" 2>/dev/null)
echo "-- gao_gadael 起始=${start}% 終=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) step=$(grep -aoE 'step=[0-9]+' "$L"|tail -1)"
echo "   collapse=$(grep -aic 'Recovered protected form as LOGIN_FORM' "$L") role-switch=$(grep -aic 'Switching to role' "$L")"
echo "   leave POST=$(grep -acE 'POST http://localhost:3201/rest/[a-z/]*request' "$L")"
echo "   admin/requests 造訪=$(grep -aic 'admin/requests') account 頁造訪=$(grep -aic '#/account/')"
python3 -c "import json,glob,os;d=[x for x in glob.glob('output_runs/gao_gadael_run*') if os.path.isdir(x)];s=json.load(open(os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json'))).get('summary',{}) if d else {};print(f\"   coverage: line {s.get('line_coverage_rate')}% srv {(s.get('server_source_scope') or {}).get('line_coverage_rate')}% pages {s.get('total_explored_pages')}\")"
echo "==== DONE $(date -Is) ===="
