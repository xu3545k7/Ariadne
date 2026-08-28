#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Re-run of the two groups that failed on the os-NameError bug (now fixed):
#   auditOFF_valid (patched override, audit truly OFF) + cleanbase_r3 (3rd clean baseline).
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/audit_rerun_orchestrator.log
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }

log "=================================================================="
log "audit-rerun orchestrator pid $$ started."
# guard: wait if any agent_launcher currently running (avoid collision)
while pgrep -f "agent_launcher\.py" >/dev/null 2>&1; do sleep 30; done

verify_audit(){
  ( for _ in $(seq 1 30); do
      pid=$(pgrep -f "main\.py" | head -1)
      if [ -n "$pid" ] && grep -q auditOFF_valid /proc/$pid/environ 2>/dev/null; then
        val=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^ENABLE_ONLINE_ATTENTION_AUDIT=')
        rt=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^RUN_TAG=')
        log "VERIFY child pid=$pid  $rt  $val"
        break
      fi
      sleep 20
    done ) &
}
run_group(){
  local tag="$1"; local override="$2"
  log ">>> START $tag (audit_off=${override:-0}) parabank -> agilefant"
  if [ "$override" = "1" ]; then
    AGENT_LAUNCHER_ENV_OVERRIDE=ENABLE_ONLINE_ATTENTION_AUDIT ENABLE_ONLINE_ATTENTION_AUDIT=0 \
      "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
        --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  else
    "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
        --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  fi
  log "<<< DONE $tag (exit $?)"
}

verify_audit
run_group auditOFF_valid 1
run_group cleanbase_r3 ""
log "ALL RERUN DONE."
