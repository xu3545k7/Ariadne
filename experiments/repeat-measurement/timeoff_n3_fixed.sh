#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# timeoff n=3 with the stuck-form-escape fix + role-cycle off, on a fresh machine.
# Waits for VSCode to close AND no agent running, then runs 3 timeoff rounds and
# prints the final RQ3 six-AUT table. Launch: setsid nohup ./timeoff_n3_fixed.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/timeoff_n3_fixed.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "timeoff n=3 (fixed) up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1

run() { echo ""; echo "########## $1 start $(date -Is) ##########"
    env ROLE_CYCLE_DISABLE_OVERRIDE=1 "$PY" agent_launcher.py $COMMON --group-id "$1" timeoff
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    auth=$(grep -c "authentication$" "$L" 2>/dev/null)
    echo "---- $1 rc=$? | $(grep -E 'Status.*step=' "$L" 2>/dev/null | tail -1 | grep -oE 'step=[0-9]+|line=[0-9.]+%') | auth-perceptions=$auth"; }

run timeoff_fix_r1
run timeoff_fix_r2
run timeoff_fix_r3

echo ""; echo "=== timeoff n=3 (fixed) + FINAL RQ3 TABLE $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    return s.get("line_coverage_rate"), s.get("total_explored_pages")
tf=[cov(f"timeoff_fix_r{i}") for i in (1,2,3)]
print("timeoff (fixed):", [f"{c[0]}%(pg{c[1]})" if c else "-" for c in tf])
tfv=[c[0] for c in tf if c and c[0]]; tfm=round(st.mean(tfv),2) if tfv else 0
rows={"realworld":["rq3_realworld_r2","rq3_realworld_rr1","rq3_realworld_rr3"],
 "gadael":["rq1_base_gadael","rq3_gadael_r2","rq3_gadael_r3"],
 "4gaboards":["rq3_4gaboards_r1","rq3_4gaboards_r2","rq3_4gaboards_r3"],
 "parabank":["rq1_base_parabank","rq1_base_parabank_r2","rq1_base_parabank_r3"],
 "agilefant":["rq1_base_agilefant","rq3_agilefant_r2","rq3_agilefant_r3"]}
means={}
print(f"\n{'AUT':11s}{'mean':>8}")
for a,gs in rows.items():
    v=[cov(g)[0] for g in gs if cov(g)]; means[a]=round(st.mean(v),2); print(f"{a:11s}{means[a]:>8}")
means["timeoff"]=tfm
print(f"{'timeoff':11s}{tfm:>8}  *stuck-form-escape fix + role-cycle off")
avg=round(st.mean(list(means.values())),2)
print(f"\n6-AUT mean = {avg}%  vs TEMAC 49.71  ->  {avg-49.71:+.2f}")
PYEOF
echo "==== DONE $(date -Is) ===="
