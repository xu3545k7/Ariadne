#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Full-on ablation run against TimeOff (2h exploration + 30min DeepAudit)
# Usage: nohup bash run_timeoff_audit.sh > /dev/null 2>&1 &
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="${SCRIPT_DIR}/docker/timeoff_management_with_coverage_3001.yml"

# ---- Reset only the TimeOff stack for a clean run ----
docker compose -f "${COMPOSE_FILE}" down -v 2>/dev/null || true

# ---- Start TimeOff via docker-compose ----
echo "[$(date '+%H:%M:%S')] Starting TimeOff via docker-compose..."
docker compose -f "${COMPOSE_FILE}" up -d

echo "[$(date '+%H:%M:%S')] Waiting for TimeOff to be ready (may take up to 5 min)..."
for i in $(seq 1 300); do
  if curl -sf -o /dev/null "http://localhost:3001/login/"; then
    echo "[$(date '+%H:%M:%S')] TimeOff ready after ${i}s"
    break
  fi
  sleep 1
done
if ! curl -sf -o /dev/null "http://localhost:3001/login/"; then
  echo "ERROR: TimeOff not responding after 300s"
  docker compose -f "${COMPOSE_FILE}" logs
  exit 1
fi

# ---- Override AUT params for TimeOff ----
export AUT_NAME=timeoff
export AUT_PORT=3001
export AUT_HOST=localhost
export CONTAINER_NAME="docker-timeoff_management_with_coverage_3001-1"
export AUT_IMAGE="ntutselab/timeoff_management_with_coverage"

# ---- All features ON ----
export TIMEOUT_MIN=150         # 2h exploration + 30min audit headroom
export MAX_STEPS=1000

export ENABLE_ISP=1
export ENABLE_GRAPH_MEMORY=1
export ENABLE_ERROR_CORRECTION=1
export ENABLE_COVERAGE_STALL=1
export ENABLE_INPUT_AWARENESS=1
export ENABLE_MULTI_SECTION=1
export ENABLE_CONTROL_TESTING=1
export ENABLE_PLANTREE=1
export CAUSAL_RECOVERY_MODE=1

export LLM_CLASSIFY=1
export LLM_FILL=1
export LLM_PROVIDER=openai
export LLM_MODEL=gpt-4o-mini
source ${PROJECT_ROOT}/key.sh
export OPENAI_API_KEY="${OPENAI_API_KEY_gpt_4o_mini}"

export ENABLE_LLM_DIAGNOSTIC=1
export ENABLE_SCOPED_DIFF=1
export ENABLE_ERROR_SCAN=1

export TWO_PHASE=1
export PHASE_SWITCH_STALL_STEPS=25
export EARLY_TERMINATION_STALL_STEPS=50

# Knowledge Persistence (Layer 5)
export ENABLE_KNOWLEDGE_PERSISTENCE=1

# InteractionTree + CoT Mutations + Delete Commander
export ENABLE_INTERACTION_TREE=1
export ENABLE_COT_MUTATIONS=1
export ENABLE_DELETE_COMMANDER=1

# ---- DeepAudit: ISP-driven branch blasting after stall ----
export ENABLE_DEEP_AUDIT=1
export DEEP_AUDIT_SECONDS=1800   # 30 minutes

exec bash "${SCRIPT_DIR}/run_aiguide_python.sh"
