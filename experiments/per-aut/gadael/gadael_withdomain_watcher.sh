#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
cd ${PROJECT_ROOT}
LOG=output_runs/gadael_withdomain.log
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }
log "watcher started, waiting for VSCode to close..."
for _ in $(seq 1 720); do
  pgrep -f "vscode-server|/usr/share/code|[c]ode-server|/usr/share/code/code" >/dev/null 2>&1 || break
  sleep 10
done
sleep 30
log "VSCode gone. free RAM: $(free -m | awk 'NR==2{print $7"MB"}'). launching WITH-domain-bootstrap run (default config)."
source ${PROJECT_ROOT}/key.sh 2>/dev/null
# 關鍵：AUTH_BOOTSTRAP=1 + DOMAIN_BOOTSTRAP=1 (預設可登入 account 使用者)，不再關掉
env ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
    MEMORY_GUARD_TREE_RSS_MB=5500 MEMORY_GUARD_HARD_TREE_RSS_MB=6500 \
    ${PROJECT_ROOT}/.venv/bin/python agent_launcher.py --launch-mode sequential --no-stop-existing \
      --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 \
      --group-id gadael_withdomain gadael >> "$LOG" 2>&1
log "run finished (exit $?)."
