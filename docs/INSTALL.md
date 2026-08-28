# Installing aiguide_standalone

## TL;DR

```bash
cd aiguide_standalone
./setup_env.sh --venv          # deps + Chromium into ./.venv, then verify
nano key.sh                    # paste your OPENAI_API_KEY
source ./key.sh
./run_aiguide_python.sh        # first run: TimeOff on port 3001
```

`setup_env.sh` is idempotent — re-run it any time. It never overwrites an
existing `key.sh`.

---

## What the agent needs

| Layer | Requirement | Installed by |
|---|---|---|
| Python | >= 3.10 | you (system package / conda / pyenv) |
| Python packages | playwright, openai, bs4, lxml, psutil, matplotlib, networkx, pillow | `setup_env.sh` |
| Browser | Chromium (Playwright build) + its system libs | `setup_env.sh` |
| AUT hosting | Docker Engine + Compose v2, `curl` | you |
| LLM access | an OpenAI API key in `key.sh` | you |
| GUI launcher (optional) | tkinter + a display | your distro (`python3-tk`) |

Only Chromium is downloaded — the code never uses Firefox or WebKit.

---

## Setup options

```bash
./setup_env.sh                  # install into the current Python
./setup_env.sh --venv           # create ./.venv and install there (recommended)
./setup_env.sh --all            # core + dev (pytest) + docs (python-docx) + Gemini
./setup_env.sh --with-dev       # add pytest
./setup_env.sh --with-docs      # add python-docx for the docs/ thesis scripts
./setup_env.sh --with-optional  # add the Gemini backend
./setup_env.sh --pull-auts      # also docker pull the ntutselab/* AUT images
./setup_env.sh --check          # verify only, install nothing
./setup_env.sh --skip-browser   # skip the Chromium download
```

Pick the interpreter explicitly when the default is wrong:

```bash
AIGUIDE_PYTHON=/usr/bin/python3.12 ./setup_env.sh --venv
```

### Manual equivalent

```bash
python3 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
playwright install chromium --with-deps
python check_env.py
```

---

## Which interpreter the run scripts use

`run_aiguide_python.sh`, `launcher.py` and `parallel_env.py` all resolve
`PYTHON_BIN` the same way, first match wins:

1. `PYTHON_BIN` already exported
2. `AIGUIDE_PYTHON`
3. `aiguide_standalone/.venv/bin/python`
4. the Python interpreter currently running the launcher
5. `python3` on `PATH`

So `./setup_env.sh --venv` is enough — nothing else needs configuring. To force
a specific one: `export PYTHON_BIN=/path/to/python`.

---

## API keys

Keys live in `key.sh` at the repository root:

```bash
touch key.sh
chmod 600 key.sh
# edit key.sh, set OPENAI_API_KEY_gpt_4o_mini
```

`setup_env.sh` creates it from the template automatically if it is missing.

Two ways it gets used, both supported:

- `source ./key.sh` before running a script;
- `launcher.py` / `parallel_env.py` source it themselves and pick up every
  `*_API_KEY` — so the GUI works without a pre-sourced shell.

Point elsewhere with `AIGUIDE_KEY_FILE=/path/to/key.sh`.

For Gemini instead of OpenAI: `pip install -r requirements-optional.txt`, then
set `LLM_PROVIDER=gemini` and `GOOGLE_API_KEY`.

---

## Docker and the AUTs

Each application under test runs as a container with a coverage-instrumented
build. The compose files live in `docker/`.

```bash
docker pull ntutselab/timeoff_management_with_coverage   # or ./setup_env.sh --pull-auts
```

| AUT | Port | Image source |
|---|---|---|
| timeoff | 3001 | `ntutselab/timeoff_management_with_coverage` (Docker Hub) |
| keystonejs | 3002 | `ntutselab/keystonejs_with_coverage` (Docker Hub) |
| mern | 3004 | `ntutselab/mern_forum_app` (Docker Hub) |
| nodebb | 4567 | built locally from `docker/` |
| petclinic | 8080 | built locally from `docker/petclinic/` |
| faveo | 3003 | built locally from `docker/faveo/` |
| phpmyadmin | 3100 | built locally from `docker/phpmyadmin/` |

The run scripts start the right container themselves; set
`AUT_BUILD_ON_START=1` for the locally built ones on first use, or
`SKIP_AUT_STARTUP=1` if you already have it running.

> `docker/petclinic/spring-petclinic.jar` and the JaCoCo jars are build outputs
> and are not in git — rebuild them from the PetClinic source if you need that AUT.

---

## Verifying

```bash
python check_env.py            # full report with a fix line per problem
python check_env.py --quiet    # problems only
```

Exit code 0 means every required item is present. It checks the interpreter,
each package, the Chromium download, tkinter/display, the Docker daemon and
Compose, the compose files and local AUT images, and the key file.

---

## Running

```bash
source ./key.sh

./run_aiguide_python.sh                      # single run (defaults to timeoff)
AUT_NAME=nodebb AUT_PORT=4567 ./run_aiguide_python.sh
python agent_launcher.py --help              # CLI launcher, parallel runs
python agent_launcher.py                     # Tkinter GUI (needs a display)
```

Results land in `results/` and `output_runs/` inside this directory; both are
gitignored.

---

## Troubleshooting

**`ModuleNotFoundError: playwright`** — the run script picked a different
interpreter than the one you installed into. Check `python check_env.py` and
set `export PYTHON_BIN=$(pwd)/.venv/bin/python`.

**Chromium fails to launch / missing shared libraries** — the OS libs were not
installed (no passwordless sudo during setup):
`sudo $(pwd)/.venv/bin/python -m playwright install-deps chromium`.

**`ModuleNotFoundError: No module named 'aiguide_standalone'` when running
tests** — run pytest from the parent directory:
`cd .. && python -m pytest aiguide_standalone/tests/ -q`.

**`tkinter` missing** — `sudo apt install python3-tk`, or under conda
`conda install tk`. Only the GUI needs it; CLI runs are unaffected.

**Docker permission denied** — `sudo usermod -aG docker $USER`, then log out
and back in.

**401 from the LLM** — a stale `OPENAI_API_KEY` in your shell shadowing
`key.sh`. `unset OPENAI_API_KEY && source ./key.sh`. The launchers prefer the
model-specific `OPENAI_API_KEY_<model>` entry for exactly this reason.
