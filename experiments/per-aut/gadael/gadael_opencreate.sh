#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Test: gadael's highest-value action is open_create on a fresh entity-edit form (+11.6% line
# EACH in the old 49% run). Newer workflow mechanisms (structured observer -> observer_widget_
# continue, bdd planner -> bdd_frontier), enabled by the profile AFTER 20260809, crowd the early
# steps so open_create no longer fires on fresh pages (new runs cap at 45, max gain only +2.4%).
# Disable STRUCTURED_OBSERVER to un-crowd open_create early. Keep role-cycle + all session/speed/
# memory fixes. Prediction: open_create fires early -> big early jump -> ~48-49%, past the 45 cap.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_opencreate.log
COMMON="--launch-mode sequential --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
GENV="ENABLE_STRUCTURED_OBSERVER=0 CONTEXT_REFRESH_PRESERVE_SESSION=1 ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael open_create-focus up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
echo ""; echo "## gadael open_create start $(date -Is) ##"
env $GENV "$PY" agent_launcher.py $COMMON --group-id goc_gadael gadael
L=$(ls -t tmp_run_logs/goc_gadael_*/run_python.log 2>/dev/null|head -1)
rd=$(grep -aoE "Log file: [^ ]+/logs/run_python.log" "$L"|head -1|sed 's/Log file: //;s|/logs/run_python.log||')
echo "-- goc_gadael 終=$(grep -aoE 'line=[0-9.]+%' "$L"|tail -1) step=$(grep -aoE 'step=[0-9]+' "$L"|tail -1)"
echo "   open_create觸發=$(grep -aic 'open_create') 最大單次增益=$(grep -aoE 'open_create[^+]*\+[0-9.]+% line|Productive:[^+]*\+[0-9.]+% line' "$L"|grep -aoE '\+[0-9.]+'|sort -rn|head -1)"
echo "   step6覆蓋=$(python3 -c "import json;d=json.load(open('$rd/logs/coverage_history.json'));print(next((p['line_pct'] for p in d if p['step']>=6),'?'))" 2>/dev/null)% collapse=$(grep -aic 'Recovered protected form as LOGIN_FORM' "$L")"
python3 -c "import json,glob,os;d=[x for x in glob.glob('output_runs/goc_gadael_run*') if os.path.isdir(x)];s=json.load(open(os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json'))).get('summary',{}) if d else {};print(f\"   coverage: line {s.get('line_coverage_rate')}% srv {(s.get('server_source_scope') or {}).get('line_coverage_rate')}%\")"
echo "==== DONE $(date -Is) ===="
