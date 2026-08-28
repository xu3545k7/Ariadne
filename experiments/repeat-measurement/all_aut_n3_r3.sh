#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# 去硬編碼後的全 AUT n=3 量測（六應用 × 3 輪 × 60 分鐘）。
#
# ENABLE_AUT_SPECIFIC_RECIPES 不設 → 預設 0 = 零 AUT 專屬行為。
# 這是可以拿去和 baseline 比較的組態。
#
# ── 排程依據（實測，非猜測）──────────────────────────────────────────
# 記憶體峰值（memory_samples.log）：
#   gadael 6.13GB / 4gaboards 4.25-5.44GB / realworld 0.90 / agilefant 0.71
#   parabank 0.69 / timeoff 0.65                              （15GB 機器）
# 步速（步/分，實測併行 vs 單跑）：
#   parabank 併行×4 = 18.40   ← 全場最快，併行沒有拖慢它
#   timeoff  單跑    = 17.79
#   realworld 併行×4 = 14.53   agilefant 併行×4 = 11.61
#   4gaboards 併行×4 = 2.0     gadael 單跑 = 2.0-3.2  ← 慢是 DOM 肥，與併行無關
# 結論：LLM 排隊與 CPU（24 核）都不是瓶頸，只有記憶體是。
#   → 第一波：4 個中輕量同一 invocation + timeoff 另開（它要自己的 env），約 9GB
#   → 第二波：gadael 單獨（需 7GB guard，且是最受檢視的 AUT）
# 每輪 2 小時 × 3 = 6 小時。三輪排程方式完全相同，spread 才反映 run-to-run 變異。
#
# Launch: setsid nohup ./experiments/repeat-measurement/all_aut_n3_r3.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/all_aut_n3_r3.log
# --no-stop-existing 是必要的：launcher 預設會 _terminate_agents() 殺掉其他 agent
# 並 _stop_all_aut_containers()，併行時後啟動者會把先啟動者整輪端掉。
COMMON="--no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
MEM="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000"
TOE="ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50"
GAD="ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 EXPLORE_BUDGET_FLOOR_MINUTES=55"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""; echo "=================================================================="
echo "全 AUT n=3（零硬編碼）排程 $(date -Is) pid=$$"
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
MIN_FREE_GB=10 wait_for_quiet_host

purge_stale() {
    local n
    n=$(docker ps -aq --filter "name=timeoff" --filter "name=parabank" \
                      --filter "name=agilefant" --filter "name=4gaboards" \
                      --filter "name=realworld" --filter "name=gadael" 2>/dev/null)
    [ -n "$n" ] && docker rm -f $n >/dev/null 2>&1 || true
    sleep 5
}

for R in 3; do
    echo ""; echo "##################### ROUND $R start $(date -Is) #####################"

    echo "--- 第一波 (parabank/agilefant/realworld/4gaboards ‖ timeoff) $(date -Is)"
    purge_stale
    env $MEM "$PY" agent_launcher.py $COMMON --launch-mode parallel \
        --group-id "n4r${R}a" parabank agilefant realworld 4gaboards &
    P1=$!
    sleep 25
    env $MEM $TOE "$PY" agent_launcher.py $COMMON --launch-mode sequential \
        --group-id "n4r${R}t" timeoff &
    P2=$!
    wait "$P1"; echo "wave1 rc=$?"
    wait "$P2"; echo "timeoff rc=$?"

    echo "--- 第二波 (gadael 單獨) $(date -Is)"
    purge_stale
    env $MEM $GAD "$PY" agent_launcher.py $COMMON --launch-mode sequential \
        --group-id "n4r${R}g" gadael
    echo "gadael rc=$?"
    echo "##################### ROUND $R done $(date -Is) #####################"
done

echo ""; echo "=== n=3 結果 $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st

def cov(round_no, aut):
    hits = [d for d in glob.glob(f"output_runs/n4r{round_no}*_run*{aut}_*") if os.path.isdir(d)]
    if not hits:
        return None
    f = os.path.join(sorted(hits, key=os.path.getmtime)[-1], "coverage.json")
    if not os.path.exists(f):
        return None
    s = json.load(open(f)).get("summary", {})
    ss = s.get("server_source_scope") or {}
    return s.get("line_coverage_rate"), ss.get("line_coverage_rate")

base = {"realworld": 84.31, "gadael": 43.82, "4gaboards": 41.84,
        "parabank": 39.82, "agilefant": 39.50, "timeoff": 64.95}
order = ["realworld", "gadael", "4gaboards", "parabank", "agilefant", "timeoff"]

print(f"{'AUT':<11}{'r1':>8}{'r2':>8}{'r3':>8}{'mean':>8}{'spread':>8}{'baseline':>10}{'Δ':>8}")
means = {}
for a in order:
    vals, srv = [], []
    for r in (1, 2, 3):
        c = cov(r, a)
        if c and c[0] is not None:
            vals.append(c[0])
            if c[1]:
                srv.append(c[1])
    cells = "".join(f"{v:>8.2f}" for v in vals) + "".join(f"{'—':>8}" for _ in range(3 - len(vals)))
    if vals:
        m = st.mean(vals)
        means[a] = m
        sp = max(vals) - min(vals) if len(vals) > 1 else 0.0
        print(f"{a:<11}{cells}{m:>8.2f}{sp:>8.2f}{base[a]:>10.2f}{m - base[a]:>+8.2f}")
        if srv:
            print(f"{'':<11}{'(server-source)':>32} mean={st.mean(srv):.2f}")
    else:
        print(f"{a:<11}{cells}{'—':>8}{'—':>8}{base[a]:>10.2f}{'n/a':>8}")

if means:
    avg = st.mean(list(means.values()))
    bavg = st.mean([base[a] for a in means])
    print(f"\n{len(means)} 應用平均 {avg:.2f}  vs baseline 同組 {bavg:.2f}  → {avg - bavg:+.2f}")
    print("組態：ENABLE_AUT_SPECIFIC_RECIPES=0（零 AUT 專屬行為），三輪排程方式相同")

# gadael 的決定性指標：請假單有沒有真的建立（pendingapproval.js 只在建立時執行）
import sys as _sys
_sys.path.insert(0, ".")
try:
    from agent_framework.line_branch_coverage import normalize_istanbul_payload
    print("\ngadael 請假流程是否走完（pendingapproval.js > 0% 代表建立了請假單）:")
    for r in (1, 2, 3):
        hits = [d for d in glob.glob(f"output_runs/n4r{r}g_run*") if os.path.isdir(d)]
        if not hits:
            print(f"  r{r}: (無資料)"); continue
        raw = os.path.join(sorted(hits, key=os.path.getmtime)[-1], "coverage_raw_istanbul.json")
        if not os.path.exists(raw):
            print(f"  r{r}: (無 raw payload)"); continue
        p_ = normalize_istanbul_payload(json.load(open(raw)))
        out = []
        for key in ("modules/emails/pendingapproval.js", "api/services/user/requests/save.js"):
            fc = p_.get(key)
            if fc and fc.get("statementMap"):
                c = sum(1 for i in fc["statementMap"] if fc.get("s", {}).get(i, 0) > 0)
                out.append(f"{key.rsplit('/',1)[-1]}={round(100*c/len(fc['statementMap']))}%")
        mark = "OK" if out and not out[0].endswith("=0%") else "NO"
        print(f"  r{r}: [{mark}] " + "  ".join(out))
except Exception as _e:
    print("  (gadael 指標計算失敗:", _e, ")")
PYEOF
echo "==== ALL DONE $(date -Is) ===="
