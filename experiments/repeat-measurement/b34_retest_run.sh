#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# B3 (family-local) + B4 (role-cycle) re-test via AGENT_LAUNCHER_ENV_FORCE (last-mile force).
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/b34_retest.log
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }
lanes(){ if pgrep -f "vscode-server|/usr/share/code|[p]ylance|jdt_ws" >/dev/null 2>&1; then echo 2; else echo 3; fi; }
# group|aut|FORCE(space-sep K=V)|verifyregex
UNITS=(
 "ablC_B3v2_familylocal|parabank|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE"
 "ablC_B3v2_familylocal|agilefant|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE"
 "ablC_B3v2_familylocal|4gaboards|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE"
 "ablC_B4v2_rolecycle|parabank|ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0|ENABLE_ROLE_VALUE_SWITCHING|ENABLE_ROLE_CYCLE_EXPLORATION"
 "ablC_B4v2_rolecycle|agilefant|ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0|ENABLE_ROLE_VALUE_SWITCHING|ENABLE_ROLE_CYCLE_EXPLORATION"
 "ablC_B4v2_rolecycle|4gaboards|ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0|ENABLE_ROLE_VALUE_SWITCHING|ENABLE_ROLE_CYCLE_EXPLORATION"
)
log "=================================================================="
log "B3/B4 re-test (ENV_FORCE) pid $$. ${#UNITS[@]} units."
while pgrep -f "[a]gent_launcher.py" >/dev/null 2>&1; do sleep 15; done
verify(){ ( local g="$1"; for _ in $(seq 1 45); do for pid in $(pgrep -f "python [m]ain.py"); do
  if grep -q "RUN_TAG=$g" /proc/$pid/environ 2>/dev/null; then
    rt=$(tr '\0' '\n'</proc/$pid/environ 2>/dev/null|grep '^RUN_TAG=')
    dd=$(tr '\0' '\n'</proc/$pid/environ 2>/dev/null|grep -E "^(ENABLE_FAMILY_LOCAL_EXPLORATION_MODE|ENABLE_ROLE_VALUE_SWITCHING|ENABLE_ROLE_CYCLE_EXPLORATION)="|tr '\n' ' ')
    log "VERIFY $rt  $dd"; return; fi; done; sleep 15; done ) & }
declare -A BUSY; declare -a CONS; for i in "${!UNITS[@]}"; do CONS[$i]=0; done
rem(){ local n=0 i; for i in "${!UNITS[@]}"; do [ "${CONS[$i]}" = 0 ] && n=$((n+1)); done; echo $n; }
while [ "$(rem)" -gt 0 ] || [ "${#BUSY[@]}" -gt 0 ]; do
  for a in "${!BUSY[@]}"; do kill -0 "${BUSY[$a]}" 2>/dev/null || unset "BUSY[$a]"; done
  L=$(lanes)
  while [ "${#BUSY[@]}" -lt "$L" ]; do
    pick=-1; for i in "${!UNITS[@]}"; do [ "${CONS[$i]}" = 1 ] && continue; a=$(echo "${UNITS[$i]}"|cut -d'|' -f2); [ -z "${BUSY[$a]}" ] && { pick=$i; break; }; done
    [ "$pick" -lt 0 ] && break
    group=$(echo "${UNITS[$pick]}"|cut -d'|' -f1); aut=$(echo "${UNITS[$pick]}"|cut -d'|' -f2); force=$(echo "${UNITS[$pick]}"|cut -d'|' -f3)
    log ">>> START $group / $aut  FORCE[$force]"
    verify "$group"
    ( env AGENT_LAUNCHER_ENV_FORCE="$force" "$PY" agent_launcher.py --launch-mode sequential --no-stop-existing \
        --profile online-attention --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$group" "$aut"; \
      log "<<< DONE $group / $aut (exit $?)" ) >> "$LOG" 2>&1 &
    BUSY[$aut]=$!; CONS[$pick]=1; sleep 10
  done
  sleep 20
done
log "ALL B34v2 RETEST DONE."
