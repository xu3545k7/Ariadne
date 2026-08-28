#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Quick headed-mode launch for Faveo testing (30 steps max)
set -euo pipefail

cd "$(dirname "$0")"
source ${PROJECT_ROOT}/key.sh

export AUT_NAME=faveo
export AUT_PORT=3003
export AUT_HOST=localhost
export AUT_ROOT_URL="http://localhost:3003/"
export CONTAINER_NAME="docker-faveo_helpdesk_with_coverage_3003-1"
export MAX_AGENT_STEPS="${1:-30}"
export MAX_STEPS="${MAX_AGENT_STEPS}"
export TIMEOUT_MIN=10

# --- Visible browser ---
export HEADED_MODE=1
export PLAYWRIGHT_HEADLESS=0
export PLAYWRIGHT_SLOW_MO=300

# --- Coverage ---
export ISTANBUL_COVERAGE_URL="http://localhost:3006"
export ISTANBUL_RESET_ON_START=1
export BLACKBOX_COVERAGE_OUTPUT="$(pwd)/output/coverage.json"

# --- Features ---
export ENABLE_ISP=1
export ENABLE_GRAPH_MEMORY=1
export ENABLE_ERROR_CORRECTION=1
export ENABLE_COVERAGE_STALL=1
export ENABLE_INPUT_AWARENESS=1
export ENABLE_MULTI_SECTION=1
export ENABLE_CONTROL_TESTING=1
export ENABLE_PLANTREE=1
export CAUSAL_RECOVERY_MODE=1
export ENABLE_KNOWLEDGE_PERSISTENCE=1
export ENABLE_LLM_DIAGNOSTIC=1
export ENABLE_SCOPED_DIFF=1
export ENABLE_ERROR_SCAN=1
export TWO_PHASE=1
export PHASE_SWITCH_STALL_STEPS=25
export EARLY_TERMINATION_STALL_STEPS=500
export ENABLE_INTERACTION_TREE=1
export ENABLE_COT_MUTATIONS=1
export ENABLE_DELETE_COMMANDER=1
export ENABLE_DEEP_AUDIT=0
export DEEP_AUDIT_SECONDS=1800
export ENABLE_SEED_URLS=1
export ENABLE_VAULT_CREDENTIALS=1
export ENABLE_COV_VISIBLE=1

# --- LLM ---
export LLM_CLASSIFY=1
export LLM_FILL=1
export LLM_PROVIDER=openai
export LLM_MODEL=gpt-4o-mini

echo "[launch] CWD=$(pwd)"
echo "[launch] Starting headed Faveo agent (max_steps=${MAX_AGENT_STEPS})..."
headed_run_dir="results/headed_faveo_$(date +%Y%m%d_%H%M%S)"
mkdir -p "${headed_run_dir}/logs"
exec ${PROJECT_ROOT}/.venv/bin/python main.py 2>&1 | tee "${headed_run_dir}/logs/run_python.log"
