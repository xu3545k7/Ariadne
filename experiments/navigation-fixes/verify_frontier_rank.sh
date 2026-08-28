#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Measure, do not assume: what actually outranks a never-entered feature area?
#
# The novelty preference I was about to build already exists —
# _frontier_unvisited_family_novelty_boost, +3.0 with +1.5 more for config/admin
# routes — and every one of its four guards passes for /admin/exports: the flag
# defaults on, the deny pattern misses, the route is its own similarity family,
# and the admin bonus applies. So it should be scoring +4.5.
#
# It still lost 66 times out of 66. The suspected reason is that live-workflow
# scoring reaches +8.0 (min(8.0, unfinished_score * 2.0)) and the novelty boost
# is documented as deliberately sitting below it — but the actual scores at the
# moment of each decision were never recorded, so that is a hypothesis.
#
# This run records them. _bfs_dequeue now logs one line whenever it passes over
# the best never-entered family for something else, with both scores and the
# margin. What the margin looks like decides the fix:
#
#   margin ~3.5 (4.5 vs 8.0)   starvation guarantee — reserve 1 in N frontier
#                              navigations for the best unvisited family
#   margin small/negative      the boost is being cancelled by a penalty; find it
#   line never appears         the novel candidate is not surviving to scoring;
#                              the blocker is one of the skip guards, not ranking
#
# 30 minutes is enough: the previous 60-minute run made 66 frontier navigations.
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_frontier_rank.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
GID=vx6g
exec >>"$BASE/verify_frontier_rank.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== frontier 排名診斷 $(date -Is) pid=$$ ==="
docker rm -f $(docker ps -aq --filter "name=gadael" 2>/dev/null) >/dev/null 2>&1 || true
sleep 5
MIN_FREE_GB=10 wait_for_quiet_host

env MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 \
    ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
    EXPLORE_BUDGET_FLOOR_MINUTES=26 \
    "$PY" agent_launcher.py --no-stop-existing --launch-mode sequential \
    --profile online-attention --rule-min 30 --planning-min 0 --deep-min 0 \
    --max-steps 8000 --group-id "$GID" gadael
echo "rc=$?"

echo ""; echo "=== 判讀 $(date -Is) ==="
L=$(ls -t tmp_run_logs/${GID}_run*_gadael_*/run_python.log 2>/dev/null | head -1)
[ -z "$L" ] && { echo "!! 無 run log"; exit 1; }
N=$(grep -c "FrontierRank" "$L")
echo "  被擠掉的未造訪家族事件 = $N"
if [ "$N" = "0" ]; then
    echo "  >>> 診斷行從未出現：未造訪候選根本沒活到計分那一步。"
    echo "      瓶頸在 _bfs_dequeue 的 skip 守衛，不是排名。以下是實際的 skip 理由："
    grep -oE "Skip (dequeue|cooled)[^-]*" "$L" | sort | uniq -c | sort -rn | head -8
else
    echo "  --- 差距分布（margin 越大代表工作流壓過越多）---"
    grep -oE "margin=[0-9.-]+" "$L" | sed 's/margin=//' | sort -n | awk '
      {v[NR]=$1; s+=$1}
      END {printf "    n=%d  min=%.2f  中位=%.2f  max=%.2f  平均=%.2f\n", NR, v[1], v[int((NR+1)/2)], v[NR], s/NR}'
    echo "  --- 最常被擠掉的未造訪路由（前 10）---"
    grep -oE "never-entered family \S+" "$L" | sed 's|.*family ||; s|http://localhost:3201||' \
      | sort | uniq -c | sort -rn | head -10
    echo "  --- 擠掉它們的贏家（前 8）---"
    grep -oE "for \S+ \(score=[0-9.-]+" "$L" | sed 's|for ||; s|http://localhost:3201||' \
      | sort | uniq -c | sort -rn | head -8
    echo "  --- 樣本 ---"
    grep -m3 "FrontierRank" "$L" | sed 's/^/    /' | cut -c1-190
fi
echo ""
echo "  admin/exports 被擠掉次數 = $(grep -c 'never-entered family.*admin/exports' "$L")"
echo "  不重複路由 = $(grep -oE '\[Perception\] --- Step [0-9]+: [A-Z_]+ @ \S+' "$L" | sed 's/.*@ //; s|.*#||; s|/[0-9a-f]\{16,\}|/:id|g; s/?.*//' | sort -u | wc -l)"
echo ""; echo "==== DONE $(date -Is) ===="
