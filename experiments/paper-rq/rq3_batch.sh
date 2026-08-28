#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# RQ3 n=3 completion: chained AFTER the RQ1-A parabank batch. Brings every RQ3 AUT
# to three current-code online-attention rounds. gadael/agilefant/timeoff already
# have round-1 (12-run batch) so need +2; parabank is covered by the A batch;
# realworld/4gaboards had only old-code/wrong-profile runs so need all 3.
# Launch detached:  setsid nohup ./rq3_batch.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/rq3_batch.log
A_LOG=$BASE/rq1_repeat_parabank.log
COMPOSE_GADAEL=$BASE/docker/temac_candidates/gadael_candidate_3201.yml
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
GADAEL_ENV="ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 MEMORY_GUARD_TREE_RSS_MB=5500 MEMORY_GUARD_HARD_TREE_RSS_MB=6500"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "RQ3 batch up $(date -Is) pid=$$ — waiting for VSCode gone AND RQ1-A complete"

vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
a_done()   { grep -q "PARABANK n=3 COMPLETE" "$A_LOG" 2>/dev/null; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }

# 1) VSCode must be gone (3 consecutive)
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
echo "VSCode gone $(date -Is)"
# 2) wait until the A batch has finished and no agent is running
while ! a_done || agent_up; do sleep 30; done
echo "RQ1-A complete + no agent running — starting RQ3 $(date -Is)"; sleep 30
cd "$BASE" || exit 1

report() {
    local group="$1" f
    f=$(ls -t output_runs/${group}_*/coverage.json 2>/dev/null | head -1)
    echo "---- $group done $(date -Is) ----"
    [ -z "$f" ] && { echo "  no coverage.json"; return; }
    "$PY" - "$f" <<'PYEOF'
import json,sys
s=json.load(open(sys.argv[1])).get("summary",{})
ss=s.get("server_source_scope") or {}
print(f"  line={s.get('line_coverage_rate')}% branch={s.get('branch_coverage_rate')}% pages={s.get('total_explored_pages')}"
      + (f" | server-source={ss.get('line_coverage_rate')}%" if ss else ""))
PYEOF
}
run() {  # $1=group $2=aut $3=xenv
    echo ""; echo "########## $1 ($2) start $(date -Is) ##########"
    [ "$2" = "gadael" ] && docker compose -f "$COMPOSE_GADAEL" down >/dev/null 2>&1
    env $3 "$PY" agent_launcher.py $COMMON --group-id "$1" "$2"
    echo "---- $1 exited rc=$? ----"; report "$1"
}

# gadael / agilefant / timeoff: +2 rounds (round-1 from the 12-run batch)
run rq3_gadael_r2    gadael    "$GADAEL_ENV"
run rq3_gadael_r3    gadael    "$GADAEL_ENV"
run rq3_agilefant_r2 agilefant ""
run rq3_agilefant_r3 agilefant ""
run rq3_timeoff_r2   timeoff   ""
run rq3_timeoff_r3   timeoff   ""
# realworld / 4gaboards: all 3 rounds (prior runs were old code / wrong profile).
# Both need ENABLE_AUTH_BOOTSTRAP=1 to pre-create the login account (smoke-verified).
run rq3_realworld_r1 realworld "ENABLE_AUTH_BOOTSTRAP=1"
run rq3_realworld_r2 realworld "ENABLE_AUTH_BOOTSTRAP=1"
run rq3_realworld_r3 realworld "ENABLE_AUTH_BOOTSTRAP=1"
run rq3_4gaboards_r1 4gaboards "ENABLE_AUTH_BOOTSTRAP=1"
run rq3_4gaboards_r2 4gaboards "ENABLE_AUTH_BOOTSTRAP=1"
run rq3_4gaboards_r3 4gaboards "ENABLE_AUTH_BOOTSTRAP=1"

echo ""; echo "==== RQ3 BATCH COMPLETE $(date -Is) ===="
