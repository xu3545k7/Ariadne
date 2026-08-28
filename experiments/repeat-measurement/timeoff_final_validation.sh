#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# FINAL validation of the login-bounce fix (session_established-gated dead-target guard):
#   - timeoff n=2: confirm the fix is COMPLETE — exactly 1 legit login, then ~0 spurious
#     re-logins (login-submits should collapse from 445 to a handful), both runs 60+.
#   - agilefant n=1: confirm NO REGRESSION on another AUT — the guard must stay dormant
#     (PostAuthGuard=0) and coverage must stay ~39.4 (P51 fix is global, this proves it
#     doesn't hurt a normal-login AUT).
# All timeoff fixes on. Waits for VSCode + idle. Launch: setsid nohup ./timeoff_final_validation.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/timeoff_final_validation.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "FINAL validation up $(date -Is) pid=$$ — waiting for VSCode + idle"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m | head -2; cd "$BASE" || exit 1

report() { # $1=group  $2=aut
    L=$(ls -t tmp_run_logs/${1}_*/run_python.log 2>/dev/null | head -1)
    login=$(grep -cE 'Judgment: success=(True|False)' "$L" 2>/dev/null)
    guard=$(grep -c 'PostAuthLogin' "$L" 2>/dev/null)
    echo "---- $1 ($2) | $(grep -E 'Status.*step=' "$L" 2>/dev/null | tail -1 | grep -oE 'step=[0-9]+') | login-submits=$login PostAuthGuard=$guard"; }
run() { echo ""; echo "########## $1 ($2) start $(date -Is) ##########"
    env ROLE_CYCLE_DISABLE_OVERRIDE=1 EXPLORE_BUDGET_FLOOR_MINUTES=50 \
        "$PY" agent_launcher.py $COMMON --group-id "$1" "$2"; echo "rc=$?"; report "$1" "$2"; }

run timeoff_finv2_r1 timeoff
run timeoff_finv2_r2 timeoff
run agilefant_finv2_r1 agilefant

echo ""; echo "=== FINAL VALIDATION RESULT $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    return s.get("line_coverage_rate"), s.get("total_explored_pages")
t=[cov(f"timeoff_finv2_r{i}") for i in (1,2)]
print("timeoff:", [f"{c[0]}%(pg{c[1]})" if c else "-" for c in t])
tv=[c[0] for c in t if c and c[0]]
if tv: print(f"  timeoff mean={round(st.mean(tv),2)} min={min(tv)} max={max(tv)} spread={round(max(tv)-min(tv),2)}")
a=cov("agilefant_finv2_r1")
print(f"agilefant: {a[0]}%(pg{a[1]})  <- baseline ~39.4, must be unchanged (no regression)" if a else "agilefant: -")
print("\nPASS if: timeoff both 60+ with login-submits in single digits, AND agilefant ~39.4 + PostAuthGuard=0")
PYEOF
echo "==== DONE $(date -Is) ===="
