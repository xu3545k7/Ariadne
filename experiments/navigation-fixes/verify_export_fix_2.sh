#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Does the export fix pay off where the export code is NOT already covered?
#
# On agilefant it did not: the fallback produced 7 real clicks on export anchors
# that were structurally unreachable before (score<=0 under the SUBMIT target,
# so best_match returned None), but the code behind databaseExport.action and
# timesheet.action had already been covered by other paths during the 60-minute
# rounds. Net gain versus the n=3 union: +2 statements, i.e. noise.
#
# gadael and 4gaboards have no such alternative path — their export endpoints sat
# at 0-7% across all three rounds:
#     gadael     api/services/admin/exports/requests.js    0%   (49 statements)
#                api/services/admin/exports/lunchs.js      0%   (18)
#                api/services/admin/exports/balance.js     2%   (85)
#     4gaboards  api/controllers/boards/export.js          7%   (86)
# If the fix is worth anything, it shows here.
#
# Distinct group-ids per AUT. The previous attempt reused one id for both runs
# and the second overwrote the first, destroying the run-to-run comparison.
#
# Sequential, not parallel: gadael alone wants a 7GB guard and 4gaboards peaks
# near 5GB on a 15GB machine, and gadael is slow for DOM reasons (2-3 steps/min)
# rather than contention, so overlapping them buys nothing.
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_export_fix_2.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
exec >>"$BASE/verify_export_fix_2.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== export 修法 gadael/4gaboards 驗證 $(date -Is) pid=$$ ==="
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
# Stale gadael containers from an earlier session hold ~6GB, which alone keeps
# the free-memory gate from ever clearing. This run rebuilds gadael anyway.
docker rm -f $(docker ps -aq --filter "name=gadael" 2>/dev/null) >/dev/null 2>&1 || true
sleep 5
MIN_FREE_GB=10 wait_for_quiet_host

COMMON="--no-stop-existing --launch-mode sequential --profile online-attention \
        --rule-min 30 --planning-min 0 --deep-min 0 --max-steps 8000"
MEM="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000"

run_one() {                       # $1=aut  $2=group-id  $3...=extra env
    local a="$1" gid="$2"; shift 2
    echo ""; echo "--- $a (group=$gid) $(date -Is) ---"
    docker rm -f $(docker ps -aq --filter "name=$a" 2>/dev/null) >/dev/null 2>&1 || true
    sleep 5
    env $MEM EXPLORE_BUDGET_FLOOR_MINUTES=26 "$@" \
        "$PY" agent_launcher.py $COMMON --group-id "$gid" "$a"
    echo "$a rc=$?"
}

run_one 4gaboards vx2b
run_one gadael    vx2g ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1

echo ""; echo "=== 判讀 $(date -Is) ==="
for pair in "4gaboards:vx2b" "gadael:vx2g"; do
    a="${pair%%:*}"; gid="${pair##*:}"
    L=$(ls -t tmp_run_logs/${gid}_run*_${a}_*/run_python.log 2>/dev/null | head -1)
    echo ""; echo "### $a"
    if [ -z "$L" ]; then echo "  !! 無 run log"; continue; fi
    echo "  fallback 觸發          = $(grep -c 'artifact-producing control' "$L")"
    # The one that matters: a click the SUBMIT target could not have produced.
    echo "  fallback 後導向的點擊  = $(grep -A 2 'artifact-producing control' "$L" | grep -c 'click SUBMIT ->')"
    echo "  DownloadOutcome        = $(grep -c 'DownloadOutcome' "$L")"
    grep -A 2 'artifact-producing control' "$L" | grep -oE 'click SUBMIT -> [^ ]+ \(score=[0-9.]+\)' \
        | sort | uniq -c | sed 's/^/    /'
    grep -oE '\[DownloadOutcome\][^—]*' "$L" | head -3 | sed 's/^/    /'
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
        return {}                      # r2 of gadael was truncated by a full disk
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

for aut, gid, grp, watch in (
    ("4gaboards", "vx2b", "a", ("export",)),
    ("gadael", "vx2g", "g", ("exports/", "export")),
):
    runs = sorted(glob.glob(f"output_runs/{gid}_run*_{aut}_*"), key=os.path.getmtime)
    if not runs:
        print(f"\n### {aut}: 無 run 目錄"); continue
    new = per_file(runs[-1])
    if not new:
        print(f"\n### {aut}: raw payload 讀不到"); continue
    best = {}
    for r in (1, 2, 3):
        hits = glob.glob(f"output_runs/n4r{r}{grp}_run*_{aut}_*")
        if not hits:
            continue
        for k, (t, c) in per_file(sorted(hits)[0]).items():
            best[k] = (t, max(best.get(k, (t, 0))[1], c))
    cov = json.load(open(os.path.join(runs[-1], "coverage.json")))["summary"]["line_coverage_rate"]
    print(f"\n### {aut}  本輪(30分) 行覆蓋率 {cov}%")
    print("  匯出端點（前三輪 60 分最佳 -> 本輪）:")
    moved = False
    for k in sorted(new):
        if not any(w in k.lower() for w in watch):
            continue
        t, c = new[k]
        b = best.get(k, (t, 0))[1]
        flag = "  <-- 動了" if c > b else ""
        moved |= c > b
        print(f"    {k.rsplit('/',1)[-1]:<28}{round(100*b/t):>4}% -> {round(100*c/t):>3}%  ({t} 句){flag}")
    if not moved:
        print("    (匯出端點全無變化)")
    gain = sorted([(c - best.get(k, (t, 0))[1], t, c, k)
                   for k, (t, c) in new.items() if c > best.get(k, (t, 0))[1]], reverse=True)
    print(f"  整體對前三輪聯集: +{sum(g for g, *_ in gain)} 句 / {len(gain)} 檔")
    for g, t, c, k in gain[:6]:
        print(f"    +{g:>4} ({c}/{t}={round(100*c/t)}%)  {k.rsplit('/',1)[-1]}")
PYEOF
echo ""; echo "==== DONE $(date -Is) ===="
