#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Does dropping the unreachable networkidle wait actually buy steps?
#
# The two applications that never reach networkidle are also the two slowest:
#
#     parabank 3406 steps | timeoff 2122 | agilefant 1543 | realworld 1384
#     gadael 351 | 4gaboards 361                      (three 60-minute rounds each)
#
# Measured per call on 4gaboards: 5.24s -> 1.77s, a 66% saving. What that buys in
# steps is a different question and cannot be reasoned out — a step also spends
# time in the LLM, and some of the saved wait may just move elsewhere. So: same
# duration, same profile, count the steps.
#
# 30 minutes each rather than 60. The comparison is against a known per-hour rate,
# so a half-length run answers it, and a shorter experiment is one that actually
# gets run. Baselines to beat (halved from the n=3 campaign):
#
#     4gaboards  ~60 steps / 30 min
#     gadael     ~59 steps / 30 min
#
# A control arm runs with DISABLE_ADAPTIVE_SETTLE=1, so the comparison is against
# this machine on this day rather than against a number from a fortnight ago.
#
# Launch: setsid nohup ./experiments/navigation-fixes/verify_settle_speedup.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
exec >>"$BASE/verify_settle_speedup.log" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=== settle 加速驗證 $(date -Is) pid=$$ ==="
MIN_FREE_GB=8 wait_for_quiet_host

COMMON="--no-stop-existing --profile online-attention --rule-min 30 --planning-min 0 --deep-min 0 --max-steps 8000"
MEM="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000"

purge() {
    local n; n=$(docker ps -aq --filter "name=4gaboards" --filter "name=gadael" 2>/dev/null)
    [ -n "$n" ] && docker rm -f $n >/dev/null 2>&1 || true
    sleep 5
}

run() {   # run <aut> <group> <extra-env...>
    local aut="$1" group="$2"; shift 2
    echo "--- $group ($aut) $(date -Is)"
    purge
    env $MEM "$@" "$PY" agent_launcher.py $COMMON --launch-mode sequential \
        --group-id "$group" "$aut"
    echo "rc=$?"
}

# Control first: if the machine is loaded, the arm that runs first is the one
# that suffers, and the control suffering understates the fix rather than
# inventing one.
run 4gaboards s4ctl DISABLE_ADAPTIVE_SETTLE=1
run 4gaboards s4new
run gadael    sgctl DISABLE_ADAPTIVE_SETTLE=1 ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1
run gadael    sgnew                           ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1

echo ""; echo "=== 結果 $(date -Is) ==="
"$PY" - <<'PYEOF'
import glob, json, os, re

def steps_and_cov(group):
    runs = [d for d in glob.glob(f"output_runs/{group}_run*") if os.path.isdir(d)]
    if not runs:
        return None
    run = sorted(runs, key=os.path.getmtime)[-1]
    cov = json.load(open(os.path.join(run, "coverage.json")))
    logs = sorted(glob.glob(f"tmp_run_logs/{os.path.basename(run)}/run_python.log"),
                  key=os.path.getmtime)
    settle = 0
    if logs:
        text = open(logs[-1], errors="ignore").read()
        settle = len(re.findall(r"\[Settle\]", text))
    s = cov.get("summary", {})
    return {"steps": cov.get("steps", 0),
            "cov": s.get("line_coverage_rate"),
            "srv": (s.get("server_source_scope") or {}).get("line_coverage_rate"),
            "settle_log": settle}

for aut, ctl, new in (("4gaboards", "s4ctl", "s4new"), ("gadael", "sgctl", "sgnew")):
    a, b = steps_and_cov(ctl), steps_and_cov(new)
    if not a or not b:
        print(f"{aut}: 資料不全 ctl={a} new={b}"); continue
    lift = 100 * (b["steps"] - a["steps"]) / max(1, a["steps"])
    print(f"\n{aut}")
    print(f"  控制組(關閉自適應)  steps={a['steps']:>5}  cov={a['cov']}  srv={a['srv']}")
    print(f"  實驗組(啟用)        steps={b['steps']:>5}  cov={b['cov']}  srv={b['srv']}"
          f"   [Settle] 記錄={b['settle_log']}")
    print(f"  步數變化 {lift:+.0f}%")
    if b["settle_log"] == 0:
        print("  ⚠ 實驗組沒有印出 [Settle] — 自適應可能沒被觸發，先確認再解讀數字")
PYEOF
echo "==== DONE $(date -Is) ===="
