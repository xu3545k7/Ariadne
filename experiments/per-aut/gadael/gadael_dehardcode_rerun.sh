#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# 補跑 gadael：全 AUT 驗證裡只有它兩次都被腳本問題打斷，其餘五個數據有效。
#
# 前兩次失敗的原因（都不是 agent 的問題）：
#   1) 少了 MEMORY_GUARD_TREE_RSS_MB，掉回預設 2200MB，gadael 實測要 3-6GB
#      → step 26 被 MemoryGuard 砍掉
#   2) 少了 --no-stop-existing：launcher 預設 stop_existing=True，會
#      _terminate_agents() 殺掉其他 agent 並 _stop_all_aut_containers() 停掉
#      所有容器；併行的 timeoff launcher 晚 20 秒啟動，把 gadael 連容器一起端了
#      → net::ERR_CONNECTION_REFUSED，3 頁就結束
#
# 本輪：gadael 單獨跑、記憶體上限放寬、不動其他容器。
# ENABLE_AUT_SPECIFIC_RECIPES 不設（預設 0）＝ 零 AUT 專屬行為。
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
exec >>"$BASE/gadael_dehardcode_rerun.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== gadael 補跑（零硬編碼）排程 $(date -Is) pid=$$ ==="
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
MIN_FREE_GB=8 wait_for_quiet_host

docker rm -f $(docker ps -aq --filter "name=gadael" 2>/dev/null) >/dev/null 2>&1 || true

"$PY" scripts/poll_gadael_scope_coverage.py \
    --out "docs/experiments/data/gadael_dehardcode_timeline.jsonl" --interval 120 --max-minutes 75 &
POLLER=$!
trap 'kill $POLLER 2>/dev/null || true' EXIT

env ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
    MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 \
    EXPLORE_BUDGET_FLOOR_MINUTES=55 \
    "$PY" agent_launcher.py --no-stop-existing --launch-mode sequential \
    --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 \
    --max-steps 8000 --group-id dhgb gadael
echo "rc=$?"

sleep 130; kill "$POLLER" 2>/dev/null || true
echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os
d = [x for x in glob.glob('output_runs/dhgb_run*') if os.path.isdir(x)]
if d:
    run = sorted(d, key=os.path.getmtime)[-1]
    s = json.load(open(os.path.join(run, 'coverage.json')))['summary']
    srv = s.get('server_source_scope') or {}
    print(f"full-app={s['line_coverage_rate']}%  server-source={srv.get('line_coverage_rate')}%  pages={s['total_explored_pages']}")
    print("對照: 修前120分 server-source 45.48% | 手寫recipe 60分 51.84%")
L = sorted(glob.glob('tmp_run_logs/dhgb_run001_*/run_python.log'), key=os.path.getmtime)
if L:
    t = open(L[-1], errors='ignore').read()
    print(f"graphic_region_select={t.count('graphic_region_select')}  workflowGrace={t.count('[WorkflowGrace]')}  "
          f"GadaelRecipe(應為0)={t.count('GadaelRecipe')}  absence-edit={t.count('absence-edit')}")
    import re as _re
    seq=[_re.sub(r'^.*#','#',m.group(1)).rstrip('/') for m in _re.finditer(r'\[Perception\].*Step \d+:.*@ (\S+)', t)]
    runs=[];cur=None;n=0
    for r in seq:
        if r==cur: n+=1
        else:
            if cur is not None: runs.append((cur,n))
            cur=r;n=1
    if cur: runs.append((cur,n))
    mx=max([n for r,n in runs if 'absence-edit' in r] or [0])
    avg=len(seq)/max(1,len(runs))
    print(f"[驗收] absence-edit 最長連續停留={mx} (需 >=4)  全域平均停留={avg:.2f}")
    for key in ("Stopped early", "MemoryGuard] --- Stopping"):
        for line in t.splitlines():
            if key in line:
                print("  !", line.strip()[-110:])
PYEOF
echo "--- 流程漏斗 ---"
"$PY" - <<'FUNEOF'
import json, glob, os
f=sorted(glob.glob('results/*/gadael/*/logs/workflow_funnel.json'), key=os.path.getmtime)
f=[x for x in f if os.path.getmtime(x) > os.path.getmtime('gadael_dehardcode_rerun.sh')]
if not f: print("  (無 funnel 檔)")
else:
    rows=json.load(open(f[-1]))
    print(f"  {'route':<38}{'visits':>7}{'filled':>7}{'widget':>7}{'clickAdv':>9}{'submit':>8}{'commit':>8}")
    for r in rows[:10]:
        print(f"  {r['route'][:38]:<38}{r['visits']:>7}{r['filled']:>7}{r['widget']:>7}{r['clicked_advance']:>9}{r['submitted']:>8}{r['committed']:>8}   deepest={r['deepest']}")
FUNEOF
echo "==== DONE $(date -Is) ===="
