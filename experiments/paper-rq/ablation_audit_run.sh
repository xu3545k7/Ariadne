#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Attention-audit isolation — runs AFTER ablation_B_run.sh (PID-based wait) drains.
# Pure single-factor on the audit: online-attention (audit ON) vs online-attention+env(audit OFF).
# No profile differs from online-attention only in the audit, so env override is the ONLY
# pure test; we AUTO-VERIFY the child actually received ENABLE_ONLINE_ATTENTION_AUDIT=0.
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/ablation_audit_orchestrator.log
BORCH=1852361   # ablation_B_run.sh orchestrator pid
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }

log "=================================================================="
log "audit orchestrator pid $$ started. waiting for Ablation-B orchestrator ($BORCH) + all main.py to finish."
while kill -0 "$BORCH" 2>/dev/null || pgrep -f "main\.py" >/dev/null 2>&1; do sleep 30; done
# confirm idle 90s
i=0; while [ $i -lt 3 ]; do pgrep -f "main\.py" >/dev/null 2>&1 && i=0 || i=$((i+1)); sleep 30; done
log "Ablation B done + idle confirmed. starting audit isolation (parabank+agilefant, 1 repeat, 60 min each)."

# background verifier: once a main.py appears, record its real audit flag into the log
verify_audit(){
  ( for _ in $(seq 1 30); do
      pid=$(pgrep -f "main\.py" | head -1)
      if [ -n "$pid" ]; then
        val=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^ENABLE_ONLINE_ATTENTION_AUDIT=')
        rt=$(tr '\0' '\n' < /proc/$pid/environ 2>/dev/null | grep '^RUN_TAG=')
        log "VERIFY child pid=$pid  $rt  $val"
        break
      fi
      sleep 20
    done ) &
}

run_one(){
  local tag="$1"; local kv="$2"
  log ">>> START $tag  env[${kv:-none}]  parabank -> agilefant"
  if [ -n "$kv" ]; then
    env "$kv" "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
        --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  else
    "$PY" agent_launcher.py --launch-mode sequential --profile online-attention \
        --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$tag" parabank agilefant >> "$LOG" 2>&1
  fi
  log "<<< DONE  $tag  (exit $?)"
}

# 1) clean baseline (audit ON) — also the missing denominator for B9/B10/B12
run_one auditON_baseline ""
# 2) audit OFF via env override (pure single-factor); verify child got =0
verify_audit
run_one auditOFF_env "ENABLE_ONLINE_ATTENTION_AUDIT=0"

log "ALL audit-isolation runs complete. compare auditON_baseline vs auditOFF_env (check VERIFY line: must show =0)."
