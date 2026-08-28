#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# gadael session-collapse ROOT fix: the context-refresh coverage trick (hard_reset_context)
# dropped cookies at a mid-run mode-switch; gadael's REST-bootstrap re-login can't be
# reproduced by the generic auth guard, so the session stayed dead and every admin page after
# it collapsed to LOGIN_FORM (9 collapses, coverage stalled). Fix: gadael now uses
# soft_reset_context (fresh render, session PRESERVED). Stacks with domain bootstrap +
# networkidle speed + memory config. Clean measure, default role-cycle. 1 run.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_ctxfix.log
COMMON="--launch-mode sequential --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
GENV="ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael ctxfix up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
echo ""; echo "## gadael ctxfix start $(date -Is) ##"
env $GENV "$PY" agent_launcher.py $COMMON --group-id gcx_gadael gadael
L=$(ls -t tmp_run_logs/gcx_gadael_*/run_python.log 2>/dev/null|head -1)
rd=$(grep -aoE "Log file: [^ ]+/logs/run_python.log" "$L"|head -1|sed 's/Log file: //;s|/logs/run_python.log||')
start=$(python3 -c "import json;print(json.load(open('$rd/logs/coverage_history.json'))[0]['line_pct'])" 2>/dev/null)
echo "-- gcx_gadael 起始=${start}% 終=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) step=$(grep -aoE 'step=[0-9]+' "$L"|tail -1)"
echo "   collapse=$(grep -aic 'Recovered protected form as LOGIN_FORM' "$L") ctx-refresh=$(grep -aic 'fresh context #') session-preserved=$(grep -aic 'session preserved')"
echo "   leave-POST=$(grep -acE 'POST http://localhost:3201/rest/[a-z/]*request' "$L")"
python3 -c "import json,glob,os;d=[x for x in glob.glob('output_runs/gcx_gadael_run*') if os.path.isdir(x)];s=json.load(open(os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json'))).get('summary',{}) if d else {};print(f\"   coverage: line {s.get('line_coverage_rate')}% srv {(s.get('server_source_scope') or {}).get('line_coverage_rate')}% pages {s.get('total_explored_pages')}\")"
echo "==== DONE $(date -Is) ===="
