#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Focused Ablation A (2x2 profiles) + Ablation C (policy x AUT) — 1 rep each.
# AUTs: parabank, agilefant, 4gaboards. Runs AFTER audit_rerun (3727464) drains. Detached.
# Every Ablation-C run uses AGENT_LAUNCHER_ENV_OVERRIDE + auto-VERIFY the toggled flag.
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/ablation_AC_orchestrator.log
PREV=3727464   # audit_rerun orchestrator
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }

log "=================================================================="
log "ablation-AC orchestrator pid $$ started. waiting for audit_rerun ($PREV) + agent_launcher to finish."
while kill -0 "$PREV" 2>/dev/null || pgrep -f "agent_launcher\.py" >/dev/null 2>&1; do sleep 30; done
i=0; while [ $i -lt 3 ]; do pgrep -f "agent_launcher\.py" >/dev/null 2>&1 && i=0 || i=$((i+1)); sleep 30; done
log "prev drained. starting Ablation A (profiles) + Ablation C (policy toggles)."

run_profile(){   # $1=group  $2=profile  $3..=auts
  local tag="$1"; local prof="$2"; shift 2
  log ">>> A START $tag  profile=$prof  auts=$*"
  "$PY" agent_launcher.py --launch-mode sequential --profile "$prof" \
      --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" "$@" >> "$LOG" 2>&1
  log "<<< A DONE  $tag (exit $?)"
}

verify_flags(){  # $1=group-substring  $2=csv flags to dump
  ( local want="$1"; local flags="$2"
    for _ in $(seq 1 30); do
      pid=$(pgrep -f "main\.py" | head -1)
      if [ -n "$pid" ] && grep -q "$want" /proc/$pid/environ 2>/dev/null; then
        local rt; rt=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^RUN_TAG=')
        local dump; dump=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep -E "^($flags)=" | tr '\n' ' ')
        log "VERIFY $rt  $dump"
        break
      fi
      sleep 20
    done ) &
}

run_ablC(){      # $1=group  $2=override-csv  $3=space-kv  $4..=auts
  local tag="$1"; local override="$2"; local kvs="$3"; shift 3
  local flags_re; flags_re=$(echo "$override" | tr ',' '|')
  log ">>> C START $tag  override=$override  set=[$kvs]  auts=$*"
  verify_flags "$tag" "$flags_re"
  env AGENT_LAUNCHER_ENV_OVERRIDE="$override" $kvs \
      "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
      --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" "$@" >> "$LOG" 2>&1
  log "<<< C DONE  $tag (exit $?)"
}

# ---- Ablation A: 4 profiles x 3 AUT (online-attention already have for para/agile) ----
run_profile ablA_dombaseline dom-baseline     parabank agilefant 4gaboards
run_profile ablA_rolevalue   role-value       parabank agilefant 4gaboards
run_profile ablA_aligned     aligned-planning parabank agilefant 4gaboards
run_profile ablA_fullllm     full-llm         parabank agilefant 4gaboards
run_profile ablA_online4ga   online-attention 4gaboards

# ---- Ablation C: toggle one policy off from online-attention ----
run_ablC ablC_B3_familylocal "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE" "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0" parabank agilefant 4gaboards
run_ablC ablC_B4_rolecycle   "ENABLE_ROLE_VALUE_SWITCHING,ENABLE_ROLE_CYCLE_EXPLORATION" "ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0" parabank agilefant 4gaboards
run_ablC ablC_B6_workflowgate "TARGETED_REJECT_NAV_TASKS" "TARGETED_REJECT_NAV_TASKS=0" parabank agilefant 4gaboards
run_ablC ablC_B9_idreuse     "RESOURCE_ID_REUSE" "RESOURCE_ID_REUSE=0" 4gaboards
run_ablC ablC_B11_audit      "ENABLE_ONLINE_ATTENTION_AUDIT" "ENABLE_ONLINE_ATTENTION_AUDIT=0" 4gaboards

log "ALL ABLATION AC DONE."
