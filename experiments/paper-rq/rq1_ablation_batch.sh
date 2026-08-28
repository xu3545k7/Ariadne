#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# RQ1 ablation full matrix: waits for VSCode to exit, then runs baselines + single-
# factor ablations (each ablation on 2 AUTs, per the RQ1 table), all LLM-ON to match
# the thesis online-attention baseline. Launch detached:
#   setsid nohup ./rq1_ablation_batch.sh &
set -u

BASE=${PROJECT_ROOT}
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/rq1_ablation_batch.log
COMPOSE_GADAEL=$BASE/docker/temac_candidates/gadael_candidate_3201.yml
COMMON="--launch-mode sequential --no-stop-existing --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --max-steps 3000"

exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true

echo "=================================================================="
echo "RQ1 full-matrix batch up $(date -Is) pid=$$ — waiting for VSCode to exit"
vscode_running() {
    local p
    for p in $(pgrep -u "$USER" code 2>/dev/null); do
        readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0
    done
    return 1
}
gone=0
while [ "$gone" -lt 3 ]; do
    if vscode_running; then gone=0; else gone=$((gone + 1)); fi
    sleep 15
done
echo "VSCode gone $(date -Is) — 45s grace"; sleep 45
free -m | head -2
cd "$BASE" || exit 1

report() {  # $1=group $2=aut $3=verify-grep(may be empty)
    local group="$1" aut="$2" vpat="$3" L d
    echo "---- $group done $(date -Is) ----"
    L=$(ls -t tmp_run_logs/${group}_*/run_python.log 2>/dev/null | head -1)
    if [ -n "$L" ] && [ -n "$vpat" ]; then echo "  [verify] $(grep -oE "$vpat" "$L" | tail -1)"; fi
    d=$(ls -dt results/2026*/${aut}/*online-attention 2>/dev/null | head -1)
    echo "  result: $d"
    "$PY" - "$d" <<'PYEOF'
import json, os, sys
d = sys.argv[1]; p = os.path.join(d, "logs", "coverage.json")
if not os.path.exists(p): print("  no coverage.json"); raise SystemExit
s = json.load(open(p)).get("summary", {})
print(f"  full-app {s.get('line_coverage_rate')}% ({s.get('covered_lines')}/{s.get('total_lines')}) branch {s.get('branch_coverage_rate')}% pages {s.get('total_explored_pages')}")
ss = s.get("server_source_scope")
if ss: print(f"  server-source {ss.get('line_coverage_rate')}% ({ss.get('covered_lines')}/{ss.get('total_lines')})")
PYEOF
}

# aut, group, verify-pattern, then extra env (as VAR=val ...), then extra CLI args.
# Encoded as explicit blocks for clarity. gadael runs carry the domain bootstrap.

GADAEL_ENV="ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 MEMORY_GUARD_TREE_RSS_MB=5500 MEMORY_GUARD_HARD_TREE_RSS_MB=6500"
# A GUI-feature flag needs BOTH the --disable CLI flag AND the env override to
# reliably turn off through the run_ablation.sh path (each alone proved insufficient
# for some flags in smoke). Env-only flags (INLINE_EDIT_WIDGET / RESOURCE_ID_REUSE)
# are not GUI features and pass straight through, so plain VAR=0 is enough.
FORM_ENV="AGENT_LAUNCHER_ENV_OVERRIDE=ENABLE_STUCK_FORM_SUBMIT_GUARD,ENABLE_LARGE_FORM_SUBMIT_FIRST ENABLE_STUCK_FORM_SUBMIT_GUARD=0 ENABLE_LARGE_FORM_SUBMIT_FIRST=0"
FORM_CLI="--disable-stuck-form-submit-guard --disable-large-form-submit-first"
FAMILY_ENV="AGENT_LAUNCHER_ENV_OVERRIDE=ENABLE_FAMILY_LOCAL_EXPLORATION_MODE ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0"
FAMILY_CLI="--disable-family-local-exploration-mode"

run() {  # $1=group $2=aut $3=verify $4=extra_env $5=extra_cli
    local group="$1" aut="$2" verify="$3" xenv="$4" xcli="$5"
    echo ""; echo "########## $group ($aut) start $(date -Is) ##########"
    [ "$aut" = "gadael" ] && docker compose -f "$COMPOSE_GADAEL" down >/dev/null 2>&1
    env $xenv "$PY" agent_launcher.py $COMMON $xcli --group-id "$group" "$aut"
    echo "---- $group exited rc=$? ----"
    report "$group" "$aut" "$verify"
}

# ===== gadael (baseline + form-submit off) =====
run rq1_base_gadael        gadael  ""                                                             "$GADAEL_ENV" ""
run rq1_form_off_gadael    gadael  "STUCK_FORM_SUBMIT_GUARD=[A-Z]+ \| LARGE_FORM_SUBMIT_FIRST=[A-Z]+" "$GADAEL_ENV $FORM_ENV" "$FORM_CLI"

# ===== parabank (baseline + form-off + resource-off + family-off) =====
run rq1_base_parabank      parabank ""                                                            "" ""
run rq1_form_off_parabank  parabank "STUCK_FORM_SUBMIT_GUARD=[A-Z]+ \| LARGE_FORM_SUBMIT_FIRST=[A-Z]+" "$FORM_ENV" "$FORM_CLI"
run rq1_resource_off_parabank parabank "RESOURCE_ID_REUSE=[A-Z]+"                                 "RESOURCE_ID_REUSE=0" ""
run rq1_family_off_parabank parabank "FAMILY_LOCAL_EXPLORATION_MODE=[A-Z]+"                        "$FAMILY_ENV" "$FAMILY_CLI"

# ===== agilefant (baseline + inline-off + resource-off + family-off) =====
run rq1_base_agilefant     agilefant ""                                                           "" ""
run rq1_inline_off_agilefant agilefant "INLINE_EDIT_WIDGET=[A-Z]+"                                "INLINE_EDIT_WIDGET=0" ""
run rq1_resource_off_agilefant agilefant "RESOURCE_ID_REUSE=[A-Z]+"                               "RESOURCE_ID_REUSE=0" ""
run rq1_family_off_agilefant agilefant "FAMILY_LOCAL_EXPLORATION_MODE=[A-Z]+"                      "$FAMILY_ENV" "$FAMILY_CLI"

# ===== timeoff (baseline + inline-off) =====
run rq1_base_timeoff       timeoff ""                                                             "" ""
run rq1_inline_off_timeoff timeoff "INLINE_EDIT_WIDGET=[A-Z]+"                                    "INLINE_EDIT_WIDGET=0" ""

echo ""; echo "==== RQ1 BATCH COMPLETE $(date -Is) ===="
