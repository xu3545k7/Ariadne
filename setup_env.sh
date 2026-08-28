#!/usr/bin/env bash
# =============================================================================
# setup_env.sh — one-command environment setup for aiguide_standalone
#
#   ./setup_env.sh                    install core deps + Chromium into the
#                                     current Python, then verify
#   ./setup_env.sh --venv             create ./.venv first and install there
#   ./setup_env.sh --with-dev         also install pytest
#   ./setup_env.sh --with-docs        also install python-docx (thesis scripts)
#   ./setup_env.sh --with-optional    also install the Gemini backend
#   ./setup_env.sh --all              core + dev + docs + optional
#   ./setup_env.sh --pull-auts        additionally pull/build the AUT images
#   ./setup_env.sh --check            verify only, install nothing
#
# Idempotent: safe to re-run. Never touches an existing key.sh.
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${SCRIPT_DIR}"

USE_VENV=0
WITH_DEV=0
WITH_DOCS=0
WITH_OPTIONAL=0
PULL_AUTS=0
CHECK_ONLY=0
SKIP_BROWSER=0

for arg in "$@"; do
  case "$arg" in
    --venv)          USE_VENV=1 ;;
    --with-dev)      WITH_DEV=1 ;;
    --with-docs)     WITH_DOCS=1 ;;
    --with-optional) WITH_OPTIONAL=1 ;;
    --all)           WITH_DEV=1; WITH_DOCS=1; WITH_OPTIONAL=1 ;;
    --pull-auts)     PULL_AUTS=1 ;;
    --check)         CHECK_ONLY=1 ;;
    --skip-browser)  SKIP_BROWSER=1 ;;
    -h|--help)       sed -n '3,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $arg  (try --help)" >&2; exit 2 ;;
  esac
done

info() { printf '\033[1;36m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[warn]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[fail]\033[0m %s\n' "$*" >&2; exit 1; }

# ---------------------------------------------------------------------------
# 1. Pick the Python interpreter
# ---------------------------------------------------------------------------
pick_python() {
  # Must match the chain in run_aiguide_python.sh / env_paths.py, otherwise we
  # install into one interpreter and the run scripts use another.
  if [[ -n "${PYTHON_BIN:-}" && -x "${PYTHON_BIN}" ]]; then echo "${PYTHON_BIN}"; return; fi
  if [[ -n "${AIGUIDE_PYTHON:-}" && -x "${AIGUIDE_PYTHON}" ]]; then echo "${AIGUIDE_PYTHON}"; return; fi
  if [[ -x "${SCRIPT_DIR}/.venv/bin/python" ]]; then echo "${SCRIPT_DIR}/.venv/bin/python"; return; fi
  for cand in python3 python; do
    if command -v "$cand" >/dev/null 2>&1; then command -v "$cand"; return; fi
  done
  die "no python3 found on PATH"
}

PY="$(pick_python)"

version_ok() {
  "$1" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 10) else 1)' 2>/dev/null
}

if ! version_ok "${PY}"; then
  die "$(${PY} --version 2>&1) is too old — aiguide_standalone needs Python >= 3.10.
       Install a newer Python and re-run, or point at one:  AIGUIDE_PYTHON=/path/to/python3.12 ./setup_env.sh --venv"
fi

if [[ "${CHECK_ONLY}" -eq 1 ]]; then
  exec "${PY}" "${SCRIPT_DIR}/check_env.py"
fi

# ---------------------------------------------------------------------------
# 2. Optional virtualenv
# ---------------------------------------------------------------------------
if [[ "${USE_VENV}" -eq 1 ]]; then
  if [[ ! -x "${SCRIPT_DIR}/.venv/bin/python" ]]; then
    info "Creating virtualenv at ${SCRIPT_DIR}/.venv"
    "${PY}" -m venv "${SCRIPT_DIR}/.venv" \
      || die "venv creation failed — on Debian/Ubuntu: sudo apt install python3-venv"
  else
    info "Reusing existing virtualenv at ${SCRIPT_DIR}/.venv"
  fi
  PY="${SCRIPT_DIR}/.venv/bin/python"
fi

info "Using interpreter: ${PY}  ($(${PY} --version 2>&1))"

# ---------------------------------------------------------------------------
# 3. Python packages
# ---------------------------------------------------------------------------
info "Upgrading pip"
"${PY}" -m pip install --quiet --upgrade pip >/dev/null

REQ_ARGS=(-r "${SCRIPT_DIR}/requirements.txt")
[[ "${WITH_DEV}" -eq 1 ]]      && REQ_ARGS+=(-r "${SCRIPT_DIR}/requirements-dev.txt")
[[ "${WITH_DOCS}" -eq 1 ]]     && REQ_ARGS+=(-r "${SCRIPT_DIR}/requirements-docs.txt")
[[ "${WITH_OPTIONAL}" -eq 1 ]] && REQ_ARGS+=(-r "${SCRIPT_DIR}/requirements-optional.txt")

info "Installing Python dependencies"
"${PY}" -m pip install "${REQ_ARGS[@]}"

# ---------------------------------------------------------------------------
# 4. Playwright browser
# ---------------------------------------------------------------------------
if [[ "${SKIP_BROWSER}" -eq 1 ]]; then
  info "Skipping browser download (--skip-browser)"
else
  info "Installing Chromium for Playwright (only Chromium is used)"
  # --with-deps needs root for the OS libraries; fall back to a plain install
  # and tell the user what to run manually if it is unavailable.
  if [[ "$(id -u)" -eq 0 ]]; then
    "${PY}" -m playwright install --with-deps chromium
  elif command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    "${PY}" -m playwright install --with-deps chromium
  else
    "${PY}" -m playwright install chromium
    warn "System libraries were not installed (no passwordless sudo)."
    warn "If Chromium fails to launch, run:  sudo ${PY} -m playwright install-deps chromium"
  fi
fi

# ---------------------------------------------------------------------------
# 5. API key file
# ---------------------------------------------------------------------------
KEY_FILE="${AIGUIDE_KEY_FILE:-${REPO_ROOT}/key.sh}"
KEY_EXAMPLE="${REPO_ROOT}/key.sh.example"
if [[ -f "${KEY_FILE}" ]]; then
  info "API key file present: ${KEY_FILE}"
elif [[ -f "${KEY_EXAMPLE}" ]]; then
  cp "${KEY_EXAMPLE}" "${KEY_FILE}"
  chmod 600 "${KEY_FILE}"
  warn "Created ${KEY_FILE} from the template — edit it and put your real OPENAI_API_KEY in."
else
  warn "No ${KEY_FILE} and no template found; export OPENAI_API_KEY yourself before running."
fi

# ---------------------------------------------------------------------------
# 6. Optional: AUT container images
# ---------------------------------------------------------------------------
if [[ "${PULL_AUTS}" -eq 1 ]]; then
  if ! command -v docker >/dev/null 2>&1; then
    warn "docker not found — skipping AUT images"
  else
    for image in \
      ntutselab/timeoff_management_with_coverage \
      ntutselab/keystonejs_with_coverage \
      ntutselab/mern_forum_app \
      ntutselab/mongo
    do
      info "docker pull ${image}"
      docker pull "${image}" || warn "pull failed: ${image}"
    done
    warn "nodebb / petclinic / faveo / phpmyadmin images are built locally from docker/ —"
    warn "the run scripts build them on first use (AUT_BUILD_ON_START=1)."
  fi
fi

# ---------------------------------------------------------------------------
# 7. Verify
# ---------------------------------------------------------------------------
echo
info "Verifying environment"
set +e
"${PY}" "${SCRIPT_DIR}/check_env.py"
rc=$?
set -e

echo
if [[ "${USE_VENV}" -eq 1 ]]; then
  info "Activate the venv with:  source ${SCRIPT_DIR}/.venv/bin/activate"
  info "Or point the run scripts at it:  export PYTHON_BIN=${PY}"
fi
if [[ ${rc} -eq 0 ]]; then
  info "Setup complete. Next:  source ${KEY_FILE} && ./run_aiguide_python.sh"
else
  warn "Setup finished with unresolved items — see the FAIL lines above."
fi
exit ${rc}
