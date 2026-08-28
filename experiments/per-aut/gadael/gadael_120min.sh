#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# =============================================================================
# gadael_120min.sh — 單一 120 分鐘 gadael run，回答「60 分鐘後 server-source
# scope 還有沒有斜率？」
#
# 為什麼要這支：8/12 的 gdf r1+r2（各 60 分鐘、同容器連續）看起來 full-app 從
# 45.19 爬到 55.53，但 server-source 是 43.98 → 43.52（沒漲）。兩個 60 分鐘拼
# 起來會被 public/ 前端 JS 的波動污染，證不了「多給時間還會爬」。
#
# 與 gdf 的差異：
#   --rule-min 120                 一次跑滿，不拼接
#   （不帶 --no-stop-existing）     容器重啟，server coverage 從 0 起算
#   --max-steps 16000              步數上限比照時長加倍
#   EXPLORE_BUDGET_FLOOR_MINUTES=110  跟著時長放大，避免 budget-floor 早停
#
# 另外開一支輪詢器，每 2 分鐘抓 /coverage/object 並分別算兩個 scope —— 因為
# coverage_history.json 只記 full-app，單跑一輪拿不到 server-source 的時間序列。
# =============================================================================
set -u

BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
TAG=g120
LOG=$BASE/gadael_120min.log
SCOPE_LOG=docs/experiments/data/gadael_120min_scope_timeline.jsonl

COMMON="--launch-mode sequential --profile online-attention --rule-min 120 --planning-min 0 --deep-min 0 --max-steps 16000"
GENV="ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 WAIT_READY_NETWORKIDLE_MS=1000 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=110"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1

echo ""
echo "=== gadael 120min single run start $(date -Is) pid=$$ ==="
echo "COMMON: $COMMON"
echo "GENV:   $GENV"

# 輪詢器先起來等端點；容器 build/boot 期間它會自己重試。
"$PY" scripts/poll_gadael_scope_coverage.py \
    --out "$SCOPE_LOG" --interval 120 --max-minutes 140 &
POLLER=$!
echo "poller pid=$POLLER -> $SCOPE_LOG"

cleanup() { kill "$POLLER" 2>/dev/null || true; }
trap cleanup EXIT

env $GENV "$PY" agent_launcher.py $COMMON --group-id "$TAG" gadael

# 讓輪詢器補最後一筆再收掉
sleep 130
kill "$POLLER" 2>/dev/null || true
wait "$POLLER" 2>/dev/null || true

echo "=== RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os
d = [x for x in glob.glob('output_runs/g120_run*') if os.path.isdir(x)]
if not d:
    print('no run dir found')
else:
    run = sorted(d, key=os.path.getmtime)[-1]
    s = json.load(open(os.path.join(run, 'coverage.json')))['summary']
    srv = s.get('server_source_scope') or {}
    print(f"run={run}")
    print(f"full-app      : {s['line_coverage_rate']}%  ({s['covered_lines']}/{s['total_lines']})")
    print(f"server-source : {srv.get('line_coverage_rate')}%  ({srv.get('covered_lines')}/{srv.get('total_lines')})")
    print(f"pages={s['total_explored_pages']}")

rows = []
try:
    with open('docs/experiments/data/gadael_120min_scope_timeline.jsonl') as fh:
        rows = [json.loads(l) for l in fh if l.strip()]
except FileNotFoundError:
    pass
rows = [r for r in rows if 'error' not in r]
if rows:
    print(f"\n--- scope timeline ({len(rows)} samples) ---")
    for r in rows[::5] + [rows[-1]]:
        print(f"  {r['elapsed_s']/60:6.1f}min  full={r['full_line_pct']:6.2f}%  server={r['server_line_pct']:6.2f}%")
    def at(minute):
        c = [r for r in rows if r['elapsed_s'] <= minute * 60]
        return c[-1] if c else rows[0]
    a60, a120 = at(60), rows[-1]
    print(f"\n  server-source 60min={a60['server_line_pct']}%  end={a120['server_line_pct']}%  "
          f"第二小時增益={a120['server_line_pct'] - a60['server_line_pct']:+.2f}pp")
    print(f"  full-app      60min={a60['full_line_pct']}%  end={a120['full_line_pct']}%  "
          f"第二小時增益={a120['full_line_pct'] - a60['full_line_pct']:+.2f}pp")
PYEOF
echo "==== DONE $(date -Is) ===="
