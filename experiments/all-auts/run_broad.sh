#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# One-key launch for the online-attention variants. Sources key.sh so the LLM key is
# live (avoids the 401 contamination), then runs via agent_launcher.
#
# Usage:
#   ./run_broad.sh [aut ...]                                  # default: online-attention-broad
#   ./run_broad.sh -p online-attention-broad+role parabank agilefant   # + role cycling
#   ./run_broad.sh -p online-attention parabank              # form-focus variant
set -e
cd "$(dirname "$0")"

PROFILE="online-attention-broad"
if [ "$1" = "-p" ]; then
    PROFILE="$2"; shift 2
fi
AUTS="${*:-parabank}"

# Live API key (model-specific key survives; see parallel_env _env_or_value fix)
[ -f ${PROJECT_ROOT}/key.sh ] && source ${PROJECT_ROOT}/key.sh

echo "launching profile='$PROFILE' for: $AUTS  (60-min budget)"

exec python3 agent_launcher.py \
    --launch-mode sequential \
    --profile "$PROFILE" \
    --rule-min 60 --planning-min 0 --deep-min 0 \
    $AUTS
