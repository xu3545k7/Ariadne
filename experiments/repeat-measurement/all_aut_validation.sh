#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Full 6-AUT re-validation after the global login-fix changes (form_success_detector,
# blackbox_login, main.py guards). Confirms each AUT stably reaches near its max AND that
# the global code changes did not regress the other 5 AUTs. n=2 each, time-bound 60min
# (--max-steps 8000 so cheap-step AUTs don't hit the step cap early). Prints per-AUT
# mean/spread vs baseline + the 6-AUT average.
#   timeoff: with its stabilizers (role-cycle off + budget-floor).
#   others : standard config (isolates the effect of the global code fixes).
# Launch: setsid nohup ./experiments/repeat-measurement/all_aut_validation.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/all_aut_validation.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "ALL-AUT validation up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1

report() { # $1=group
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    login=$(grep -cE 'Judgment: success=(True|False)' "$L" 2>/dev/null)
    p50=$(grep -c 'P50-Breakthrough' "$L" 2>/dev/null)
    term=$(grep -oE 'max_steps|Watchdog.*Timeout' "$L" 2>/dev/null | tail -1)
    echo "---- $1 | $(grep -oE 'step=[0-9]+' "$L"|tail -1) login-submits=$login P50-Breakthrough=$p50 term=$term"; }
run() { # $1=group $2=aut $3=extra-env
    echo ""; echo "########## $1 ($2) start $(date -Is) ##########"
    env $3 "$PY" agent_launcher.py $COMMON --group-id "$1" "$2"; echo "rc=$?"; report "$1"; }

TOE="ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50"
# 5 non-timeoff AUTs first (regression check on global code changes), then timeoff (reproducibility).
run val_agilefant_r1 agilefant ""
run val_agilefant_r2 agilefant ""
run val_parabank_r1  parabank  ""
run val_parabank_r2  parabank  ""
run val_4gaboards_r1 4gaboards ""
run val_4gaboards_r2 4gaboards ""
run val_gadael_r1    gadael    ""
run val_gadael_r2    gadael    ""
run val_realworld_r1 realworld ""
run val_realworld_r2 realworld ""
run val_timeoff_r1   timeoff   "$TOE"
run val_timeoff_r2   timeoff   "$TOE"

echo ""; echo "=== ALL-AUT VALIDATION RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    ss=(s.get("server_source_scope") or {})
    return s.get("line_coverage_rate"), s.get("total_explored_pages"), ss.get("line_coverage_rate")
base={"realworld":84.31,"gadael":43.82,"4gaboards":41.84,"parabank":39.82,"agilefant":39.50,"timeoff":64.95}
order=["realworld","gadael","4gaboards","parabank","agilefant","timeoff"]
means={}
print(f"{'AUT':11s}{'r1':>16}{'r2':>16}{'mean':>8}{'spread':>8}{'baseline':>9}{'Δ':>7}")
for a in order:
    rs=[cov(f"val_{a}_r{i}") for i in (1,2)]
    cells=[]
    vals=[]
    for c in rs:
        if c and c[0] is not None:
            cells.append(f"{c[0]}%(pg{c[1]})"); vals.append(c[0])
        else:
            cells.append("-")
    m=round(st.mean(vals),2) if vals else 0
    sp=round(max(vals)-min(vals),2) if len(vals)>1 else 0
    means[a]=m
    d=round(m-base[a],2)
    print(f"{a:11s}{cells[0]:>16}{cells[1]:>16}{m:>8}{sp:>8}{base[a]:>9}{d:>+7}")
    # gadael server-source note
    if a=="gadael":
        srv=[c[2] for c in rs if c and c[2]]
        if srv: print(f"{'':11s}(server-source: {[round(x,2) for x in srv]})")
avg=round(st.mean([means[a] for a in order]),2)
print(f"\n6-AUT 平均 = {avg}%   vs TEMAC 49.71  ->  {avg-49.71:+.2f}")
print("(每個 AUT spread 小 = 穩定;Δ≈0 或正 = 無回歸;負很多 = 要查)")
PYEOF
echo "==== DONE $(date -Is) ===="
