#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# 驗證 absence-workflow 修正後的穩定值（type fix + timeline recipe），60 分鐘 n=1。
# 對照：修前 120 分鐘 server-source 45.48%；修後 15 分鐘已達 49.77%。
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
exec >>"$BASE/gadael_recipefix_60m.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
echo ""; echo "=== gadael recipe-fix 60min start $(date -Is) ==="
"$PY" scripts/poll_gadael_scope_coverage.py --out "docs/experiments/data/gadael_recipefix_60m_timeline.jsonl" --interval 120 --max-minutes 75 &
POLLER=$!
trap 'kill $POLLER 2>/dev/null || true' EXIT
env ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 \
    MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 EXPLORE_BUDGET_FLOOR_MINUTES=55 \
    "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
    --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000 --group-id gfix60 gadael
sleep 130; kill $POLLER 2>/dev/null || true
echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os
d=[x for x in glob.glob('output_runs/gfix60_run*') if os.path.isdir(x)]
if d:
    s=json.load(open(os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json')))['summary']
    srv=s.get('server_source_scope') or {}
    print(f"full-app={s['line_coverage_rate']}%  server-source={srv.get('line_coverage_rate')}%  pages={s['total_explored_pages']}")
PYEOF
echo "==== DONE 60M $(date -Is) ===="
