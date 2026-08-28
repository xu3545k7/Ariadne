#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# ============================================================================
# test_all_auts.sh — 啟動器測試：逐一測試每個 AUT 15分鐘 + 覆蓋率蒐集
#
# 流程：
#   for each AUT:
#     1. docker compose down (clean)
#     2. docker compose up -d
#     3. wait health check
#     4. run agent 15 min
#     5. collect coverage
#     6. docker compose down
#     7. report result
# ============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PYTHON_BIN="${PYTHON_BIN:-${PROJECT_ROOT}/.venv/bin/python}"
LOGDIR="${SCRIPT_DIR}/test_all_auts_logs"
SUMMARY="${LOGDIR}/summary.txt"
TIMESTAMP=$(date +%Y%m%d_%H%M%S)

mkdir -p "$LOGDIR"

# Source API keys
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true

log() { echo "[$(date '+%H:%M:%S')] $*" | tee -a "$SUMMARY"; }

# ---- AUT definitions ----
# Format: name|port|compose_file|health_url|container_name|image|coverage_port_override|health_timeout
AUTS=(
  "timeoff|3001|docker/timeoff_management_with_coverage_3001.yml|http://localhost:3001/login/|docker-timeoff_management_with_coverage_3001-1|ntutselab/timeoff_management_with_coverage||120"
  "nodebb|4567|docker/nodebb_with_coverage_4567.yml|http://localhost:4567|docker-nodebb_with_coverage_4567-1|nodebb-with-coverage-fixed||300"
  "petclinic|8080|docker/petclinic_with_coverage_8080.yml|http://localhost:8080|docker-petclinic_with_coverage_8080-1|petclinic-with-coverage|8081|120"
  "keystonejs|3002|docker/keystonejs_with_coverage_3002.yml|http://localhost:3002|docker-keystonejs_with_coverage_3002-1|ntutselab/keystonejs_with_coverage||120"
  "faveo|3003|docker/faveo_helpdesk_with_coverage_3003.yml|http://localhost:3003|docker-faveo_helpdesk_with_coverage_3003-1|ntutselab/faveo_helpdesk_with_coverage||120"
  "mern|3004|docker/mern_forum_app_3004.yml|http://localhost:3004|docker-mern_forum_app_3004-1|ntutselab/mern_forum_app|3005|120"
  "phpmyadmin|3100|docker/phpmyadmin_3100.yml|http://localhost:3100|docker-phpmyadmin_3100-1|phpmyadmin-with-coverage|3101|120"
)

# Test parameters
TEST_TIMEOUT_MIN=15
TEST_MAX_STEPS=500

PASS_COUNT=0
FAIL_COUNT=0
declare -A RESULTS

stop_all_compose() {
  log "Stopping all Docker compose stacks..."
  for entry in "${AUTS[@]}"; do
    IFS='|' read -r _name _port compose _rest <<< "$entry"
    docker compose -f "${SCRIPT_DIR}/${compose}" down -v 2>/dev/null || true
  done
}

test_one_aut() {
  local entry="$1"
  IFS='|' read -r name port compose health_url container image coverage_port health_timeout <<< "$entry"

  local aut_log="${LOGDIR}/${name}_${TIMESTAMP}.log"
  local compose_path="${SCRIPT_DIR}/${compose}"

  log "════════════════════════════════════════════════════════"
  log "  TESTING: ${name} (port=${port})"
  log "════════════════════════════════════════════════════════"

  # ---- 1. Stop everything, start fresh ----
  log "[${name}] Stopping all containers..."
  stop_all_compose >> "$aut_log" 2>&1

  # Clean output
  rm -rf "${SCRIPT_DIR}/output" 2>/dev/null || true
  mkdir -p "${SCRIPT_DIR}/output/screenshots"

  # ---- 2. Docker compose up ----
  log "[${name}] Starting via docker compose..."
  if ! docker compose -f "$compose_path" up -d >> "$aut_log" 2>&1; then
    log "[${name}] ✗ FAILED: docker compose up failed"
    RESULTS["$name"]="FAIL (compose up)"
    ((FAIL_COUNT++))
    return 1
  fi

  # ---- 3. Health check ----
  log "[${name}] Waiting for health check (timeout=${health_timeout}s)..."
  local ready=0
  for i in $(seq 1 "$health_timeout"); do
    if curl -sf -o /dev/null "$health_url"; then
      log "[${name}] Ready after ${i}s"
      ready=1
      break
    fi
    sleep 1
  done
  if [[ $ready -eq 0 ]]; then
    log "[${name}] ✗ FAILED: health check timeout after ${health_timeout}s"
    docker compose -f "$compose_path" logs >> "$aut_log" 2>&1
    RESULTS["$name"]="FAIL (health timeout)"
    ((FAIL_COUNT++))
    return 1
  fi

  # ---- 4. Detect coverage endpoint ----
  local istanbul_url=""
  if [[ -n "$coverage_port" ]]; then
    istanbul_url="http://localhost:${coverage_port}"
    log "[${name}] Coverage endpoint (pre-configured): ${istanbul_url}"
  elif curl -sf -o /dev/null "http://localhost:${port}/coverage/object"; then
    istanbul_url="http://localhost:${port}"
    log "[${name}] Istanbul coverage endpoint: OK"
  else
    log "[${name}] No coverage endpoint detected (blackbox only)"
  fi

  # ---- 5. Run agent for 15 minutes ----
  log "[${name}] Starting agent (${TEST_TIMEOUT_MIN}min, ${TEST_MAX_STEPS} steps)..."

  local timeout_sec=$((TEST_TIMEOUT_MIN * 60))

  (
    cd "${SCRIPT_DIR}"
    export AUT_NAME="${name}"
    export AUT_PORT="${port}"
    export AUT_HOST="localhost"
    export AUT_ROOT_URL="http://localhost:${port}/"
    export CONTAINER_NAME="${container}"
    export AUT_IMAGE="${image}"

    export HEADED_MODE=1
    export PLAYWRIGHT_SLOW_MO=500
    export SCREENSHOT_DIR="output/screenshots"
    export BLACKBOX_COVERAGE_OUTPUT="${SCRIPT_DIR}/output/coverage.json"
    export ISTANBUL_COVERAGE_URL="${istanbul_url}"
    export ISTANBUL_RESET_ON_START=1
    export MAX_AGENT_STEPS="${TEST_MAX_STEPS}"

    # All features ON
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
    export ABLATION_PROFILE="test"

    # LLM
    export LLM_CLASSIFY=1
    export LLM_FILL=1
    export LLM_PROVIDER=openai
    export LLM_MODEL=gpt-4o-mini
    export OPENAI_API_KEY="${OPENAI_API_KEY_gpt_4o_mini:-}"

    export TIMEOUT_MIN="${TEST_TIMEOUT_MIN}"
    export MAX_STEPS="${TEST_MAX_STEPS}"

    exec "${PYTHON_BIN}" main.py
  ) >> "$aut_log" 2>&1 &
  local agent_pid=$!

  log "[${name}] Agent PID: ${agent_pid}"

  # Watchdog
  (
    sleep "${timeout_sec}"
    if kill -0 "${agent_pid}" 2>/dev/null; then
      log "[${name}] Watchdog: timeout ${TEST_TIMEOUT_MIN}min — killing agent"
      kill "${agent_pid}" 2>/dev/null || true
      sleep 10
      kill -9 "${agent_pid}" 2>/dev/null || true
    fi
  ) &
  local watchdog_pid=$!

  # Wait for agent
  wait "${agent_pid}" 2>/dev/null || true
  local agent_exit=$?
  kill "$watchdog_pid" 2>/dev/null || true

  log "[${name}] Agent exited with code: ${agent_exit}"

  # ---- 6. Check coverage ----
  local coverage_ok=0
  if [[ -f "${SCRIPT_DIR}/output/coverage.json" ]]; then
    local cov_info
    cov_info=$("${PYTHON_BIN}" -c "
import json, sys
try:
    data = json.load(open('${SCRIPT_DIR}/output/coverage.json'))
    summary = data.get('summary', {})
    line_pct = summary.get('line_coverage_rate', 0)
    branch_pct = summary.get('branch_coverage_rate', 0)
    pages = summary.get('total_explored_pages', 0)
    steps = data.get('steps', 0)
    # Fallback: older format
    if not line_pct:
        istanbul = data.get('istanbul_coverage', {})
        line_pct = istanbul.get('line_coverage_percent', 0)
        branch_pct = istanbul.get('branch_coverage_percent', 0)
    if not steps:
        steps = data.get('total_actions', data.get('actions_performed', 0))
    print(f'steps={steps} pages={pages} line={line_pct}% branch={branch_pct}%')
    if (line_pct and float(line_pct) > 0) or (pages and int(pages) > 0) or (steps and int(steps) > 0):
        sys.exit(0)
    else:
        sys.exit(1)
except Exception as e:
    print(f'Error: {e}')
    sys.exit(1)
" 2>&1)
    if [[ $? -eq 0 ]]; then
      coverage_ok=1
      log "[${name}] ✓ Coverage collected: ${cov_info}"
    else
      log "[${name}] ✗ Coverage data invalid: ${cov_info}"
    fi
    # Copy coverage file
    cp "${SCRIPT_DIR}/output/coverage.json" "${LOGDIR}/${name}_coverage.json" 2>/dev/null
  else
    log "[${name}] ✗ No coverage.json produced"
  fi

  # ---- 7. Verdict ----
  if [[ $coverage_ok -eq 1 ]]; then
    log "[${name}] ✓ PASS"
    RESULTS["$name"]="PASS"
    ((PASS_COUNT++))
  else
    log "[${name}] ✗ FAIL (no valid coverage)"
    RESULTS["$name"]="FAIL (no coverage)"
    ((FAIL_COUNT++))
  fi

  # Cleanup: stop containers
  docker compose -f "$compose_path" down -v >> "$aut_log" 2>&1 || true

  log "[${name}] Log: ${aut_log}"
  log ""
}

# ============================================================================
# Main
# ============================================================================
log "╔══════════════════════════════════════════════════════════╗"
log "║  test_all_auts.sh — Testing all 7 AUTs (${TEST_TIMEOUT_MIN}min each)    ║"
log "║  Started: $(date)                      ║"
log "╚══════════════════════════════════════════════════════════╝"
log ""

# If user specified specific AUTs, test only those
if [[ $# -gt 0 ]]; then
  for target in "$@"; do
    found=0
    for entry in "${AUTS[@]}"; do
      IFS='|' read -r name _rest <<< "$entry"
      if [[ "$name" == "$target" ]]; then
        test_one_aut "$entry"
        found=1
        break
      fi
    done
    if [[ $found -eq 0 ]]; then
      log "ERROR: Unknown AUT '$target'"
      ((FAIL_COUNT++))
    fi
  done
else
  for entry in "${AUTS[@]}"; do
    test_one_aut "$entry"
  done
fi

# ============================================================================
# Final Summary
# ============================================================================
log ""
log "╔══════════════════════════════════════════════════════════╗"
log "║  FINAL SUMMARY                                          ║"
log "╚══════════════════════════════════════════════════════════╝"
for entry in "${AUTS[@]}"; do
  IFS='|' read -r name _rest <<< "$entry"
  if [[ -n "${RESULTS[$name]+x}" ]]; then
    log "  ${name}: ${RESULTS[$name]}"
  fi
done
log ""
log "  PASS: ${PASS_COUNT}  FAIL: ${FAIL_COUNT}"
log "  Finished: $(date)"
log ""
if [[ $FAIL_COUNT -eq 0 ]]; then
  log "  ✓ ALL TESTS PASSED"
else
  log "  ✗ SOME TESTS FAILED"
fi
