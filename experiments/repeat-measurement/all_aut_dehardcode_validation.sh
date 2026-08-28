#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# 去硬編碼後的全 AUT 回歸驗證（n=1，六個應用各跑一次 60 分鐘）。
#
# 為什麼要跑全部而不只 gadael：這批改動是全域的 ——
#   * role cycling 從「只有 gadael」改成所有 AUT 預設開啟
#   * _p46_heuristic_navigate 移除了 Faveo 風味的猜測路徑清單
#     （4gaboards 原本需要一個專屬分支去關掉那些錯誤猜測）
#   * 登入/註冊/驗證路徑、API 登入、role landing 全部改由
#     config/aut_login_profiles.json 宣告
#   * HTML/文字擷取上限從「是不是 gadael」改成依實測大小自適應
#   * AUT 命名的行為函式預設關閉（ENABLE_AUT_SPECIFIC_RECIPES=0）
# 任何一項都可能讓其他五個 AUT 變好或變壞，所以要全部量。
#
# 本輪刻意不設 ENABLE_AUT_SPECIFIC_RECIPES —— 預設 0，代表零 AUT 專屬行為。
#
# ── 分波依據（來自各 AUT 既有 memory_samples.log 的行程樹峰值）──────────
#   gadael 6.13GB / 4gaboards 5.44GB / realworld 0.90 / agilefant 0.71
#   parabank 0.69 / timeoff 0.65                       （15GB 機器）
#   → 第一波：四個輕量 + 4gaboards 併行（峰值合計約 8.4GB，尚有餘裕）
#   → 第二波：gadael 單獨（6.1GB + 它的 3 個容器）
#   兩波各 60 分鐘 ≈ 2 小時，而非依序 6 小時。
#
# 會先等 VSCode 關閉：gadael 等 DOM 較肥的 AUT 在 VSCode 開著時會撞 memory
# guard 或被 OOM 殺掉（實測整輪在 8 分鐘處陣亡）。
#
# Launch: setsid nohup ./experiments/repeat-measurement/all_aut_dehardcode_validation.sh >/dev/null 2>&1 &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/all_aut_dehardcode_validation.log
# --no-stop-existing 是必要的：launcher 預設 stop_existing=True，會 _terminate_agents()
# 殺掉其他正在跑的 agent 並 _stop_all_aut_containers() 停掉所有 AUT 容器。
# 併行時後啟動的那個會把先啟動的整輪殺掉（gadael 就是這樣拿到 ERR_CONNECTION_REFUSED）。
# 殘留容器改由 purge_stale() 負責。
COMMON="--no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
# shellcheck source=scripts/wait_for_quiet_host.sh
source "$BASE/scripts/wait_for_quiet_host.sh"

echo ""
echo "=================================================================="
echo "去硬編碼全 AUT 驗證 排程 $(date -Is) pid=$$"
echo "ENABLE_AUT_SPECIFIC_RECIPES=${ENABLE_AUT_SPECIFIC_RECIPES:-<unset → 0>}"
MIN_FREE_GB=10 wait_for_quiet_host

report() { # $1=group-id prefix
    local L
    for L in $(ls -dt tmp_run_logs/${1}_* 2>/dev/null); do
        local f="$L/run_python.log"
        [ -f "$f" ] || continue
        echo "---- $(basename "$L" | cut -c1-40)" \
             "$(grep -aoE 'step=[0-9]+' "$f" | tail -1)" \
             "graphic_region=$(grep -ac 'graphic_region_select' "$f")" \
             "roleCycle=$(grep -ac '\[RoleCycle\]' "$f")" \
             "AUT專屬=$(grep -acE 'GadaelRecipe|agilefant_workflow_chain' "$f")"
    done
}

# 記憶體上限：預設 2200/2600 是為輕量 AUT 訂的，gadael 實測行程樹要 3-6GB，
# 不放寬會在 20 分鐘內被 MemoryGuard 砍掉（第一次跑就是這樣停在 step 26）。
MEM="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000"
# timeoff 的既有穩定化設定（見 timeoff 登入迴圈根因分析，非硬編碼）。
# 必須單獨跑：launcher 的 env 套用於整個 invocation，混進第一波會把
# ROLE_CYCLE_DISABLE_OVERRIDE 加到其他 AUT 上，正好關掉這次要驗證的 role-cycle 泛化。
TOE="ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50"
# gadael 需要領域 fixture 才進得了請假流程（環境設定，非 agent 行為）
GAD="ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 EXPLORE_BUDGET_FLOOR_MINUTES=55"

# 清掉所有殘留容器：parallel-safe 模式拒絕強制移除同 AUT 的殘留，
# 第一次跑 timeoff 就是被一個舊的 docker-timeoff_..._3001-1 擋掉整輪。
purge_stale() {
    local names
    names=$(docker ps -aq --filter "name=timeoff" --filter "name=parabank" \
                          --filter "name=agilefant" --filter "name=4gaboards" \
                          --filter "name=realworld" --filter "name=gadael" 2>/dev/null)
    [ -n "$names" ] && docker rm -f $names >/dev/null 2>&1 || true
}

echo ""; echo "########## 第一波（併行 4 個）start $(date -Is) ##########"
purge_stale
env $MEM "$PY" agent_launcher.py $COMMON --launch-mode parallel --group-id dh_w1 \
    parabank agilefant realworld 4gaboards
echo "wave1 rc=$?"
report dh_w1

echo ""; echo "########## 第二波（gadael + timeoff 併行，env 各自獨立）start $(date -Is) ##########"
purge_stale
env $MEM $GAD "$PY" agent_launcher.py $COMMON --launch-mode sequential --group-id dh_w2 gadael &
W2A=$!
sleep 20
env $MEM $TOE "$PY" agent_launcher.py $COMMON --launch-mode sequential --group-id dh_w3 timeoff &
W2B=$!
wait "$W2A"; echo "gadael rc=$?"
wait "$W2B"; echo "timeoff rc=$?"
report dh_w2
report dh_w3

echo ""; echo "=== 去硬編碼驗證結果 $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os

def cov(aut):
    dirs = [d for d in glob.glob(f"output_runs/dh_w*_*{aut}_*") if os.path.isdir(d)]
    if not dirs:
        return None
    f = os.path.join(sorted(dirs, key=os.path.getmtime)[-1], "coverage.json")
    if not os.path.exists(f):
        return None
    s = json.load(open(f)).get("summary", {})
    ss = s.get("server_source_scope") or {}
    return s.get("line_coverage_rate"), s.get("total_explored_pages"), ss.get("line_coverage_rate")

# 硬編碼移除前的參考值（RQ_RESULTS 六應用表）
base = {"realworld": 84.31, "gadael": 43.82, "4gaboards": 41.84,
        "parabank": 39.82, "agilefant": 39.50, "timeoff": 64.95}
order = ["realworld", "gadael", "4gaboards", "parabank", "agilefant", "timeoff"]

print(f"{'AUT':<11}{'full-app':>10}{'server-src':>12}{'pages':>7}{'baseline':>10}{'Δ':>8}")
got = {}
for a in order:
    c = cov(a)
    if not c or c[0] is None:
        print(f"{a:<11}{'—':>10}{'—':>12}{'—':>7}{base[a]:>10.2f}{'n/a':>8}")
        continue
    full, pages, srv = c
    got[a] = full
    print(f"{a:<11}{full:>10.2f}{(srv if srv else 0):>12.2f}{pages:>7}"
          f"{base[a]:>10.2f}{full - base[a]:>+8.2f}")

if got:
    avg = sum(got.values()) / len(got)
    bavg = sum(base[a] for a in got) / len(got)
    print(f"\n{len(got)} 應用平均 {avg:.2f}  vs 移除前同組 {bavg:.2f}  → {avg - bavg:+.2f}")
    print("（n=1 僅供回歸判斷；parabank 一向 ±3-4pp 變異，小差距無法區分，要下結論需 n=3）")
    print("（第一波為 5 個併行，與基準的依序量測有資源競爭差異）")
PYEOF
echo "==== DONE $(date -Is) ===="
