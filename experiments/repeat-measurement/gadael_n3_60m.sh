#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Make the gadael number citable: n=3, 60 minutes, with all five navigation fixes.
#
# Everything measured since the fixes landed is n=1, and gadael's run-to-run
# spread before them was 0.90pp — so a single 54.20 proves less than it looks.
#
# Baseline, same length and config, before any of this:
#     server-source 49.91 / 50.77 / 49.87   mean 50.18, spread 0.90
# Single runs since:
#     50.96 (30m, layers 1-2)   52.27 (60m, layers 1-2)
#     54.20 (60m, + harvest)    52.87 (30m, + menu dedup), 35 unique routes
#
# Three separate group-ids: reusing one silently overwrote a run earlier in this
# work and destroyed the comparison it was meant to support.
#
# ~3.5 hours. Launch: setsid nohup ./gadael_n3_60m.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
exec >>"$BASE/gadael_n3_60m.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== gadael n=3 60 分鐘 $(date -Is) pid=$$ ==="
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
MIN_FREE_GB=10 wait_for_quiet_host

for R in 1 2 3; do
    echo ""; echo "--- round $R (group=vx7g$R) $(date -Is) ---"
    docker rm -f $(docker ps -aq --filter "name=gadael" 2>/dev/null) >/dev/null 2>&1 || true
    sleep 8
    env MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 \
        ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
        EXPLORE_BUDGET_FLOOR_MINUTES=55 \
        "$PY" agent_launcher.py --no-stop-existing --launch-mode sequential \
        --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 \
        --max-steps 8000 --group-id "vx7g$R" gadael
    echo "round $R rc=$?"
done

echo ""; echo "=== 判讀 $(date -Is) ==="
for R in 1 2 3; do
    L=$(ls -t tmp_run_logs/vx7g${R}_run*_gadael_*/run_python.log 2>/dev/null | head -1)
    [ -z "$L" ] && { echo "  r$R: 無 log"; continue; }
    routes=$(grep -oE "\[Perception\] --- Step [0-9]+: [A-Z_]+ @ \S+" "$L" \
        | sed 's/.*@ //; s|.*#||; s|/[0-9a-f]\{16,\}|/:id|g; s/?.*//' | sort -u | wc -l)
    admin=$(for r in requests compulsoryleaves exports users invitations departments \
                     collections calendars types rights rights-sort recoverquantities; do
        grep -qE "\[Perception\] --- Step [0-9]+:.*admin/$r([^a-z-]|$)" "$L" && echo x; done | wc -l)
    echo "  r$R: 路由=$routes  Admin選單命中=$admin/12  選單根=$(grep -c 'opened menu root' "$L")  揭露=$(grep -c 'revealed .* new link' "$L")"
done

"$PY" - <<'PYEOF'
import glob, json, os, statistics as st, sys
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

def pct(f, server_only):
    t = c = 0
    for k, (n, cov) in f.items():
        if server_only and k.startswith("js/"):
            continue
        t += n; c += cov
    return (100 * c / t) if t else 0.0

runs, srv, full = {}, [], []
for R in (1, 2, 3):
    d = sorted(glob.glob(f"output_runs/vx7g{R}_run*_gadael_*"), key=os.path.getmtime)
    if not d:
        print(f"  r{R}: 無 run 目錄"); continue
    f = per_file(d[-1])
    if not f:
        print(f"  r{R}: raw payload 讀不到"); continue
    runs[R] = f
    srv.append(pct(f, True)); full.append(pct(f, False))
    print(f"  r{R}: full-app {pct(f, False):.2f}%   server-source {pct(f, True):.2f}%")

if len(srv) >= 2:
    print(f"\n  server-source  平均 {st.mean(srv):.2f}   範圍 {min(srv):.2f}-{max(srv):.2f}"
          f"   spread {max(srv)-min(srv):.2f}")
    print(f"  full-app       平均 {st.mean(full):.2f}")
    print(f"  修法前 n=3 同長度: 平均 50.18，最佳 50.77，spread 0.90")
    print(f"  => 對平均 {st.mean(srv)-50.18:+.2f}pp ；對最佳 {st.mean(srv)-50.77:+.2f}pp")
    if min(srv) > 50.77:
        print("  ** 三輪全部高於修法前的最佳輪次 **")

if runs:
    print("\n  主管審批線（每輪）:")
    for k in ("api/services/manager/waitingrequests/list.js",
              "api/services/manager/waitingrequests/get.js",
              "api/services/manager/waitingrequests/save.js",
              "modules/emails/requestaccepted.js"):
        cells = []
        for R in (1, 2, 3):
            f = runs.get(R) or {}
            if k in f:
                n, c = f[k]; cells.append(f"{round(100*c/n):>3}%")
            else:
                cells.append("  -")
        print(f"    {k.rsplit('/',1)[-1]:<24}{' '.join(cells)}")

    print("\n  匯出端點（每輪）:")
    for k in sorted(set().union(*[set(f) for f in runs.values()])):
        if "exports/" not in k:
            continue
        cells = []
        for R in (1, 2, 3):
            f = runs.get(R) or {}
            if k in f:
                n, c = f[k]; cells.append(f"{round(100*c/n):>3}%")
            else:
                cells.append("  -")
        print(f"    {k.rsplit('/',1)[-1]:<24}{' '.join(cells)}")
PYEOF
echo ""; echo "==== DONE $(date -Is) ===="
