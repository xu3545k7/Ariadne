#!/bin/bash
# =========================================================================
# Ablation Study Runner
# =========================================================================
# Usage:
#   bash run_ablation.sh <aut> <profile>
#
# AUT:      timeoff | nodebb | petclinic | keystonejs | faveo | mern | phpmyadmin | gadael
# PROFILE:  dom-baseline | guided-lite | logic-template | reflective-workflow | role-value | aligned-planning | state-transition | resource-chain | guided-heavy
#           full | full+audit | full+v2 | full+probe | probe-only | probe-only+verified | verified-only | probe-legacy
#           -itree | -dc | -kb | -llm | -isp | -twophase | -deepaudit
#           -family | -familylocal | -familyaudit | -depthprobe | -verifiedprobe | -adaptivecandidate | minimal
#
# Examples:
#   bash run_ablation.sh timeoff full          # baseline: all ON, no audit
#   bash run_ablation.sh timeoff full+audit    # all ON + DeepAudit
#   bash run_ablation.sh nodebb  -itree        # all ON except InteractionTree
#   bash run_ablation.sh nodebb  -llm          # all ON except LLM features
#   bash run_ablation.sh timeoff minimal       # rule-only, no LLM/ITree/DC
#
# Profiles (ablation = "remove one feature from the full set"):
# ┌──────────────┬──────────────────────────────────────────────────────┐
# │ Profile      │ Description                                        │
# ├──────────────┼──────────────────────────────────────────────────────┤
# │ full         │ All features ON, DeepAudit/DepthProbe OFF           │
# │ full+probe   │ All features ON + strict DepthProbe                 │
# │ probe-only   │ DepthProbe ON, family steering OFF (recommended)    │
# │ probe-only+verified │ Strict DepthProbe + VerifiedProbe            │
# │ verified-only │ VerifiedProbe ON, formal DepthProbe OFF            │
# │ probe-legacy │ Old loose probe gate for ablation comparison        │
# │ -itree       │ Remove InteractionTree + CoT mutations              │
# │ -family      │ Remove family-local/audit/workflow steering         │
# │ -depthprobe  │ Remove DepthProbe from externally-enabled configs   │
# │ -adaptivecandidate │ Disable adaptive VerifiedProbe candidate rank │
# │ -dc          │ Remove Delete Commander                             │
# │ -kb          │ Remove Knowledge Persistence (cross-run memory)     │
# │ -llm         │ Remove ALL LLM features (pure rule-based)           │
# │ -isp         │ Remove ISP negative testing                         │
# │ -twophase    │ Remove Two-Phase state machine                      │
# │ -deepaudit   │ Same as 'full' (explicit: no DeepAudit)             │
# │ minimal      │ No LLM, No ITree, No DC, No KB (minimal engine)    │
# └──────────────┴──────────────────────────────────────────────────────┘
# =========================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARALLEL_SAFE="${PARALLEL_SAFE:-0}"
RUN_TAG="${RUN_TAG:-$(date +%Y%m%d_%H%M%S)_$$}"
PRESERVE_KB="${PRESERVE_KB:-0}"
REUSE_AUT="${REUSE_AUT:-0}"

_docker_compose_ablation() {
  if [ -n "${AUT_COMPOSE_PROJECT_NAME:-}" ]; then
    COMPOSE_PROJECT_NAME="${AUT_COMPOSE_PROJECT_NAME}" docker compose -f "$COMPOSE_FILE" "$@"
  else
    docker compose -f "$COMPOSE_FILE" "$@"
  fi
}

_docker_compose_stop() {
  if [ -z "${STOP_COMPOSE:-}" ]; then
    return 0
  fi
  if [ -n "${AUT_COMPOSE_PROJECT_NAME:-}" ]; then
    COMPOSE_PROJECT_NAME="${AUT_COMPOSE_PROJECT_NAME}" docker compose -f "$STOP_COMPOSE" "$@"
  else
    docker compose -f "$STOP_COMPOSE" "$@"
  fi
}

# ---- Parse arguments ----
AUT="${1:-}"
PROFILE="${2:-}"

# The online-attention '-broad' family (broad / +role / +config / +auto) is launched by
# parallel_env.py, which pre-exports every variant-specific flag (form-focus split, role
# cycling, config re-saturation, agentic levers) and then calls us. For run_ablation.sh's
# own profile dispatch they behave as the online-attention base cell, so collapse the name
# into that branch — but keep the full label for the results tag (ABLATION_PROFILE /
# STRATEGY_NAME) so runs stay distinguishable. The pre-exported deltas survive because the
# online-attention branch either leaves those flags untouched or reads them as ${VAR:-...}.
ABLATION_PROFILE_LABEL="$PROFILE"
case "$PROFILE" in
  online-attention-broad|online-attention-broad+role|online-attention-broad+config|online-attention-broad+auto)
    PROFILE="online-attention" ;;
esac

if [[ -z "$AUT" || -z "$PROFILE" ]]; then
  echo "Usage: bash run_ablation.sh <aut> <profile>"
  echo "  aut:     timeoff | nodebb | petclinic | keystonejs | faveo | mern | phpmyadmin | gadael"
  echo "  profile: dom-baseline | guided-lite | logic-template | reflective-workflow | role-value | aligned-planning | online-attention | state-transition | resource-chain | guided-heavy | full | full+audit | full+v2 | full+probe | probe-only | probe-only+verified | verified-only | probe-legacy | -itree | -dc | -kb | -llm | -isp | -twophase | -deepaudit | -family | -familylocal | -familyaudit | -depthprobe | -verifiedprobe | minimal"
  exit 1
fi

# ---- AUT-specific configuration ----
case "$AUT" in
  timeoff)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/timeoff_management_with_coverage_3001.yml"
    STOP_COMPOSE="${SCRIPT_DIR}/docker/nodebb_with_coverage_4567.yml"
    export AUT_NAME=timeoff
    export AUT_PORT=3001
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-timeoff_management_with_coverage_3001-1"
    export AUT_IMAGE="ntutselab/timeoff_management_with_coverage"
    HEALTH_URL="http://localhost:3001/login/"
    HEALTH_TIMEOUT=300
    ;;
  nodebb)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/nodebb_with_coverage_4567.yml"
    STOP_COMPOSE="${SCRIPT_DIR}/docker/timeoff_management_with_coverage_3001.yml"
    export AUT_NAME=nodebb
    export AUT_PORT=4567
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-nodebb_with_coverage_4567-1"
    export AUT_IMAGE="nodebb-with-coverage-fixed"
    HEALTH_URL="http://localhost:4567"
    HEALTH_TIMEOUT=180
    ;;
  petclinic)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/petclinic_with_coverage_8080.yml"
    STOP_COMPOSE="${SCRIPT_DIR}/docker/timeoff_management_with_coverage_3001.yml"
    export AUT_NAME=petclinic
    export AUT_PORT=8080
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-petclinic_with_coverage_8080-1"
    export AUT_IMAGE="petclinic-with-coverage"
    # JaCoCo coverage adapter runs on port 8081
    export ISTANBUL_COVERAGE_URL="http://localhost:8081"
    HEALTH_URL="http://localhost:8080"
    HEALTH_TIMEOUT=120
    ;;
  keystonejs)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/keystonejs_with_coverage_3002.yml"
    STOP_COMPOSE=""
    export AUT_NAME=keystonejs
    export AUT_PORT=3002
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-keystonejs_with_coverage_3002-1"
    export AUT_IMAGE="ntutselab/keystonejs_with_coverage"
    HEALTH_URL="http://localhost:3002"
    HEALTH_TIMEOUT=180
    ;;
  faveo)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/faveo_helpdesk_with_coverage_3003.yml"
    STOP_COMPOSE=""
    export AUT_NAME=faveo
    export AUT_PORT=3003
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-faveo_helpdesk_with_coverage_3003-1"
    export AUT_IMAGE="ntutselab/faveo_helpdesk_with_coverage"
    export ISTANBUL_COVERAGE_URL="http://localhost:3006"
    HEALTH_URL="http://localhost:3003"
    HEALTH_TIMEOUT=120
    ;;
  mern)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/mern_forum_app_3004.yml"
    STOP_COMPOSE=""
    export AUT_NAME=mern
    export AUT_PORT=3004
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-mern_forum_app_3004-1"
    export AUT_IMAGE="ntutselab/mern_forum_app"
    export ISTANBUL_COVERAGE_URL="http://localhost:3005"
    HEALTH_URL="http://localhost:3004"
    HEALTH_TIMEOUT=180
    ;;
  phpmyadmin)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/phpmyadmin_3100.yml"
    STOP_COMPOSE=""
    export AUT_NAME=phpmyadmin
    export AUT_PORT=3100
    export AUT_HOST=localhost
    export CONTAINER_NAME="docker-phpmyadmin_3100-1"
    export AUT_IMAGE="phpmyadmin-with-coverage"
    export ISTANBUL_COVERAGE_URL="http://localhost:3101"
    HEALTH_URL="http://localhost:3100"
    HEALTH_TIMEOUT=120
    ;;
  gadael)
    COMPOSE_FILE="${SCRIPT_DIR}/docker/temac_candidates/gadael_candidate_3201.yml"
    STOP_COMPOSE=""
    export AUT_NAME=gadael
    export AUT_PORT=3201
    export AUT_HOST=localhost
    export CONTAINER_NAME="agentoccam-gadael-candidate-3201"
    export AUT_IMAGE="agentoccam/gadael:0.1.4-coverage"
    export ISTANBUL_COVERAGE_URL="http://localhost:3206"
    export ENABLE_AUTH_BOOTSTRAP="${ENABLE_AUTH_BOOTSTRAP:-1}"
    export ENABLE_GADAEL_DOMAIN_BOOTSTRAP="${ENABLE_GADAEL_DOMAIN_BOOTSTRAP:-1}"
    export ENABLE_STRUCTURED_OBSERVER="${ENABLE_STRUCTURED_OBSERVER:-1}"
    export ENABLE_GRAPH_PLAN_CONTEXT="${ENABLE_GRAPH_PLAN_CONTEXT:-1}"
    export ENABLE_WIDGET_INTERACTION_TEACHER="${ENABLE_WIDGET_INTERACTION_TEACHER:-1}"
    export ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS="${ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS:-1}"
    export ENABLE_BDD_WORKFLOW_PLANNER="${ENABLE_BDD_WORKFLOW_PLANNER:-1}"
    export ENABLE_LOGIC_SENSING_TEMPLATES="${ENABLE_LOGIC_SENSING_TEMPLATES:-1}"
    export ENABLE_LOGIC_SENSING_LLM_ESCALATION="${ENABLE_LOGIC_SENSING_LLM_ESCALATION:-0}"
    export ENABLE_WORKFLOW_TODO_LEDGER="${ENABLE_WORKFLOW_TODO_LEDGER:-1}"
    export ENABLE_FAILURE_ABSTRACTION="${ENABLE_FAILURE_ABSTRACTION:-1}"
    export ENABLE_FAILURE_REPAIR_POLICY="${ENABLE_FAILURE_REPAIR_POLICY:-1}"
    export ENABLE_ROLE_CYCLE_EXPLORATION="${ENABLE_ROLE_CYCLE_EXPLORATION:-1}"
    export ROLE_CYCLE_MODE="${ROLE_CYCLE_MODE:-admin_first}"
    export ROLE_CYCLE_ROLES="${ROLE_CYCLE_ROLES:-account}"
    export ROLE_CYCLE_MIN_STEP="${ROLE_CYCLE_MIN_STEP:-120}"
    export ROLE_CYCLE_MIN_STALL_STEPS="${ROLE_CYCLE_MIN_STALL_STEPS:-6}"
    export ROLE_CYCLE_MIN_ELAPSED_SECONDS="${ROLE_CYCLE_MIN_ELAPSED_SECONDS:-300}"
    export ROLE_CYCLE_MAX_SWITCHES="${ROLE_CYCLE_MAX_SWITCHES:-1}"
    export ROLE_CYCLE_ADMIN_FIRST_TASK_SECONDS="${ROLE_CYCLE_ADMIN_FIRST_TASK_SECONDS:-180}"
    export WIDGET_TEACHER_MIN_STALL_STEPS="${WIDGET_TEACHER_MIN_STALL_STEPS:-3}"
    export WIDGET_TEACHER_OUTCOME_WINDOW_STEPS="${WIDGET_TEACHER_OUTCOME_WINDOW_STEPS:-4}"
    export WIDGET_TEACHER_NO_GAIN_COOLDOWN_STEPS="${WIDGET_TEACHER_NO_GAIN_COOLDOWN_STEPS:-30}"
    export WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS="${WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS:-2}"
    export WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS="${WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS:-45}"
    export WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS="${WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS:-4}"
    export WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS="${WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS:-40}"
    export AUTH_BOOTSTRAP_USERNAME="${AUTH_BOOTSTRAP_USERNAME:-vector@selab.com}"
    export AUTH_BOOTSTRAP_PASSWORD="${AUTH_BOOTSTRAP_PASSWORD:-selab1623}"
    if [ "${ENABLE_AUTH_BOOTSTRAP}" = "1" ]; then
      export ENABLE_SELF_BOOTSTRAP=0
      unset SELF_BOOTSTRAP_URLS
    else
      export SELF_BOOTSTRAP_URLS="#/login/createfirstadmin"
    fi
    HEALTH_URL="http://localhost:3201"
    HEALTH_TIMEOUT=300
    ;;
  *)
    echo "ERROR: Unknown AUT '$AUT'. Supported: timeoff nodebb petclinic keystonejs faveo mern phpmyadmin gadael"
    exit 1
    ;;
esac

AUT_PROJECT_SLUG="${AUT//[^a-zA-Z0-9_-]/_}"
AUT_PROJECT_SLUG="${AUT_PROJECT_SLUG,,}"
export AUT_COMPOSE_PROJECT_NAME="${AUT_COMPOSE_PROJECT_NAME:-agentoccam_parallel_${AUT_PROJECT_SLUG}}"

# ---- Stop conflicting containers ----
if [ "${REUSE_AUT}" != "1" ] && [ "${PARALLEL_SAFE}" != "1" ] && [ -n "${STOP_COMPOSE:-}" ]; then
  _docker_compose_stop down -v 2>/dev/null || true
fi

# ---- Fresh start: recreate AUT container + clear knowledge base ----
if [ "${REUSE_AUT}" = "1" ]; then
  echo "[$(date '+%H:%M:%S')] Reusing $AUT container/state (REUSE_AUT=1)"
else
  echo "[$(date '+%H:%M:%S')] Recreating $AUT container for clean start..."
  _docker_compose_ablation down -v 2>/dev/null || true
  if [ "${PARALLEL_SAFE}" = "1" ]; then
    if docker ps -a --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
      echo "ERROR: Existing container '${CONTAINER_NAME}' is still present."
      echo "ERROR: Parallel-safe mode will not forcibly remove same-AUT leftovers."
      echo "ERROR: Stop that AUT first or choose a different AUT set."
      exit 2
    fi
  fi
fi
# Preserve seed_urls.json (static config), clear everything else in knowledge_base/<aut>
KB_DIR="${SCRIPT_DIR}/knowledge_base/${AUT_NAME}"
if [ -d "$KB_DIR" ]; then
  if [ "${PRESERVE_KB}" = "1" ]; then
    echo "[$(date '+%H:%M:%S')] Preserving knowledge_base/${AUT_NAME} (PRESERVE_KB=1)"
  else
    find "$KB_DIR" -mindepth 1 -maxdepth 1 ! -name 'seed_urls.json' -exec rm -rf {} + 2>/dev/null || true
  fi
fi
if [ "${PARALLEL_SAFE}" != "1" ]; then
  rm -rf "${SCRIPT_DIR}/output" 2>/dev/null || true
  if [ "${PRESERVE_KB}" = "1" ]; then
    echo "[$(date '+%H:%M:%S')] Preserved knowledge_base/${AUT_NAME} and cleared output/"
  else
    echo "[$(date '+%H:%M:%S')] Cleared knowledge_base/${AUT_NAME} (preserved seed_urls.json) and output/"
  fi
else
  if [ "${PRESERVE_KB}" = "1" ]; then
    echo "[$(date '+%H:%M:%S')] Preserved knowledge_base/${AUT_NAME}"
  else
    echo "[$(date '+%H:%M:%S')] Cleared knowledge_base/${AUT_NAME} (preserved seed_urls.json)"
  fi
fi

# ---- Start AUT ----
if [ "${REUSE_AUT}" = "1" ] && docker ps --format '{{.Names}}' | grep -qx "${CONTAINER_NAME}"; then
  echo "[$(date '+%H:%M:%S')] $AUT container already running; skipping docker-compose up"
else
  if [ "${REUSE_AUT}" = "1" ]; then
    echo "[$(date '+%H:%M:%S')] $AUT container not running; starting without cleanup"
  else
    echo "[$(date '+%H:%M:%S')] Starting $AUT via docker-compose..."
  fi
  if [ "$AUT" = "gadael" ]; then
    _docker_compose_ablation up -d --build
  else
    _docker_compose_ablation up -d
  fi
fi

echo "[$(date '+%H:%M:%S')] Waiting for $AUT to be ready..."
_aut_ready=0
for i in $(seq 1 "$HEALTH_TIMEOUT"); do
  if curl -sf -o /dev/null "$HEALTH_URL"; then
    echo "[$(date '+%H:%M:%S')] $AUT ready after ${i}s"
    _aut_ready=1
    break
  fi
  sleep 1
done
# Use the loop result, not a fresh probe: apps like NodeBB flap briefly right after they
# first answer (server restarts during coverage instrumentation / plugin load), and a
# single confirming curl would fail on that transient and kill an already-up run.
if [ "$_aut_ready" != "1" ]; then
  echo "ERROR: $AUT not responding after ${HEALTH_TIMEOUT}s"
  _docker_compose_ablation logs
  exit 1
fi

if [ "$AUT" = "gadael" ] && [ "${ENABLE_AUTH_BOOTSTRAP:-1}" = "1" ]; then
  echo "[$(date '+%H:%M:%S')] Running Gadael minimal auth bootstrap..."
  GADAEL_BASE_URL="$HEALTH_URL" bash "${SCRIPT_DIR}/scripts/gadael_auth_bootstrap.sh"
fi

if [ "$AUT" = "gadael" ] && [ "${ENABLE_GADAEL_DOMAIN_BOOTSTRAP:-1}" = "1" ]; then
  echo "[$(date '+%H:%M:%S')] Running Gadael domain bootstrap..."
  GADAEL_BASE_URL="$HEALTH_URL" "${PYTHON_BIN:-python3}" "${SCRIPT_DIR}/scripts/gadael_domain_bootstrap.py"
fi

# ---- Common defaults: ALL features ON ----
export TIMEOUT_MIN=${TIMEOUT_MIN:-120}
export MAX_STEPS=${MAX_STEPS:-1000}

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
export LLM_PROVIDER="${LLM_PROVIDER:-openai}"
# Targeted planning uses GPT-4o for its four reasoning/planning agents. Respect an
# explicit override for ablations, and otherwise match that benchmark model.
export LLM_MODEL="${LLM_MODEL:-gpt-4o}"
KEY_FILE="${AIGUIDE_KEY_FILE:-${SCRIPT_DIR}/key.sh}"
if [ -f "${KEY_FILE}" ]; then
  # shellcheck disable=SC1090
  source "${KEY_FILE}"
fi
export OPENAI_API_KEY="${OPENAI_API_KEY:-${OPENAI_API_KEY_gpt_4o:-${OPENAI_API_KEY_gpt_4o_mini:-${OPENAI_API_KEY_gpt_5_mini:-}}}}"

export ENABLE_LLM_DIAGNOSTIC=1
export ENABLE_SCOPED_DIFF=1
export ENABLE_ERROR_SCAN=1

export TWO_PHASE=1
export PHASE_SWITCH_STALL_STEPS=25
export EARLY_TERMINATION_STALL_STEPS=500

export ENABLE_KNOWLEDGE_PERSISTENCE=1
export ENABLE_INTERACTION_TREE=1
export ENABLE_COT_MUTATIONS=1
export ENABLE_DELETE_COMMANDER=1
export ENABLE_ACTION_FAILURE_MEMORY=1
export ENABLE_SIMILARITY_ROUTE_THROTTLING=1
export ENABLE_ACTIONABILITY_AWARE_EXPLORATION=1
export ENABLE_ADAPTIVE_EXPLORATION_PROFILE=1
# respect a caller's explicit 0 (RQ1 single-factor ablation): a hard =1 here in the
# global defaults clobbered the caller before the profile branch's ${VAR:-1} could
# read it — the run_ablation flag-clobber pattern.
export ENABLE_STUCK_FORM_SUBMIT_GUARD="${ENABLE_STUCK_FORM_SUBMIT_GUARD:-1}"
export ENABLE_LARGE_FORM_SUBMIT_FIRST="${ENABLE_LARGE_FORM_SUBMIT_FIRST:-1}"
export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE="${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE:-1}"
export ENABLE_PERIODIC_FAMILY_AUDIT=1
export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
export ENABLE_WORKFLOW_COMMITMENT_POLICY=0

export ENABLE_DEEP_AUDIT=0
export DEEP_AUDIT_SECONDS=1800
export ENABLE_DEEP_AUDIT_V2=0
export ENABLE_DEPTH_PROBE_TOOL="${ENABLE_DEPTH_PROBE_TOOL:-0}"
export DEPTH_PROBE_BUDGET_SECONDS="${DEPTH_PROBE_BUDGET_SECONDS:-1200}"
export DEPTH_PROBE_GLOBAL_BUDGET_SECONDS="${DEPTH_PROBE_GLOBAL_BUDGET_SECONDS:-1200}"
export DEPTH_PROBE_MAX_CALLS="${DEPTH_PROBE_MAX_CALLS:-1}"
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
export VERIFIED_PROBE_PROMOTE_DEPTH_SECONDS="${VERIFIED_PROBE_PROMOTE_DEPTH_SECONDS:-${DEPTH_PROBE_BUDGET_SECONDS:-600}}"
export ENABLE_ADAPTIVE_CANDIDATE_SCORING="${ENABLE_ADAPTIVE_CANDIDATE_SCORING:-1}"
export ENABLE_STRUCTURED_OBSERVER="${ENABLE_STRUCTURED_OBSERVER:-0}"
export STRUCTURED_OBSERVER_MAX_ELEMENTS="${STRUCTURED_OBSERVER_MAX_ELEMENTS:-80}"
export ENABLE_GRAPH_PLAN_CONTEXT="${ENABLE_GRAPH_PLAN_CONTEXT:-0}"
export ENABLE_WIDGET_INTERACTION_TEACHER="${ENABLE_WIDGET_INTERACTION_TEACHER:-0}"
export ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS="${ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS:-0}"
export ENABLE_BDD_WORKFLOW_PLANNER="${ENABLE_BDD_WORKFLOW_PLANNER:-0}"
export ENABLE_LOGIC_SENSING_TEMPLATES="${ENABLE_LOGIC_SENSING_TEMPLATES:-1}"
export ENABLE_LOGIC_SENSING_LLM_ESCALATION="${ENABLE_LOGIC_SENSING_LLM_ESCALATION:-0}"
export ENABLE_WORKFLOW_SUCCESS_REFLECTION="${ENABLE_WORKFLOW_SUCCESS_REFLECTION:-1}"
export ENABLE_WORKFLOW_TODO_LEDGER="${ENABLE_WORKFLOW_TODO_LEDGER:-1}"
export WORKFLOW_TODO_MAX_ATTEMPTS="${WORKFLOW_TODO_MAX_ATTEMPTS:-4}"
export ENABLE_ROLE_VALUE_SWITCHING="${ENABLE_ROLE_VALUE_SWITCHING:-0}"
export ROLE_SWITCH_VALUE_THRESHOLD="${ROLE_SWITCH_VALUE_THRESHOLD:-5.0}"
export ENABLE_STUCK_VIRTUAL_ROLE_TASKS="${ENABLE_STUCK_VIRTUAL_ROLE_TASKS:-1}"
export STUCK_VIRTUAL_ROLE_MIN_STALL_STEPS="${STUCK_VIRTUAL_ROLE_MIN_STALL_STEPS:-7}"
export STUCK_VIRTUAL_ROLE_MAX_TASKS="${STUCK_VIRTUAL_ROLE_MAX_TASKS:-16}"
export STUCK_VIRTUAL_ROLE_WINDOW_MIN_ELAPSED_SECONDS="${STUCK_VIRTUAL_ROLE_WINDOW_MIN_ELAPSED_SECONDS:-1800}"
export STUCK_VIRTUAL_ROLE_WINDOW_MIN_STALL_STEPS="${STUCK_VIRTUAL_ROLE_WINDOW_MIN_STALL_STEPS:-8}"
export STUCK_VIRTUAL_ROLE_WINDOW_BUDGET_SECONDS="${STUCK_VIRTUAL_ROLE_WINDOW_BUDGET_SECONDS:-240}"
export STUCK_VIRTUAL_ROLE_WINDOW_STOP_ON_NO_GAIN="${STUCK_VIRTUAL_ROLE_WINDOW_STOP_ON_NO_GAIN:-0}"
export ENABLE_PLATEAU_WORKFLOW_TARGETS="${ENABLE_PLATEAU_WORKFLOW_TARGETS:-1}"
export BDD_WORKFLOW_MIN_STALL_STEPS="${BDD_WORKFLOW_MIN_STALL_STEPS:-2}"
export BDD_WORKFLOW_MIN_ELAPSED_SECONDS="${BDD_WORKFLOW_MIN_ELAPSED_SECONDS:-120}"
export BDD_WORKFLOW_MAX_SCENARIOS="${BDD_WORKFLOW_MAX_SCENARIOS:-3}"
export BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS="${BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS:-80}"
export BDD_WORKFLOW_STRICT_OUTCOME="${BDD_WORKFLOW_STRICT_OUTCOME:-1}"
export PLATEAU_WORKFLOW_MIN_STALL_STEPS="${PLATEAU_WORKFLOW_MIN_STALL_STEPS:-8}"
export PLATEAU_WORKFLOW_COOLDOWN_STEPS="${PLATEAU_WORKFLOW_COOLDOWN_STEPS:-90}"
export WIDGET_TEACHER_MIN_STALL_STEPS="${WIDGET_TEACHER_MIN_STALL_STEPS:-3}"
export WIDGET_TEACHER_OUTCOME_WINDOW_STEPS="${WIDGET_TEACHER_OUTCOME_WINDOW_STEPS:-4}"
export WIDGET_TEACHER_NO_GAIN_COOLDOWN_STEPS="${WIDGET_TEACHER_NO_GAIN_COOLDOWN_STEPS:-30}"
export WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS="${WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS:-2}"
export WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS="${WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS:-60}"
export WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS="${WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS:-4}"
export WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS="${WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS:-40}"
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

if [ "${PARALLEL_SAFE}" = "1" ]; then
  export RESULTS_ALIAS_SCOPE="${RESULTS_ALIAS_SCOPE:-aut}"
  export OUTPUT_DIR="${OUTPUT_DIR:-${SCRIPT_DIR}/output_runs/${RUN_TAG}}"
  echo "[$(date '+%H:%M:%S')] Parallel-safe mode ON"
  echo "[$(date '+%H:%M:%S')] Isolated output dir: ${OUTPUT_DIR}"
fi

# ---- Apply ablation profile ----
case "$PROFILE" in
  dom-baseline)
    export ENABLE_ISP=0
    export ENABLE_INTERACTION_TREE=0
    export ENABLE_COT_MUTATIONS=0
    export ENABLE_DELETE_COMMANDER=0
    export ENABLE_KNOWLEDGE_PERSISTENCE=0
    export LLM_CLASSIFY=0
    export LLM_FILL=0
    export ENABLE_LLM_DIAGNOSTIC=0
    export TWO_PHASE=0
    export ENABLE_DEEP_AUDIT=0
    export ENABLE_DEEP_AUDIT_V2=0
    export ENABLE_ACTION_FAILURE_MEMORY=0
    export ENABLE_SIMILARITY_ROUTE_THROTTLING=0
    export ENABLE_ACTIONABILITY_AWARE_EXPLORATION=0
    if [ "$PROFILE" = "role-value" ] || [ "$PROFILE" = "state-transition" ] || [ "$PROFILE" = "resource-chain" ]; then
      export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE="${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE:-1}"
    else
      export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE="${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE:-0}"
    fi
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    export ENABLE_ADAPTIVE_EXPLORATION_PROFILE=0
    export ENABLE_FRONTIER_PRIORITY_POLICY=0
    export ENABLE_STUCK_FORM_SUBMIT_GUARD=0
    export ENABLE_LARGE_FORM_SUBMIT_FIRST=0
    export ENABLE_SEED_URLS=0
    export ENABLE_PRESEED=0
    export ENABLE_STRUCTURED_OBSERVER=0
    export ENABLE_GRAPH_PLAN_CONTEXT=0
    export ENABLE_WIDGET_INTERACTION_TEACHER=0
    export ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS=0
    export ENABLE_BDD_WORKFLOW_PLANNER=0
    export ENABLE_LOGIC_SENSING_TEMPLATES=0
    export ENABLE_LOGIC_SENSING_LLM_ESCALATION=0
    export ENABLE_WORKFLOW_SUCCESS_REFLECTION=0
    export ENABLE_WORKFLOW_TODO_LEDGER=0
    export ENABLE_ROLE_VALUE_SWITCHING=0
    export ENABLE_TARGETED_OPPORTUNITY_TRIGGER=0
    export ENABLE_TARGETED_TASK_FILTER=0
    export TARGETED_REJECT_NAV_TASKS=0
    export ENABLE_TARGETED_LIVE_MICRO_PLANNER=0
    export ENABLE_TARGETED_MICRO_REPAIR=0
    export ENABLE_ACTION_TYPED_GROUNDING=0
    export TARGETED_REJECT_WEAK_GROUNDING=0
    export ENABLE_EARLY_DEEP_AUDIT=0
    export ENABLE_ADAPTIVE_CANDIDATE_SCORING=0
    export ENABLE_VERIFIED_PROBE=0
    export ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN=0
    export ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN=0
    export ENABLE_DEPTH_PROBE_TOOL=0
    export ENABLE_SUPERVISOR_TOOL=0
    echo "[$(date '+%H:%M:%S')] Profile: dom-baseline (high-throughput DOM baseline; guidance OFF)"
    ;;
  guided-lite|logic-template|reflective-workflow|role-value|aligned-planning|online-attention|full-llm|state-transition|resource-chain)
    export ENABLE_ISP=0
    export ENABLE_INTERACTION_TREE=1
    export ENABLE_COT_MUTATIONS=0
    export ENABLE_DELETE_COMMANDER=0
    export ENABLE_KNOWLEDGE_PERSISTENCE=0
    # Default OFF (this cell is the rule-first / cheap ablation), but allow an experiment
    # to turn LLM classification / value-fill back on from the environment — needed for
    # AUTs like KeystoneJS whose admin forms are mostly complex widgets (relationship /
    # date / markdown / image) that rule-based random values cannot fill, so the LLM must
    # supply values. Preserves the ablation default while enabling `LLM_FILL=1 ...`.
    export LLM_CLASSIFY="${LLM_CLASSIFY:-0}"
    export LLM_FILL="${LLM_FILL:-0}"
    # Default OFF, but respect a caller's pre-set value (same convention as the
    # submit guards below): the cross-role reasoning experiment needs the LLM
    # diagnostic reasoner, and a hard '=0' here silently clobbered the launcher's
    # profile/preset for three runs straight.
    export ENABLE_LLM_DIAGNOSTIC="${ENABLE_LLM_DIAGNOSTIC:-0}"
    export TWO_PHASE=0
    export ENABLE_DEEP_AUDIT=0
    export ENABLE_DEEP_AUDIT_V2=0
    export ENABLE_ACTION_FAILURE_MEMORY=1
    export ENABLE_SIMILARITY_ROUTE_THROTTLING=1
    export ENABLE_ACTIONABILITY_AWARE_EXPLORATION=1
    if [ "$PROFILE" = "role-value" ] || [ "$PROFILE" = "aligned-planning" ] || [ "$PROFILE" = "online-attention" ] || [ "$PROFILE" = "full-llm" ] || [ "$PROFILE" = "state-transition" ] || [ "$PROFILE" = "resource-chain" ]; then
      export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE="${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE:-1}"
    else
      export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE="${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE:-0}"
    fi
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    export ENABLE_ADAPTIVE_EXPLORATION_PROFILE=1
    export ENABLE_FRONTIER_PRIORITY_POLICY=1
    export FRONTIER_PRIORITY_EARLY_SECONDS="${FRONTIER_PRIORITY_EARLY_SECONDS:-1800}"
    export FRONTIER_PRIORITY_EARLY_STEPS="${FRONTIER_PRIORITY_EARLY_STEPS:-240}"
    export FRONTIER_PRIORITY_STALL_STEPS="${FRONTIER_PRIORITY_STALL_STEPS:-4}"
    export FRONTIER_PRIORITY_COOLDOWN_STEPS="${FRONTIER_PRIORITY_COOLDOWN_STEPS:-1}"
    # Default ON, but respect a caller's pre-set value: the online-attention '-broad'
    # variants drop the form-dwelling submit guards (parallel_env exports these as 0) so
    # the agent explores broadly instead of grinding forms. A hard '=1' here would clobber
    # that A/B distinction back to form-focus.
    export ENABLE_STUCK_FORM_SUBMIT_GUARD="${ENABLE_STUCK_FORM_SUBMIT_GUARD:-1}"
    export ENABLE_LARGE_FORM_SUBMIT_FIRST="${ENABLE_LARGE_FORM_SUBMIT_FIRST:-1}"
    export ENABLE_SEED_URLS=0
    export ENABLE_PRESEED=0
    export ENABLE_STRUCTURED_OBSERVER=1
    export ENABLE_GRAPH_PLAN_CONTEXT=1
    export ENABLE_WIDGET_INTERACTION_TEACHER=1
    export ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS=1
    export ENABLE_BDD_WORKFLOW_PLANNER=1
    export ENABLE_LOGIC_SENSING_TEMPLATES="${ENABLE_LOGIC_SENSING_TEMPLATES:-1}"
    export ENABLE_LOGIC_SENSING_LLM_ESCALATION="${ENABLE_LOGIC_SENSING_LLM_ESCALATION:-0}"
    export ENABLE_RESOURCE_DEPENDENCY_CHAINS="${ENABLE_RESOURCE_DEPENDENCY_CHAINS:-0}"
    export STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL="${STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL:-0}"
    export ENABLE_ROLE_BLOCKED_DONE_RECOVERY="${ENABLE_ROLE_BLOCKED_DONE_RECOVERY:-1}"
    export ROLE_BLOCKED_FRONTIER_SWITCH_MIN="${ROLE_BLOCKED_FRONTIER_SWITCH_MIN:-3}"
    if [ "$PROFILE" = "logic-template" ]; then
      export ENABLE_WIDGET_INTERACTION_TEACHER=0
      export ENABLE_WORKFLOW_SUCCESS_REFLECTION=0
      export ENABLE_WORKFLOW_TODO_LEDGER=0
      export ENABLE_ROLE_VALUE_SWITCHING=0
      export ENABLE_ROLE_CYCLE_EXPLORATION=0
    elif [ "$PROFILE" = "role-value" ] || [ "$PROFILE" = "aligned-planning" ] || [ "$PROFILE" = "online-attention" ] || [ "$PROFILE" = "full-llm" ]; then
      # Default OFF for this cell, but allow an experiment to enable the widget-interaction
      # teacher — it is what learns to drive non-text widgets (react-select / date / chooser)
      # that rule-based fill cannot, so AUTs like KeystoneJS need it. Preserves the ablation
      # default while enabling `ENABLE_WIDGET_INTERACTION_TEACHER=1`.
      export ENABLE_WIDGET_INTERACTION_TEACHER="${ENABLE_WIDGET_INTERACTION_TEACHER:-0}"
      export ENABLE_WORKFLOW_SUCCESS_REFLECTION=1
      export ENABLE_WORKFLOW_TODO_LEDGER=1
      export ENABLE_STATE_TRANSITION_AWARENESS=0
      export ENABLE_RESOURCE_DEPENDENCY_CHAINS="${ENABLE_RESOURCE_DEPENDENCY_CHAINS:-0}"
      export ENABLE_ROLE_VALUE_SWITCHING=1
      export ENABLE_ROLE_CYCLE_EXPLORATION="${ENABLE_ROLE_CYCLE_EXPLORATION:-1}"
      export ROLE_CYCLE_MODE=stall
      export ROLE_CYCLE_ROLES="${ROLE_CYCLE_ROLES:-account,admin}"
      export ROLE_CYCLE_MIN_STEP=80
      export ROLE_CYCLE_MIN_STALL_STEPS=5
      export ROLE_CYCLE_MIN_ELAPSED_SECONDS=180
      export ROLE_CYCLE_MIN_DWELL_STEPS=20
      export ROLE_CYCLE_MAX_SWITCHES=0
    elif [ "$PROFILE" = "state-transition" ] || [ "$PROFILE" = "resource-chain" ]; then
      export ENABLE_WIDGET_INTERACTION_TEACHER=0
      export ENABLE_WORKFLOW_SUCCESS_REFLECTION=1
      export ENABLE_WORKFLOW_TODO_LEDGER=1
      export ENABLE_STATE_TRANSITION_AWARENESS=1
      export ENABLE_RESOURCE_DEPENDENCY_CHAINS=$([ "$PROFILE" = "resource-chain" ] && echo 1 || echo 0)
      export STATE_TRANSITION_STRICT_VERIFY="${STATE_TRANSITION_STRICT_VERIFY:-1}"
      if [ "$PROFILE" = "resource-chain" ]; then
        export STATE_TRANSITION_REVISIT_ATTEMPTS="${STATE_TRANSITION_REVISIT_ATTEMPTS:-4}"
        export STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL="${STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL:-1}"
        export WORKFLOW_TODO_MAX_ATTEMPTS="${WORKFLOW_TODO_MAX_ATTEMPTS:-4}"
        export RESOURCE_CHAIN_MIN_STEP="${RESOURCE_CHAIN_MIN_STEP:-120}"
        export RESOURCE_CHAIN_MIN_STALL_STEPS="${RESOURCE_CHAIN_MIN_STALL_STEPS:-8}"
      else
        export STATE_TRANSITION_REVISIT_ATTEMPTS="${STATE_TRANSITION_REVISIT_ATTEMPTS:-8}"
        export STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL="${STATE_TRANSITION_REQUIRE_COVERAGE_OR_URL:-0}"
        export WORKFLOW_TODO_MAX_ATTEMPTS="${WORKFLOW_TODO_MAX_ATTEMPTS:-6}"
      fi
      export ENABLE_ROLE_VALUE_SWITCHING=1
      export ENABLE_ROLE_CYCLE_EXPLORATION="${ENABLE_ROLE_CYCLE_EXPLORATION:-1}"
      export ROLE_CYCLE_MODE=stall
      export ROLE_CYCLE_ROLES="${ROLE_CYCLE_ROLES:-account,admin}"
      export ROLE_CYCLE_MIN_STEP=80
      export ROLE_CYCLE_MIN_STALL_STEPS=5
      export ROLE_CYCLE_MIN_ELAPSED_SECONDS=180
      export ROLE_CYCLE_MIN_DWELL_STEPS=20
      export ROLE_CYCLE_MAX_SWITCHES=0
    elif [ "$PROFILE" = "reflective-workflow" ]; then
      export ENABLE_WIDGET_INTERACTION_TEACHER=0
      export ENABLE_WORKFLOW_SUCCESS_REFLECTION=1
      export ENABLE_WORKFLOW_TODO_LEDGER=1
      export ENABLE_STATE_TRANSITION_AWARENESS=0
      export ENABLE_RESOURCE_DEPENDENCY_CHAINS=0
      export ENABLE_ROLE_VALUE_SWITCHING=0
      export ENABLE_ROLE_CYCLE_EXPLORATION=0
    else
      export ENABLE_WORKFLOW_SUCCESS_REFLECTION=1
      export ENABLE_WORKFLOW_TODO_LEDGER=1
      export ENABLE_STATE_TRANSITION_AWARENESS=0
      export ENABLE_RESOURCE_DEPENDENCY_CHAINS=0
      export ENABLE_ROLE_VALUE_SWITCHING=0
      export ENABLE_ROLE_CYCLE_EXPLORATION=0
    fi
    export BDD_WORKFLOW_MIN_STALL_STEPS="${BDD_WORKFLOW_MIN_STALL_STEPS:-2}"
    export BDD_WORKFLOW_MIN_ELAPSED_SECONDS="${BDD_WORKFLOW_MIN_ELAPSED_SECONDS:-120}"
    export BDD_WORKFLOW_MAX_SCENARIOS="${BDD_WORKFLOW_MAX_SCENARIOS:-3}"
    export BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS="${BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS:-80}"
    export WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS="${WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS:-1}"
    export WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS="${WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS:-0}"
    export WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS="${WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS:-3}"
    export WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS="${WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS:-80}"
    export ENABLE_TARGETED_OPPORTUNITY_TRIGGER=0
    export ENABLE_ONLINE_ATTENTION_AUDIT=0
    export ENABLE_TARGETED_TASK_FILTER=0
    export TARGETED_REJECT_NAV_TASKS=0
    export ENABLE_TARGETED_LIVE_MICRO_PLANNER=0
    export ENABLE_TARGETED_MICRO_REPAIR=0
    export ENABLE_ACTION_TYPED_GROUNDING=0
    export TARGETED_REJECT_WEAK_GROUNDING=0
    # NOTE: aligned-planning and online-attention are the two single-hook cells of the
    # 2x2 (targeted task window vs. attention audit); full-llm is the combined cell and
    # therefore fires BOTH blocks below (independent ifs, not if/elif).
    if [ "$PROFILE" = "aligned-planning" ] || [ "$PROFILE" = "full-llm" ]; then
      export LLM_PLANNING=1
      export ENABLE_TARGETED_OPPORTUNITY_TRIGGER=1
      export TARGETED_OPPORTUNITY_WORKFLOW_GATE=1
      export TARGETED_OPPORTUNITY_TIMED_FALLBACK=1
      export ENABLE_TARGETED_TASK_FILTER=1
      export TARGETED_REJECT_NAV_TASKS=1
      export ENABLE_TARGETED_LIVE_MICRO_PLANNER=1
      export ENABLE_TARGETED_MICRO_REPAIR=1
      export TARGETED_MICRO_MAX_STEPS="${TARGETED_MICRO_MAX_STEPS:-6}"
      export TARGETED_MICRO_REPAIR_ATTEMPTS="${TARGETED_MICRO_REPAIR_ATTEMPTS:-1}"
      export ENABLE_ACTION_TYPED_GROUNDING=1
      export TARGETED_REJECT_WEAK_GROUNDING=1
    fi
    if [ "$PROFILE" = "online-attention" ] || [ "$PROFILE" = "full-llm" ]; then
      export LLM_PLANNING=1
      # Conditional LLM value rescue on submit failure — rule-based fill first, LLM
      # only after a submit error / equivalence rotation is spent. No-op without a
      # live backend, so it fits online-attention's "rule-first + LLM rescue" design.
      export ENABLE_LLM_VALUE_ESCALATION="${ENABLE_LLM_VALUE_ESCALATION:-1}"
      export ENABLE_PRE_DEEP_LOGIC=0
      export ENABLE_ONLINE_ATTENTION_AUDIT=1
      export ONLINE_ATTENTION_AUDIT_MIN_STEP="${ONLINE_ATTENTION_AUDIT_MIN_STEP:-12}"
      # Breadth-steering defaults (2026-07-05, rebalanced): audit a bit more often
      # and intervene on stall a bit sooner, and BOOST more unexplored URLs — but
      # keep PENALTY light. An earlier over-penalised variant (PENALTY 35 / FAM_ADJ 4
      # / STALL 15) starved the frontier (penalty:boost ~7:1 → 168 dead-ends, stuck
      # at 28%); the win is boosting breadth, not suppressing stalled families.
      export ONLINE_ATTENTION_AUDIT_INTERVAL_SECONDS="${ONLINE_ATTENTION_AUDIT_INTERVAL_SECONDS:-90}"
      export ONLINE_ATTENTION_AUDIT_MIN_NEW_STATES="${ONLINE_ATTENTION_AUDIT_MIN_NEW_STATES:-40}"
      export ONLINE_ATTENTION_AUDIT_MIN_NEW_URLS="${ONLINE_ATTENTION_AUDIT_MIN_NEW_URLS:-8}"
      export ONLINE_ATTENTION_AUDIT_STALL_STEPS="${ONLINE_ATTENTION_AUDIT_STALL_STEPS:-20}"
      export ONLINE_ATTENTION_AUDIT_MAX_URL_BOOSTS="${ONLINE_ATTENTION_AUDIT_MAX_URL_BOOSTS:-5}"
      export ONLINE_ATTENTION_AUDIT_MAX_FAMILY_ADJUSTMENTS="${ONLINE_ATTENTION_AUDIT_MAX_FAMILY_ADJUSTMENTS:-2}"
      export ONLINE_ATTENTION_AUDIT_BOOST_STEPS="${ONLINE_ATTENTION_AUDIT_BOOST_STEPS:-24}"
      export ONLINE_ATTENTION_AUDIT_PENALTY_STEPS="${ONLINE_ATTENTION_AUDIT_PENALTY_STEPS:-20}"
      export ONLINE_ATTENTION_AUDIT_CURRENT_FAMILY_FOCUS_STEPS="${ONLINE_ATTENTION_AUDIT_CURRENT_FAMILY_FOCUS_STEPS:-6}"
    fi
    if [ "$PROFILE" = "full-llm" ]; then
      # full-llm keeps BOTH LLM hooks purely online/conditional. The aligned block
      # above set TARGETED_OPPORTUNITY_TIMED_FALLBACK=1; disable it here so the
      # targeted window stays opportunity-gated (not force-fired on a timer) and does
      # not introduce phasing that would confound the 2x2 with the online audit.
      export TARGETED_OPPORTUNITY_TIMED_FALLBACK=0
    fi
    export ENABLE_EARLY_DEEP_AUDIT=0
    export ENABLE_ADAPTIVE_CANDIDATE_SCORING=1
    export ENABLE_VERIFIED_PROBE=0
    export ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN=0
    export ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN=0
    export ENABLE_DEPTH_PROBE_TOOL=0
    export ENABLE_SUPERVISOR_TOOL=0
    if [ "$AUT" = "gadael" ] && { [ "$PROFILE" = "role-value" ] || [ "$PROFILE" = "aligned-planning" ] || [ "$PROFILE" = "online-attention" ] || [ "$PROFILE" = "full-llm" ]; }; then
      export ROLE_CYCLE_MIN_ELAPSED_SECONDS=300
      export ROLE_CYCLE_MIN_DWELL_STEPS=35
      export ROLE_BLOCKED_FRONTIER_SWITCH_MIN=5
      export BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS=120
      export WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS=120
      export STUCK_VIRTUAL_ROLE_WINDOW_MIN_ELAPSED_SECONDS=720
      export STUCK_VIRTUAL_ROLE_WINDOW_MIN_STALL_STEPS=6
      export STUCK_VIRTUAL_ROLE_WINDOW_BUDGET_SECONDS=180
      export STUCK_VIRTUAL_ROLE_WINDOW_STOP_ON_NO_GAIN=1
      export ENABLE_MEMORY_GUARD="${ENABLE_MEMORY_GUARD:-1}"
      export MEMORY_GUARD_TREE_RSS_MB="${MEMORY_GUARD_TREE_RSS_MB:-2200}"
      export MEMORY_GUARD_HARD_TREE_RSS_MB="${MEMORY_GUARD_HARD_TREE_RSS_MB:-2600}"
      export MEMORY_GUARD_MIN_ELAPSED_SECONDS="${MEMORY_GUARD_MIN_ELAPSED_SECONDS:-45}"
      export MEMORY_GUARD_CHECK_EVERY_STEPS="${MEMORY_GUARD_CHECK_EVERY_STEPS:-1}"
      export MEMORY_GUARD_REBUILD_COOLDOWN_STEPS="${MEMORY_GUARD_REBUILD_COOLDOWN_STEPS:-4}"
      # Rebuild budget + Chromium low-memory flags are AUT-agnostic policy and default
      # globally in main.py (MEMORY_GUARD_MAX_REBUILDS, BROWSER_LOW_MEMORY,
      # BROWSER_V8_MAX_OLD_SPACE_MB); only the RSS ceiling above is Gadael-specific.
      # Override any of them from the environment if a specific run needs to.
      export HISTORY_TRIM_EVERY_STEPS="${HISTORY_TRIM_EVERY_STEPS:-1}"
      export STRUCTURED_OBSERVER_MAX_ELEMENTS="${STRUCTURED_OBSERVER_MAX_ELEMENTS:-60}"
      export BROWSER_HTML_SCOPE="${BROWSER_HTML_SCOPE:-body}"
      export BROWSER_HTML_COMPACT="${BROWSER_HTML_COMPACT:-1}"
      export BROWSER_HTML_MAX_CHARS="${BROWSER_HTML_MAX_CHARS:-200000}"
      export SNAPSHOT_VISIBLE_TEXT_MAX_CHARS="${SNAPSHOT_VISIBLE_TEXT_MAX_CHARS:-12000}"
    fi
    if [ "$PROFILE" = "aligned-planning" ]; then
      echo "[$(date '+%H:%M:%S')] Profile: aligned-planning (grounded short-horizon planning ablation)"
    elif [ "$PROFILE" = "online-attention" ]; then
      echo "[$(date '+%H:%M:%S')] Profile: online-attention (background attention steering ablation)"
    elif [ "$PROFILE" = "full-llm" ]; then
      echo "[$(date '+%H:%M:%S')] Profile: full-llm (2x2 combined: targeted planning + attention audit)"
    else
      echo "[$(date '+%H:%M:%S')] Profile: ${PROFILE} (cheap structural workflow guidance ablation)"
    fi
    ;;
  guided-heavy)
    export ENABLE_ISP=1
    export ENABLE_INTERACTION_TREE=1
    export ENABLE_COT_MUTATIONS=1
    export ENABLE_DELETE_COMMANDER=1
    export ENABLE_KNOWLEDGE_PERSISTENCE=1
    export LLM_CLASSIFY=1
    export LLM_FILL=1
    export ENABLE_LLM_DIAGNOSTIC=1
    export TWO_PHASE=1
    export ENABLE_DEEP_AUDIT=0
    export ENABLE_DEEP_AUDIT_V2=1
    export ENABLE_ACTION_FAILURE_MEMORY=1
    export ENABLE_SIMILARITY_ROUTE_THROTTLING=1
    export ENABLE_ACTIONABILITY_AWARE_EXPLORATION=1
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=1
    export ENABLE_PERIODIC_FAMILY_AUDIT=1
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=1
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=1
    export ENABLE_ADAPTIVE_EXPLORATION_PROFILE=1
    export ENABLE_FRONTIER_PRIORITY_POLICY=1
    export ENABLE_STUCK_FORM_SUBMIT_GUARD=1
    export ENABLE_LARGE_FORM_SUBMIT_FIRST=1
    export ENABLE_SEED_URLS=0
    export ENABLE_PRESEED=0
    export ENABLE_STRUCTURED_OBSERVER=1
    export ENABLE_GRAPH_PLAN_CONTEXT=1
    export ENABLE_WIDGET_INTERACTION_TEACHER=1
    export ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS=1
    export ENABLE_BDD_WORKFLOW_PLANNER=1
    export ENABLE_LOGIC_SENSING_TEMPLATES="${ENABLE_LOGIC_SENSING_TEMPLATES:-1}"
    export ENABLE_LOGIC_SENSING_LLM_ESCALATION="${ENABLE_LOGIC_SENSING_LLM_ESCALATION:-0}"
    export ENABLE_WORKFLOW_SUCCESS_REFLECTION=1
    export ENABLE_WORKFLOW_TODO_LEDGER=1
    export ENABLE_ROLE_VALUE_SWITCHING=1
    export ENABLE_TARGETED_OPPORTUNITY_TRIGGER=1
    export TARGETED_OPPORTUNITY_WORKFLOW_GATE=1
    export ENABLE_TARGETED_TASK_FILTER=1
    export TARGETED_REJECT_NAV_TASKS=1
    export ENABLE_TARGETED_LIVE_MICRO_PLANNER=1
    export ENABLE_TARGETED_MICRO_REPAIR=1
    export ENABLE_ACTION_TYPED_GROUNDING=1
    export TARGETED_REJECT_WEAK_GROUNDING=1
    export ENABLE_ADAPTIVE_CANDIDATE_SCORING=1
    export ENABLE_VERIFIED_PROBE=1
    export ENABLE_VERIFIED_PROBE_LOW_GAIN_COOLDOWN=1
    export ENABLE_VERIFIED_PROBE_PATTERN_COOLDOWN=1
    export ENABLE_SUPERVISOR_TOOL=1
    echo "[$(date '+%H:%M:%S')] Profile: guided-heavy (full guided-agent stack)"
    ;;
  full)
    # Baseline: all ON, no DeepAudit
    echo "[$(date '+%H:%M:%S')] Profile: full (baseline — all features ON)"
    ;;
  full+audit)
    # All ON + DeepAudit
    export ENABLE_DEEP_AUDIT=1
    export TIMEOUT_MIN=${TIMEOUT_MIN:-170}   # 2h + 50min audit headroom
    echo "[$(date '+%H:%M:%S')] Profile: full+audit (all ON + DeepAudit 30min)"
    ;;
  full+v2)
    # All ON + DeepAudit V2 (3-level orchestrator)
    export ENABLE_DEEP_AUDIT_V2=1
    echo "[$(date '+%H:%M:%S')] Profile: full+v2 (all ON + DeepAudit V2 3-Level)"
    ;;
  full+probe)
    # All ON + strict DepthProbe. Use this to test probe as an additive tool.
    export ENABLE_DEPTH_PROBE_TOOL=1
    export ENABLE_DEEP_AUDIT_V2=1
    export DEPTH_PROBE_GATE_MODE=score_and_stall
    echo "[$(date '+%H:%M:%S')] Profile: full+probe (all ON + strict DepthProbe)"
    ;;
  probe-only)
    # Recommended probe experiment: family scores can rank probes, but family steering does not drive exploration.
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    export ENABLE_DEPTH_PROBE_TOOL=1
    export ENABLE_DEEP_AUDIT_V2=1
    export DEPTH_PROBE_GATE_MODE=score_and_stall
    echo "[$(date '+%H:%M:%S')] Profile: probe-only (strict DepthProbe, family steering OFF)"
    ;;
  probe-only+verified)
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    export ENABLE_DEPTH_PROBE_TOOL=1
    export ENABLE_VERIFIED_PROBE=1
    export ENABLE_DEEP_AUDIT_V2=1
    export DEPTH_PROBE_GATE_MODE=score_and_stall
    echo "[$(date '+%H:%M:%S')] Profile: probe-only+verified (strict DepthProbe + VerifiedProbe, family steering OFF)"
    ;;
  verified-only)
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    export ENABLE_DEPTH_PROBE_TOOL=0
    export ENABLE_VERIFIED_PROBE=1
    export ENABLE_DEEP_AUDIT_V2=1
    echo "[$(date '+%H:%M:%S')] Profile: verified-only (VerifiedProbe ON, formal DepthProbe OFF)"
    ;;
  probe-legacy)
    # Compatibility ablation: reproduce the older loose gate where score OR stall could trigger a probe.
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    export ENABLE_DEPTH_PROBE_TOOL=1
    export ENABLE_DEEP_AUDIT_V2=1
    export DEPTH_PROBE_GATE_MODE=score_or_stall
    echo "[$(date '+%H:%M:%S')] Profile: probe-legacy (DepthProbe old loose score-or-stall gate)"
    ;;
  -itree)
    # Remove InteractionTree + CoT mutations
    export ENABLE_INTERACTION_TREE=0
    export ENABLE_COT_MUTATIONS=0
    echo "[$(date '+%H:%M:%S')] Profile: -itree (no InteractionTree, no CoT mutations)"
    ;;
  -dc)
    # Remove Delete Commander
    export ENABLE_DELETE_COMMANDER=0
    echo "[$(date '+%H:%M:%S')] Profile: -dc (no Delete Commander)"
    ;;
  -kb)
    # Remove Knowledge Persistence
    export ENABLE_KNOWLEDGE_PERSISTENCE=0
    echo "[$(date '+%H:%M:%S')] Profile: -kb (no Knowledge Persistence)"
    ;;
  -llm)
    # Remove ALL LLM features → pure rule-based
    export LLM_CLASSIFY=0
    export LLM_FILL=0
    export ENABLE_LLM_DIAGNOSTIC=0
    export TWO_PHASE=0
    export ENABLE_COT_MUTATIONS=0
    echo "[$(date '+%H:%M:%S')] Profile: -llm (no LLM — pure rule-based)"
    ;;
  -isp)
    # Remove ISP negative testing
    export ENABLE_ISP=0
    echo "[$(date '+%H:%M:%S')] Profile: -isp (no ISP negative testing)"
    ;;
  -twophase)
    # Remove Two-Phase state machine
    export TWO_PHASE=0
    echo "[$(date '+%H:%M:%S')] Profile: -twophase (no Two-Phase state machine)"
    ;;
  -family)
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    export ENABLE_WORKFLOW_COMMITMENT_POLICY=0
    echo "[$(date '+%H:%M:%S')] Profile: -family (no family-local/audit/workflow steering)"
    ;;
  -familylocal)
    export ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0
    echo "[$(date '+%H:%M:%S')] Profile: -familylocal (no family-local action policy)"
    ;;
  -familyaudit)
    export ENABLE_PERIODIC_FAMILY_AUDIT=0
    export ENABLE_LLM_FAMILY_AUDIT_REVIEWER=0
    echo "[$(date '+%H:%M:%S')] Profile: -familyaudit (no periodic/LLM family audit)"
    ;;
  -depthprobe)
    export ENABLE_DEPTH_PROBE_TOOL=0
    echo "[$(date '+%H:%M:%S')] Profile: -depthprobe (DepthProbe disabled)"
    ;;
  -verifiedprobe)
    export ENABLE_VERIFIED_PROBE=0
    echo "[$(date '+%H:%M:%S')] Profile: -verifiedprobe (VerifiedProbe disabled)"
    ;;
  -adaptivecandidate)
    export ENABLE_ADAPTIVE_CANDIDATE_SCORING=0
    echo "[$(date '+%H:%M:%S')] Profile: -adaptivecandidate (VerifiedProbe adaptive candidate scoring disabled)"
    ;;
  -deepaudit)
    # Explicit no DeepAudit (same as full for clarity)
    export ENABLE_DEEP_AUDIT=0
    echo "[$(date '+%H:%M:%S')] Profile: -deepaudit (explicit no DeepAudit = full baseline)"
    ;;
  minimal)
    # Minimal: no LLM, no ITree, no DC, no KB
    export LLM_CLASSIFY=0
    export LLM_FILL=0
    export ENABLE_LLM_DIAGNOSTIC=0
    export TWO_PHASE=0
    export ENABLE_COT_MUTATIONS=0
    export ENABLE_INTERACTION_TREE=0
    export ENABLE_DELETE_COMMANDER=0
    export ENABLE_KNOWLEDGE_PERSISTENCE=0
    echo "[$(date '+%H:%M:%S')] Profile: minimal (no LLM, no ITree, no DC, no KB)"
    ;;
  *)
    echo "ERROR: Unknown profile '$PROFILE'."
    echo "Available: dom-baseline | guided-lite | logic-template | reflective-workflow | role-value | aligned-planning | online-attention | state-transition | resource-chain | guided-heavy | full | full+audit | full+v2 | full+probe | probe-only | probe-only+verified | verified-only | probe-legacy | -itree | -dc | -kb | -llm | -isp | -twophase | -deepaudit | -family | -familylocal | -familyaudit | -depthprobe | -verifiedprobe | minimal"
    exit 1
    ;;
esac

# ---- Tag results dir with profile name ----
export ABLATION_PROFILE="$ABLATION_PROFILE_LABEL"
export STRATEGY_NAME="${STRATEGY_NAME:-$ABLATION_PROFILE_LABEL}"
export AUT_ROOT_URL="${AUT_ROOT_URL:-http://${AUT_HOST}:${AUT_PORT}/}"
export AUT_HEALTHCHECK_URL="${AUT_HEALTHCHECK_URL:-$HEALTH_URL}"

echo "[$(date '+%H:%M:%S')] ═══════════════════════════════════════════════════"
echo "[$(date '+%H:%M:%S')]   ABLATION: aut=$AUT  profile=$PROFILE"
echo "[$(date '+%H:%M:%S')]   TIMEOUT=${TIMEOUT_MIN}min  DEEP_AUDIT=${ENABLE_DEEP_AUDIT}"
echo "[$(date '+%H:%M:%S')]   Core: ISP=${ENABLE_ISP} TWO_PHASE=${TWO_PHASE} SIM_ROUTE=${ENABLE_SIMILARITY_ROUTE_THROTTLING} ACT_AWARE=${ENABLE_ACTIONABILITY_AWARE_EXPLORATION} ADAPT=${ENABLE_ADAPTIVE_EXPLORATION_PROFILE}"
echo "[$(date '+%H:%M:%S')]   Family: LOCAL=${ENABLE_FAMILY_LOCAL_EXPLORATION_MODE} PERIODIC_AUDIT=${ENABLE_PERIODIC_FAMILY_AUDIT} LLM_REVIEW=${ENABLE_LLM_FAMILY_AUDIT_REVIEWER} WORKFLOW=${ENABLE_WORKFLOW_COMMITMENT_POLICY}"
echo "[$(date '+%H:%M:%S')]   DepthProbe: ON=${ENABLE_DEPTH_PROBE_TOOL} gate=${DEPTH_PROBE_GATE_MODE} budget=${DEPTH_PROBE_BUDGET_SECONDS}s global=${DEPTH_PROBE_GLOBAL_BUDGET_SECONDS}s max=${DEPTH_PROBE_MAX_CALLS} fail_cd=${DEPTH_PROBE_FAILED_COOLDOWN_STEPS}"
echo "[$(date '+%H:%M:%S')]   VerifiedProbe: ON=${ENABLE_VERIFIED_PROBE} adaptive_candidate=${ENABLE_ADAPTIVE_CANDIDATE_SCORING} budget=${VERIFIED_PROBE_BUDGET_SECONDS}s micro=${VERIFIED_PROBE_MICRO_DEEP_SECONDS}s max=${VERIFIED_PROBE_MAX_GLOBAL} per_family=${VERIFIED_PROBE_MAX_PER_FAMILY} min_signal=${VERIFIED_PROBE_SUCCESS_MIN_SIGNAL} scout=${VERIFIED_PROBE_ENABLE_SCOUT} scout_score=${VERIFIED_PROBE_SCOUT_MIN_CANDIDATE_SCORE} scout_signal=${VERIFIED_PROBE_SCOUT_MIN_SIGNAL} promote=${VERIFIED_PROBE_PROMOTE_TO_DEPTH} promote_gain=${VERIFIED_PROBE_PROMOTE_MIN_GAIN} promote_budget=${VERIFIED_PROBE_PROMOTE_DEPTH_SECONDS}s fail_cd=${VERIFIED_PROBE_FAILURE_COOLDOWN_STEPS}"
echo "[$(date '+%H:%M:%S')]   Observer: structured=${ENABLE_STRUCTURED_OBSERVER} max_elements=${STRUCTURED_OBSERVER_MAX_ELEMENTS} graph_plan=${ENABLE_GRAPH_PLAN_CONTEXT}"
echo "[$(date '+%H:%M:%S')]   WidgetTeacher: ON=${ENABLE_WIDGET_INTERACTION_TEACHER} min_stall=${WIDGET_TEACHER_MIN_STALL_STEPS} outcome_window=${WIDGET_TEACHER_OUTCOME_WINDOW_STEPS} no_gain_cd=${WIDGET_TEACHER_NO_GAIN_COOLDOWN_STEPS} failure_abs=${ENABLE_FAILURE_ABSTRACTION:-1} repair=${ENABLE_FAILURE_REPAIR_POLICY:-1}"
echo "[$(date '+%H:%M:%S')]   WorkflowOpportunity: ON=${ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS} min_stall=${WORKFLOW_OPPORTUNITY_MIN_STALL_STEPS} min_elapsed=${WORKFLOW_OPPORTUNITY_MIN_ELAPSED_SECONDS}s outcome_window=${WORKFLOW_OPPORTUNITY_OUTCOME_WINDOW_STEPS} no_gain_cd=${WORKFLOW_OPPORTUNITY_NO_GAIN_COOLDOWN_STEPS} bdd=${ENABLE_BDD_WORKFLOW_PLANNER} logic_templates=${ENABLE_LOGIC_SENSING_TEMPLATES} logic_llm=${ENABLE_LOGIC_SENSING_LLM_ESCALATION} reflection=${ENABLE_WORKFLOW_SUCCESS_REFLECTION} todo=${ENABLE_WORKFLOW_TODO_LEDGER} todo_max=${WORKFLOW_TODO_MAX_ATTEMPTS} role_value=${ENABLE_ROLE_VALUE_SWITCHING}/${ROLE_SWITCH_VALUE_THRESHOLD} stuck_vrole=${ENABLE_STUCK_VIRTUAL_ROLE_TASKS}/${STUCK_VIRTUAL_ROLE_MIN_STALL_STEPS}/${STUCK_VIRTUAL_ROLE_MAX_TASKS} stuck_window=${STUCK_VIRTUAL_ROLE_WINDOW_MIN_ELAPSED_SECONDS}s/${STUCK_VIRTUAL_ROLE_WINDOW_MIN_STALL_STEPS}/${STUCK_VIRTUAL_ROLE_WINDOW_BUDGET_SECONDS}s stop=${STUCK_VIRTUAL_ROLE_WINDOW_STOP_ON_NO_GAIN} bdd_min_stall=${BDD_WORKFLOW_MIN_STALL_STEPS} bdd_min_elapsed=${BDD_WORKFLOW_MIN_ELAPSED_SECONDS}s bdd_cd=${BDD_WORKFLOW_NO_GAIN_COOLDOWN_STEPS} bdd_strict=${BDD_WORKFLOW_STRICT_OUTCOME} plateau=${ENABLE_PLATEAU_WORKFLOW_TARGETS} plateau_min_stall=${PLATEAU_WORKFLOW_MIN_STALL_STEPS} plateau_cd=${PLATEAU_WORKFLOW_COOLDOWN_STEPS}"
if [ "$AUT" = "gadael" ]; then
  echo "[$(date '+%H:%M:%S')]   GadaelBootstrap: auth=${ENABLE_AUTH_BOOTSTRAP:-0} domain=${ENABLE_GADAEL_DOMAIN_BOOTSTRAP:-0}"
  echo "[$(date '+%H:%M:%S')]   RoleCycle: ON=${ENABLE_ROLE_CYCLE_EXPLORATION:-0} mode=${ROLE_CYCLE_MODE:-stall} roles=${ROLE_CYCLE_ROLES:-} min_step=${ROLE_CYCLE_MIN_STEP:-} min_stall=${ROLE_CYCLE_MIN_STALL_STEPS:-} min_elapsed=${ROLE_CYCLE_MIN_ELAPSED_SECONDS:-}s min_dwell=${ROLE_CYCLE_MIN_DWELL_STEPS:-0} max=${ROLE_CYCLE_MAX_SWITCHES:-} admin_task=${ROLE_CYCLE_ADMIN_FIRST_TASK_SECONDS:-0}s value=${ENABLE_ROLE_VALUE_SWITCHING:-0}/${ROLE_SWITCH_VALUE_THRESHOLD:-5.0}"
fi
echo "[$(date '+%H:%M:%S')]   FrontierPriority: ON=${ENABLE_FRONTIER_PRIORITY_POLICY} early=${FRONTIER_PRIORITY_EARLY_SECONDS}s/${FRONTIER_PRIORITY_EARLY_STEPS}steps stall=${FRONTIER_PRIORITY_STALL_STEPS} cooldown=${FRONTIER_PRIORITY_COOLDOWN_STEPS}"
echo "[$(date '+%H:%M:%S')]   Supervisor: ON=${ENABLE_SUPERVISOR_TOOL} min_stall=${SUPERVISOR_MIN_STALL_STEPS} max=${SUPERVISOR_MAX_CALLS} conf=${SUPERVISOR_MIN_CONFIDENCE} cooldown=${SUPERVISOR_COOLDOWN_STEPS} strict=${ENABLE_SUPERVISOR_STRICT_VERDICT} recovery=${ENABLE_SUPERVISOR_RECOVERY_POLICY} nav=${ENABLE_SUPERVISOR_RECOVERY_NAVIGATE} noop_nav=${ENABLE_SUPERVISOR_NOOP_NAVIGATE} cand_queue=${ENABLE_SUPERVISOR_CANDIDATE_QUEUE} cand_ttl=${SUPERVISOR_CANDIDATE_TTL_STEPS} structured=${ENABLE_SUPERVISOR_STRUCTURED_CANDIDATES} structured_max=${SUPERVISOR_STRUCTURED_MAX_CANDIDATES} parent=${ENABLE_SUPERVISOR_PARENT_CANDIDATES} sibling=${ENABLE_SUPERVISOR_SIBLING_CANDIDATES} frontier=${ENABLE_SUPERVISOR_FRONTIER_CANDIDATES} state=${ENABLE_SUPERVISOR_STATE_CANDIDATES} knowledge=${ENABLE_SUPERVISOR_KNOWLEDGE_CANDIDATES} outcome_guard=${ENABLE_SUPERVISOR_OUTCOME_GUARD} outcome_window=${SUPERVISOR_OUTCOME_WINDOW_STEPS} no_gain_cd=${SUPERVISOR_NO_GAIN_COOLDOWN_STEPS} budget_guard=${ENABLE_SUPERVISOR_BUDGET_GUARD} max_accepts=${SUPERVISOR_MAX_ACCEPTS_PER_WINDOW}/${SUPERVISOR_BUDGET_WINDOW_STEPS} max_family=${SUPERVISOR_MAX_FAMILY_ACCEPTS_PER_WINDOW} nav_repeat=${SUPERVISOR_NAVIGATE_REPEAT} nav_stall=${SUPERVISOR_NAVIGATE_STALL} esc_repeat=${SUPERVISOR_ESCALATE_REPEAT} recovery_cd=${SUPERVISOR_RECOVERY_COOLDOWN_STEPS}"
echo "[$(date '+%H:%M:%S')]   Memory: KB=${ENABLE_KNOWLEDGE_PERSISTENCE} ITree=${ENABLE_INTERACTION_TREE} CoT=${ENABLE_COT_MUTATIONS} DC=${ENABLE_DELETE_COMMANDER}"
echo "[$(date '+%H:%M:%S')]   LLM: classify=${LLM_CLASSIFY} fill=${LLM_FILL} diag=${ENABLE_LLM_DIAGNOSTIC} scoped=${ENABLE_SCOPED_DIFF} scan=${ENABLE_ERROR_SCAN}"
echo "[$(date '+%H:%M:%S')] ═══════════════════════════════════════════════════"

export SKIP_AUT_STARTUP=1
exec bash "${SCRIPT_DIR}/run_aiguide_python.sh"
