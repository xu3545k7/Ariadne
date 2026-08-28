#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Short instrumented gadael run: STEP_TIMING=1 logs per-op ms (wait/html/text/nodes/LLM) so we
# can see exactly where the ~30s/step goes. Short duration (rule-min 8) — just need the breakdown.
set -u
BASE=${PROJECT_ROOT}; PY=${PROJECT_ROOT}/.venv/bin/python
LOG=$BASE/gadael_timing.log
exec >>"$LOG" 2>&1
source ${PROJECT_ROOT}/key.sh 2>/dev/null || true
echo "=== gadael timing up $(date -Is) pid=$$ — waiting for VSCode + idle ==="
vscode_running() { local p; for p in $(pgrep -u "$USER" code 2>/dev/null); do readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/" && return 0; done; return 1; }
agent_up() { pgrep -u "$USER" -f "agent_launcher.py" >/dev/null 2>&1; }
gone=0; while [ "$gone" -lt 3 ]; do if vscode_running; then gone=0; else gone=$((gone+1)); fi; sleep 15; done
while agent_up; do sleep 30; done
echo "VSCode gone $(date -Is)"; sleep 30; cd "$BASE"||exit 1
env STEP_TIMING=1 MEMORY_GUARD_TREE_RSS_MB=7000 MEMORY_GUARD_HARD_TREE_RSS_MB=13000 \
    "$PY" agent_launcher.py --launch-mode sequential --no-stop-existing --profile online-attention \
    --rule-min 8 --planning-min 0 --deep-min 0 --max-steps 25 --group-id gtiming gadael
echo "=== DONE $(date -Is) ==="
