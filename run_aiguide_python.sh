#!/bin/bash
# ============================================================================
# run_aiguide_python.sh — 純 Python Agent 對 TimeOff 的獨立執行腳本
#
# 執行序列:
#   1. 啟動 / 確認 Docker (TimeOff with Istanbul coverage)
#   2. 執行 clear.sh 清除舊狀態
#   3. 以 watchdog 限時執行 aiguide_python/main.py
#   4. 收集 coverage 與 log
#   5. 執行 clear.sh 清除 Docker + 殘留程序
# ============================================================================
set -euo pipefail
# Do not enable shell xtrace here: it expands inherited API keys into run logs.
# Structured log messages below retain the launcher diagnostics we need.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
py_dir="${script_dir}"
timestamp=$(date +%Y%m%d_%H%M%S)

# ---- 可調參數 ----
TIMEOUT_MIN="${TIMEOUT_MIN:-60}"
AUT_NAME="${AUT_NAME:-timeoff}"
AUT_PORT="${AUT_PORT:-3001}"
AUT_HOST="${AUT_HOST:-localhost}"
AUT_ROOT_URL="${AUT_ROOT_URL:-http://${AUT_HOST}:${AUT_PORT}/}"
AUT_IMAGE="${AUT_IMAGE:-ntutselab/timeoff_management_with_coverage}"
CONTAINER_NAME="${CONTAINER_NAME:-timeoff_${AUT_PORT}}"
AUT_COMPOSE_FILE="${AUT_COMPOSE_FILE:-}"
AUT_COMPOSE_PROJECT_NAME="${AUT_COMPOSE_PROJECT_NAME:-}"
AUT_BUILD_ON_START="${AUT_BUILD_ON_START:-0}"
AUT_HEALTHCHECK_URL="${AUT_HEALTHCHECK_URL:-}"
AUT_STARTUP_TIMEOUT_SEC="${AUT_STARTUP_TIMEOUT_SEC:-120}"
SKIP_AUT_STARTUP="${SKIP_AUT_STARTUP:-0}"
AUTO_DOCKER_CACHE_PRUNE_ON_AUT_SWITCH="${AUTO_DOCKER_CACHE_PRUNE_ON_AUT_SWITCH:-1}"
FORCE_DOCKER_CACHE_PRUNE="${FORCE_DOCKER_CACHE_PRUNE:-0}"
DOCKER_AUT_SWITCH_STATE_FILE="${DOCKER_AUT_SWITCH_STATE_FILE:-${script_dir}/.last_started_aut}"
DEMO_USER="${AUT_DEMO_USERNAME:-}"
DEMO_PASS="${AUT_DEMO_PASSWORD:-}"
# Interpreter resolution: explicit PYTHON_BIN → AIGUIDE_PYTHON → project .venv
# → this machine's conda env → whatever python3 is on PATH.  Must point at an
# interpreter with playwright installed; ./setup_env.sh guarantees one.
if [ -z "${PYTHON_BIN:-}" ]; then
  if [ -n "${AIGUIDE_PYTHON:-}" ] && [ -x "${AIGUIDE_PYTHON}" ]; then
    PYTHON_BIN="${AIGUIDE_PYTHON}"
  elif [ -x "${script_dir}/.venv/bin/python" ]; then
    PYTHON_BIN="${script_dir}/.venv/bin/python"
  else
    PYTHON_BIN="$(command -v python3 || echo python3)"
  fi
fi
MAX_STEPS="${MAX_STEPS:-1000}"

if [ -z "${AUT_HEALTHCHECK_URL}" ]; then
  AUT_HEALTHCHECK_URL="${AUT_ROOT_URL}login/"
fi

# ---- Memory limits (protect host from agent/browser OOM) ----
# CONTAINER_MEMORY: memory for the AUT container (docker run -m). Example: 6g, 4096m
CONTAINER_MEMORY="${CONTAINER_MEMORY:-6g}"
# AGENT_MAX_VIRT_MB: maximum virtual memory (approx) for the Python agent and its children (MB)
AGENT_MAX_VIRT_MB="${AGENT_MAX_VIRT_MB:-6144}"
# Whether to enforce RLIMIT_AS for the agent (0/1). Default: disabled (0).
AGENT_ENFORCE_RLIMIT_AS="${AGENT_ENFORCE_RLIMIT_AS:-0}"

# ---- 消融實驗開關 (1=ON, 0=OFF; 預設全開) ----
ENABLE_ISP="${ENABLE_ISP:-1}"
# Graph generation can use a lot of memory; default to disabled to improve reliability
ENABLE_GRAPH_MEMORY="${ENABLE_GRAPH_MEMORY:-0}"
ENABLE_ERROR_CORRECTION="${ENABLE_ERROR_CORRECTION:-1}"
ENABLE_COVERAGE_STALL="${ENABLE_COVERAGE_STALL:-1}"
ENABLE_INPUT_AWARENESS="${ENABLE_INPUT_AWARENESS:-1}"
ENABLE_MULTI_SECTION="${ENABLE_MULTI_SECTION:-1}"
ENABLE_CONTROL_TESTING="${ENABLE_CONTROL_TESTING:-1}"
ENABLE_PLANTREE="${ENABLE_PLANTREE:-1}"
CAUSAL_RECOVERY_MODE="${CAUSAL_RECOVERY_MODE:-1}"

# ---- Knowledge Persistence (Layer 5) ----
ENABLE_KNOWLEDGE_PERSISTENCE="${ENABLE_KNOWLEDGE_PERSISTENCE:-0}"

# ---- LLM diagnostic + scoped diff + error scan ----
ENABLE_LLM_DIAGNOSTIC="${ENABLE_LLM_DIAGNOSTIC:-1}"
ENABLE_SCOPED_DIFF="${ENABLE_SCOPED_DIFF:-1}"
ENABLE_ERROR_SCAN="${ENABLE_ERROR_SCAN:-1}"
TWO_PHASE="${TWO_PHASE:-0}"
PHASE_SWITCH_STALL_STEPS="${PHASE_SWITCH_STALL_STEPS:-25}"
EARLY_TERMINATION_STALL_STEPS="${EARLY_TERMINATION_STALL_STEPS:-50}"

# ---- InteractionTree + CoT + Delete Commander ----
ENABLE_INTERACTION_TREE="${ENABLE_INTERACTION_TREE:-1}"
ENABLE_COT_MUTATIONS="${ENABLE_COT_MUTATIONS:-1}"
ENABLE_DELETE_COMMANDER="${ENABLE_DELETE_COMMANDER:-1}"

# ---- DeepAudit (post-stall ISP branch blasting) ----
ENABLE_DEEP_AUDIT="${ENABLE_DEEP_AUDIT:-0}"
DEEP_AUDIT_SECONDS="${DEEP_AUDIT_SECONDS:-1800}"

# ---- Ablation profile tag (for results dir naming) ----
ABLATION_PROFILE="${ABLATION_PROFILE:-}"
STRATEGY_NAME="${STRATEGY_NAME:-${ABLATION_PROFILE:-}}"

# ---- LLM 表單填寫 (預設關閉) ----
LLM_CLASSIFY="${LLM_CLASSIFY:-0}"
LLM_FILL="${LLM_FILL:-0}"
LLM_PROVIDER="${LLM_PROVIDER:-openai}"
LLM_MODEL="${LLM_MODEL:-}"
OPENAI_API_KEY="${OPENAI_API_KEY:-}"
GEMINI_API_KEY="${GEMINI_API_KEY:-}"
PARALLEL_SAFE="${PARALLEL_SAFE:-0}"
RUN_TAG="${RUN_TAG:-${timestamp}_${AUT_NAME}_$$}"

# Gadael comparisons use one minimal authenticated account when explicitly
# enabled. Keep these in process environment only; never include values in logs.
if [[ "${AUT_NAME}" == "gadael" && "${ENABLE_AUTH_BOOTSTRAP:-0}" == "1" ]]; then
  export AUTH_BOOTSTRAP_USERNAME="${AUTH_BOOTSTRAP_USERNAME:-vector@selab.com}"
  export AUTH_BOOTSTRAP_PASSWORD="${AUTH_BOOTSTRAP_PASSWORD:-selab1623}"
fi

DEFAULT_OUTPUT_DIR="${py_dir}/output"
if [[ "${PARALLEL_SAFE}" == "1" ]]; then
  DEFAULT_OUTPUT_DIR="${py_dir}/output_runs/${RUN_TAG}"
fi
OUTPUT_DIR="${OUTPUT_DIR:-${DEFAULT_OUTPUT_DIR}}"
OUTPUT_DIR="$(mkdir -p "${OUTPUT_DIR}" && cd "${OUTPUT_DIR}" && pwd)"
SCREENSHOT_OUTPUT_DIR="${OUTPUT_DIR}/screenshots"
STAGING_LOG_DIR="${py_dir}/tmp_run_logs/${RUN_TAG}"
mkdir -p "${STAGING_LOG_DIR}"

run_day="$(date +%Y%m%d)"
strategy_slug=""
if [[ -n "${STRATEGY_NAME}" ]]; then
  strategy_slug="$(printf '%s' "${STRATEGY_NAME}" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9_.-]+/-/g; s/^-+|-+$//g')"
fi
if [[ -n "${strategy_slug}" ]]; then
  run_results_basename="$(date +%Y%m%d_%H%M)_${AUT_NAME}_${strategy_slug}"
else
  run_results_basename="$(date +%Y%m%d_%H%M)_${AUT_NAME}"
fi
run_results_dir="${script_dir}/results/${run_day}/${AUT_NAME}/${run_results_basename}"
run_logs_dir="${run_results_dir}/logs"
mkdir -p "${run_logs_dir}"
results_logs_dir="${run_results_dir}"
logfile="${STAGING_LOG_DIR}/run_python.log"
memlog="${STAGING_LOG_DIR}/memory_samples.log"

log() { echo "[$(date '+%H:%M:%S')] $*" | tee -a "$logfile"; }

_docker_compose_aut() {
  if [ -n "${AUT_COMPOSE_PROJECT_NAME:-}" ]; then
    COMPOSE_PROJECT_NAME="${AUT_COMPOSE_PROJECT_NAME}" docker compose -f "${AUT_COMPOSE_FILE}" "$@"
  else
    docker compose -f "${AUT_COMPOSE_FILE}" "$@"
  fi
}

_docker_compose_force_down() {
  if [ -z "${AUT_COMPOSE_FILE:-}" ]; then
    return 0
  fi
  # Some candidate AUTs pin explicit container_name values for both app and DB.
  # Tear down both the requested project and the plain compose-file variant so
  # stale fixed-name containers never poison the next run.
  _docker_compose_aut down -v --remove-orphans >/dev/null 2>&1 || true
  docker compose -f "${AUT_COMPOSE_FILE}" down -v --remove-orphans >/dev/null 2>&1 || true
}

_remember_last_started_aut() {
  printf '%s\n' "${AUT_NAME}" > "${DOCKER_AUT_SWITCH_STATE_FILE}" 2>/dev/null || true
}

_maybe_prune_docker_cache_for_aut_switch() {
  local previous_aut=""
  local should_prune=0

  if [ -f "${DOCKER_AUT_SWITCH_STATE_FILE}" ]; then
    previous_aut="$(tr -d '\r\n' < "${DOCKER_AUT_SWITCH_STATE_FILE}" 2>/dev/null || true)"
  fi

  if [ "${FORCE_DOCKER_CACHE_PRUNE}" = "1" ]; then
    should_prune=1
    log "Forcing Docker cache prune before AUT startup (${previous_aut:-none} -> ${AUT_NAME})"
  elif [ "${AUTO_DOCKER_CACHE_PRUNE_ON_AUT_SWITCH}" = "1" ] && [ -n "${previous_aut}" ] && [ "${previous_aut}" != "${AUT_NAME}" ]; then
    should_prune=1
    log "Detected AUT switch (${previous_aut} -> ${AUT_NAME}); pruning Docker cache before startup"
  fi

  if [ "${should_prune}" = "1" ]; then
    docker builder prune -af >> "$logfile" 2>&1 || true
    docker image prune -f >> "$logfile" 2>&1 || true
  elif [ "${AUTO_DOCKER_CACHE_PRUNE_ON_AUT_SWITCH}" != "1" ]; then
    log "Docker cache prune on AUT switch disabled; tracking AUT=${AUT_NAME}"
  elif [ -z "${previous_aut}" ]; then
    log "Tracking first AUT startup for Docker cache handoff: ${AUT_NAME}"
  else
    log "Docker cache prune skipped; AUT unchanged (${AUT_NAME})"
  fi

  _remember_last_started_aut
}

sync_logs_to_results() {
  if [ -z "${results_logs_dir:-}" ] || [ ! -d "${results_logs_dir}" ]; then
    return 0
  fi
  local target_logs_dir="${results_logs_dir}/logs"
  mkdir -p "${target_logs_dir}"
  cp "${logfile}" "${target_logs_dir}/run_python.log" 2>/dev/null || true
  if [ -f "${memlog}" ]; then
    cp "${memlog}" "${target_logs_dir}/memory_samples.log" 2>/dev/null || true
  fi
}

# Clear any leftover watchdog markers from previous runs
rm -f "${script_dir}"/.agent_killed_by_watchdog.* 2>/dev/null || true

# ============================================================================
# Step 1: Docker — 啟動 TimeOff (with Istanbul coverage)
# ============================================================================
log "=== Step 1: Docker ==="
if [ "${SKIP_AUT_STARTUP}" != "1" ] || [ "${FORCE_DOCKER_CACHE_PRUNE}" = "1" ]; then
  _maybe_prune_docker_cache_for_aut_switch
else
  log "Skipping Docker cache prune because AUT startup is reused (SKIP_AUT_STARTUP=1)"
  _remember_last_started_aut
fi
if [ "${SKIP_AUT_STARTUP}" = "1" ]; then
  log "Skipping AUT startup; reusing running service at ${AUT_HEALTHCHECK_URL}"
  for i in $(seq 1 "${AUT_STARTUP_TIMEOUT_SEC}"); do
    if curl -sf -o /dev/null "${AUT_HEALTHCHECK_URL}"; then
      log "Existing AUT ready after ${i}s"
      break
    fi
    sleep 1
  done
  if ! curl -sf -o /dev/null "${AUT_HEALTHCHECK_URL}"; then
    log "ERROR: Reused AUT not responding after ${AUT_STARTUP_TIMEOUT_SEC}s"
    exit 1
  fi
elif [ -n "${AUT_COMPOSE_FILE}" ]; then
  log "Cleaning compose AUT state via ${AUT_COMPOSE_FILE} before startup"
  _docker_compose_force_down
  if docker ps -a --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
    log "Removing existing app container '${CONTAINER_NAME}' before compose startup"
    docker rm -f "${CONTAINER_NAME}" >> "$logfile" 2>&1 || true
  fi
  compose_up_args=(up -d)
  if [ "${AUT_BUILD_ON_START}" = "1" ]; then
    compose_up_args=(up -d --build)
  fi
  log "Ensuring compose AUT is up via ${AUT_COMPOSE_FILE} project=${AUT_COMPOSE_PROJECT_NAME:-default} (${compose_up_args[*]})"
  _docker_compose_aut "${compose_up_args[@]}" >> "$logfile" 2>&1
  log "Waiting for compose AUT to be ready at ${AUT_HEALTHCHECK_URL} (timeout=${AUT_STARTUP_TIMEOUT_SEC}s)..."
  for i in $(seq 1 "${AUT_STARTUP_TIMEOUT_SEC}"); do
    if curl -sf -o /dev/null "${AUT_HEALTHCHECK_URL}"; then
      log "Compose AUT ready after ${i}s"
      break
    fi
    sleep 1
  done
  if ! curl -sf -o /dev/null "${AUT_HEALTHCHECK_URL}"; then
    log "ERROR: Compose AUT not responding after ${AUT_STARTUP_TIMEOUT_SEC}s"
    _docker_compose_aut logs --tail 200 >> "$logfile" 2>&1 || true
    exit 1
  fi
elif docker ps --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
  log "Container '${CONTAINER_NAME}' already running"
else
  # Remove dead container if exists
  docker rm -f "${CONTAINER_NAME}" 2>/dev/null || true
  log "Starting ${CONTAINER_NAME} (image=${AUT_IMAGE}, port=${AUT_PORT}, memory=${CONTAINER_MEMORY})"
  # Enforce container memory limit to protect the host from heavy AUT memory usage
  docker run -d --name "${CONTAINER_NAME}" -p "${AUT_PORT}:3000" --memory "${CONTAINER_MEMORY}" --memory-swap "${CONTAINER_MEMORY}" "${AUT_IMAGE}" >> "$logfile" 2>&1
  log "Waiting for container to be ready at ${AUT_HEALTHCHECK_URL} (timeout=${AUT_STARTUP_TIMEOUT_SEC}s)..."
  for i in $(seq 1 "${AUT_STARTUP_TIMEOUT_SEC}"); do
    if curl -sf -o /dev/null "${AUT_HEALTHCHECK_URL}"; then
      log "Container ready after ${i}s"
      break
    fi
    if ! docker ps --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
      log "ERROR: Container exited during startup"
      docker logs --tail 120 "${CONTAINER_NAME}" >> "$logfile" 2>&1 || true
      exit 1
    fi
    sleep 1
  done
  if ! curl -sf -o /dev/null "${AUT_HEALTHCHECK_URL}"; then
    log "ERROR: Container not responding after ${AUT_STARTUP_TIMEOUT_SEC}s"
    docker logs --tail 120 "${CONTAINER_NAME}" >> "$logfile" 2>&1 || true
    exit 1
  fi
fi

# Check coverage endpoint (Istanbul or JaCoCo adapter)
if [ -n "${ISTANBUL_COVERAGE_URL:-}" ]; then
  # Pre-configured coverage URL (e.g., JaCoCo adapter on a different port)
  ISTANBUL_URL="${ISTANBUL_COVERAGE_URL}"
  log "Coverage endpoint (pre-configured): ${ISTANBUL_URL}"
elif [ "${DISABLE_AUTO_COVERAGE_DETECTION:-0}" = "1" ]; then
  log "Istanbul coverage endpoint: skipped (experimental harness disabled)"
  ISTANBUL_URL=""
elif curl -sf -o /dev/null "http://${AUT_HOST}:${AUT_PORT}/coverage/object"; then
  log "Istanbul coverage endpoint: OK"
  ISTANBUL_URL="http://${AUT_HOST}:${AUT_PORT}"
else
  log "Istanbul coverage endpoint: not available (blackbox only)"
  ISTANBUL_URL=""
fi

# ============================================================================
# Step 2: Clear old state
# ============================================================================
log "=== Step 2: Clear old state ==="
rm -rf "${OUTPUT_DIR}"
mkdir -p "${SCREENSHOT_OUTPUT_DIR}"
log "Prepared isolated output dir: ${OUTPUT_DIR}"

# Reset white-box coverage before any pre-seed traffic so each run starts clean
# without wiping useful pre-seed coverage afterward.
if [[ -n "${ISTANBUL_URL}" && "${ISTANBUL_RESET_ON_START:-1}" != "0" ]]; then
  if curl -sf "${ISTANBUL_URL}/coverage/reset" >/dev/null 2>&1; then
    log "Coverage reset via ${ISTANBUL_URL}/coverage/reset"
  else
    log "WARNING: Coverage reset failed at ${ISTANBUL_URL}/coverage/reset"
  fi
fi

# ============================================================================
# Step 2.5: Pre-run container tweaks (rate limit, etc.)
# ============================================================================
# MERN: increase API rate limit from 50 to 500/min (express-rate-limit)
if [[ "$AUT_NAME" == "mern" ]]; then
  _mern_ctn="docker-mern_forum_app_3004-1"
  if docker ps --format '{{.Names}}' | grep -qx "$_mern_ctn"; then
    docker exec "$_mern_ctn" sed -i 's/max: 50/max: 500/g' /usr/src/app/src/index.js 2>/dev/null || true
    docker restart "$_mern_ctn" >/dev/null 2>&1 && sleep 15
    log "MERN: API rate limit increased to 500/min, container restarted"
  fi
fi

# Run content pre-seed script (if available for this AUT)
_preseed_script="${py_dir}/scripts/${AUT_NAME}_preseed.sh"
if [ "${ENABLE_PRESEED:-0}" != "1" ]; then
  log "Content pre-seed skipped (ENABLE_PRESEED=0)"
elif [ -f "$_preseed_script" ]; then
  log "Running content pre-seed: $_preseed_script"
  # Pass coverage/API URL as $1 for AUTs that need it (e.g. MERN → Express API)
  _preseed_url="${ISTANBUL_URL:-}"
  bash "$_preseed_script" ${_preseed_url:+"$_preseed_url"} >> "$logfile" 2>&1 || log "WARNING: Pre-seed script exited with errors (non-fatal)"
  log "Content pre-seed completed"
else
  log "Content pre-seed skipped (no script for ${AUT_NAME})"
fi

if [[ "${ENABLE_AUTH_BOOTSTRAP:-0}" == "1" && "${AUTH_BOOTSTRAP_AFTER_RESET:-0}" == "1" ]]; then
  _bootstrap_script="${AUTH_BOOTSTRAP_SCRIPT:-}"
  if [[ -n "${_bootstrap_script}" && -f "${_bootstrap_script}" ]]; then
    log "Re-running auth bootstrap after reset: ${_bootstrap_script}"
    if bash "${_bootstrap_script}" >> "$logfile" 2>&1; then
      if [[ -n "${AUTH_BOOTSTRAP_STATE_FILE:-}" && -f "${AUTH_BOOTSTRAP_STATE_FILE}" ]]; then
        set -a
        # shellcheck disable=SC1090
        . "${AUTH_BOOTSTRAP_STATE_FILE}"
        set +a
      fi
      log "Post-reset auth bootstrap completed"
    else
      log "WARNING: Post-reset auth bootstrap failed (${_bootstrap_script})"
    fi
  else
    log "WARNING: Post-reset auth bootstrap skipped (missing script)"
  fi
fi

# ============================================================================
# Step 3: Run aiguide_python with watchdog
# ============================================================================
log "=== Step 3: Run Agent (timeout=${TIMEOUT_MIN}min, max_steps=${MAX_STEPS}) ==="
log "AUT: ${AUT_ROOT_URL}  (credential values are never logged)"
log "Run logs directory: ${run_logs_dir}"
log "Staging logs directory: ${STAGING_LOG_DIR}"

log "=== Pre-run env snapshot ==="
env | grep -E '^(TIMEOUT_MIN|AUT_NAME|PYTHON_BIN|MAX_STEPS|ISTANBUL_URL|AUT_COVERAGE_TOOL|AUT_COVERAGE_SCOPE|AUT_COVERAGE_EXPERIMENTAL|AUT_BENCHMARK_COMPARABLE|PLAYWRIGHT_SLOW_MO|HEADED_MODE|LLM_MODEL|AGENT_ENFORCE_RLIMIT_AS|ENABLE_PRE_DEEP_LOGIC|PRE_DEEP_LOGIC_SECONDS|ENABLE_TARGETED_OPPORTUNITY_TRIGGER|TARGETED_OPPORTUNITY_BUDGET_SECONDS|TARGETED_OPPORTUNITY_MIN_SCORE|TARGETED_OPPORTUNITY_MIN_STEP|TARGETED_OPPORTUNITY_MIN_ELAPSED_SECONDS|TARGETED_OPPORTUNITY_TIMED_FALLBACK|TARGETED_OPPORTUNITY_LOCAL_SCOPE|TARGETED_OPPORTUNITY_WORKFLOW_GATE|ENABLE_TARGETED_TASK_FILTER|TARGETED_ALLOW_NAVIGATE_ONLY|TARGETED_REJECT_NAV_TASKS|ENABLE_TARGETED_LIVE_MICRO_PLANNER|ENABLE_TARGETED_MICRO_REPAIR|TARGETED_MICRO_MAX_STEPS|TARGETED_MICRO_REPAIR_ATTEMPTS|ENABLE_ACTION_TYPED_GROUNDING|TARGETED_REJECT_WEAK_GROUNDING|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE|ENABLE_PERIODIC_FAMILY_AUDIT|ENABLE_LLM_FAMILY_AUDIT_REVIEWER|ENABLE_WORKFLOW_COMMITMENT_POLICY|ENABLE_FRONTIER_PRIORITY_POLICY|FRONTIER_PRIORITY_EARLY_SECONDS|FRONTIER_PRIORITY_EARLY_STEPS|FRONTIER_PRIORITY_STALL_STEPS|FRONTIER_PRIORITY_COOLDOWN_STEPS|ENABLE_DEPTH_PROBE_TOOL|DEPTH_PROBE_BUDGET_SECONDS|DEPTH_PROBE_GLOBAL_BUDGET_SECONDS|DEPTH_PROBE_MAX_CALLS|DEPTH_PROBE_MIN_STALL_STEPS|DEPTH_PROBE_MIN_SCORE|DEPTH_PROBE_MIN_GAIN|DEPTH_PROBE_COOLDOWN_STEPS|DEPTH_PROBE_FAILED_COOLDOWN_STEPS|DEPTH_PROBE_GATE_MODE|ENABLE_VERIFIED_PROBE|ENABLE_ADAPTIVE_CANDIDATE_SCORING|ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN|ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN|VERIFIED_PROBE_BUDGET_SECONDS|VERIFIED_PROBE_MICRO_DEEP_SECONDS|VERIFIED_PROBE_MAX_GLOBAL|VERIFIED_PROBE_MAX_PER_FAMILY|VERIFIED_PROBE_MIN_STALL_STEPS|VERIFIED_PROBE_FAILURE_COOLDOWN_STEPS|VERIFIED_PROBE_SUCCESS_COOLDOWN_STEPS|VERIFIED_PROBE_SUCCESS_MIN_SIGNAL|VERIFIED_PROBE_ENABLE_MICRO_DEEP|VERIFIED_PROBE_PROMOTE_TO_DEPTH|VERIFIED_PROBE_ENABLE_SCOUT|VERIFIED_PROBE_SCOUT_MIN_CANDIDATE_SCORE|VERIFIED_PROBE_SCOUT_MIN_SIGNAL|VERIFIED_PROBE_PROMOTE_MIN_GAIN|VERIFIED_PROBE_PATTERN_GAIN_MIN|VERIFIED_PROBE_MIN_USEFUL_GAIN|VERIFIED_PROBE_PROMOTE_DEPTH_SECONDS|ENABLE_AUTH_BOOTSTRAP|SELF_BOOTSTRAP_URLS|ENABLE_STRUCTURED_OBSERVER|STRUCTURED_OBSERVER_MAX_ELEMENTS|ENABLE_GRAPH_PLAN_CONTEXT|ENABLE_SUPERVISOR_TOOL|SUPERVISOR_MIN_STALL_STEPS|SUPERVISOR_MAX_CALLS|SUPERVISOR_MIN_CONFIDENCE|SUPERVISOR_COOLDOWN_STEPS|ENABLE_SUPERVISOR_STRICT_VERDICT|ENABLE_SUPERVISOR_RECOVERY_POLICY|ENABLE_SUPERVISOR_LLM_ESCALATION|ENABLE_SUPERVISOR_RECOVERY_NAVIGATE|ENABLE_SUPERVISOR_NOOP_NAVIGATE|ENABLE_SUPERVISOR_CANDIDATE_QUEUE|SUPERVISOR_CANDIDATE_TTL_STEPS|ENABLE_SUPERVISOR_STRUCTURED_CANDIDATES|SUPERVISOR_STRUCTURED_MAX_CANDIDATES|SUPERVISOR_ESCALATE_REPEAT|SUPERVISOR_RECOVERY_COOLDOWN_STEPS|SUPERVISOR_NAVIGATE_REPEAT|SUPERVISOR_NAVIGATE_STALL)=' >> "$logfile" 2>&1 || true
env | grep -E '^(ENABLE_MEMORY_GUARD|MEMORY_GUARD_TREE_RSS_MB|MEMORY_GUARD_HARD_TREE_RSS_MB|MEMORY_GUARD_MIN_ELAPSED_SECONDS|MEMORY_GUARD_CHECK_EVERY_STEPS|MEMORY_GUARD_REBUILD_COOLDOWN_STEPS|MEMORY_GUARD_MAX_REBUILDS|HISTORY_TRIM_EVERY_STEPS)=' >> "$logfile" 2>&1 || true
env | grep -E '^(BROWSER_HTML_SCOPE|BROWSER_HTML_COMPACT|BROWSER_HTML_MAX_CHARS|SNAPSHOT_VISIBLE_TEXT_MAX_CHARS)=' >> "$logfile" 2>&1 || true
env | grep -E '^(ENABLE_SUPERVISOR_PARENT_CANDIDATES|ENABLE_SUPERVISOR_SIBLING_CANDIDATES|ENABLE_SUPERVISOR_FRONTIER_CANDIDATES|ENABLE_SUPERVISOR_STATE_CANDIDATES|ENABLE_SUPERVISOR_KNOWLEDGE_CANDIDATES|ENABLE_SUPERVISOR_ESCAPE_CANDIDATES|ENABLE_SUPERVISOR_OUTCOME_GUARD|SUPERVISOR_OUTCOME_WINDOW_STEPS|SUPERVISOR_NO_GAIN_COOLDOWN_STEPS|ENABLE_SUPERVISOR_BUDGET_GUARD|SUPERVISOR_BUDGET_WINDOW_STEPS|SUPERVISOR_MAX_ACCEPTS_PER_WINDOW|SUPERVISOR_MAX_FAMILY_ACCEPTS_PER_WINDOW)=' >> "$logfile" 2>&1 || true
env | grep -E '^(ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS|WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS|WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS|WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS|WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS)=' >> "$logfile" 2>&1 || true

timeout_sec=$((TIMEOUT_MIN * 60))
agent_pid=""
agent_exit=0

(
  cd "${py_dir}"
  export AUT_NAME="${AUT_NAME}"
  export AUT_ROOT_URL="${AUT_ROOT_URL}"
  # Prefer headless runs by default to reduce memory usage; allow override via env
  export HEADED_MODE="${HEADED_MODE:-0}"
  export PLAYWRIGHT_SLOW_MO="${PLAYWRIGHT_SLOW_MO:-0}"
  export PLAYWRIGHT_HEADLESS="${PLAYWRIGHT_HEADLESS:-1}"
  export SCREENSHOT_DIR="${SCREENSHOT_OUTPUT_DIR}"
  export BLACKBOX_COVERAGE_OUTPUT="${OUTPUT_DIR}/coverage.json"
  export CREDENTIAL_STORE_PATH="${OUTPUT_DIR}/credential_store.json"
  export RESULTS_ROOT_DIR="${script_dir}/results"
  export RESULTS_DAY="${run_day}"
  export RESULTS_RUN_BASENAME="${run_results_basename}"
  export ISTANBUL_COVERAGE_URL="${ISTANBUL_URL}"
  # Reset already happened before pre-seed; keep runtime from wiping
  # accumulated pre-seed coverage again during app bootstrap.
  export ISTANBUL_RESET_ON_START=0
  export MAX_AGENT_STEPS="${MAX_STEPS}"
  export CAUSAL_RECOVERY_MODE="${CAUSAL_RECOVERY_MODE}"

  # Ablation switches
  export ENABLE_ISP="${ENABLE_ISP}"
  export ENABLE_GRAPH_MEMORY="${ENABLE_GRAPH_MEMORY}"
  export ENABLE_ERROR_CORRECTION="${ENABLE_ERROR_CORRECTION}"
  export ENABLE_COVERAGE_STALL="${ENABLE_COVERAGE_STALL}"
  export ENABLE_INPUT_AWARENESS="${ENABLE_INPUT_AWARENESS}"
  export ENABLE_MULTI_SECTION="${ENABLE_MULTI_SECTION}"
  export ENABLE_CONTROL_TESTING="${ENABLE_CONTROL_TESTING}"
  export ENABLE_PLANTREE="${ENABLE_PLANTREE}"

  # Knowledge Persistence (Layer 5)
  export ENABLE_KNOWLEDGE_PERSISTENCE="${ENABLE_KNOWLEDGE_PERSISTENCE}"

  # LLM diagnostic / TwoPhase / stall config
  export ENABLE_LLM_DIAGNOSTIC="${ENABLE_LLM_DIAGNOSTIC}"
  export ENABLE_SCOPED_DIFF="${ENABLE_SCOPED_DIFF}"
  export ENABLE_ERROR_SCAN="${ENABLE_ERROR_SCAN}"
  export TWO_PHASE="${TWO_PHASE}"
  export PHASE_SWITCH_STALL_STEPS="${PHASE_SWITCH_STALL_STEPS}"
  export EARLY_TERMINATION_STALL_STEPS="${EARLY_TERMINATION_STALL_STEPS}"

  # InteractionTree + CoT + Delete Commander
  export ENABLE_INTERACTION_TREE="${ENABLE_INTERACTION_TREE}"
  export ENABLE_COT_MUTATIONS="${ENABLE_COT_MUTATIONS}"
  export ENABLE_DELETE_COMMANDER="${ENABLE_DELETE_COMMANDER}"
  export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE="${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE:-1}"
  export ENABLE_PERIODIC_FAMILY_AUDIT="${ENABLE_PERIODIC_FAMILY_AUDIT:-1}"
  export ENABLE_LLM_FAMILY_AUDIT_REVIEWER="${ENABLE_LLM_FAMILY_AUDIT_REVIEWER:-0}"
  export ENABLE_WORKFLOW_COMMITMENT_POLICY="${ENABLE_WORKFLOW_COMMITMENT_POLICY:-0}"

  # DeepAudit
  export ENABLE_DEEP_AUDIT="${ENABLE_DEEP_AUDIT}"
  export DEEP_AUDIT_SECONDS="${DEEP_AUDIT_SECONDS}"
  export ENABLE_DEEP_AUDIT_V2="${ENABLE_DEEP_AUDIT_V2:-0}"
  export ENABLE_DEPTH_PROBE_TOOL="${ENABLE_DEPTH_PROBE_TOOL:-0}"
  export DEPTH_PROBE_BUDGET_SECONDS="${DEPTH_PROBE_BUDGET_SECONDS:-1200}"
  export DEPTH_PROBE_GLOBAL_BUDGET_SECONDS="${DEPTH_PROBE_GLOBAL_BUDGET_SECONDS:-2400}"
  export DEPTH_PROBE_MAX_CALLS="${DEPTH_PROBE_MAX_CALLS:-2}"
  export DEPTH_PROBE_MIN_STALL_STEPS="${DEPTH_PROBE_MIN_STALL_STEPS:-4}"
  export DEPTH_PROBE_MIN_SCORE="${DEPTH_PROBE_MIN_SCORE:-6.0}"
  export DEPTH_PROBE_MIN_GAIN="${DEPTH_PROBE_MIN_GAIN:-0.05}"
  export DEPTH_PROBE_COOLDOWN_STEPS="${DEPTH_PROBE_COOLDOWN_STEPS:-20}"
  export DEPTH_PROBE_FAILED_COOLDOWN_STEPS="${DEPTH_PROBE_FAILED_COOLDOWN_STEPS:-120}"
  export DEPTH_PROBE_GATE_MODE="${DEPTH_PROBE_GATE_MODE:-score_and_stall}"
  export ENABLE_VERIFIED_PROBE="${ENABLE_VERIFIED_PROBE:-0}"
  export VERIFIED_PROBE_BUDGET_SECONDS="${VERIFIED_PROBE_BUDGET_SECONDS:-60}"
  export VERIFIED_PROBE_MICRO_DEEP_SECONDS="${VERIFIED_PROBE_MICRO_DEEP_SECONDS:-180}"
  export VERIFIED_PROBE_MAX_GLOBAL="${VERIFIED_PROBE_MAX_GLOBAL:-20}"
  export VERIFIED_PROBE_MAX_PER_FAMILY="${VERIFIED_PROBE_MAX_PER_FAMILY:-1}"
  export VERIFIED_PROBE_MIN_STALL_STEPS="${VERIFIED_PROBE_MIN_STALL_STEPS:-4}"
  export VERIFIED_PROBE_FAILURE_COOLDOWN_STEPS="${VERIFIED_PROBE_FAILURE_COOLDOWN_STEPS:-120}"
  export VERIFIED_PROBE_SUCCESS_COOLDOWN_STEPS="${VERIFIED_PROBE_SUCCESS_COOLDOWN_STEPS:-60}"
  export VERIFIED_PROBE_SUCCESS_MIN_SIGNAL="${VERIFIED_PROBE_SUCCESS_MIN_SIGNAL:-1.0}"
  export VERIFIED_PROBE_ENABLE_MICRO_DEEP="${VERIFIED_PROBE_ENABLE_MICRO_DEEP:-1}"
  export VERIFIED_PROBE_PROMOTE_TO_DEPTH="${VERIFIED_PROBE_PROMOTE_TO_DEPTH:-0}"
  export VERIFIED_PROBE_ENABLE_SCOUT="${VERIFIED_PROBE_ENABLE_SCOUT:-1}"
  export VERIFIED_PROBE_SCOUT_MIN_CANDIDATE_SCORE="${VERIFIED_PROBE_SCOUT_MIN_CANDIDATE_SCORE:-6.5}"
  export VERIFIED_PROBE_SCOUT_MIN_SIGNAL="${VERIFIED_PROBE_SCOUT_MIN_SIGNAL:-4.0}"
  export VERIFIED_PROBE_PROMOTE_MIN_GAIN="${VERIFIED_PROBE_PROMOTE_MIN_GAIN:-0.05}"
  export ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN="${ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN:-1}"
  export VERIFIED_PROBE_PATTERN_GAIN_MIN="${VERIFIED_PROBE_PATTERN_GAIN_MIN:-0.25}"
  export VERIFIED_PROBE_MIN_USEFUL_GAIN="${VERIFIED_PROBE_MIN_USEFUL_GAIN:-0.25}"
  export VERIFIED_PROBE_PROMOTE_DEPTH_SECONDS="${VERIFIED_PROBE_PROMOTE_DEPTH_SECONDS:-${DEPTH_PROBE_BUDGET_SECONDS:-600}}"
  export ENABLE_ADAPTIVE_CANDIDATE_SCORING="${ENABLE_ADAPTIVE_CANDIDATE_SCORING:-1}"
  export ENABLE_STRUCTURED_OBSERVER="${ENABLE_STRUCTURED_OBSERVER:-0}"
  export STRUCTURED_OBSERVER_MAX_ELEMENTS="${STRUCTURED_OBSERVER_MAX_ELEMENTS:-80}"
  export ENABLE_GRAPH_PLAN_CONTEXT="${ENABLE_GRAPH_PLAN_CONTEXT:-0}"
  export ENABLE_TARGETED_OPPORTUNITY_TRIGGER="${ENABLE_TARGETED_OPPORTUNITY_TRIGGER:-0}"
  export TARGETED_OPPORTUNITY_BUDGET_SECONDS="${TARGETED_OPPORTUNITY_BUDGET_SECONDS:-120}"
  export TARGETED_OPPORTUNITY_MIN_SCORE="${TARGETED_OPPORTUNITY_MIN_SCORE:-5.0}"
  export TARGETED_OPPORTUNITY_MIN_STEP="${TARGETED_OPPORTUNITY_MIN_STEP:-10}"
  export TARGETED_OPPORTUNITY_MIN_ELAPSED_SECONDS="${TARGETED_OPPORTUNITY_MIN_ELAPSED_SECONDS:-600}"
  export TARGETED_OPPORTUNITY_TIMED_FALLBACK="${TARGETED_OPPORTUNITY_TIMED_FALLBACK:-0}"
  export TARGETED_OPPORTUNITY_LOCAL_SCOPE="${TARGETED_OPPORTUNITY_LOCAL_SCOPE:-1}"
  export TARGETED_OPPORTUNITY_WORKFLOW_GATE="${TARGETED_OPPORTUNITY_WORKFLOW_GATE:-1}"
  export TARGETED_REJECT_NAV_TASKS="${TARGETED_REJECT_NAV_TASKS:-1}"
  export ENABLE_TARGETED_MICRO_REPAIR="${ENABLE_TARGETED_MICRO_REPAIR:-1}"
  export TARGETED_MICRO_REPAIR_ATTEMPTS="${TARGETED_MICRO_REPAIR_ATTEMPTS:-2}"
  export ENABLE_FRONTIER_PRIORITY_POLICY="${ENABLE_FRONTIER_PRIORITY_POLICY:-0}"
  export FRONTIER_PRIORITY_EARLY_SECONDS="${FRONTIER_PRIORITY_EARLY_SECONDS:-900}"
  export FRONTIER_PRIORITY_EARLY_STEPS="${FRONTIER_PRIORITY_EARLY_STEPS:-80}"
  export FRONTIER_PRIORITY_STALL_STEPS="${FRONTIER_PRIORITY_STALL_STEPS:-6}"
  export FRONTIER_PRIORITY_COOLDOWN_STEPS="${FRONTIER_PRIORITY_COOLDOWN_STEPS:-2}"
  export ENABLE_SUPERVISOR_TOOL="${ENABLE_SUPERVISOR_TOOL:-0}"
  export SUPERVISOR_MIN_STALL_STEPS="${SUPERVISOR_MIN_STALL_STEPS:-2}"
  export SUPERVISOR_MAX_CALLS="${SUPERVISOR_MAX_CALLS:-60}"
  export SUPERVISOR_MIN_CONFIDENCE="${SUPERVISOR_MIN_CONFIDENCE:-0.65}"
  export SUPERVISOR_COOLDOWN_STEPS="${SUPERVISOR_COOLDOWN_STEPS:-12}"
  export ENABLE_SUPERVISOR_STRICT_VERDICT="${ENABLE_SUPERVISOR_STRICT_VERDICT:-1}"
  export ENABLE_SUPERVISOR_RECOVERY_POLICY="${ENABLE_SUPERVISOR_RECOVERY_POLICY:-1}"
  export ENABLE_SUPERVISOR_LLM_ESCALATION="${ENABLE_SUPERVISOR_LLM_ESCALATION:-1}"
  export ENABLE_SUPERVISOR_RECOVERY_NAVIGATE="${ENABLE_SUPERVISOR_RECOVERY_NAVIGATE:-1}"
  export ENABLE_SUPERVISOR_NOOP_NAVIGATE="${ENABLE_SUPERVISOR_NOOP_NAVIGATE:-0}"
  export ENABLE_SUPERVISOR_CANDIDATE_QUEUE="${ENABLE_SUPERVISOR_CANDIDATE_QUEUE:-1}"
  export SUPERVISOR_CANDIDATE_TTL_STEPS="${SUPERVISOR_CANDIDATE_TTL_STEPS:-24}"
  export ENABLE_SUPERVISOR_STRUCTURED_CANDIDATES="${ENABLE_SUPERVISOR_STRUCTURED_CANDIDATES:-1}"
  export SUPERVISOR_STRUCTURED_MAX_CANDIDATES="${SUPERVISOR_STRUCTURED_MAX_CANDIDATES:-4}"
  export ENABLE_SUPERVISOR_PARENT_CANDIDATES="${ENABLE_SUPERVISOR_PARENT_CANDIDATES:-1}"
  export ENABLE_SUPERVISOR_SIBLING_CANDIDATES="${ENABLE_SUPERVISOR_SIBLING_CANDIDATES:-0}"
  export ENABLE_SUPERVISOR_FRONTIER_CANDIDATES="${ENABLE_SUPERVISOR_FRONTIER_CANDIDATES:-1}"
  export ENABLE_SUPERVISOR_STATE_CANDIDATES="${ENABLE_SUPERVISOR_STATE_CANDIDATES:-1}"
  export ENABLE_SUPERVISOR_KNOWLEDGE_CANDIDATES="${ENABLE_SUPERVISOR_KNOWLEDGE_CANDIDATES:-1}"
  export ENABLE_SUPERVISOR_ESCAPE_CANDIDATES="${ENABLE_SUPERVISOR_ESCAPE_CANDIDATES:-1}"
  export ENABLE_SUPERVISOR_OUTCOME_GUARD="${ENABLE_SUPERVISOR_OUTCOME_GUARD:-1}"
  export SUPERVISOR_OUTCOME_WINDOW_STEPS="${SUPERVISOR_OUTCOME_WINDOW_STEPS:-4}"
  export SUPERVISOR_NO_GAIN_COOLDOWN_STEPS="${SUPERVISOR_NO_GAIN_COOLDOWN_STEPS:-80}"
  export ENABLE_SUPERVISOR_BUDGET_GUARD="${ENABLE_SUPERVISOR_BUDGET_GUARD:-1}"
  export SUPERVISOR_BUDGET_WINDOW_STEPS="${SUPERVISOR_BUDGET_WINDOW_STEPS:-50}"
  export SUPERVISOR_MAX_ACCEPTS_PER_WINDOW="${SUPERVISOR_MAX_ACCEPTS_PER_WINDOW:-4}"
  export SUPERVISOR_MAX_FAMILY_ACCEPTS_PER_WINDOW="${SUPERVISOR_MAX_FAMILY_ACCEPTS_PER_WINDOW:-1}"
  export SUPERVISOR_ESCALATE_REPEAT="${SUPERVISOR_ESCALATE_REPEAT:-2}"
  export SUPERVISOR_RECOVERY_COOLDOWN_STEPS="${SUPERVISOR_RECOVERY_COOLDOWN_STEPS:-36}"
  export SUPERVISOR_NAVIGATE_REPEAT="${SUPERVISOR_NAVIGATE_REPEAT:-2}"
  export SUPERVISOR_NAVIGATE_STALL="${SUPERVISOR_NAVIGATE_STALL:-5}"

  # Ablation profile tag
  export ABLATION_PROFILE="${ABLATION_PROFILE}"
  export STRATEGY_NAME="${STRATEGY_NAME}"

  # LLM form filling
  export LLM_CLASSIFY="${LLM_CLASSIFY}"
  export LLM_FILL="${LLM_FILL}"
  export LLM_PROVIDER="${LLM_PROVIDER}"
  export LLM_MODEL="${LLM_MODEL}"
  export OPENAI_API_KEY="${OPENAI_API_KEY}"
  export GEMINI_API_KEY="${GEMINI_API_KEY}"

  # Launch agent with enforced virtual memory limit to avoid host OOM.
  if [ "${AGENT_ENFORCE_RLIMIT_AS}" = "1" ]; then
    if command -v prlimit >/dev/null 2>&1; then
      AGENT_AS_BYTES=$((AGENT_MAX_VIRT_MB * 1024 * 1024))
      log "Launching agent with prlimit RLIMIT_AS=${AGENT_AS_BYTES} bytes"
      exec prlimit --as=${AGENT_AS_BYTES} -- "${PYTHON_BIN}" main.py
    else
      # fallback: limit virtual memory (KB) for this shell before exec
      AGENT_VIRT_KB=$((AGENT_MAX_VIRT_MB * 1024))
      log "Launching agent with ulimit -v=${AGENT_VIRT_KB} KB (fallback)"
      ulimit -v "${AGENT_VIRT_KB}"
      exec "${PYTHON_BIN}" main.py
    fi
  else
    log "Launching agent without enforced RLIMIT_AS (AGENT_ENFORCE_RLIMIT_AS=${AGENT_ENFORCE_RLIMIT_AS})"
    exec "${PYTHON_BIN}" main.py
  fi
) >> "$logfile" 2>&1 &
agent_pid=$!

log "Agent PID: ${agent_pid}"

# Start periodic memory sampling (every 30s) to capture RSS/VSZ trends for the agent and direct children.
(
  echo "timestamp,pid,ppid,vsz_kb,rss_kb,cmd" > "$memlog" || true
  while kill -0 "${agent_pid}" 2>/dev/null; do
    if [ -d "/proc/${agent_pid}" ]; then
      date -Iseconds >> "$memlog" 2>/dev/null || true
      ps -o pid,ppid,vsz,rss,cmd -p "${agent_pid}" --no-headers 2>/dev/null | awk -v ts="$(date -Iseconds)" '{printf "%s,%s,%s,%s,%s\n", ts, $1, $2, $3, $4, substr($0, index($0,$5))}' >> "$memlog" 2>/dev/null || true
      for c in $(pgrep -P "${agent_pid}" || true); do
        if [ -n "$c" ]; then
          ps -o pid,ppid,vsz,rss,cmd -p "$c" --no-headers 2>/dev/null | awk -v ts="$(date -Iseconds)" '{printf "%s,%s,%s,%s,%s\n", ts, $1, $2, $3, $4, substr($0, index($0,$5))}' >> "$memlog" 2>/dev/null || true
        fi
      done
    else
      echo "$(date -Iseconds),${agent_pid},ENDED" >> "$memlog" 2>/dev/null || true
      break
    fi
    sleep 30
  done
) &
mem_sampler_pid=$!
log "Memory sampler PID: ${mem_sampler_pid} (writing ${memlog})"

log "=== Post-launch process snapshot ==="
ps -o pid,ppid,cmd -axww | head -200 >> "$logfile" 2>&1 || true

# Watchdog: kill after timeout
(
  sleep "${timeout_sec}"
  if kill -0 "${agent_pid}" 2>/dev/null; then
    echo "[$(date '+%H:%M:%S')] [Watchdog] Timeout (${TIMEOUT_MIN}min) — killing agent" >> "$logfile"
    # Mark that watchdog initiated the kill so launcher can annotate exit code
    marker="${script_dir}/.agent_killed_by_watchdog.${agent_pid}"
    touch "${marker}" 2>/dev/null || true
    kill -TERM "${agent_pid}" 2>/dev/null || true
    sleep 10
    kill -9 "${agent_pid}" 2>/dev/null || true
  fi
) &
watchdog_pid=$!

# Wait for agent. Capture the real status without letting `set -e` abort the
# wrapper; the watchdog timeout below is an expected experiment stop condition.
set +e
wait "${agent_pid}" 2>/dev/null
agent_exit=$?
set -e

# If the launcher watchdog forced a kill, treat it as a normal time-budget
# completion. The agent handles SIGTERM by saving coverage, graph, and logs.
marker_file="${script_dir}/.agent_killed_by_watchdog.${agent_pid}"
if [ -f "${marker_file}" ]; then
  agent_exit=0
  log "[Watchdog] Agent was stopped by time budget — treating as normal completion"
  rm -f "${marker_file}" 2>/dev/null || true
fi

# ---- Disable set -e for cleanup/results phase (grep | head can exit 1) ----
set +e

log "Agent exited with code: ${agent_exit}"

# Kill watchdog if still running
kill "${watchdog_pid}" 2>/dev/null || true
wait "${watchdog_pid}" 2>/dev/null || true

# ---- Resolve the final results directory (it may be renamed with duration) ----
results_logs_dir=$(grep -oP '(?<=Results directory renamed to ).*' "$logfile" | tail -1)
if [ -z "${results_logs_dir}" ]; then
  results_logs_dir=$(grep -oP '(?<=Results directory: ).*' "$logfile" | tail -1)
fi
# Resolve relative path against script_dir
if [[ -n "${results_logs_dir}" && "${results_logs_dir}" != /* ]]; then
  results_logs_dir="${script_dir}/${results_logs_dir}"
fi
if [ -z "${results_logs_dir}" ]; then
  results_logs_dir="${run_results_dir}"
fi
sync_logs_to_results
log "Resolved final results directory: ${results_logs_dir}"

# ============================================================================
# Step 4: Collect results
# ============================================================================
log "=== Step 4: Results ==="

# Coverage file
if [ -f "${OUTPUT_DIR}/coverage.json" ]; then
  log "--- coverage.json ---"
  "${PYTHON_BIN}" -c "
import json, sys
try:
    data = json.load(open('${OUTPUT_DIR}/coverage.json'))
    states = data.get('unique_states_visited', data.get('states_visited', 0))
    actions = data.get('total_actions', data.get('actions_performed', 0))
    # Istanbul line/branch coverage if available
    istanbul = data.get('istanbul_coverage', {})
    line_pct = istanbul.get('line_coverage_percent', 'N/A')
    branch_pct = istanbul.get('branch_coverage_percent', 'N/A')
    func_pct = istanbul.get('function_coverage_percent', 'N/A')
    print(f'States visited: {states}')
    print(f'Actions performed: {actions}')
    if line_pct != 'N/A':
        print(f'Istanbul line coverage: {line_pct}%')
        print(f'Istanbul branch coverage: {branch_pct}%')
        print(f'Istanbul function coverage: {func_pct}%')
    # Print full summary
    for k,v in data.items():
        if k not in ('istanbul_coverage',):
            print(f'  {k}: {v}')
except Exception as e:
    print(f'Error reading coverage: {e}')
" 2>&1 | tee -a "$logfile"
else
  log "No coverage.json produced"
fi

# Site map graph
graph_file="${OUTPUT_DIR}/site_map.json"
if [ ! -f "${graph_file}" ] && [ -n "${results_logs_dir:-}" ]; then
  candidate_graph="${results_logs_dir}/webgraph/site_map.json"
  if [ -f "${candidate_graph}" ]; then
    graph_file="${candidate_graph}"
  fi
fi
if [ -f "${graph_file}" ]; then
  log "--- site_map.json ---"
  "${PYTHON_BIN}" -c "
import json
data = json.load(open('${graph_file}'))
states = len(data.get('states', {}))
edges = len(data.get('edges', []))
funcs = data.get('functions', {})
payloads = sum(1 for e in data.get('edges', []) if e.get('interaction_payload'))
print(f'Graph: {states} states, {edges} edges, {payloads} edges with payload')
for fn, hashes in funcs.items():
    print(f'  function {fn}: {len(hashes)} state(s)')
" 2>&1 | tee -a "$logfile"
else
  log "No site_map.json produced"
fi

# Credential store
if [ -f "${OUTPUT_DIR}/credential_store.json" ]; then
  log "--- credential_store.json ---"
  "${PYTHON_BIN}" -c "
import json
data = json.load(open('${OUTPUT_DIR}/credential_store.json'))
for aut, creds in data.items():
    print(f'{aut}: {len(creds)} credential(s)')
    for c in creds:
        print(f'  status={c.get(\"status\",\"?\")}')
" 2>&1 | tee -a "$logfile"
else
  log "No credential_store.json"
fi

# Istanbul live coverage summary
if [ -n "${ISTANBUL_URL}" ]; then
  log "--- Istanbul live coverage (from AUT) ---"
  "${PYTHON_BIN}" -c "
import json, urllib.request
try:
    raw = urllib.request.urlopen('${ISTANBUL_URL}/coverage/object', timeout=5).read()
    cov = json.loads(raw)
    if isinstance(cov, dict) and isinstance(cov.get('coverage'), dict):
        cov = cov['coverage']
    total_stmts = 0
    covered_stmts = 0
    total_branches = 0
    covered_branches = 0
    total_funcs = 0
    covered_funcs = 0
    for fname, fdata in cov.items():
        s = fdata.get('s', {})
        total_stmts += len(s)
        covered_stmts += sum(1 for v in s.values() if v > 0)
        b = fdata.get('b', {})
        for bkey, branches in b.items():
            total_branches += len(branches)
            covered_branches += sum(1 for v in branches if v > 0)
        f = fdata.get('f', {})
        total_funcs += len(f)
        covered_funcs += sum(1 for v in f.values() if v > 0)
    line_pct = (covered_stmts / total_stmts * 100) if total_stmts else 0
    branch_pct = (covered_branches / total_branches * 100) if total_branches else 0
    func_pct = (covered_funcs / total_funcs * 100) if total_funcs else 0
    print(f'Statements: {covered_stmts}/{total_stmts} ({line_pct:.1f}%)')
    print(f'Branches:   {covered_branches}/{total_branches} ({branch_pct:.1f}%)')
    print(f'Functions:  {covered_funcs}/{total_funcs} ({func_pct:.1f}%)')
    print(f'Files instrumented: {len(cov)}')
    if '${AUT_COVERAGE_EXPERIMENTAL:-0}' == '1':
        print('WARNING: coverage harness is experimental/non-comparable for this AUT')
    elif '${AUT_BENCHMARK_COMPARABLE:-1}' != '1':
        print('NOTE: coverage scope is partial (${AUT_COVERAGE_SCOPE:-unknown}), so direct paper comparison is unsafe')
except Exception as e:
    print(f'Error: {e}')
" 2>&1 | tee -a "$logfile"
fi

# Log summary
log "=== Agent Log (last 30 lines) ==="
grep -E '^\-\-\- \[(Agent|Memory|Perception|Action|SiteMap|Plan|Decision)' "$logfile" | tail -30 | tee -a /dev/null

log ""
log "=== Summary ==="
if [ -n "${results_logs_dir}" ] && [ -d "${results_logs_dir}/logs" ]; then
  sync_logs_to_results
  log "Log file: ${results_logs_dir}/logs/run_python.log"
else
  log "Log file: ${logfile}"
fi
log "Agent exit code: ${agent_exit}"
log "Done at $(date)"
sync_logs_to_results
exit "${agent_exit}"
