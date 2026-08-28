#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Does opening navigation menus actually reach the routes that were unreachable?
#
# Baseline is vx2g: gadael, 30 minutes, same profile and settings, run before
# these two fixes existed. Same duration and config, so the comparison is direct.
#
#   vx2g   18 of gadael's 90 frontend routes visited; 4 admin routes
#          (users, user-edit, requests, departments) — exactly the neighbours of
#          the login profile's protected_verify_paths, the only entry it knew
#          admin/exports, admin/calendars, admin/collections, ... never once
#          logged, not even as a link
#
# Under test:
#   1. _is_navigable_href accepts "#/..." — every gadael in-app link is a hash
#      route, so perception.links was empty for the whole application
#   2. the observer flags menu roots and _explore_menu_roots opens them, since
#      gadael renders menu.admin's items only on click
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_menu_reveal.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
GID=vx3g
exec >>"$BASE/verify_menu_reveal.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== 選單展開修法驗證 $(date -Is) pid=$$ ==="
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
# The container currently holds a hand-made admin whose password never hashed,
# left over from diagnosing the menu markup. Rebuild so the run bootstraps its own.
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
NEW=$(ls -t tmp_run_logs/${GID}_run*_gadael_*/run_python.log 2>/dev/null | head -1)
OLD=$(ls -t tmp_run_logs/vx2g_run*_gadael_*/run_python.log 2>/dev/null | head -1)
if [ -z "$NEW" ]; then echo "!! 無 run log"; exit 1; fi

routes() {   # unique logical routes a run actually stood on
    grep -oE "\[Perception\] --- Step [0-9]+: [A-Z_]+ @ \S+" "$1" \
      | sed 's/.*@ //; s|.*#||; s|/[0-9a-f]\{16,\}|/:id|g; s/?.*//' | sort -u
}
echo "  [MenuReveal] 出現        = $(grep -c 'MenuReveal' "$NEW")"
echo "  開啟的選單根             = $(grep -c 'opened menu root' "$NEW")"
echo "  選單揭露的新連結行       = $(grep -c "Menu '.*' revealed" "$NEW")"
grep -m5 -E "opened menu root|Menu '.*' revealed" "$NEW" | sed 's/^/    /' | cut -c1-140
echo ""
echo "  不重複路由  修後=$(routes "$NEW" | wc -l)   修前(vx2g)=$( [ -n "$OLD" ] && routes "$OLD" | wc -l || echo '?' )   (gadael 共 90 條)"
echo "  admin 路由  修後=$(routes "$NEW" | grep -c '^/admin')   修前=$( [ -n "$OLD" ] && routes "$OLD" | grep -c '^/admin' || echo '?' )"
echo "  --- 修後新到達、修前沒到過的路由 ---"
if [ -n "$OLD" ]; then comm -23 <(routes "$NEW") <(routes "$OLD") | sed 's/^/    /' | head -25; fi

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
        return {}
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

def newest(gid):
    d = sorted(glob.glob(f"output_runs/{gid}_run*_gadael_*"), key=os.path.getmtime)
    return d[-1] if d else ""

new_dir, old_dir = newest("vx3g"), newest("vx2g")
if not new_dir:
    print("\n  (無 run 目錄)"); raise SystemExit
new, old = per_file(new_dir), per_file(old_dir) if old_dir else {}

def scope(files, server_only):
    t = c = 0
    for k, (n, cov) in files.items():
        if server_only and k.startswith("js/"):
            continue
        t += n; c += cov
    return (100 * c / t) if t else 0.0

print(f"\n  覆蓋率（兩輪皆 30 分鐘，同組態）")
print(f"    full-app        修後 {scope(new, False):.2f}%   修前 {scope(old, False):.2f}%")
print(f"    server-source   修後 {scope(new, True):.2f}%   修前 {scope(old, True):.2f}%")

print("\n  先前完全到不了的 admin 端點:")
watch = ("exports/", "calendars", "collections", "compulsoryleaves",
         "invitations", "recoverquantities")
moved = False
for k in sorted(new):
    if not any(w in k for w in watch):
        continue
    n, c = new[k]
    b = old.get(k, (n, 0))[1]
    if n < 12:
        continue
    flag = "  <-- 動了" if c > b else ""
    moved |= c > b
    print(f"    {k:<52}{round(100*b/n):>4}% -> {round(100*c/n):>3}%  ({n} 句){flag}")
if not moved:
    print("    (全無變化)")

gain = sorted([(c - old.get(k, (n, 0))[1], n, c, k)
               for k, (n, c) in new.items() if c > old.get(k, (n, 0))[1]], reverse=True)
print(f"\n  整體對修前同長度輪次: +{sum(g for g, *_ in gain)} 句 / {len(gain)} 檔")
for g, n, c, k in gain[:10]:
    print(f"    +{g:>4} ({c}/{n}={round(100*c/n)}%)  {k}")
PYEOF
echo ""; echo "==== DONE $(date -Is) ===="
