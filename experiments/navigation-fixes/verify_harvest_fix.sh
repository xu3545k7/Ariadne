#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Does queueing what a revealed menu contains beat relying on luck?
#
# Single variable. The control is vx4g: gadael, 60 minutes, same config, with the
# navigation fixes but with the harvest still broken — server-source 52.27%.
#
# What changed since: _harvest_revealed_links read candidate["href"] from
# SemanticResourceViewport.get_actionable_elements, which never emits an href
# key at all (the URL survives only inside the selector string), so every
# candidate was skipped and nothing was ever queued. P44-Tabs appears in 234 run
# logs and "revealed N new link(s)" in none of them — the tab handler has been
# clicking tabs and discarding what they revealed for the project's whole life.
# It now reads links through PagePerceptor._extract_links.
#
# So vx4g reached its new routes by luck: the WidgetTeacher happening to click a
# menu item, plus hash-route links finally being visible to perception. With the
# queue actually fed, those routes should be reached deliberately.
#
# 60 minutes, not 120: vx4g is the same length, so this isolates the harvest.
# The 120-minute question comes after, one variable at a time.
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_harvest_fix.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
GID=vx5g
exec >>"$BASE/verify_harvest_fix.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== 收割修法 60 分鐘驗證 $(date -Is) pid=$$ ==="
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
echo "  選單揭露連結行 = $(grep -c "revealed .* new link" "$NEW")   (vx4g 是 0；本輪為 0 = 收割修法仍未生效)"
echo "  不重複路由     = $(routes "$NEW" | wc -l)   對照 vx4g 60分=20 / 30分=23 / 修前30分=18 / 全app=90"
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

d = sorted(glob.glob("output_runs/vx5g_run*_gadael_*"), key=os.path.getmtime)
if not d:
    print("\n  (無 run 目錄)"); raise SystemExit
new = per_file(d[-1])
print(f"\n  本輪 60 分   full-app {pct(new, False):.2f}%   server-source {pct(new, True):.2f}%")
print("  對照 n=3 60 分（全部修法之前）server-source 49.91 / 50.77 / 49.87，平均 50.18")
print("  對照 vx4g 60 分（收割修法之前）server-source 52.27  <-- 本輪唯一變因")
print("  對照 30 分 50.96 / 50.60")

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
