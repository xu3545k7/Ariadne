#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Faveo 30-min headed deep audit with LLM enabled
set -euo pipefail

source ${PROJECT_ROOT}/key.sh

export AUT_NAME=faveo
export AUT_PORT=3003
export AUT_HOST=localhost
export CONTAINER_NAME="docker-faveo_helpdesk_with_coverage_3003-1"
export AUT_IMAGE="ntutselab/faveo_helpdesk_with_coverage"
export ISTANBUL_COVERAGE_URL="http://localhost:3006"
export PYTHON_BIN="${PROJECT_ROOT}/.venv/bin/python"
export HEADED_MODE=1
export TIMEOUT_MIN=30
export ENABLE_DEEP_AUDIT=1
export DEEP_AUDIT_SECONDS=900
export ENABLE_LLM_DIAGNOSTIC=1
export LLM_CLASSIFY=1
export LLM_FILL=1
export LLM_PROVIDER=openai
export LLM_MODEL=gpt-4o-mini
export PLAYWRIGHT_SLOW_MO=50

echo "=== Faveo Deep Audit Launch ==="
echo "  OPENAI_API_KEY: ${OPENAI_API_KEY:0:12}..."
echo "  MODEL: $LLM_MODEL"
echo "  DEEP_AUDIT: $ENABLE_DEEP_AUDIT (${DEEP_AUDIT_SECONDS}s)"
echo "  LLM_CLASSIFY=$LLM_CLASSIFY LLM_FILL=$LLM_FILL"
echo "  HEADED: $HEADED_MODE"
echo "  TIMEOUT: ${TIMEOUT_MIN}min"
echo ""

cd "$(dirname "$0")"
exec bash run_aiguide_python.sh
