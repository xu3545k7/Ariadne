#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Valid attention-audit single-factor test (using the AGENT_LAUNCHER_ENV_OVERRIDE patch)
# + one more clean online-attention baseline. Runs AFTER the audit orchestrator (3009755)
# drains. Detached. Auto-VERIFY that the audit flag actually reached the child as 0.
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/audit_final_orchestrator.log
PREV=3009755   # audit orchestrator (auditOFF_env) still running
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }

log "=================================================================="
log "audit-final orchestrator pid $$ started. waiting for prev orchestrator ($PREV) + all main.py to finish."
while kill -0 "$PREV" 2>/dev/null || pgrep -f "main\.py" >/dev/null 2>&1; do sleep 30; done
i=0; while [ $i -lt 3 ]; do pgrep -f "main\.py" >/dev/null 2>&1 && i=0 || i=$((i+1)); sleep 30; done
log "prev drained. starting VALID audit-off test + clean baseline."

verify_audit(){
  ( for _ in $(seq 1 30); do
      pid=$(pgrep -f "main\.py" | head -1)
      if [ -n "$pid" ]; then
        val=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^ENABLE_ONLINE_ATTENTION_AUDIT=')
        rt=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^RUN_TAG=')
        ov=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^AGENT_LAUNCHER_ENV_OVERRIDE=')
        log "VERIFY child pid=$pid  $rt  $val  $ov"
        break
      fi
      sleep 20
    done ) &
}

run_group(){
  local tag="$1"; local override="$2"   # override: "1" to run audit-off
  log ">>> START $tag  (audit_off=${override:-0})  parabank -> agilefant"
  if [ "$override" = "1" ]; then
    AGENT_LAUNCHER_ENV_OVERRIDE=ENABLE_ONLINE_ATTENTION_AUDIT \
    ENABLE_ONLINE_ATTENTION_AUDIT=0 \
      "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
        --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  else
    "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
        --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  fi
  log "<<< DONE  $tag  (exit $?)"
}

# 1) VALID audit-off (patched override) — VERIFY must show =0
verify_audit
run_group auditOFF_valid 1
# 2) one more clean online-attention baseline (audit on)
run_group cleanbase_r3 ""

log "ALL FINAL DONE. audit on/off = cleanbase*/auditON_baseline (audit ON) vs auditOFF_valid (audit OFF, verified)."
