#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Causal check for the export/download fix, on the one AUT where the blocker was
# actually measured: agilefant's #generateTree_generateExcel was perceived
# 31/39/54 times across the n=3 rounds and clicked 0 times, because
# _is_explicit_submit_candidate only accepts commit-sounding text.
#
# Two changes are under test, and they only work as a pair:
#   1. _is_artifact_producing_candidate  — lets the button be chosen at all
#      (fallback only: fires when the page has no conventional submit)
#   2. the download-outcome signal       — stops the resulting "no write, no DOM
#      change" step from being counted as stall
#
# What would make this a pass, in order of how much it proves:
#   a. [Action] no commit control here — trying N artifact-producing control(s)
#   b. a click on generateExcel (was exactly 0 in all three previous rounds)
#   c. [DownloadOutcome] lines
#   d. ExportIterationBusinessImpl moving off 1%
# (a) without (b) means the fallback fires but the matcher still ranks it last;
# (b) without (c) means the click does not actually produce a file.
#
# 30 minutes: the validation length, and enough for agilefant, which reached the
# unlock at step 106-181 of ~600 in an hour.
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_export_fix.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
GROUP=vexp
exec >>"$BASE/verify_export_fix.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== export/download 修法驗證 $(date -Is) pid=$$ ==="
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
MIN_FREE_GB=10 wait_for_quiet_host

# Leftover gadael containers from an earlier session hold ~6GB; agilefant needs
# none of them. --no-stop-existing keeps the launcher from tearing down anything
# it did not start, so this only removes what this script is responsible for.
docker rm -f $(docker ps -aq --filter "name=agilefant" 2>/dev/null) >/dev/null 2>&1 || true
sleep 5

env MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 \
    EXPLORE_BUDGET_FLOOR_MINUTES=26 \
    "$PY" agent_launcher.py --no-stop-existing --launch-mode sequential \
    --profile online-attention --rule-min 30 --planning-min 0 --deep-min 0 \
    --max-steps 8000 --group-id "$GROUP" agilefant
echo "rc=$?"

echo ""; echo "=== 判讀 $(date -Is) ==="
L=$(ls -t tmp_run_logs/${GROUP}_run*_agilefant_*/run_python.log 2>/dev/null | head -1)
if [ -z "$L" ]; then
    echo "!! 沒有產生 run log — 這輪沒跑起來，先看 parallel_runs/${GROUP}/"
else
    echo "log: $L"
    echo "  (a) fallback 觸發次數      = $(grep -c 'artifact-producing control' "$L")"
    echo "  (b) generateExcel 被感知   = $(grep -c 'generateExcel' "$L")"
    echo "      generateExcel 被點擊   = $(grep -cE '\[Action\].*generateExcel' "$L")   <-- 前三輪皆為 0"
    echo "  (c) DownloadOutcome        = $(grep -c 'DownloadOutcome' "$L")"
    grep -m3 -E "artifact-producing control|\[Action\].*generateExcel|DownloadOutcome" "$L" | cut -c1-150
fi

"$PY" - <<'PYEOF'
import glob, json, os, sys
sys.path.insert(0, ".")
from agent_framework.line_branch_coverage import (
    _file_excluded, _stable_key, flatten_istanbul_values,
    looks_like_istanbul_file_coverage,
)

runs = [d for d in glob.glob("output_runs/vexp_run*_agilefant_*") if os.path.isdir(d)]
if not runs:
    print("  (無 run 目錄)"); raise SystemExit
run = sorted(runs, key=os.path.getmtime)[-1]
cov = json.load(open(os.path.join(run, "coverage.json")))
print(f"\n  行覆蓋率 {cov['summary']['line_coverage_rate']}%  "
      f"(對照 60 分 n=3 平均 39.60；本輪只有 30 分，數字本來就會低)")

# Per-file, from the merged vector — the raw payload is only a final snapshot.
payload = json.load(open(os.path.join(run, "coverage_raw_istanbul.json")))
vec = cov["code_coverage"]["line_vector"]
watch = ("ExportIterationBusinessImpl", "SpentEffortAction", "HourEntryAction",
         "TimesheetExportRowData", "CustomXYStepRenderer")
before = {"ExportIterationBusinessImpl": 1, "SpentEffortAction": 0,
          "HourEntryAction": 0, "TimesheetExportRowData": 0, "CustomXYStepRenderer": 13}
print("  匯出/報表路徑（前三輪 60 分的最佳值 -> 本輪）:")
i = 0
for fname in sorted(payload):
    fc = payload.get(fname) or {}
    if not isinstance(fc, dict) or not looks_like_istanbul_file_coverage(fc):
        continue
    if _file_excluded(fname, fc, None):
        continue
    sd = fc.get("s") or {}
    n = 0
    for k in sorted(sd, key=_stable_key):
        v = sd.get(k)
        n += len(flatten_istanbul_values(v)) if isinstance(v, list) else 1
    if n and any(w in fname for w in watch):
        pct = round(100 * sum(1 for x in vec[i:i + n] if x) / n)
        name = fname.rsplit("/", 1)[-1].replace(".java", "")
        mark = "  <-- 動了" if pct > before.get(name, 0) else ""
        print(f"    {name:<32}{before.get(name, 0):>4}% -> {pct:>3}%{mark}")
    i += n
PYEOF
echo "==== DONE $(date -Is) ===="
