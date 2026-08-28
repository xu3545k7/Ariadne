#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Full-on ablation run against NodeBB (with Istanbul coverage)
# Usage: nohup bash run_nodebb.sh > /dev/null 2>&1 &
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="${SCRIPT_DIR}/docker/nodebb_with_coverage_4567.yml"

# ---- Reset only the NodeBB stack for a clean run ----
docker compose -f "${COMPOSE_FILE}" down -v 2>/dev/null || true

# ---- Start NodeBB via docker-compose ----
echo "[$(date '+%H:%M:%S')] Starting NodeBB + MongoDB via docker-compose..."
docker compose -f "${COMPOSE_FILE}" up -d

echo "[$(date '+%H:%M:%S')] Waiting for NodeBB to be ready (may take up to 5 min)..."
for i in $(seq 1 300); do
  if curl -sf -o /dev/null "http://localhost:4567"; then
    echo "[$(date '+%H:%M:%S')] NodeBB responded after ${i}s, waiting 10s for full init..."
    sleep 10
    # Verify 3 consecutive successful checks
    ok=0
    for j in 1 2 3; do
      if curl -sf -o /dev/null "http://localhost:4567"; then
        ok=$((ok + 1))
      fi
      sleep 2
    done
    if [ "$ok" -eq 3 ]; then
      echo "[$(date '+%H:%M:%S')] NodeBB stable and ready"
      break
    fi
  fi
  sleep 1
done
if ! curl -sf -o /dev/null "http://localhost:4567"; then
  echo "ERROR: NodeBB not responding after 300s"
  docker compose -f "${COMPOSE_FILE}" logs
  exit 1
fi

# ---- Override AUT params for NodeBB ----
export AUT_NAME=nodebb
export AUT_PORT=4567
export AUT_HOST=localhost
# Compose project = "docker" (directory name), service = "nodebb_with_coverage_4567"
export CONTAINER_NAME="docker-nodebb_with_coverage_4567-1"
# Internal port in NodeBB container is 4567 (same as host)
export AUT_IMAGE="nodebb-with-coverage-fixed"

# ---- Same as run_full_on.sh: all features ON ----
export TIMEOUT_MIN=360
export MAX_STEPS=3000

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
export EARLY_TERMINATION_STALL_STEPS=500

# Knowledge Persistence (Layer 5)
export ENABLE_KNOWLEDGE_PERSISTENCE=1

# InteractionTree + CoT Mutations + Delete Commander
export ENABLE_INTERACTION_TREE=1
export ENABLE_COT_MUTATIONS=1
export ENABLE_DELETE_COMMANDER=1

exec bash "${SCRIPT_DIR}/run_aiguide_python.sh"
