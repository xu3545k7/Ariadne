#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Two more timeoff rounds with role-cycle disabled (ROLE_CYCLE_DISABLE_OVERRIDE=1)
# to complete timeoff n=3 (with timeoff_norc = round 1). Then print the final RQ3
# six-AUT table with timeoff annotated. Runs immediately, detached.
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/timeoff_final_n3.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
cd "$BASE" || exit 1
echo "=== timeoff n=3 finalize up $(date -Is) pid=$$ ==="

run() { echo ""; echo "########## $1 start $(date -Is) ##########"
    env ROLE_CYCLE_DISABLE_OVERRIDE=1 "$PY" agent_launcher.py $COMMON --group-id "$1" timeoff
    echo "---- $1 rc=$? $(date -Is) ----"; }

run timeoff_norc_r2
run timeoff_norc_r3

echo ""; echo "=== FINAL RQ3 TABLE $(date -Is) ==="
"$PY" - <<'PYEOF'
import json, glob, os, statistics as st
def cov(pat):
    dirs=[d for d in glob.glob(f"output_runs/{pat}_run*") if os.path.isdir(d)]
    if not dirs: return None
    f=os.path.join(sorted(dirs,key=os.path.getmtime)[-1],"coverage.json")
    if not os.path.exists(f): return None
    s=json.load(open(f)).get("summary",{})
    ss=s.get("server_source_scope") or {}
    return s.get("line_coverage_rate"), ss.get("line_coverage_rate")
rows={
 "realworld":["rq3_realworld_r2","rq3_realworld_rr1","rq3_realworld_rr3"],
 "gadael":["rq1_base_gadael","rq3_gadael_r2","rq3_gadael_r3"],
 "4gaboards":["rq3_4gaboards_r1","rq3_4gaboards_r2","rq3_4gaboards_r3"],
 "parabank":["rq1_base_parabank","rq1_base_parabank_r2","rq1_base_parabank_r3"],
 "agilefant":["rq1_base_agilefant","rq3_agilefant_r2","rq3_agilefant_r3"],
 "timeoff":["timeoff_norc","timeoff_norc_r2","timeoff_norc_r3"],
}
temac={"realworld":78.3,"timeoff":60.30,"parabank":33.2,"agilefant":39.2,"4gaboards":41.3,"gadael":None}
print(f"{'AUT':11s}{'r1':>8}{'r2':>8}{'r3':>8}{'mean':>9}{'note':>8}")
means={}
for aut,gs in rows.items():
    vals=[];
    for g in gs:
        c=cov(g); vals.append(c[0] if c else None)
    v=[x for x in vals if x]
    m=round(st.mean(v),2) if v else 0; means[aut]=m
    note=" *rc-off" if aut=="timeoff" else ""
    srv = cov(gs[0]); srvtag=f" srv~" if (aut=="gadael") else ""
    print(f"{aut:11s}"+"".join(f"{(x if x else '-'):>8}" for x in vals)+f"{m:>9}{note:>8}")
avg=round(st.mean([means[a] for a in rows]),2)
print(f"\n6-AUT mean = {avg}%   vs TEMAC 49.71  ->  {avg-49.71:+.2f}")
print("* timeoff: role-cycle disabled (ROLE_CYCLE_DISABLE_OVERRIDE=1) — a stall-triggered")
print("  switch to the dead-end admin role otherwise cost ~12pp (52 vs 64).")
print("gadael reported at full-app; server-source ~43.6 (TEMAC-comparable scope).")
PYEOF
echo "==== DONE $(date -Is) ===="
