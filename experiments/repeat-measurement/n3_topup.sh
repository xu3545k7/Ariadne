#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Top up to n=3 per AUT (realworld/4gaboards/agilefant/gadael were n=2), then emit a CSV of
# ALL runs. Each AUT's 3 runs share one config:
#   realworld/4gaboards/agilefant : standard (global fixes only)
#   gadael  : memory-rebuild config (7000/13000/40) + budget-floor  [matches gm4]
#   parabank: standard  [s_parabank r1-3 already done]
#   timeoff : role-cycle off + budget-floor  [val r1/r2 + s_timeoff already done]
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/n3_topup.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 8000"
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== n=3 topup up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone + idle $(date -Is) — 45s grace"; sleep 45; free -m|head -2; cd "$BASE"||exit 1
GAD="MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 MEMORY_GUARD_MAX_REBUILDS=40 EXPLORE_BUDGET_FLOOR_MINUTES=50"
run() { echo ""; echo "## $1 ($2) start $(date -Is) ##"; env $3 "$PY" agent_launcher.py $COMMON --group-id "$1" "$2"; echo "rc=$?"; }
run n3_realworld_r3 realworld ""
run n3_4gaboards_r3 4gaboards ""
run n3_agilefant_r3 agilefant ""
run n3_gadael_r3    gadael    "$GAD"

echo ""; echo "=== BUILD CSV $(date -Is) ==="
export CSV_DIR="$(ls -dt "$BASE"/results/*/ 2>/dev/null | head -1)"
[ -z "$CSV_DIR" ] && CSV_DIR="$BASE"
echo "CSV_DIR=$CSV_DIR"
"$PY" - <<'PYEOF'
import json, glob, os, csv, statistics as st
def cov(pat):
    d=[x for x in glob.glob(f'output_runs/{pat}_run*') if os.path.isdir(x)]
    if not d: return None
    f=os.path.join(sorted(d,key=os.path.getmtime)[-1],'coverage.json')
    if not os.path.exists(f): return None
    s=json.load(open(f)).get('summary',{}) or {}
    ss=s.get('server_source_scope') or {}
    return dict(line=s.get('line_coverage_rate'), branch=s.get('branch_coverage_rate'),
               pages=s.get('total_explored_pages'), srv=ss.get('line_coverage_rate'))
# AUT -> (config_label, [group names for the 3 runs])
runs = {
 'realworld':('standard',   ['val_realworld_r1','val_realworld_r2','n3_realworld_r3']),
 'gadael'   :('mem-rebuild', ['gm4_gadael_r1','gm4_gadael_r2','n3_gadael_r3']),
 '4gaboards':('standard',   ['val_4gaboards_r1','val_4gaboards_r2','n3_4gaboards_r3']),
 'parabank' :('standard',   ['s_parabank_r1','s_parabank_r2','s_parabank_r3']),
 'agilefant':('standard',   ['val_agilefant_r1','val_agilefant_r2','n3_agilefant_r3']),
 'timeoff'  :('rolecycle-off+floor',['val_timeoff_r1','val_timeoff_r2','s_timeoff_r1']),
}
temac={'realworld':78.3,'timeoff':60.30,'parabank':33.2,'agilefant':39.2,'4gaboards':41.3,'gadael':None}
out=os.path.join(os.environ.get('CSV_DIR','.'), 'RQ3_experiment_data.csv')
means=[]
with open(out,'w',newline='') as fh:
    w=csv.writer(fh)
    w.writerow(['aut','config','run','line_coverage','branch_coverage','explored_pages','server_source_line'])
    for aut,(cfg,gs) in runs.items():
        vals=[]
        for i,g in enumerate(gs,1):
            c=cov(g)
            if c:
                w.writerow([aut,cfg,i,c['line'],c['branch'],c['pages'],c['srv'] if c['srv'] else ''])
                if c['line'] is not None: vals.append(c['line'])
            else:
                w.writerow([aut,cfg,i,'','','',''])
        m=round(st.mean(vals),2) if vals else 0
        sd=round(st.pstdev(vals),2) if len(vals)>1 else 0
        means.append(m)
        w.writerow([aut,cfg,'MEAN',m,'','',''])
        w.writerow([aut,cfg,'STD',sd,'','',''])
    avg=round(st.mean(means),2)
    w.writerow([])
    w.writerow(['6-AUT_AVERAGE','','',avg,'','',''])
    w.writerow(['TEMAC_baseline','','',49.71,'','',''])
    w.writerow(['delta_vs_TEMAC','','',round(avg-49.71,2),'','',''])
print(f'CSV written: {out}')
print(open(out).read())
PYEOF
echo "==== DONE $(date -Is) ===="
