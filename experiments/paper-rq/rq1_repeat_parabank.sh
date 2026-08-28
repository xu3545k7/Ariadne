#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# RQ1 "A": parabank n=3 repeats (the ±4pp-variance AUT) to pin the noise-band deltas.
# Adds runs r2,r3 for baseline + form-off + family-off + resource-off (r1 = the
# 12-run batch). Launch detached:  setsid nohup ./rq1_repeat_parabank.sh &
set -u
BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/rq1_repeat_parabank.log
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"
FORM_ENV="AGENT_LAUNCHER_ENV_OVERRIDE=ENABLE_STUCK_FORM_SUBMIT_GUARD,ENABLE_LARGE_FORM_SUBMIT_FIRST ENABLE_STUCK_FORM_SUBMIT_GUARD=0 ENABLE_LARGE_FORM_SUBMIT_FIRST=0"
FORM_CLI="--disable-stuck-form-submit-guard --disable-large-form-submit-first"
FAMILY_ENV="AGENT_LAUNCHER_ENV_OVERRIDE=ENABLE_FAMILY_LOCAL_EXPLORATION_MODE ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0"
FAMILY_CLI="--disable-family-local-exploration-mode"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=================================================================="
echo "RQ1-A parabank n=3 batch up $(date -Is) pid=$$ — waiting for VSCode"
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
echo "VSCode gone $(date -Is) — 45s grace"; sleep 45; cd "$BASE" || exit 1

report() {
    local group="$1" f
    f=$(ls -t output_runs/${group}_*/coverage.json 2>/dev/null | head -1)
    echo "---- $group done $(date -Is) ----"
    [ -z "$f" ] && { echo "  no coverage.json"; return; }
    "$PY" - "$f" <<'PYEOF'
import json,sys
s=json.load(open(sys.argv[1])).get("summary",{})
print(f"  line={s.get('line_coverage_rate')}% pages={s.get('total_explored_pages')}")
PYEOF
}
run() {  # $1=group $2=xenv $3=xcli
    echo ""; echo "########## $1 start $(date -Is) ##########"
    env $2 "$PY" agent_launcher.py $COMMON $3 --group-id "$1" parabank
    echo "---- $1 exited rc=$? ----"; report "$1"
}

for r in r2 r3; do
    run rq1_base_parabank_$r      ""            ""
    run rq1_form_off_parabank_$r  "$FORM_ENV"   "$FORM_CLI"
    run rq1_family_off_parabank_$r "$FAMILY_ENV" "$FAMILY_CLI"
    run rq1_resource_off_parabank_$r "RESOURCE_ID_REUSE=0" ""
done
echo ""; echo "==== RQ1-A PARABANK n=3 COMPLETE $(date -Is) ===="
