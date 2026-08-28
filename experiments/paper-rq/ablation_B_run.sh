#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Ablation B (single-factor removal) — 1 repeat, online-attention base, parabank + agilefant.
# Auto-starts AFTER the current launcher batch fully drains. Detached (survives VSCode close).
# Runs sequentially; each AUT gets a 60-min budget.
#   B9  RESOURCE_ID_REUSE=0                    (cross-form real-ID reuse OFF)
#   B10 INLINE_EDIT_WIDGET=0                   (inline-edit/create widget OFF)
#   B11 ENABLE_ONLINE_ATTENTION_AUDIT=0        (attention audit OFF)
#   B12 ENABLE_RESOURCE_DEPENDENCY_CHAINS=1    (resource-chain planning ON)
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/ablation_B_orchestrator.log
STATE=${PROJECT_ROOT}/.agent_launcher_active_runs.json
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }

active(){
  # active if any main.py agent is running, OR active_runs lists a live pid
  if pgrep -f "main\.py" >/dev/null 2>&1; then return 0; fi
  if [ -f "$STATE" ]; then
    for p in $(grep -oE '"pid":[[:space:]]*[0-9]+' "$STATE" | grep -oE '[0-9]+'); do
      kill -0 "$p" 2>/dev/null && return 0
    done
  fi
  return 1
}

log "=================================================================="
log "orchestrator pid $$ started. waiting for current batch to fully drain (need 6 min continuous idle)."
idle=0
while true; do
  if active; then idle=0; else idle=$((idle+1)); fi
  if [ $idle -ge 12 ]; then break; fi   # 12 * 30s = 6 min continuous idle
  sleep 30
done
log "current batch drained. starting Ablation B (online-attention base, parabank+agilefant, 1 repeat)."

run_one(){
  local tag="$1"; local kv="$2"
  log ">>> START $tag  env[$kv]  parabank -> agilefant  (60 min each)"
  env "$kv" "$PY" agent_launcher.py \
      --launch-mode sequential --profile online-attention \
      --rule-min 60 --planning-min 0 --deep-min 0 \
      --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  log "<<< DONE  $tag  (exit $?)"
}

run_one ablB9_noreuse   "RESOURCE_ID_REUSE=0"
run_one ablB10_noinline "INLINE_EDIT_WIDGET=0"
run_one ablB11_noaudit  "ENABLE_ONLINE_ATTENTION_AUDIT=0"
run_one ablB12_chains   "ENABLE_RESOURCE_DEPENDENCY_CHAINS=1"

log "ALL Ablation B runs complete. results in output_runs/ablB*_run*  (parallel_runs/ablB* for monitor)."
