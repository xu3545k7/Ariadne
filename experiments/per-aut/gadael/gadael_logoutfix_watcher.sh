#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd ${PROJECT_ROOT}
LOG=output_runs/gadael_logoutfix.log
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }
log "watcher started, waiting for VSCode to close..."
for _ in $(seq 1 720); do
  pgrep -f "vscode-server|/usr/share/code|[c]ode-server|/usr/share/code/code" >/dev/null 2>&1 || break
  sleep 10
done
sleep 30
log "VSCode gone. free RAM: $(free -m | awk 'NR==2{print $7"MB"}'). launching logout-FIX run (domain bootstrap ON)."
source ${PROJECT_ROOT}/key.sh 2>/dev/null
env ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
    MEMORY_GUARD_TREE_RSS_MB=5500 MEMORY_GUARD_HARD_TREE_RSS_MB=6500 \
    ${PROJECT_ROOT}/.venv/bin/python agent_launcher.py --launch-mode sequential --no-stop-existing \
      --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 \
      --group-id gadael_logoutfix gadael >> "$LOG" 2>&1
log "run finished (exit $?)."
