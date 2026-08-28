#!/usr/bin/env bash
PROJECT_ROOT="$(git -C "$(dirname "${BASH_SOURCE[0]}")" rev-parse --show-toplevel)"
# Wait for VSCode to fully exit, then run the Gadael datepicker-fix confirmation run.
# Launch detached:  setsid nohup ./watch_and_run_gadael.sh &
set -u

BASE=${PROJECT_ROOT}
LOG=$BASE/gadael_dpfix19.log          # repo path on purpose: /tmp is wiped by reboot
PY=${PROJECT_ROOT}/.venv/bin/python
GROUP=gadael_dpfix19

# Match on the resolved executable, not the cmdline: a `pgrep -f /snap/code/` would
# also hit any shell whose arguments merely mention that path (this script's own
# launcher included).
vscode_running() {
    local p
    for p in $(pgrep -u "$USER" code 2>/dev/null); do
        if readlink -f "/proc/$p/exe" 2>/dev/null | grep -q "^/snap/code/"; then return 0; fi
    done
    return 1
}

exec >>"$LOG" 2>&1
echo "=================================================================="
echo "watcher up $(date -Is) pid=$$ — waiting for VSCode to exit"

# Require VSCode to be gone on 3 consecutive checks, so a transient restart
# during shutdown doesn't trip the launch early.
gone=0
while [ "$gone" -lt 3 ]; do
    if vscode_running; then gone=0; else gone=$((gone + 1)); fi
    sleep 15
done

echo "VSCode gone $(date -Is) — 45s grace for its children to die"
sleep 45
free -m | head -2

cd "$BASE" || exit 1
docker compose -f docker/temac_candidates/gadael_candidate_3201.yml down >/dev/null 2>&1

echo "launching run $(date -Is)"
# Clean dpfix8 config: require_approval auto-approves → consumption logic runs on
# submit. Manager-approval / resource-chain / LLM-diagnostic experiments reverted
# (they regressed server-source); the datepicker + overlay + cooldown fixes stay.
env ENABLE_AUTH_BOOTSTRAP=1 ENABLE_GADAEL_DOMAIN_BOOTSTRAP=1 \
    MEMORY_GUARD_TREE_RSS_MB=5500 MEMORY_GUARD_HARD_TREE_RSS_MB=6500 \
    "$PY" agent_launcher.py --launch-mode sequential --no-stop-existing \
    --profile online-attention --enable-role-cycle-exploration \
    --rule-min 60 --planning-min 0 --deep-min 0 \
    --group-id "$GROUP" gadael
echo "run exited rc=$? $(date -Is)"

# Post-run verdict: server-source is the TEMAC-comparable scope, full-app inflates
# gadael with client-side public/ JS. Baseline to beat: 1749 = 38.24% server-source.
"$PY" - <<'EOF'
import glob, json, os, re
from collections import Counter
dirs = sorted(glob.glob("results/2026*/gadael/*"), key=os.path.getmtime)
if dirs:
    d = dirs[-1]
    print(f"\n===== VERDICT: {os.path.basename(d)}")
    try:
        s = json.load(open(os.path.join(d, "logs", "coverage.json")))["summary"]
    except Exception as e:
        print("  no coverage.json:", e); raise SystemExit
    ss = s.get("server_source_scope") or {}
    print(f"  full-app      {s.get('line_coverage_rate')}%  ({s.get('covered_lines')}/{s.get('total_lines')})")
    print(f"  server-source {ss.get('line_coverage_rate')}%  ({ss.get('covered_lines')}/{ss.get('total_lines')})  <-- the number that counts")
    print(f"  baseline 1749 38.24%  (3558/9305)")
    sm = os.path.join(d, "webgraph", "site_map.json")
    if os.path.exists(sm):
        r = Counter(re.findall(r'#/[A-Za-z0-9/_-]+', open(sm).read()))
        acct = sum(c for k, c in r.items() if k.startswith("#/account"))
        print(f"  account route hits = {acct}  (0 => role cycling never reached the leave workflow)")
EOF
grep -c "DatepickerSweep" "$LOG" | sed 's/^/DatepickerSweep hits in log: /'
echo "watcher done $(date -Is)"
