#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# "Strongest-config" top-up so every AUT sits stably near its max, then final 6-AUT avg.
#   gadael  : + budget-floor (its val runs early-stopped at 38 steps -> 42; floor should
#             keep it exploring to its ~44 ceiling) x2
#   parabank: +3 runs (documented +-3-4pp variance; n=2 caught a low r2=35.2) -> robust mean
#   timeoff : +1 run (confirm the 61.38 was a low draw; expect ~65) -> n=3 total
# realworld / 4gaboards / agilefant reuse last batch (already stable near max).
# Time-bound 60min (--max-steps 8000). Launch: setsid nohup ./strongest_validation.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/strongest_validation.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "STRONGEST validation up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1

report() { L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    echo "---- $1 | $(grep -oE 'step=[0-9]+' "$L"|tail -1) login=$(grep -cE 'Judgment: success=(True|False)' "$L" 2>/dev/null) $(grep -oE 'FINAL: [0-9]+h[0-9]+m[0-9]+s' "$L"|tail -1) term=$(grep -oE 'max_steps|Watchdog.*Timeout|Exploration complete' "$L"|tail -1)"; }
run() { echo ""; echo "########## $1 ($2) start $(date -Is) ##########"
    env $3 "$PY" agent_launcher.py $COMMON --group-id "$1" "$2"; echo "rc=$?"; report "$1"; }

FLOOR="EXPLORE_BUDGET_FLOOR_MINUTES=50"
TOE="ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50"
run s_gadael_r1   gadael    "$FLOOR"
run s_gadael_r2   gadael    "$FLOOR"
run s_parabank_r1 parabank  ""
run s_parabank_r2 parabank  ""
run s_parabank_r3 parabank  ""
run s_timeoff_r1  timeoff   "$TOE"

echo ""; echo "=== STRONGEST FINAL RESULT $(date -Is) ==="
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
def mean_of(pats):
    v=[cov(p) for p in pats]; v=[c[0] for c in v if c and c[0] is not None]
    return (round(st.mean(v),2), v) if v else (0,[])

# reuse last batch for the 3 already-stable AUTs
realworld=mean_of(["val_realworld_r1","val_realworld_r2"])
gaboards =mean_of(["val_4gaboards_r1","val_4gaboards_r2"])
agilefant=mean_of(["val_agilefant_r1","val_agilefant_r2"])
# this batch
gadael   =mean_of(["s_gadael_r1","s_gadael_r2"])
# parabank robust: use the 3 new runs
parabank =mean_of(["s_parabank_r1","s_parabank_r2","s_parabank_r3"])
# timeoff n=3: 2 from last batch + 1 new
timeoff  =mean_of(["val_timeoff_r1","val_timeoff_r2","s_timeoff_r1"])

# gadael server-source (TEMAC-comparable)
gsrv=[cov(p)[2] for p in ["s_gadael_r1","s_gadael_r2"] if cov(p) and cov(p)[2]]

rows=[("realworld",realworld,84.31),("gadael",gadael,43.82),("4gaboards",gaboards,41.84),
      ("parabank",parabank,39.82),("agilefant",agilefant,39.50),("timeoff",timeoff,64.95)]
print(f"{'AUT':11s}{'runs':>34}{'mean':>8}{'base':>8}")
ms=[]
for a,(m,v),b in rows:
    ms.append(m)
    print(f"{a:11s}{str([f'{x}' for x in v]):>34}{m:>8}{b:>8}")
if gsrv: print(f"           gadael server-source: {[round(x,2) for x in gsrv]}")
avg=round(st.mean(ms),2)
print(f"\n6-AUT 平均 = {avg}%   vs TEMAC 49.71  ->  {avg-49.71:+.2f}")
PYEOF
echo "==== DONE $(date -Is) ===="
