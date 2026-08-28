#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# gadael OOM root cause: the browser-recycle rebuild (_recover_browser_session force_rebuild
# -> snapshot_storage_state+close+start, which frees Chromium memory AND keeps the session)
# was gated off because the gadael guardrail set hard_limit_mb=2600 BELOW the working RSS,
# so hard_limit_hit=True disabled rebuild and the run was just killed. Fix = config only:
# hard limit far above the main limit + enough rebuilds so the recycle fires repeatedly
# across 60min. Machine has 15.5GB, so 3500 trigger / 13000 hard is safe.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_memfix.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
MEM="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael memfix v3 (rebuild-config) up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m|head -2; cd "$BASE"||exit 1
run() { echo ""; echo "## $1 start $(date -Is) ##"
    env $MEM "$PY" agent_launcher.py $COMMON --group-id "$1" gadael
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null|head -1)
    echo "-- $1 $(grep -oE 'step=[0-9]+' "$L"|tail -1) $(grep -oE 'FINAL: [0-9]+h[0-9]+m[0-9]+s' "$L"|tail -1) rebuilds=$(grep -c 'rebuilding browser session' "$L") $(grep -oE 'Stopped early at step [0-9]+: [a-z_]+' "$L"|tail -1)"; }
run gm4_gadael_r1
run gm4_gadael_r2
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
r=[cov(f'gm4_gadael_r{i}') for i in (1,2)]
print('gadael:',[(c[0],f'pg{c[1]}',f'srv{round(c[2],2) if c[2] else 0}') for c in r if c])
v=[c[0] for c in r if c]
if v: print('full-app mean=',round(st.mean(v),2),'| baseline 43.82 | spread',round(max(v)-min(v),2))
PYEOF
echo "==== DONE $(date -Is) ===="
