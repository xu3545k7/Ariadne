#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Test the user's insight: the old memory-capped runs hit 47% in 6 steps / 49% total by staying
# PURE ADMIN with zero churn (1 role switch, 0 collapse, 0 context-refresh). The full-mechanism
# runs wander (role-cycle, collapses) and only reach 44-45 in 60min. So strip the churn:
# admin-only (ROLE_CYCLE_DISABLE_OVERRIDE) + session-preserving context refresh (soft_reset) +
# networkidle speed + memory. Prediction: replicate the old efficiency -> ~48-49%, past the 45 cap.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_adminfocus.log
COMMON="--launch-mode sequential --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
GENV="ROLE_CYCLE_DISABLE_OVERRIDE=1 CONTEXT_REFRESH_PRESERVE_SESSION=1 ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael admin-focus up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
echo ""; echo "## gadael admin-focus start $(date -Is) ##"
env $GENV "$PY" agent_launcher.py $COMMON --group-id gaf_gadael gadael
L=$(ls -t tmp_run_logs/gaf_gadael_*/run_python.log 2>/dev/null|head -1)
rd=$(grep -aoE "Log file: [^ ]+/logs/run_python.log" "$L"|head -1|sed 's/Log file: //;s|/logs/run_python.log||')
echo "-- gaf_gadael 起始=$(python3 -c "import json;print(json.load(open('$rd/logs/coverage_history.json'))[0]['line_pct'])" 2>/dev/null)% 終=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) step=$(grep -aoE 'step=[0-9]+' "$L"|tail -1)"
echo "   role-switch=$(grep -aic 'Switching to role' "$L") collapse=$(grep -aic 'Recovered protected form as LOGIN_FORM' "$L") ctx-refresh=$(grep -aic 'fresh context')"
echo "   step6覆蓋: $(python3 -c "import json;d=json.load(open('$rd/logs/coverage_history.json'));print(next((p['line_pct'] for p in d if p['step']>=6),'?'))" 2>/dev/null)%"
python3 -c "import json,glob,os;d=[x for x in glob.glob('output_runs/gaf_gadael_run*') if os.path.isdir(x)];s=json.load(open(os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json'))).get('summary',{}) if d else {};print(f\"   coverage: line {s.get('line_coverage_rate')}% srv {(s.get('server_source_scope') or {}).get('line_coverage_rate')}%\")"
echo "==== DONE $(date -Is) ===="
