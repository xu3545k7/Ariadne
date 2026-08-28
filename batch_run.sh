#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Do NOT use set -e: one AUT failure must not abort the batch
cd ${PROJECT_ROOT}
echo "═══════════════════════════════════════════════════"
echo "  Batch Run: 2 AUTs — Profile: custom"
echo "═══════════════════════════════════════════════════"

echo ""
echo "━━━ [1/2] Starting: timeoff ━━━"
echo ""
export ABLATION_PROFILE='custom'
export AUT_HOST='localhost'
export AUT_IMAGE='ntutselab/timeoff_management_with_coverage'
export AUT_NAME='timeoff'
export AUT_PORT='3001'
export CAUSAL_RECOVERY_MODE='1'
export CONTAINER_NAME='docker-timeoff_management_with_coverage_3001-1'
export DEEP_AUDIT_SECONDS='1800'
export EARLY_TERMINATION_STALL_STEPS='500'
export ENABLE_CONTROL_TESTING='1'
export ENABLE_COT_MUTATIONS='1'
export ENABLE_COVERAGE_STALL='1'
export ENABLE_COV_VISIBLE='1'
export ENABLE_DEEP_AUDIT='0'
export ENABLE_DEEP_AUDIT_V2='1'
export ENABLE_DELETE_COMMANDER='1'
export ENABLE_EARLY_DEEP_AUDIT='1'
export ENABLE_ERROR_CORRECTION='1'
export ENABLE_ERROR_SCAN='1'
export ENABLE_GRAPH_MEMORY='1'
export ENABLE_INPUT_AWARENESS='1'
export ENABLE_INTERACTION_TREE='1'
export ENABLE_ISP='1'
export ENABLE_KNOWLEDGE_PERSISTENCE='0'
export ENABLE_LLM_DIAGNOSTIC='1'
export ENABLE_MULTI_SECTION='1'
export ENABLE_PLANTREE='1'
export ENABLE_SCOPED_DIFF='1'
export ENABLE_SEED_URLS='0'
export ENABLE_VAULT_CREDENTIALS='1'
export HEADED_MODE='1'
export LLM_CLASSIFY='1'
export LLM_FILL='1'
export LLM_MODEL='gpt-4o-mini'
export LLM_PROVIDER='openai'
export MAX_AGENT_STEPS='99999'
export MAX_STEPS='99999'
export OPENAI_API_KEY='[REDACTED]'
export OPENAI_API_KEY_gpt_4o_mini='[REDACTED]'
export OPENAI_API_KEY_gpt_5_mini='[REDACTED]'
export PHASE_SWITCH_STALL_STEPS='25'
export PLAYWRIGHT_HEADLESS='0'
export PLAYWRIGHT_SLOW_MO='300'
export PYTHON_BIN="${PROJECT_ROOT}/.venv/bin/python"
export TIMEOUT_MIN='180'
export TWO_PHASE='1'
export OPENAI_API_KEY='[REDACTED]'

echo "[Batch] docker-compose up: timeoff"
docker compose -f ${PROJECT_ROOT}/docker/timeoff_management_with_coverage_3001.yml up -d
echo "[Batch] Waiting for timeoff health check..."
for _i in $(seq 1 300); do
  curl -sf -o /dev/null http://localhost:3001/login/ && echo '[Batch] timeoff ready' && break
  sleep 1
done

echo "[Batch] Running agent on timeoff..."
bash run_aiguide_python.sh || echo '[Batch] WARNING: timeoff exited with error (continuing batch)'
echo "[Batch] docker-compose down: timeoff"
docker compose -f ${PROJECT_ROOT}/docker/timeoff_management_with_coverage_3001.yml down

echo "━━━ [1/2] Completed: timeoff ━━━"

echo ""
echo "━━━ [2/2] Starting: nodebb ━━━"
echo ""
export ABLATION_PROFILE='custom'
export AUT_HOST='localhost'
export AUT_IMAGE='nodebb-with-coverage-fixed'
export AUT_NAME='nodebb'
export AUT_PORT='4567'
export CAUSAL_RECOVERY_MODE='1'
export CONTAINER_NAME='docker-nodebb_with_coverage_4567-1'
export DEEP_AUDIT_SECONDS='1800'
export EARLY_TERMINATION_STALL_STEPS='500'
export ENABLE_CONTROL_TESTING='1'
export ENABLE_COT_MUTATIONS='1'
export ENABLE_COVERAGE_STALL='1'
export ENABLE_COV_VISIBLE='1'
export ENABLE_DEEP_AUDIT='0'
export ENABLE_DEEP_AUDIT_V2='1'
export ENABLE_DELETE_COMMANDER='1'
export ENABLE_EARLY_DEEP_AUDIT='1'
export ENABLE_ERROR_CORRECTION='1'
export ENABLE_ERROR_SCAN='1'
export ENABLE_GRAPH_MEMORY='1'
export ENABLE_INPUT_AWARENESS='1'
export ENABLE_INTERACTION_TREE='1'
export ENABLE_ISP='1'
export ENABLE_KNOWLEDGE_PERSISTENCE='0'
export ENABLE_LLM_DIAGNOSTIC='1'
export ENABLE_MULTI_SECTION='1'
export ENABLE_PLANTREE='1'
export ENABLE_SCOPED_DIFF='1'
export ENABLE_SEED_URLS='0'
export ENABLE_VAULT_CREDENTIALS='1'
export HEADED_MODE='1'
export LLM_CLASSIFY='1'
export LLM_FILL='1'
export LLM_MODEL='gpt-4o-mini'
export LLM_PROVIDER='openai'
export MAX_AGENT_STEPS='99999'
export MAX_STEPS='99999'
export OPENAI_API_KEY='[REDACTED]'
export OPENAI_API_KEY_gpt_4o_mini='[REDACTED]'
export OPENAI_API_KEY_gpt_5_mini='[REDACTED]'
export PHASE_SWITCH_STALL_STEPS='25'
export PLAYWRIGHT_HEADLESS='0'
export PLAYWRIGHT_SLOW_MO='300'
export PYTHON_BIN="${PROJECT_ROOT}/.venv/bin/python"
export TIMEOUT_MIN='180'
export TWO_PHASE='1'
export OPENAI_API_KEY='[REDACTED]'

echo "[Batch] docker-compose up: nodebb"
docker compose -f ${PROJECT_ROOT}/docker/nodebb_with_coverage_4567.yml up -d
echo "[Batch] Waiting for nodebb health check..."
for _i in $(seq 1 300); do
  curl -sf -o /dev/null http://localhost:4567 && echo '[Batch] nodebb ready' && break
  sleep 1
done

echo "[Batch] Running agent on nodebb..."
bash run_aiguide_python.sh || echo '[Batch] WARNING: nodebb exited with error (continuing batch)'
echo "[Batch] docker-compose down: nodebb"
docker compose -f ${PROJECT_ROOT}/docker/nodebb_with_coverage_4567.yml down

echo "━━━ [2/2] Completed: nodebb ━━━"

echo "═══════════════════════════════════════════════════"
echo "  Batch Complete: 2 AUTs finished"
echo "═══════════════════════════════════════════════════"
