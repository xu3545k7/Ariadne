# aiguide_standalone

An LLM-driven agent that explores a running web application on its own and
measures how much of that application's code it managed to execute. You point it
at a URL; it logs in, finds the forms, fills them, submits them, follows what it
discovers, and reports line and branch coverage collected from inside the
application under test (AUT).

It is given no site map, no route list and no hand-written script.

**Handing this project over?** [DOCS.md](docs/DOCS.md) maps every document to current / reference / historical, and lists the three things newcomers trip over.

---

## 1. Install the environment

```bash
cd aiguide_standalone
./setup_env.sh --venv
```

That creates `./.venv`, installs the Python packages, downloads Chromium and its
system libraries, and verifies the result. It is idempotent — re-run it any time
something looks wrong. It never overwrites an existing `key.sh`.

You need these yourself first:

| | | |
|---|---|---|
| Python | >= 3.10 | system package, conda, or pyenv |
| Docker | Engine + Compose v2 | your distro |
| An OpenAI API key | | step 2 |

To check at any point what is present and what is missing:

```bash
./check_env.py
```

It prints each requirement with a pass/fail and the exact command that fixes a
failure. Detail on manual setup, choosing a different interpreter, and pulling
the AUT images: **[INSTALL.md](docs/INSTALL.md)**.

---

## 2. Set up your API key

Keys live in `key.sh` at the repository root. `setup_env.sh` creates it from
the template if one is available; otherwise:

```bash
touch key.sh
chmod 600 key.sh
nano key.sh
```

Fill in the key for the model you intend to use:

```bash
export OPENAI_API_KEY_gpt_4o_mini="sk-..."     # default model
export OPENAI_API_KEY_gpt_5_mini="sk-..."      # only if you switch to it
export OPENAI_MODEL="${OPENAI_MODEL:-gpt-4o-mini}"
```

Keys are **per model** on purpose: the launchers prefer
`OPENAI_API_KEY_<model slug>`, so a stale `OPENAI_API_KEY` left in your shell
cannot silently shadow the right one. `key.sh` then derives the unified
`OPENAI_API_KEY` from whichever `OPENAI_MODEL` is set.

Two ways it reaches a run, both fine:

- `source ./key.sh` in your shell before running anything on the command line;
- the GUI launcher and `parallel_env.py` source it themselves, so **the GUI
  needs no pre-sourced shell**.

Keeping it somewhere else: `export AIGUIDE_KEY_FILE=/path/to/key.sh`.
Using Gemini instead: `pip install -r requirements-optional.txt`, then set
`LLM_PROVIDER=gemini` and `GOOGLE_API_KEY`. Never commit a filled-in `key.sh`.

---

## 3. Open the launcher

```bash
python launcher.py
```

A desktop entry is also provided (`AgentLauncher.desktop`). The launcher needs
tkinter and a display; on a headless machine skip to
[section 5](#5-running-from-the-command-line).

If a run is already in progress — or finished recently — it offers to attach to
it instead of starting fresh, so you can reopen the launcher mid-run and keep
watching.

---

## 4. What the launcher does

### Target and feature toggles

![Launcher, top](docs/images/launcher_main.png)

**TARGET APPLICATION** picks the AUT. Port and coverage tool fill in
automatically, and the line underneath tells you which applications are
benchmark-comparable and which are coverage-ready.

**FEATURE TOGGLES** is the ablation surface — every strategy the agent can use,
grouped and individually switchable:

| Group | What lives there |
|---|---|
| Core Exploration | negative testing, state machine, failure memory, route throttling, frontier priority |
| Family & Workflow | family-local mode, periodic audit, commitment policy, opportunity actions |
| Memory & Replay | interaction tree, CoT mutations, delete commander, knowledge persistence |
| LLM Reasoning | classify, fill, diagnostic |
| Audit & Probe | deep audit, candidate scoring, probe cooldowns, supervisor verifier |
| Observer & Structure | structured observer, GraphPlan context, widget interaction teacher |
| Task Planning | BDD workflow planner, logic sensing templates |
| Bootstrap & Access | seed URLs, content/API preseed |

Turning one off and re-running is how each feature's contribution gets measured.

### Presets, parameters, and batch mode

![Launcher, middle](docs/images/launcher_parameters.png)

**QUICK PRESETS** set the whole toggle board at once — `online-attention` is the
configuration behind the numbers in section 7.

**PARAMETERS** are the run's shape: timeout in minutes (the main knob), max
steps, deep-audit minutes, and the workflow stall/wait/outcome-window settings.

**BATCH MODE** selects several AUTs to run one after another with the current
settings — this is how a full comparison sweep is started.

**COVERAGE MONITOR** updates live during a run: line and branch coverage, step,
phase, stage, elapsed and remaining. **GRAPH VIEWER** shows the plan tree and the
web graph the agent is building.

### Launching

![Launcher, bottom](docs/images/launcher_launch.png)

- **Preview Command** — shows the exact command line your settings produce
- **Copy Command** — copies it, so you can reproduce the same run headlessly
- **Launch** — runs it
- **Early Finish** — stops a running agent cleanly, keeping its results

Preview/Copy is the bridge between the two interfaces: configure in the GUI,
then paste the command onto a server.

---

## 5. Running from the command line

```bash
source ./key.sh
python agent_launcher.py --launch-mode sequential --profile online-attention \
       --rule-min 30 --max-steps 8000 --group-id myrun gadael
```

Several at once — they are independent, and memory is the limit rather than CPU:

```bash
python agent_launcher.py --launch-mode parallel --profile online-attention \
       --rule-min 60 --group-id myrun parabank agilefant realworld 4gaboards
```

Omit the AUT names to run all of them.

| Option | What it does |
|---|---|
| `--rule-min N` | how long to explore, in minutes. The main knob |
| `--launch-mode` | `sequential`, `parallel`, or `ablation-sequential` |
| `--profile NAME` | preset — same list as QUICK PRESETS in the GUI |
| `--group-id NAME` | names the output directory. **Use a fresh one per experiment**, or the next run overwrites the last |
| `--max-steps N` | hard cap on steps; 8000 is effectively "no cap" for a timed run |
| `--headed` | watch the browser instead of running headless |

Environment variables worth knowing:

```bash
ENABLE_AUT_SPECIFIC_RECIPES=1   # allow hand-written per-application behaviour
                                # (default 0 — see Fairness below)
EXPLORE_BUDGET_FLOOR_MINUTES=55 # keep exploring this long before early-stop
                                # logic may fire; set it near --rule-min
MEMORY_GUARD_TREE_RSS_MB=7000   # raise for heavy SPAs; gadael needs ~6GB
```

### The applications

Each runs in Docker with coverage instrumentation built in; the launcher starts
and stops them for you.

| AUT | Port | Stack |
|---|---:|---|
| `timeoff` | 3001 | Node / Express |
| `gadael` | 3201 | Node / AngularJS |
| `4gaboards` | 3200 | Node / React |
| `realworld` | 3203 | Node / React |
| `parabank` | 3202 | Java |
| `agilefant` | 3204 | Java |

Also present: `nodebb` (4567), `keystonejs` (3002), `faveo` (3003),
`mern` (3004), `petclinic` (8080), `phpmyadmin` (3100).

---

## 6. Reading the results

A run writes to `results/<date>/<aut>/<timestamp>_<aut>_<profile>/`:

| | |
|---|---|
| `logs/` | run log, `coverage_history.json`, `workflow_funnel.json` |
| `screenshot/` | one image per step |
| `webgraph/` | the state graph the agent built |
| `rca_insights.md` | what the agent concluded about its own failures |

Machine-readable output goes to `output_runs/<group-id>_run*/`, where
`coverage.json` holds the summary and `coverage_raw_istanbul.json` the per-file
detail.

### Coverage scopes — read this before comparing numbers

The headline percentage counts every instrumented file, and that is often not
the number you want:

```bash
python scripts/coverage_scope_table.py
```

prints each AUT under three scopes — **full** (everything), **server-source**
(browser-delivered code removed), and **reachable** (also drops code with no
entry point from the UI at all, such as parabank's bundled SOAP demo, which the
agent never saw a link to across 855 explored states).

The scope matters more than it sounds. gadael's frontend bundle is 24,056 of its
33,361 statements; 4gaboards is the opposite, with most of its logic in the
browser, so applying server-source there measures a quarter of the application.

```bash
python scripts/plot_six_aut_trend.py    # coverage curves, tail slope, saturation
```

---

## 7. Where it currently stands

Six applications, n=3, 60-minute runs, `ENABLE_AUT_SPECIFIC_RECIPES=0`:

| AUT | full | server-source | reachable |
|---|---:|---:|---:|
| realworld | 85.62 | 88.74 | 88.74 |
| timeoff | 65.33 | 65.33 | 65.33 |
| gadael | 46.98 | 49.89 | 49.89 |
| 4gaboards | 42.87 | 31.82 | 37.90 |
| agilefant | 39.60 | 39.60 | 39.60 |
| parabank | 39.17 | 39.17 | 48.05 |

Since that campaign, work on reaching navigation that only exists once a menu is
opened moved gadael's server-source to **53.97** (n=3, range 53.77-54.19) — every
round above the best round before it, and the spread tightened from 0.90 to 0.42.
The other five have not been re-measured since, so the average above still stands. [docs/gadael/gadeal_improve_idea.md](docs/gadael/gadeal_improve_idea.md)
has the account, including the hypotheses that were tested and rejected.

### Fairness

`ENABLE_AUT_SPECIFIC_RECIPES` defaults to **0**, so no hand-written,
application-named behaviour runs. Coverage produced by such a recipe measures
the person who wrote it, not the agent, and a reader cannot tell the two apart
from a headline number. Set it to 1 only to measure the gap between the generic
path and the hand-written one, and label any such number as an upper bound.

---

## 8. Tests

Run them from the **repository root** — the tests import `aiguide_standalone.*`,
so the parent must be on the path:

```bash
cd ..
python -m pytest aiguide_standalone/tests/ -q
```

Around 35 failures are expected on a clean checkout: they need Docker services
or a live AUT. Everything else should pass (~1400 tests).

---

## 9. Repository layout

| Path | |
|---|---|
| `launcher.py` | the GUI |
| `agent_launcher.py` | the command-line launcher |
| `main.py` | the agent loop |
| `strategies/` | exploration, form handling, login, recovery |
| `agent_framework/` | perception, coverage accounting, viewport filtering |
| `core/` | browser driver, structured observer, prompts, logging |
| `infrastructure/` | the Playwright driver |
| `scripts/` | reusable tooling — coverage tables, plots, diagnostics, AUT bootstraps |
| `scripts/manual/` | standalone demos run by hand (`test_`-prefixed but not pytest) |
| `docs/` | everything written down; [DOCS.md](docs/DOCS.md) maps it |
| `experiments/` | one-off scripts from past investigations, by topic and [indexed](experiments/README.md) |
| `docker/` | AUT compose files |

Shell scripts at the top level are the ones the code itself calls:
`setup_env.sh`, `run_aiguide_python.sh`, `run_ablation.sh`, `run_full_on.sh`,
`batch_run.sh`, `clear.sh`. Everything else moved into `experiments/`.

---

## 10. Architecture

Clean Architecture, four layers. The Domain Layer must stay pure Python — no
network, browser, or automation imports.

#### Domain entities

- `Resource`: typed resource with `type`, `value`, and lifecycle `status`.
- `PlanningNode`: task node with `goal`, `pre_conditions`, `post_conditions`, `status`, and `child_nodes`.
- `StateNode`: directed-state node with `ui_hash`, `url`, and `captured_resources`.
- `NavigationEdge`: directed transition edge with `action_type` and `target_locator`.
- `ResourcePool`: manager for all discovered resources.
- `TaskGraph`: maintains node/resource relationships and provides:
	- `add_dependency(parent_goal_id, child_node)`
	- `resolve_node(goal_id)`

#### Clean Architecture rule

- The Domain Layer must remain pure Python logic.
- Do not import network/browser/automation frameworks in this layer.

### Use Case Layer

#### Core business rules

- `ResourcePool`: use-case level resource scheduling view.
- `TaskOrchestrator`: accepts a high-level goal, checks `ResourcePool`, and auto-generates child task paths when resources are missing.
- `CausalInferenceEngine`: receives execution failure signals and dynamically repairs `TaskGraph` paths (for example, switching from consumed-resource paths to producer paths).
- `RestartPlanUseCase`: coordinates `PlanningTree`, `ResourcePool`, and `DirectedGraph` on restart:
	- stores failure context into `ExecutionHistory`
	- resets FAILED/ACTIVE nodes to PENDING
	- supports `keep_resources` policy (for example, keep `CREDENTIAL`)
	- clears directed graph temporary states and resets navigation failure weights
	- provides `should_restart()` based on threshold or environment-crash detection
- `ResourceDrivenDispatcher`: selects next executable PENDING node by resource readiness and activates it; can trigger prerequisite producer insertion when resources are missing.
- `CausalRecoveryLogic`: when a node is FAILED, finds missing resources, injects producer template nodes before retry, and resets the failed node back to PENDING via compensation reset.

#### Ports (Abstract Interfaces)

- `BrowserPort.execute_action(command: ActionCommand) -> ActionResult`
- `LLMPort.analyze_page(request: PageAnalysisRequest) -> PageAnalysisResult`

### Adapter Layer

#### Interface adapters

- `SemanticAnalyzer`: converts LLM natural language/JSON suggestions into Domain `Action` objects and classifies semantic role (`PRODUCER` / `CONSUMER`).
- `DOMParser`: simplifies Playwright-captured raw HTML and converts it into `StateNode` with resource-relevance hints in `captured_resources`.
- `FailureTranslator`: translates browser/tool failures (for example, `Timeout`, `Text not found`) into use-case level causal failure reports (`FailureSignal`).
- `ResourceAwareViewport`: filters noisy DOM by `current_node.required_resources`, keeps only semantically relevant interactive elements.
- `VerificationAuditor`: converts infrastructure evidence (HTTP status, page text markers, error payloads) into `PlanningStatus.SUCCESS/FAILED` with error context.
- Compatibility wrappers kept: `WebPageAdapter` and `LLMResponseAdapter`.

### Infrastructure Layer

#### Framework implementation (Playwright only here)

- `PlaywrightDriver`: concrete `BrowserPort` implementation for browser startup, click, input/fill, screenshot, and state observation.
- `DependencyInjector`: reads environment variables (such as `ENABLE_PLAYWRIGHT`, `PLAYWRIGHT_HEADLESS`, `PLAYWRIGHT_TIMEOUT_MS`, `AUT_ROOT_URL`, `BROWSER_DRIVER`) and injects runtime dependencies.
- `main.py`: starts the full loop through orchestrator + browser driver.
- `MockDriver`: drop-in replacement for `PlaywrightDriver`; upper layers remain unchanged.

---

## Troubleshooting

| Symptom | Cause |
|---|---|
| Run ends in seconds, no results directory | AUT container failed to start — look in `parallel_runs/<group-id>/` |
| `ERR_CONNECTION_REFUSED` mid-run | another launcher tore the containers down; pass `--no-stop-existing` when running concurrently |
| Agent stops long before `--rule-min` | raise `EXPLORE_BUDGET_FLOOR_MINUTES` toward your run length |
| Killed around step 20-30 | memory guard; raise `MEMORY_GUARD_TREE_RSS_MB` |
| Container name conflicts that will not clear | sidecars from another compose project: `docker rm -f $(docker ps -aq --filter name=<aut>)` |
| `launcher.py` will not start | tkinter missing (`python3-tk`) or no display — use the command line instead |

More in [INSTALL.md](docs/INSTALL.md#troubleshooting).
