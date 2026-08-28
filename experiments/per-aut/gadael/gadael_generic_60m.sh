#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# 驗證「零 AUT 專屬硬編碼」：ENABLE_AUT_SPECIFIC_RECIPES 不設（預設 0），
# 請假時間軸只能靠通用的 graphic_region_select 觸及。
#
# 對照組：
#   修前（無 type fix、無 timeline）          120 分 server-source 45.48%
#   專屬 recipe 開啟（type fix + 手寫 recipe） 60 分 server-source 51.84%
#   本輪（type fix + 通用機制，零專屬碼）      待測
#
# 會先等 VSCode 關閉再開跑 —— gadael 的 DOM 很肥，VSCode 同時開著會撞 memory
# guard 或被 OOM 殺掉（實測 8 分鐘處整輪陣亡）。
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
exec >>"$BASE/gadael_generic_60m.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1

# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== gadael 通用機制 60min 排程 $(date -Is) pid=$$ ==="
wait_for_quiet_host

echo "=== 開跑 $(date -Is) ==="
docker rm -f agentoccam-gadael-candidate-3201 agentoccam-gadael-mongodb-3201 \
             agentoccam-gadael-mail-3201 >/dev/null 2>&1 || true

"$PY" scripts/poll_gadael_scope_coverage.py \
    --out "$BASE/gadael_generic_60m_timeline.jsonl" --interval 120 --max-minutes 75 &
POLLER=$!
trap 'kill $POLLER 2>/dev/null || true' EXIT

env ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 \
    MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 EXPLORE_BUDGET_FLOOR_MINUTES=55 \
    "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
    --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000 --group-id ggen gadael

sleep 130; kill "$POLLER" 2>/dev/null || true
echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, re
d=[x for x in glob.glob('output_runs/ggen_run*') if os.path.isdir(x)]
if d:
    run=sorted(d,key=os.path.getmtime)[-1]
    s=json.load(open(os.path.join(run,'coverage.json')))['summary']
    srv=s.get('server_source_scope') or {}
    print(f"full-app={s['line_coverage_rate']}%  server-source={srv.get('line_coverage_rate')}%  pages={s['total_explored_pages']}")
L=sorted(glob.glob('tmp_run_logs/ggen_run001_*/run_python.log'), key=os.path.getmtime)
if L:
    txt=open(L[-1],errors='ignore').read()
    print(f"graphic_region_select 觸發: {txt.count('graphic_region_select')}")
    print(f"GadaelRecipe (應為 0)      : {txt.count('GadaelRecipe')}")
    print(f"到過 absence-edit          : {txt.count('absence-edit')}")
PYEOF
echo "==== DONE GENERIC $(date -Is) ===="
