#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Is the 30-minute result budget-bound rather than ineffective?
#
# At 30 minutes the two navigation fixes took gadael from 18 reachable routes to
# 23 and opened the manager approval line for the first time
# (manager/waitingrequests/list.js 0->97%), but server-source moved only
# 50.60 -> 50.96 because the newly reachable routes were paid for out of the same
# fixed budget: 22 files gained 170 statements while 12 lost 136.
#
# Two reasons to expect an hour to read differently:
#   - the tail slope measured over the n=3 campaign was +1.63 pp/hr, i.e. gadael
#     was still climbing when its hour ended
#   - reachability expanded, so there is more to climb toward
#
# Baseline here is the n=3 60-minute rounds — same duration, same config, before
# these fixes: server-source 49.91 / 50.77 / 49.87, mean 50.18 (r2's raw payload
# was truncated by a full disk, so per-file comparison uses r1 and r3).
# A single round cannot beat that spread on its own; what it can show is whether
# the hour behaves like the half-hour or better.
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_menu_reveal_60m.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
GID=vx4g
exec >>"$BASE/verify_menu_reveal_60m.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== 選單展開修法 60 分鐘驗證 $(date -Is) pid=$$ ==="
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
docker rm -f $(docker ps -aq --filter "name=gadael" 2>/dev/null) >/dev/null 2>&1 || true
sleep 5
MIN_FREE_GB=10 wait_for_quiet_host

env MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 \
    ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
    EXPLORE_BUDGET_FLOOR_MINUTES=55 \
    "$PY" agent_launcher.py --no-stop-existing --launch-mode sequential \
    --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 \
    --max-steps 8000 --group-id "$GID" gadael
echo "rc=$?"

echo ""; echo "=== 判讀 $(date -Is) ==="
NEW=$(ls -t tmp_run_logs/${GID}_run*_gadael_*/run_python.log 2>/dev/null | head -1)
[ -z "$NEW" ] && { echo "!! 無 run log"; exit 1; }
routes() {
    grep -oE "\[Perception\] --- Step [0-9]+: [A-Z_]+ @ \S+" "$1" \
      | sed 's/.*@ //; s|.*#||; s|/[0-9a-f]\{16,\}|/:id|g; s/?.*//' | sort -u
}
echo "  開啟的選單根   = $(grep -c 'opened menu root' "$NEW")"
echo "  選單揭露連結行 = $(grep -c "revealed .* new link" "$NEW")   (30 分那輪是 0，這段仍未生效則同樣為 0)"
echo "  不重複路由     = $(routes "$NEW" | wc -l)   對照 30分修後=23 / 30分修前=18 / 全app=90"
for r in manager/waitingrequests user/settings admin/invitations admin/exports; do
    echo "  造訪 $r = $(grep -cE "\[Perception\] --- Step [0-9]+:.*$r" "$NEW")"
done

"$PY" - <<'PYEOF'
import glob, json, os, sys
sys.path.insert(0, ".")
from agent_framework.line_branch_coverage import (
    _file_excluded, _stable_key, flatten_istanbul_values,
    looks_like_istanbul_file_coverage,
)

def per_file(run):
    raw = os.path.join(run, "coverage_raw_istanbul.json")
    if not os.path.exists(raw):
        return {}
    try:
        payload = json.load(open(raw))
    except Exception:
        return {}                       # gadael r2's payload was truncated
    vec = json.load(open(os.path.join(run, "coverage.json")))["code_coverage"]["line_vector"]
    out, i = {}, 0
    for fn in sorted(payload):
        fc = payload.get(fn) or {}
        if not isinstance(fc, dict) or not looks_like_istanbul_file_coverage(fc):
            continue
        if _file_excluded(fn, fc, None):
            continue
        sd = fc.get("s") or {}
        n = 0
        for k in sorted(sd, key=_stable_key):
            v = sd.get(k)
            n += len(flatten_istanbul_values(v)) if isinstance(v, list) else 1
        if n:
            out[fn] = (n, sum(1 for x in vec[i:i + n] if x))
        i += n
    return out

def pct(files, server_only):
    t = c = 0
    for k, (n, cov) in files.items():
        if server_only and k.startswith("js/"):
            continue
        t += n; c += cov
    return (100 * c / t) if t else 0.0

d = sorted(glob.glob("output_runs/vx4g_run*_gadael_*"), key=os.path.getmtime)
if not d:
    print("\n  (無 run 目錄)"); raise SystemExit
new = per_file(d[-1])
print(f"\n  本輪 60 分   full-app {pct(new, False):.2f}%   server-source {pct(new, True):.2f}%")
print("  對照 n=3 60 分（修前）server-source 49.91 / 50.77 / 49.87，平均 50.18")
print("  對照 30 分修後 server-source 50.96 ；30 分修前 50.60")

# Per-file against the two intact pre-fix 60-minute rounds.
base = {}
for r in (1, 3):
    hits = glob.glob(f"output_runs/n4r{r}g_run*_gadael_*")
    if hits:
        for k, (n, c) in per_file(sorted(hits)[0]).items():
            base[k] = (n, max(base.get(k, (n, 0))[1], c))
if base:
    up = [(c - base.get(k, (n, 0))[1], n, c, k) for k, (n, c) in new.items()
          if c > base.get(k, (n, 0))[1] and not k.startswith("js/")]
    dn = [(c - base.get(k, (n, 0))[1], n, c, k) for k, (n, c) in new.items()
          if c < base.get(k, (n, 0))[1] and not k.startswith("js/")]
    print(f"\n  server-source 對修前兩輪的最佳聯集: 上升 {len(up)} 檔 +{sum(g for g,*_ in up)} 句"
          f" | 下降 {len(dn)} 檔 {sum(g for g,*_ in dn)} 句"
          f" | 淨 {sum(g for g,*_ in up) + sum(g for g,*_ in dn):+d} 句")
    print("  (聯集是兩輪取最佳，單輪本來就難勝過它 —— 看的是哪些檔案第一次被碰到)")
    for g, n, c, k in sorted(up, reverse=True)[:12]:
        print(f"    +{g:>4} ({c}/{n}={round(100*c/n)}%)  {k}")

print("\n  主管審批線:")
for k in sorted(new):
    if "waitingrequests" in k:
        n, c = new[k]
        b = base.get(k, (n, 0))[1]
        print(f"    {k:<48}{round(100*b/n):>4}% -> {round(100*c/n):>3}%  ({n} 句)")
PYEOF
echo ""; echo "==== DONE $(date -Is) ===="
