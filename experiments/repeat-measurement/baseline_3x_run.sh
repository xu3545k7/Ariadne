#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# 2 more clean online-attention reps (parabank+agilefant) to complete a 3x mean with
# auditON_baseline (r1). Runs AFTER the audit orchestrator (PID 3009755) drains. Detached.
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/baseline_3x_orchestrator.log
AUDITORCH=3009755
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }

log "=================================================================="
log "baseline-3x orchestrator pid $$ started. waiting for audit orchestrator ($AUDITORCH) + all main.py to finish."
while kill -0 "$AUDITORCH" 2>/dev/null || pgrep -f "main\.py" >/dev/null 2>&1; do sleep 30; done
i=0; while [ $i -lt 3 ]; do pgrep -f "main\.py" >/dev/null 2>&1 && i=0 || i=$((i+1)); sleep 30; done
log "audit experiment done + idle confirmed. running 2 more clean online-attention reps (parabank+agilefant)."

run_one(){
  local tag="$1"
  log ">>> START $tag  online-attention (clean)  parabank -> agilefant"
  "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
      --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  log "<<< DONE  $tag  (exit $?)"
}

run_one cleanbase_r2
run_one cleanbase_r3

log "ALL baseline-3x runs complete. 3x mean = auditON_baseline(r1) + cleanbase_r2 + cleanbase_r3, per AUT."
