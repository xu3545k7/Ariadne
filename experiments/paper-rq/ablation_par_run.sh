#!/bin/bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# N-lane parallel scheduler (N read from output_runs/.max_lanes each loop, default 2).
# Runs at most N AUTs concurrently, never the same AUT twice. Each agent_launcher call uses
# --no-stop-existing so concurrent launchers don't kill each other.
# Covers: cleanbase_r3 (3rd baseline) + Ablation A (profiles) + Ablation C (policy toggles).
cd ${PROJECT_ROOT} || exit 1
source ${PROJECT_ROOT}/key.sh 2>/dev/null
PY=${PROJECT_ROOT}/.venv/bin/python
LOG=${PROJECT_ROOT}/output_runs/ablation_AC_orchestrator.log
LANEF=${PROJECT_ROOT}/output_runs/.max_lanes
log(){ echo "[$(date '+%F %T')] $*" >> "$LOG"; }
lanes(){
  local f; f=$(cat "$LANEF" 2>/dev/null)
  case "$f" in ''|*[!0-9]*) : ;; *) echo "$f"; return;; esac   # explicit override in .max_lanes wins
  # auto: VSCode present -> 2 lanes; VSCode closed (RAM freed) -> 3 lanes
  if pgrep -f "vscode-server|/usr/share/code|[p]ylance|jdt_ws" >/dev/null 2>&1; then echo 2; else echo 3; fi
}

UNITS=(
  "cleanbase_r3|parabank|online-attention||"
  "cleanbase_r3|agilefant|online-attention||"
  "ablA_dombaseline|parabank|dom-baseline||"
  "ablA_dombaseline|agilefant|dom-baseline||"
  "ablA_dombaseline|4gaboards|dom-baseline||"
  "ablA_rolevalue|parabank|role-value||"
  "ablA_rolevalue|agilefant|role-value||"
  "ablA_rolevalue|4gaboards|role-value||"
  "ablA_aligned|parabank|aligned-planning||"
  "ablA_aligned|agilefant|aligned-planning||"
  "ablA_aligned|4gaboards|aligned-planning||"
  "ablA_fullllm|parabank|full-llm||"
  "ablA_fullllm|agilefant|full-llm||"
  "ablA_fullllm|4gaboards|full-llm||"
  "ablA_online4ga|4gaboards|online-attention||"
  "ablC_B3_familylocal|parabank|online-attention|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0"
  "ablC_B3_familylocal|agilefant|online-attention|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0"
  "ablC_B3_familylocal|4gaboards|online-attention|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE|ENABLE_FAMILY_LOCAL_EXPLORATION_MODE=0"
  "ablC_B4_rolecycle|parabank|online-attention|ENABLE_ROLE_VALUE_SWITCHING,ENABLE_ROLE_CYCLE_EXPLORATION|ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0"
  "ablC_B4_rolecycle|agilefant|online-attention|ENABLE_ROLE_VALUE_SWITCHING,ENABLE_ROLE_CYCLE_EXPLORATION|ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0"
  "ablC_B4_rolecycle|4gaboards|online-attention|ENABLE_ROLE_VALUE_SWITCHING,ENABLE_ROLE_CYCLE_EXPLORATION|ENABLE_ROLE_VALUE_SWITCHING=0 ENABLE_ROLE_CYCLE_EXPLORATION=0"
  "ablC_B6_workflowgate|parabank|online-attention|TARGETED_REJECT_NAV_TASKS|TARGETED_REJECT_NAV_TASKS=0"
  "ablC_B6_workflowgate|agilefant|online-attention|TARGETED_REJECT_NAV_TASKS|TARGETED_REJECT_NAV_TASKS=0"
  "ablC_B6_workflowgate|4gaboards|online-attention|TARGETED_REJECT_NAV_TASKS|TARGETED_REJECT_NAV_TASKS=0"
  "ablC_B9_idreuse|4gaboards|online-attention|RESOURCE_ID_REUSE|RESOURCE_ID_REUSE=0"
  "ablC_B11_audit|4gaboards|online-attention|ENABLE_ONLINE_ATTENTION_AUDIT|ENABLE_ONLINE_ATTENTION_AUDIT=0"
  "gadael_online_r1|gadael|online-attention||"
  "gadael_online_r2|gadael|online-attention||"
  "gadael_online_r3|gadael|online-attention||"
)

log "=================================================================="
log "N-lane scheduler pid $$ started. ${#UNITS[@]} units, lanes=$(lanes) (from .max_lanes)."
while pgrep -f "[a]gent_launcher.py" >/dev/null 2>&1; do sleep 15; done

verify_flags(){  # $1=group  $2=regex
  ( local want="$1" re="$2"
    for _ in $(seq 1 45); do
      for pid in $(pgrep -f "python [m]ain.py"); do
        if grep -q "RUN_TAG=$want" /proc/$pid/environ 2>/dev/null; then
          local rt d; rt=$(tr '\0' '\n'</proc/$pid/environ 2>/dev/null|grep '^RUN_TAG=')
          d=$(tr '\0' '\n'</proc/$pid/environ 2>/dev/null|grep -E "^($re)="|tr '\n' ' ')
          log "VERIFY $rt  $d"; return
        fi
      done
      sleep 15
    done ) &
}

declare -A BUSY
declare -a CONS; for i in "${!UNITS[@]}"; do CONS[$i]=0; done
rem(){ local n=0 i; for i in "${!UNITS[@]}"; do [ "${CONS[$i]}" = 0 ] && n=$((n+1)); done; echo $n; }

while [ "$(rem)" -gt 0 ] || [ "${#BUSY[@]}" -gt 0 ]; do
  for a in "${!BUSY[@]}"; do kill -0 "${BUSY[$a]}" 2>/dev/null || unset "BUSY[$a]"; done
  L=$(lanes)
  # Gadael is exclusive: if it is running, launch nothing else this pass.
  [ -n "${BUSY[gadael]}" ] && { sleep 20; continue; }
  while [ "${#BUSY[@]}" -lt "$L" ]; do
    pick=-1
    for i in "${!UNITS[@]}"; do
      [ "${CONS[$i]}" = 1 ] && continue
      a=$(echo "${UNITS[$i]}"|cut -d'|' -f2)
      # Gadael only launches solo (no other AUT currently running)
      [ "$a" = gadael ] && [ "${#BUSY[@]}" -gt 0 ] && continue
      [ -z "${BUSY[$a]}" ] && { pick=$i; break; }
    done
    [ "$pick" -lt 0 ] && break
    # if we picked Gadael, make sure nothing else is running (double-guard)
    ga=$(echo "${UNITS[$pick]}"|cut -d'|' -f2)
    [ "$ga" = gadael ] && [ "${#BUSY[@]}" -gt 0 ] && break
    IFS='|' read -r group aut prof override flags <<< "${UNITS[$pick]}"
    log ">>> START $group / $aut  profile=$prof  ${override:+override=$override}"
    [ -n "$override" ] && verify_flags "$group" "$(echo "$override"|tr ',' '|')"
    if [ -n "$override" ]; then
      ( env AGENT_LAUNCHER_ENV_OVERRIDE="$override" $flags "$PY" agent_launcher.py \
          --launch-mode sequential --no-stop-existing --profile "$prof" \
          --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$group" "$aut"; \
        log "<<< DONE $group / $aut (exit $?)" ) >> "$LOG" 2>&1 &
    else
      ( "$PY" agent_launcher.py --launch-mode sequential --no-stop-existing --profile "$prof" \
          --rule-min 60 --planning-min 0 --deep-min 0 --group-id "$group" "$aut"; \
        log "<<< DONE $group / $aut (exit $?)" ) >> "$LOG" 2>&1 &
    fi
    BUSY[$aut]=$!
    CONS[$pick]=1
    [ "$aut" = gadael ] && break   # Gadael runs alone; add nothing else this pass
    sleep 10
  done
  sleep 20
done
log "ALL ABLATION AC DONE."
