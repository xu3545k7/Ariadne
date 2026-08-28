#!/usr/bin/env python3
from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import threading
import time
import tkinter as tk
from pathlib import Path
from tkinter import messagebox, ttk, font as tkfont
from typing import Any

try:
    import psutil
except Exception:  # pragma: no cover - psutil should be present
    psutil = None


def _free_ram_mb() -> int:
    """Currently available system RAM in MB (0 if psutil unavailable)."""
    if psutil is None:
        return 0
    try:
        return int(psutil.virtual_memory().available / (1024 * 1024))
    except Exception:
        return 0


def _default_mem_guard_mb() -> int:
    """Dynamic per-run memory-guard default derived from free RAM, leaving
    headroom for the OS/desktop. Clamped to a sane [1200, 4096] MB window."""
    avail = _free_ram_mb()
    if avail <= 0:
        return 2200
    # leave ~2 GB headroom for OS + browser + other runs, then clamp. Ceiling
    # raised to 4096 so freeing RAM (e.g. closing the IDE) lets heavy AUTs like
    # gadael use up to ~4 GB (soft) before self-trimming.
    return max(1200, min(4096, avail - 2000))


def _process_tree_rss_mb(pid: int) -> int:
    """Resident memory (MB) of a process plus all descendants; 0 on failure."""
    if psutil is None or not pid:
        return 0
    try:
        proc = psutil.Process(int(pid))
        rss = proc.memory_info().rss
        for child in proc.children(recursive=True):
            try:
                rss += child.memory_info().rss
            except Exception:
                pass
        return int(rss / (1024 * 1024))
    except Exception:
        return 0

try:
    from .launcher import (
        ALWAYS_ON as GUI_ALWAYS_ON,
        AUTS as GUI_AUTS,
        BENCHMARK_EVALUATION_AUTS as GUI_BENCHMARK_EVALUATION_AUTS,
        FEATURES as GUI_FEATURES,
        FEATURE_GROUPS as GUI_FEATURE_GROUPS,
        KEY_ABLATION_PRESETS as GUI_KEY_ABLATION_PRESETS,
        PRESETS as GUI_PRESETS,
        _refresh_results_aliases as _refresh_results_aliases_for_launcher,
        benchmark_batch_groups as _targeted_batch_groups,
        benchmark_testable_auts as _targeted_testable_auts,
        benchmark_target_status_text as _targeted_target_status_text,
    )
    from .launcher_config import apply_registry_env, format_config_health
    from .parallel_env import (
        build_gui_parallel_env as _build_gui_parallel_env,
        build_run_spec_for_aut as _build_run_spec_for_aut,
        detect_profile_from_feature_flags as _detect_profile_from_feature_flags,
        make_common_env as _make_common_env,
        supervisor_registry_overrides as _supervisor_registry_overrides,
    )
    from .parallel_monitor import (
        collect_snapshot as _monitor_collect_snapshot,
        finalize_summary as _monitor_finalize_summary,
        format_duration as _monitor_format_duration,
        print_dashboard as _monitor_print_dashboard,
        resolve_run_dir as _monitor_resolve_run_dir,
        write_snapshot_log as _monitor_write_snapshot_log,
    )
    from .parallel_processes import (
        find_existing_aut_containers as _process_find_existing_aut_containers,
        find_running_agents as _process_find_running_agents,
        stop_all_aut_containers as _process_stop_all_aut_containers,
        stop_aut_containers as _process_stop_aut_containers,
        terminate_agents as _process_terminate_agents,
        terminate_run_processes as _process_terminate_run_processes,
    )
except ImportError:
    from launcher import (
        ALWAYS_ON as GUI_ALWAYS_ON,
        AUTS as GUI_AUTS,
        BENCHMARK_EVALUATION_AUTS as GUI_BENCHMARK_EVALUATION_AUTS,
        FEATURES as GUI_FEATURES,
        FEATURE_GROUPS as GUI_FEATURE_GROUPS,
        KEY_ABLATION_PRESETS as GUI_KEY_ABLATION_PRESETS,
        PRESETS as GUI_PRESETS,
        _refresh_results_aliases as _refresh_results_aliases_for_launcher,
        benchmark_batch_groups as _targeted_batch_groups,
        benchmark_testable_auts as _targeted_testable_auts,
        benchmark_target_status_text as _targeted_target_status_text,
    )
    from launcher_config import apply_registry_env, format_config_health
    from parallel_env import (
        build_gui_parallel_env as _build_gui_parallel_env,
        build_run_spec_for_aut as _build_run_spec_for_aut,
        detect_profile_from_feature_flags as _detect_profile_from_feature_flags,
        make_common_env as _make_common_env,
        supervisor_registry_overrides as _supervisor_registry_overrides,
    )
    from parallel_monitor import (
        collect_snapshot as _monitor_collect_snapshot,
        finalize_summary as _monitor_finalize_summary,
        format_duration as _monitor_format_duration,
        print_dashboard as _monitor_print_dashboard,
        resolve_run_dir as _monitor_resolve_run_dir,
        write_snapshot_log as _monitor_write_snapshot_log,
    )
    from parallel_processes import (
        find_existing_aut_containers as _process_find_existing_aut_containers,
        find_running_agents as _process_find_running_agents,
        stop_all_aut_containers as _process_stop_all_aut_containers,
        stop_aut_containers as _process_stop_aut_containers,
        terminate_agents as _process_terminate_agents,
        terminate_run_processes as _process_terminate_run_processes,
    )


def _resolve_script_dir() -> Path:
    if getattr(sys, "frozen", False):
        _d = Path(sys.executable).resolve().parent
        for _cand in (_d, *_d.parents):
            if (_cand / "run_ablation.sh").exists():
                return _cand
        return _d
    return Path(__file__).resolve().parent


SCRIPT_DIR = _resolve_script_dir()
RESULTS_ROOT = SCRIPT_DIR / "results"
PARALLEL_RUNS_ROOT = SCRIPT_DIR / "parallel_runs"
GUI_STATE_PATH = SCRIPT_DIR / ".agent_launcher_state.json"
ACTIVE_RUNS_PATH = SCRIPT_DIR / ".agent_launcher_active_runs.json"
AUTO_REFRESH_MS = 5_000
PARALLEL_LAUNCH_STAGGER_SEC = 5


class _ReattachedProc:
    """A lightweight stand-in for subprocess.Popen used when the launcher
    re-attaches to a run that is still alive but was started by a previous
    launcher session. It exposes only the interface the monitor loop needs
    (pid / poll / returncode / terminate) and is backed by psutil."""

    def __init__(self, pid: int) -> None:
        self.pid = int(pid)
        self.returncode: int | None = None

    def poll(self) -> int | None:
        if self.returncode is not None:
            return self.returncode
        alive = False
        if psutil is not None:
            try:
                alive = psutil.pid_exists(self.pid) and psutil.Process(self.pid).status() != psutil.STATUS_ZOMBIE
            except Exception:
                alive = False
        if not alive:
            self.returncode = 0
        return self.returncode

    def terminate(self) -> None:
        if psutil is None:
            return
        try:
            p = psutil.Process(self.pid)
            for c in p.children(recursive=True):
                try:
                    c.terminate()
                except Exception:
                    pass
            p.terminate()
        except Exception:
            pass

    def wait(self, timeout: float | None = None) -> int | None:
        return self.poll()


def _pid_alive_for_run(pid: int, run_tag: str) -> bool:
    """True if pid is alive AND looks like this run (guards against PID reuse)."""
    if psutil is None or not pid:
        return False
    try:
        if not psutil.pid_exists(int(pid)):
            return False
        p = psutil.Process(int(pid))
        if p.status() == psutil.STATUS_ZOMBIE:
            return False
        # validate identity: the run tag, or the known run scripts, in the cmdline/env
        blob = " ".join(p.cmdline()) if p.cmdline() else ""
        for child in p.children(recursive=True):
            try:
                blob += " " + " ".join(child.cmdline())
            except Exception:
                pass
        return bool(run_tag and run_tag in blob) or "run_aiguide_python.sh" in blob or "run_ablation.sh" in blob or "main.py" in blob
    except Exception:
        return False

AUTS = GUI_AUTS
BENCHMARK_EVALUATION_AUTS = GUI_BENCHMARK_EVALUATION_AUTS
TEMAC_EVALUATION_AUTS = BENCHMARK_EVALUATION_AUTS
_temac_batch_groups = _targeted_batch_groups
_temac_testable_auts = _targeted_testable_auts
_temac_target_status_text = _targeted_target_status_text
DEFAULT_LLM_MODEL = str(GUI_ALWAYS_ON.get("LLM_MODEL", "gpt-4o"))

_COMPARISON_PRESETS = {
    "dom-baseline",
    "guided-lite",
    "guided-heavy",
    "logic-template",
    "reflective-workflow",
    "role-value",
    "aligned-planning",
    "online-attention",
    "state-transition",
    "resource-chain",
}

KEY_ABLATION_PRESETS = tuple(
    name for name in GUI_KEY_ABLATION_PRESETS
    if name in GUI_PRESETS
)

_KEY_ABLATION_GUI_OVERRIDES = {
    name: {
        "rule_min": 20,
        "planning_min": 20,
        "deep_min": 0,
        "max_steps": 99997,
        "refresh_sec": 5,
        "slow_mo": 0,
        "launch_mode": "sequential",
        "llm_model": DEFAULT_LLM_MODEL,
        "stop_existing": True,
    }
    for name in KEY_ABLATION_PRESETS
}
# LLM-hook profiles run the TEMAC-aligned 60-minute single-phase budget
# (rule_min=60, planning_min=0), not the 20+20 default of the rule-based presets.
# The online-attention-broad variants are LLM-hook profiles too — they were getting the
# 20-20 default on a GUI button click; give them the same 60-0 budget.
for _llm_profile in ("aligned-planning", "online-attention", "online-attention-broad",
                     "online-attention-broad+role", "online-attention-broad+config",
                     "online-attention-broad+auto", "full-llm"):
    if _llm_profile in _KEY_ABLATION_GUI_OVERRIDES:
        _KEY_ABLATION_GUI_OVERRIDES[_llm_profile].update({
            "rule_min": 60,
            "planning_min": 0,
        })


def _key_ablation_gui_overrides(name: str) -> dict[str, Any]:
    return dict(_KEY_ABLATION_GUI_OVERRIDES.get(name, {}))


def _find_running_agents() -> list[dict[str, Any]]:
    return _process_find_running_agents(SCRIPT_DIR)


def _terminate_agents(agents: list[dict[str, Any]], timeout_s: int = 15) -> dict[str, int]:
    return _process_terminate_agents(agents, timeout_s=timeout_s)


def _terminate_run_processes(procs: dict[str, subprocess.Popen[str]], timeout_s: int = 20) -> dict[str, int]:
    return _process_terminate_run_processes(procs, timeout_s=timeout_s)


def _stop_all_aut_containers() -> None:
    _process_stop_all_aut_containers(AUTS, SCRIPT_DIR)


def _find_existing_aut_containers(auts: list[str]) -> list[dict[str, str]]:
    return _process_find_existing_aut_containers(auts, AUTS)


def _stop_aut_containers(auts: list[str]) -> None:
    _process_stop_aut_containers(auts, AUTS, SCRIPT_DIR)


def _format_duration(seconds: float | int | None) -> str:
    return _monitor_format_duration(seconds)


def _resolve_run_dir(aut: str, run_started_at: float | None = None) -> Path | None:
    return _monitor_resolve_run_dir(
        RESULTS_ROOT,
        _refresh_results_aliases_for_launcher,
        aut,
        run_started_at=run_started_at,
    )


def _collect_snapshot(
    aut: str,
    proc: subprocess.Popen[str],
    previous_cov: dict[str, tuple[float, float]],
    run_started_at: float | None = None,
    cov_key: str | None = None,
) -> dict[str, Any]:
    return _monitor_collect_snapshot(
        aut,
        proc,
        previous_cov,
        results_root=RESULTS_ROOT,
        refresh_aliases=_refresh_results_aliases_for_launcher,
        run_started_at=run_started_at,
        cov_key=cov_key,
    )


def _print_dashboard(group_id: str, started_at: float, snapshots: list[dict[str, Any]]) -> None:
    _monitor_print_dashboard(group_id, started_at, snapshots)


def _write_snapshot_log(path: Path, snapshots: list[dict[str, Any]]) -> None:
    _monitor_write_snapshot_log(path, snapshots)


def _finalize_summary(group_dir: Path, snapshots: list[dict[str, Any]]) -> None:
    _monitor_finalize_summary(group_dir, snapshots)


def _feature_flags_for_profile(profile: str) -> dict[str, bool]:
    feature_flags = {
        env_var: bool(default)
        for env_var, _label, default in GUI_FEATURES
    }
    for env_var, value in GUI_PRESETS.get(profile, {}).items():
        if env_var in feature_flags:
            feature_flags[env_var] = bool(value)
    return feature_flags


def _slugify_token(value: str) -> str:
    token = "".join(ch.lower() if ch.isalnum() else "-" for ch in str(value).strip())
    while "--" in token:
        token = token.replace("--", "-")
    return token.strip("-") or "run"


def _parse_ablation_profiles(raw: str | list[str] | tuple[str, ...] | None) -> list[str]:
    if raw is None:
        return []
    if isinstance(raw, str):
        values = [raw]
    else:
        values = list(raw)
    profiles: list[str] = []
    for value in values:
        for part in str(value).split(","):
            profile = part.strip()
            if profile:
                profiles.append(profile)
    return profiles


def _build_run_plan(
    auts: list[str],
    profiles: list[str],
    repeats: int,
) -> list[dict[str, Any]]:
    plan: list[dict[str, Any]] = []
    total = max(1, len(auts) * len(profiles) * max(1, repeats))
    run_index = 0
    for profile in profiles:
        for aut in auts:
            for repeat_index in range(1, max(1, repeats) + 1):
                run_index += 1
                run_key = f"run{run_index:03d}_{_slugify_token(aut)}_{_slugify_token(profile)}_r{repeat_index}"
                if total == 1:
                    display_name = aut
                else:
                    display_name = f"{aut} | {profile} | r{repeat_index}"
                plan.append(
                    {
                        "run_index": run_index,
                        "run_key": run_key,
                        "aut": aut,
                        "profile": profile,
                        "repeat_index": repeat_index,
                        "repeat_total": max(1, repeats),
                        "display_name": display_name,
                    }
                )
    return plan


def _spec_with_run_metadata(spec: dict[str, Any], run_item: dict[str, Any]) -> dict[str, Any]:
    updated = dict(spec)
    updated.update(
        {
            "run_key": run_item["run_key"],
            "run_index": run_item["run_index"],
            "profile": run_item["profile"],
            "repeat_index": run_item["repeat_index"],
            "repeat_total": run_item["repeat_total"],
            "display_name": run_item["display_name"],
        }
    )
    return updated


def _run_info_from_spec(spec: dict[str, Any]) -> dict[str, Any]:
    aut = str(spec.get("aut") or "")
    return {
        "run_key": str(spec.get("run_key") or aut),
        "aut": aut,
        "profile": str(spec.get("profile") or ""),
        "repeat_index": int(spec.get("repeat_index") or 1),
        "repeat_total": int(spec.get("repeat_total") or 1),
        "display_name": str(spec.get("display_name") or aut),
        "started_at": None,
        "final_snapshot": None,
    }


def _pending_snapshot(run_info: dict[str, Any]) -> dict[str, Any]:
    return {
        "run_key": run_info["run_key"],
        "aut": run_info["aut"],
        "label": run_info["display_name"],
        "display_name": run_info["display_name"],
        "profile": run_info["profile"],
        "repeat_index": run_info["repeat_index"],
        "repeat_total": run_info["repeat_total"],
        "pid": "-",
        "exit_code": None,
        "results_dir": "",
        "run_name": "",
        "status": {
            "phase": "QUEUE",
            "stage": "pending",
        },
        "history_points": 0,
        "line_pct": None,
        "branch_pct": None,
        "line_delta": None,
        "branch_delta": None,
        "trust_tier": "-",
        "covered_lines": None,
        "total_lines": None,
        "covered_branches": None,
        "total_branches": None,
    }


def _collect_run_snapshot(
    run_info: dict[str, Any],
    proc: subprocess.Popen[str],
    previous_cov: dict[str, tuple[float, float]],
) -> dict[str, Any]:
    snap = _collect_snapshot(
        run_info["aut"],
        proc,
        previous_cov,
        run_started_at=run_info.get("started_at"),
        cov_key=run_info["run_key"],
    )
    snap.update(
        {
            "run_key": run_info["run_key"],
            "label": run_info["display_name"],
            "display_name": run_info["display_name"],
            "profile": run_info["profile"],
            "repeat_index": run_info["repeat_index"],
            "repeat_total": run_info["repeat_total"],
        }
    )
    return snap


def _freeze_completed_run(run_state: dict[str, Any], run_key: str) -> None:
    run_infos: dict[str, dict[str, Any]] = run_state.get("run_infos", {})
    procs: dict[str, subprocess.Popen[str]] = run_state.get("procs", {})
    run_info = run_infos.get(run_key)
    proc = procs.get(run_key)
    if not run_info or proc is None or run_info.get("final_snapshot") is not None:
        return
    if proc.poll() is None:
        return
    run_info["final_snapshot"] = _collect_run_snapshot(run_info, proc, run_state["previous_cov"])


def _gather_run_snapshots(run_state: dict[str, Any]) -> list[dict[str, Any]]:
    run_infos: dict[str, dict[str, Any]] = run_state.get("run_infos", {})
    procs: dict[str, subprocess.Popen[str]] = run_state.get("procs", {})
    previous_cov: dict[str, tuple[float, float]] = run_state.get("previous_cov", {})
    snapshots: list[dict[str, Any]] = []
    for run_key in run_state.get("run_order", []):
        run_info = run_infos.get(run_key)
        if not run_info:
            continue
        if run_info.get("final_snapshot") is not None:
            snapshots.append(dict(run_info["final_snapshot"]))
            continue
        proc = procs.get(run_key)
        if proc is None:
            snapshots.append(_pending_snapshot(run_info))
            continue
        if proc.poll() is not None:
            _freeze_completed_run(run_state, run_key)
            if run_info.get("final_snapshot") is not None:
                snapshots.append(dict(run_info["final_snapshot"]))
                continue
        snapshots.append(_collect_run_snapshot(run_info, proc, previous_cov))
    return snapshots


def _snapshot_metric(status: dict[str, Any], key: str) -> Any:
    if key in status:
        value = status.get(key)
    else:
        coverage = status.get("coverage") or {}
        if isinstance(coverage, dict):
            value = coverage.get(key)
        else:
            value = None
    if isinstance(value, str) and value.isdigit():
        return int(value)
    return value


def _format_coverage_display(
    covered: Any,
    total: Any,
    pct: Any,
    label: str,
) -> str:
    if isinstance(covered, int) and isinstance(total, int):
        if isinstance(pct, (int, float)):
            return f"{label}: {covered}/{total} ({float(pct):.2f}%)"
        return f"{label}: {covered}/{total}"
    if isinstance(pct, (int, float)):
        return f"{label}: {float(pct):.2f}%"
    return f"{label}: -"


def _write_ablation_report(group_dir: Path, run_state: dict[str, Any], snapshots: list[dict[str, Any]]) -> Path | None:
    profiles = list(run_state.get("ablation_profiles") or [])
    repeats = int(run_state.get("ablation_repeats") or 1)
    if len(profiles) <= 1 and repeats <= 1:
        return None

    report_path = group_dir / "ablation_report.md"
    baseline_profile = profiles[0] if profiles else ""
    report_title = "Sequential Comparison Report" if len(profiles) > 1 else "Sequential Repeat Report"
    lines = [
        f"# {report_title}",
        "",
        f"- Group: `{run_state.get('group_id', '')}`",
        f"- Launch mode: `{run_state.get('launch_mode', '')}`",
        f"- Profiles: {', '.join(f'`{name}`' for name in profiles) if profiles else '`-`'}",
        f"- Repeats: `{repeats}`",
        "",
        "## Raw Runs",
        "",
        "| Run | AUT | Profile | Repeat | Exit | Line % | Branch % | Steps | Pages | Result |",
        "| --- | --- | --- | --- | --- | ---: | ---: | ---: | ---: | --- |",
    ]
    for snap in snapshots:
        status = snap.get("status") or {}
        line_pct = snap.get("line_pct")
        branch_pct = snap.get("branch_pct")
        steps = _snapshot_metric(status, "step")
        pages = status.get("unique_urls", status.get("pages", "-"))
        result_name = Path(str(snap.get("results_dir") or "")).name or "-"
        run_label = str(snap.get("label") or snap.get("display_name") or snap.get("run_key") or snap.get("aut") or "-")
        run_label = run_label.replace("|", "/")
        lines.append(
            "| "
            + " | ".join(
                [
                    run_label,
                    str(snap.get("aut") or "-"),
                    str(snap.get("profile") or "-"),
                    str(snap.get("repeat_index") or 1),
                    str(snap.get("exit_code") if snap.get("exit_code") is not None else "RUN"),
                    f"{line_pct:.2f}" if isinstance(line_pct, (int, float)) else "-",
                    f"{branch_pct:.2f}" if isinstance(branch_pct, (int, float)) else "-",
                    str(steps if steps is not None else "-"),
                    str(pages if pages is not None else "-"),
                    result_name,
                ]
            )
            + " |"
        )

    grouped: dict[str, dict[str, list[dict[str, Any]]]] = {}
    for snap in snapshots:
        grouped.setdefault(str(snap.get("aut") or ""), {}).setdefault(str(snap.get("profile") or ""), []).append(snap)

    for aut, profile_map in grouped.items():
        if not aut:
            continue
        baseline_runs = profile_map.get(baseline_profile, [])
        baseline_line = None
        baseline_branch = None
        if baseline_runs:
            line_values = [float(s["line_pct"]) for s in baseline_runs if isinstance(s.get("line_pct"), (int, float))]
            branch_values = [float(s["branch_pct"]) for s in baseline_runs if isinstance(s.get("branch_pct"), (int, float))]
            if line_values:
                baseline_line = sum(line_values) / len(line_values)
            if branch_values:
                baseline_branch = sum(branch_values) / len(branch_values)
        lines.extend(
            [
                "",
                f"## {aut}",
                "",
                f"Baseline profile: `{baseline_profile or '-'}`",
                "",
                "| Profile | Runs | Mean Line % | Delta Line | Mean Branch % | Delta Branch | Mean Steps | Mean Pages | Exit Codes |",
                "| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |",
            ]
        )
        for profile_name in profiles:
            runs = profile_map.get(profile_name, [])
            if not runs:
                continue
            line_values = [float(s["line_pct"]) for s in runs if isinstance(s.get("line_pct"), (int, float))]
            branch_values = [float(s["branch_pct"]) for s in runs if isinstance(s.get("branch_pct"), (int, float))]
            step_values = [
                int(step)
                for s in runs
                for step in [_snapshot_metric(s.get("status") or {}, "step")]
                if isinstance(step, int)
            ]
            page_values = [
                int(page)
                for s in runs
                for page in [s.get("status", {}).get("unique_urls", s.get("status", {}).get("pages"))]
                if isinstance(page, int)
            ]
            mean_line = (sum(line_values) / len(line_values)) if line_values else None
            mean_branch = (sum(branch_values) / len(branch_values)) if branch_values else None
            mean_steps = (sum(step_values) / len(step_values)) if step_values else None
            mean_pages = (sum(page_values) / len(page_values)) if page_values else None
            delta_line = mean_line - baseline_line if mean_line is not None and baseline_line is not None else None
            delta_branch = mean_branch - baseline_branch if mean_branch is not None and baseline_branch is not None else None
            exit_codes = ",".join(
                str(s.get("exit_code") if s.get("exit_code") is not None else "RUN")
                for s in runs
            )
            lines.append(
                "| "
                + " | ".join(
                    [
                        profile_name,
                        str(len(runs)),
                        f"{mean_line:.2f}" if mean_line is not None else "-",
                        f"{delta_line:+.2f}" if delta_line is not None else "-",
                        f"{mean_branch:.2f}" if mean_branch is not None else "-",
                        f"{delta_branch:+.2f}" if delta_branch is not None else "-",
                        f"{mean_steps:.1f}" if mean_steps is not None else "-",
                        f"{mean_pages:.1f}" if mean_pages is not None else "-",
                        exit_codes or "-",
                    ]
                )
                + " |"
            )

    report_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return report_path


def _apply_cli_profile_modules(
    profile: str,
    *,
    slow_mo: int,
    enable_frontier_priority_policy: bool,
    frontier_priority_early_min: int,
    frontier_priority_early_steps: int,
    frontier_priority_stall_steps: int,
    frontier_priority_cooldown_steps: int,
    enable_role_cycle_exploration: bool,
    role_cycle_mode: str,
    role_cycle_roles: str,
    role_cycle_min_step: int,
    role_cycle_min_stall_steps: int,
    role_cycle_min_elapsed_seconds: int,
    role_cycle_max_switches: int,
    enable_depth_probe_tool: bool,
    enable_verified_probe: bool,
    enable_supervisor_tool: bool,
    workflow_opportunity_min_stall_steps: int,
    workflow_opportunity_min_elapsed_seconds: int,
    workflow_opportunity_outcome_window_steps: int,
    workflow_opportunity_no_gain_cooldown_steps: int,
) -> dict[str, Any]:
    # The 'online-attention-broad[+role]' variants are 'online-attention' with form-focus
    # off (and +role adds role cycling); those splits are applied later in
    # build_run_spec_for_aut. For every base-config decision here they must behave EXACTLY
    # like online-attention, so the A/B differs only in form focus / role cycling.
    if profile in ("online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto"):
        profile = "online-attention"
    values = {
        "slow_mo": slow_mo,
        "enable_frontier_priority_policy": enable_frontier_priority_policy,
        "frontier_priority_early_min": frontier_priority_early_min,
        "frontier_priority_early_steps": frontier_priority_early_steps,
        "frontier_priority_stall_steps": frontier_priority_stall_steps,
        "frontier_priority_cooldown_steps": frontier_priority_cooldown_steps,
        "enable_role_cycle_exploration": enable_role_cycle_exploration,
        "role_cycle_mode": role_cycle_mode,
        "role_cycle_roles": role_cycle_roles,
        "role_cycle_min_step": role_cycle_min_step,
        "role_cycle_min_stall_steps": role_cycle_min_stall_steps,
        "role_cycle_min_elapsed_seconds": role_cycle_min_elapsed_seconds,
        "role_cycle_max_switches": role_cycle_max_switches,
        "enable_depth_probe_tool": enable_depth_probe_tool,
        "enable_verified_probe": enable_verified_probe,
        "enable_supervisor_tool": enable_supervisor_tool,
        "workflow_opportunity_min_stall_steps": workflow_opportunity_min_stall_steps,
        "workflow_opportunity_min_elapsed_seconds": workflow_opportunity_min_elapsed_seconds,
        "workflow_opportunity_outcome_window_steps": workflow_opportunity_outcome_window_steps,
        "workflow_opportunity_no_gain_cooldown_steps": workflow_opportunity_no_gain_cooldown_steps,
    }

    if profile not in _COMPARISON_PRESETS:
        return values

    values["slow_mo"] = 0
    if profile == "dom-baseline":
        values["enable_frontier_priority_policy"] = False
        values["enable_role_cycle_exploration"] = False
        values["enable_depth_probe_tool"] = False
        values["enable_verified_probe"] = False
        values["enable_supervisor_tool"] = False
        values["workflow_opportunity_min_stall_steps"] = 2
        values["workflow_opportunity_min_elapsed_seconds"] = 60
        values["workflow_opportunity_outcome_window_steps"] = 4
        values["workflow_opportunity_no_gain_cooldown_steps"] = 40
        return values

    if profile in {
        "guided-lite",
        "logic-template",
        "reflective-workflow",
        "role-value",
        "aligned-planning",
        "online-attention",
        "state-transition",
        "resource-chain",
    }:
        values["enable_frontier_priority_policy"] = True
        values["frontier_priority_early_min"] = 30
        values["frontier_priority_early_steps"] = 240
        values["frontier_priority_stall_steps"] = 4
        values["frontier_priority_cooldown_steps"] = 1
        values["enable_role_cycle_exploration"] = profile in {"role-value", "aligned-planning", "online-attention", "online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto", "state-transition", "resource-chain"}
        # Escape hatch: a named profile forces role-cycle on, overriding the
        # --disable CLI flag. ROLE_CYCLE_DISABLE_OVERRIDE=1 lets an experiment turn
        # it off (e.g. timeoff, where a stall-triggered switch to the dead-end admin
        # role costs ~10pp of coverage).
        if os.environ.get("ROLE_CYCLE_DISABLE_OVERRIDE", "").strip() == "1":
            values["enable_role_cycle_exploration"] = False
        if values["enable_role_cycle_exploration"]:
            values["role_cycle_mode"] = "stall"
            values["role_cycle_roles"] = "account,admin"
            values["role_cycle_min_step"] = 80
            values["role_cycle_min_stall_steps"] = 5
            values["role_cycle_min_elapsed_seconds"] = 180
            # Allow ONE role switch: after exploring as the freshly-registered CUSTOMER
            # (account role, from the registration window), stall → switch to the
            # pre-existing ADMIN creds. The two roles render different state (customer's
            # own accounts vs admin config / all customers) → different code. Was 0
            # (role cycling effectively off).
            values["role_cycle_max_switches"] = 1
        values["enable_depth_probe_tool"] = False
        values["enable_verified_probe"] = False
        values["enable_supervisor_tool"] = False
        values["workflow_opportunity_min_stall_steps"] = 1
        values["workflow_opportunity_min_elapsed_seconds"] = 0
        values["workflow_opportunity_outcome_window_steps"] = 3
        values["workflow_opportunity_no_gain_cooldown_steps"] = 80
        return values

    if profile == "guided-heavy":
        values["enable_frontier_priority_policy"] = True
        values["frontier_priority_early_min"] = 15
        values["frontier_priority_early_steps"] = 80
        values["frontier_priority_stall_steps"] = 6
        values["frontier_priority_cooldown_steps"] = 2
    return values


def _launch_run_spec(
    *,
    spec: dict[str, Any],
    group_dir: Path,
    group_id: str,
) -> tuple[str, subprocess.Popen[str], Any, float]:
    aut = spec["aut"]
    run_key = str(spec.get("run_key") or aut)
    aut_log = group_dir / f"{run_key}.log"
    log_handle = aut_log.open("w", encoding="utf-8")
    env = dict(spec["env"])
    # Last-mile hard override for single-factor ablations: AGENT_LAUNCHER_ENV_FORCE holds
    # space-separated K=V pairs that are forced into the child env right before launch,
    # winning over ALL profile/parallel_env hard-sets (e.g. family-local, role-cycle).
    for _kv in str(env.get("AGENT_LAUNCHER_ENV_FORCE", "")).split():
        if "=" in _kv:
            _k, _v = _kv.split("=", 1)
            env[_k] = _v
    run_tag = f"{group_id}_{run_key}"
    env["RUN_TAG"] = run_tag
    env["OUTPUT_DIR"] = str(SCRIPT_DIR / "output_runs" / run_tag)
    started_at = time.time()
    proc = subprocess.Popen(
        spec["cmd"],
        cwd=SCRIPT_DIR,
        env=env,
        stdout=log_handle,
        stderr=subprocess.STDOUT,
        text=True,
        start_new_session=True,
    )
    return run_key, proc, log_handle, started_at


def _run_state_complete(run_state: dict[str, Any]) -> bool:
    procs = run_state.get("procs", {})
    pending_specs = run_state.get("pending_specs", [])
    if pending_specs:
        return False
    return bool(procs) and all(proc.poll() is not None for proc in procs.values())


def _maybe_advance_sequential_group(run_state: dict[str, Any]) -> bool:
    if run_state.get("launch_mode") not in {"sequential", "ablation-sequential"}:
        return False

    procs: dict[str, subprocess.Popen[str]] = run_state.get("procs", {})
    pending_specs: list[dict[str, Any]] = run_state.get("pending_specs", [])
    run_infos: dict[str, dict[str, Any]] = run_state.get("run_infos", {})
    run_order: list[str] = run_state.get("run_order", [])
    completed_runs: list[str] = run_state.setdefault("completed_runs", [])
    current_run_key = str(run_state.get("current_run_key") or "")

    if current_run_key:
        current_proc = procs.get(current_run_key)
        if current_proc is not None and current_proc.poll() is not None and current_run_key not in completed_runs:
            _freeze_completed_run(run_state, current_run_key)
            completed_runs.append(current_run_key)
            current_info = run_infos.get(current_run_key, {})
            try:
                _stop_aut_containers([str(current_info.get("aut") or "")])
            except Exception:
                pass

    if any(proc.poll() is None for proc in procs.values()):
        return False
    if not pending_specs:
        return False

    spec = pending_specs.pop(0)
    run_key, proc, log_handle, started_at = _launch_run_spec(
        spec=spec,
        group_dir=run_state["group_dir"],
        group_id=run_state["group_id"],
    )
    procs[run_key] = proc
    run_state.setdefault("log_handles", []).append(log_handle)
    run_state["current_run_key"] = run_key
    if run_key in run_infos:
        run_infos[run_key]["started_at"] = started_at
    launched_count = len(procs)
    total = len(run_order) or launched_count
    label = str(run_infos.get(run_key, {}).get("display_name") or spec.get("display_name") or spec["aut"])
    print(
        f"Sequential Launcher | starting {label} ({launched_count}/{total})",
        flush=True,
    )
    return True


def _launch_parallel_group(
    auts: list[str] | None,
    *,
    launch_mode: str = "parallel",
    profile: str,
    rule_min: int,
    planning_min: int,
    deep_min: int,
    max_steps: int,
    refresh_sec: int,
    slow_mo: int,
    group_id: str,
    headed: bool,
    enable_seed_urls: bool,
    llm_model: str = DEFAULT_LLM_MODEL,
    enable_knowledge_persistence: bool = False,
    enable_action_failure_memory: bool = True,
    enable_similarity_route_throttling: bool = True,
    enable_actionability_aware_exploration: bool = True,
    enable_family_local_exploration_mode: bool = True,
    enable_periodic_family_audit: bool = True,
    enable_llm_family_audit_reviewer: bool = False,
    enable_workflow_commitment_policy: bool = False,
    enable_workflow_opportunity_actions: bool = False,
    workflow_opportunity_min_stall_steps: int = 2,
    workflow_opportunity_min_elapsed_seconds: int = 60,
    workflow_opportunity_outcome_window_steps: int = 4,
    workflow_opportunity_no_gain_cooldown_steps: int = 40,
    enable_role_cycle_exploration: bool = True,
    role_cycle_mode: str = "admin_first",
    role_cycle_roles: str = "account",
    role_cycle_min_step: int = 120,
    role_cycle_min_stall_steps: int = 6,
    role_cycle_min_elapsed_seconds: int = 300,
    role_cycle_max_switches: int = 1,
    role_cycle_admin_first_task_seconds: int = 180,
    enable_adaptive_exploration_profile: bool = True,
    enable_frontier_priority_policy: bool = False,
    frontier_priority_early_min: int = 15,
    frontier_priority_early_steps: int = 80,
    frontier_priority_stall_steps: int = 6,
    frontier_priority_cooldown_steps: int = 2,
    enable_stuck_form_submit_guard: bool = True,
    enable_large_form_submit_first: bool = True,
    enable_adaptive_candidate_scoring: bool = True,
    enable_preseed: bool = False,
    enable_depth_probe_tool: bool = False,
    depth_probe_budget_min: int = 20,
    depth_probe_global_budget_min: int = 20,
    depth_probe_max_calls: int = 1,
    depth_probe_min_stall_steps: int = 4,
    depth_probe_min_score: float = 6.0,
    depth_probe_min_gain: float = 0.05,
    depth_probe_cooldown_steps: int = 20,
    depth_probe_failed_cooldown_steps: int = 120,
    depth_probe_gate_mode: str = "score_and_stall",
    enable_verified_probe: bool = False,
    verified_probe_budget_sec: int = 60,
    verified_probe_micro_deep_sec: int = 180,
    verified_probe_max_global: int = 20,
    verified_probe_max_per_family: int = 1,
    verified_probe_success_min_signal: float = 1.0,
    verified_probe_failure_cooldown_steps: int = 120,
    verified_probe_enable_scout: bool = True,
    verified_probe_scout_min_candidate_score: float = 6.5,
    verified_probe_scout_min_signal: float = 4.0,
    verified_probe_promote_to_depth: bool = False,
    verified_probe_promote_min_gain: float = 0.05,
    verified_probe_promote_depth_sec: int = 600,
    enable_supervisor_tool: bool = False,
    supervisor_min_stall_steps: int = 2,
    supervisor_max_calls: int = 60,
    supervisor_min_confidence: float = 0.65,
    supervisor_cooldown_steps: int = 12,
    enable_supervisor_strict_verdict: bool = True,
    enable_supervisor_recovery_policy: bool = True,
    enable_supervisor_llm_escalation: bool = True,
    enable_supervisor_recovery_navigate: bool = True,
    supervisor_escalate_repeat: int = 2,
    supervisor_recovery_cooldown_steps: int = 36,
    supervisor_navigate_repeat: int = 2,
    supervisor_navigate_stall: int = 5,
    enable_supervisor_noop_navigate: bool = False,
    enable_supervisor_candidate_queue: bool = True,
    supervisor_candidate_ttl_steps: int = 24,
    enable_supervisor_structured_candidates: bool = True,
    supervisor_structured_max_candidates: int = 4,
    ablation_profiles: list[str] | None = None,
    ablation_repeats: int = 1,
    stop_existing: bool = True,
    run_specs: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    if stop_existing:
        agents = _find_running_agents()
        if agents:
            stop_stats = _terminate_agents(agents)
            print(f"Stopped agent processes: term={stop_stats['terminated']} kill={stop_stats['killed']}")
        print("Stopping AUT containers before launch...")
        _stop_all_aut_containers()

    group_dir = PARALLEL_RUNS_ROOT / group_id
    group_dir.mkdir(parents=True, exist_ok=True)
    snapshot_log = group_dir / "monitor_snapshots.jsonl"

    selected_profiles = _parse_ablation_profiles(ablation_profiles) or [profile]
    matrix_repeats = max(1, int(ablation_repeats or 1))
    if launch_mode != "ablation-sequential" and len(selected_profiles) > 1:
        raise ValueError("Multiple profiles require launch_mode='ablation-sequential'.")
    if launch_mode not in {"sequential", "ablation-sequential"} and matrix_repeats > 1:
        raise ValueError("Repeated runs require launch_mode='sequential' or 'ablation-sequential'.")

    if run_specs is None:
        run_specs = []
        run_plan = _build_run_plan(list(auts or []), selected_profiles, matrix_repeats)
        for run_item in run_plan:
            run_profile = str(run_item["profile"])
            profile_modules = _apply_cli_profile_modules(
                run_profile,
                slow_mo=slow_mo,
                enable_frontier_priority_policy=enable_frontier_priority_policy,
                frontier_priority_early_min=frontier_priority_early_min,
                frontier_priority_early_steps=frontier_priority_early_steps,
                frontier_priority_stall_steps=frontier_priority_stall_steps,
                frontier_priority_cooldown_steps=frontier_priority_cooldown_steps,
                enable_role_cycle_exploration=enable_role_cycle_exploration,
                role_cycle_mode=role_cycle_mode,
                role_cycle_roles=role_cycle_roles,
                role_cycle_min_step=role_cycle_min_step,
                role_cycle_min_stall_steps=role_cycle_min_stall_steps,
                role_cycle_min_elapsed_seconds=role_cycle_min_elapsed_seconds,
                role_cycle_max_switches=role_cycle_max_switches,
                enable_depth_probe_tool=enable_depth_probe_tool,
                enable_verified_probe=enable_verified_probe,
                enable_supervisor_tool=enable_supervisor_tool,
                workflow_opportunity_min_stall_steps=workflow_opportunity_min_stall_steps,
                workflow_opportunity_min_elapsed_seconds=workflow_opportunity_min_elapsed_seconds,
                workflow_opportunity_outcome_window_steps=workflow_opportunity_outcome_window_steps,
                workflow_opportunity_no_gain_cooldown_steps=workflow_opportunity_no_gain_cooldown_steps,
            )
            common_env = _make_common_env(
                rule_min=rule_min,
                planning_min=planning_min,
                deep_min=deep_min,
                max_steps=max_steps,
                headed=headed,
                enable_seed_urls=enable_seed_urls,
                llm_model=llm_model,
                enable_knowledge_persistence=enable_knowledge_persistence,
                enable_action_failure_memory=enable_action_failure_memory,
                enable_similarity_route_throttling=enable_similarity_route_throttling,
                enable_actionability_aware_exploration=enable_actionability_aware_exploration,
                enable_family_local_exploration_mode=enable_family_local_exploration_mode,
                enable_periodic_family_audit=enable_periodic_family_audit,
                enable_llm_family_audit_reviewer=enable_llm_family_audit_reviewer,
                enable_workflow_commitment_policy=enable_workflow_commitment_policy,
                enable_workflow_opportunity_actions=enable_workflow_opportunity_actions,
                workflow_opportunity_min_stall_steps=profile_modules["workflow_opportunity_min_stall_steps"],
                workflow_opportunity_min_elapsed_seconds=profile_modules["workflow_opportunity_min_elapsed_seconds"],
                workflow_opportunity_outcome_window_steps=profile_modules["workflow_opportunity_outcome_window_steps"],
                workflow_opportunity_no_gain_cooldown_steps=profile_modules["workflow_opportunity_no_gain_cooldown_steps"],
                enable_role_cycle_exploration=profile_modules["enable_role_cycle_exploration"],
                role_cycle_mode=profile_modules["role_cycle_mode"],
                role_cycle_roles=profile_modules["role_cycle_roles"],
                role_cycle_min_step=profile_modules["role_cycle_min_step"],
                role_cycle_min_stall_steps=profile_modules["role_cycle_min_stall_steps"],
                role_cycle_min_elapsed_seconds=profile_modules["role_cycle_min_elapsed_seconds"],
                role_cycle_max_switches=profile_modules["role_cycle_max_switches"],
                role_cycle_admin_first_task_seconds=role_cycle_admin_first_task_seconds,
                enable_adaptive_exploration_profile=enable_adaptive_exploration_profile,
                enable_frontier_priority_policy=profile_modules["enable_frontier_priority_policy"],
                frontier_priority_early_min=profile_modules["frontier_priority_early_min"],
                frontier_priority_early_steps=profile_modules["frontier_priority_early_steps"],
                frontier_priority_stall_steps=profile_modules["frontier_priority_stall_steps"],
                frontier_priority_cooldown_steps=profile_modules["frontier_priority_cooldown_steps"],
                enable_stuck_form_submit_guard=enable_stuck_form_submit_guard,
                enable_large_form_submit_first=enable_large_form_submit_first,
                enable_adaptive_candidate_scoring=enable_adaptive_candidate_scoring,
                enable_preseed=enable_preseed,
                enable_depth_probe_tool=profile_modules["enable_depth_probe_tool"],
                depth_probe_budget_min=depth_probe_budget_min,
                depth_probe_global_budget_min=depth_probe_global_budget_min,
                depth_probe_max_calls=depth_probe_max_calls,
                depth_probe_min_stall_steps=depth_probe_min_stall_steps,
                depth_probe_min_score=depth_probe_min_score,
                depth_probe_min_gain=depth_probe_min_gain,
                depth_probe_cooldown_steps=depth_probe_cooldown_steps,
                depth_probe_failed_cooldown_steps=depth_probe_failed_cooldown_steps,
                depth_probe_gate_mode=depth_probe_gate_mode,
                enable_verified_probe=profile_modules["enable_verified_probe"],
                verified_probe_budget_sec=verified_probe_budget_sec,
                verified_probe_micro_deep_sec=verified_probe_micro_deep_sec,
                verified_probe_max_global=verified_probe_max_global,
                verified_probe_max_per_family=verified_probe_max_per_family,
                verified_probe_success_min_signal=verified_probe_success_min_signal,
                verified_probe_failure_cooldown_steps=verified_probe_failure_cooldown_steps,
                verified_probe_enable_scout=verified_probe_enable_scout,
                verified_probe_scout_min_candidate_score=verified_probe_scout_min_candidate_score,
                verified_probe_scout_min_signal=verified_probe_scout_min_signal,
                verified_probe_promote_to_depth=verified_probe_promote_to_depth,
                verified_probe_promote_min_gain=verified_probe_promote_min_gain,
                verified_probe_promote_depth_sec=verified_probe_promote_depth_sec,
                enable_supervisor_tool=profile_modules["enable_supervisor_tool"],
                supervisor_min_stall_steps=supervisor_min_stall_steps,
                supervisor_max_calls=supervisor_max_calls,
                supervisor_min_confidence=supervisor_min_confidence,
                supervisor_cooldown_steps=supervisor_cooldown_steps,
                enable_supervisor_strict_verdict=enable_supervisor_strict_verdict,
                enable_supervisor_recovery_policy=enable_supervisor_recovery_policy,
                enable_supervisor_llm_escalation=enable_supervisor_llm_escalation,
                enable_supervisor_recovery_navigate=enable_supervisor_recovery_navigate,
                supervisor_escalate_repeat=supervisor_escalate_repeat,
                supervisor_recovery_cooldown_steps=supervisor_recovery_cooldown_steps,
                supervisor_navigate_repeat=supervisor_navigate_repeat,
                supervisor_navigate_stall=supervisor_navigate_stall,
                enable_supervisor_noop_navigate=enable_supervisor_noop_navigate,
                enable_supervisor_candidate_queue=enable_supervisor_candidate_queue,
                supervisor_candidate_ttl_steps=supervisor_candidate_ttl_steps,
                enable_supervisor_structured_candidates=enable_supervisor_structured_candidates,
                supervisor_structured_max_candidates=supervisor_structured_max_candidates,
                slow_mo=profile_modules["slow_mo"],
            )
            common_env["ABLATION_PROFILE"] = run_profile
            common_env["STRATEGY_NAME"] = run_profile
            # Opt-in single-factor override: env vars named in AGENT_LAUNCHER_ENV_OVERRIDE
            # keep their explicit os.environ value instead of being reset to the profile's
            # GUI_PRESET default. Lets an ablation flip one GUI feature flag (e.g.
            # ENABLE_ONLINE_ATTENTION_AUDIT=0) while everything else stays online-attention.
            # No effect when the var is unset — default behaviour is unchanged.
            _env_overrides = {
                _v.strip()
                for _v in common_env.get("AGENT_LAUNCHER_ENV_OVERRIDE", "").split(",")
                if _v.strip()
            }
            for env_var, value in GUI_PRESETS.get(run_profile, {}).items():
                if env_var in _env_overrides:
                    continue
                if env_var in common_env:
                    common_env[env_var] = "1" if value else "0"
            feature_flags = _feature_flags_for_profile(run_profile)
            for env_var, _label, _default in GUI_FEATURES:
                if env_var in common_env:
                    feature_flags[env_var] = common_env.get(env_var, "0") == "1"
            aut_env = _build_gui_parallel_env(
                aut_name=str(run_item["aut"]),
                feature_flags=feature_flags,
                rule_min=rule_min,
                planning_min=planning_min,
                deep_min=deep_min,
                max_steps=max_steps,
                slow_mo=profile_modules["slow_mo"],
                llm_model=llm_model,
                workflow_opportunity_min_stall_steps=profile_modules["workflow_opportunity_min_stall_steps"],
                workflow_opportunity_min_elapsed_seconds=profile_modules["workflow_opportunity_min_elapsed_seconds"],
                workflow_opportunity_outcome_window_steps=profile_modules["workflow_opportunity_outcome_window_steps"],
                workflow_opportunity_no_gain_cooldown_steps=profile_modules["workflow_opportunity_no_gain_cooldown_steps"],
                enable_role_cycle_exploration=profile_modules["enable_role_cycle_exploration"],
                role_cycle_mode=profile_modules["role_cycle_mode"],
                role_cycle_roles=profile_modules["role_cycle_roles"],
                role_cycle_min_step=profile_modules["role_cycle_min_step"],
                role_cycle_min_stall_steps=profile_modules["role_cycle_min_stall_steps"],
                role_cycle_min_elapsed_seconds=profile_modules["role_cycle_min_elapsed_seconds"],
                role_cycle_max_switches=profile_modules["role_cycle_max_switches"],
                role_cycle_admin_first_task_seconds=role_cycle_admin_first_task_seconds,
                frontier_priority_early_min=profile_modules["frontier_priority_early_min"],
                frontier_priority_early_steps=profile_modules["frontier_priority_early_steps"],
                frontier_priority_stall_steps=profile_modules["frontier_priority_stall_steps"],
                frontier_priority_cooldown_steps=profile_modules["frontier_priority_cooldown_steps"],
                enable_depth_probe_tool=profile_modules["enable_depth_probe_tool"],
                depth_probe_budget_min=depth_probe_budget_min,
                depth_probe_global_budget_min=depth_probe_global_budget_min,
                depth_probe_max_calls=depth_probe_max_calls,
                depth_probe_min_stall_steps=depth_probe_min_stall_steps,
                depth_probe_min_score=depth_probe_min_score,
                depth_probe_min_gain=depth_probe_min_gain,
                depth_probe_cooldown_steps=depth_probe_cooldown_steps,
                depth_probe_failed_cooldown_steps=depth_probe_failed_cooldown_steps,
                depth_probe_gate_mode=depth_probe_gate_mode,
                enable_verified_probe=profile_modules["enable_verified_probe"],
                verified_probe_budget_sec=verified_probe_budget_sec,
                verified_probe_micro_deep_sec=verified_probe_micro_deep_sec,
                verified_probe_max_global=verified_probe_max_global,
                verified_probe_max_per_family=verified_probe_max_per_family,
                verified_probe_success_min_signal=verified_probe_success_min_signal,
                verified_probe_failure_cooldown_steps=verified_probe_failure_cooldown_steps,
                verified_probe_enable_scout=verified_probe_enable_scout,
                verified_probe_scout_min_candidate_score=verified_probe_scout_min_candidate_score,
                verified_probe_scout_min_signal=verified_probe_scout_min_signal,
                verified_probe_promote_to_depth=verified_probe_promote_to_depth,
                verified_probe_promote_min_gain=verified_probe_promote_min_gain,
                verified_probe_promote_depth_sec=verified_probe_promote_depth_sec,
                enable_supervisor_tool=profile_modules["enable_supervisor_tool"],
                supervisor_min_stall_steps=supervisor_min_stall_steps,
                supervisor_max_calls=supervisor_max_calls,
                supervisor_min_confidence=supervisor_min_confidence,
                supervisor_cooldown_steps=supervisor_cooldown_steps,
                enable_supervisor_strict_verdict=enable_supervisor_strict_verdict,
                enable_supervisor_recovery_policy=enable_supervisor_recovery_policy,
                enable_supervisor_llm_escalation=enable_supervisor_llm_escalation,
                enable_supervisor_recovery_navigate=enable_supervisor_recovery_navigate,
                supervisor_escalate_repeat=supervisor_escalate_repeat,
                supervisor_recovery_cooldown_steps=supervisor_recovery_cooldown_steps,
                supervisor_navigate_repeat=supervisor_navigate_repeat,
                supervisor_navigate_stall=supervisor_navigate_stall,
                enable_supervisor_noop_navigate=enable_supervisor_noop_navigate,
                enable_supervisor_candidate_queue=enable_supervisor_candidate_queue,
                supervisor_candidate_ttl_steps=supervisor_candidate_ttl_steps,
                enable_supervisor_structured_candidates=enable_supervisor_structured_candidates,
                supervisor_structured_max_candidates=supervisor_structured_max_candidates,
            )
            aut_env["ABLATION_PROFILE"] = run_profile
            aut_env["STRATEGY_NAME"] = run_profile
            # Final, unconditional override: any env var named in AGENT_LAUNCHER_ENV_OVERRIDE
            # keeps its explicit os.environ value, winning over profile presets AND the
            # profile-module logic in _apply_cli_profile_modules (e.g. role-cycle). This is
            # the reliable single-factor off-switch for ablations.
            for _ov in _env_overrides:
                if _ov in common_env:
                    aut_env[_ov] = common_env[_ov]
            run_specs.append(
                _spec_with_run_metadata(
                    _build_run_spec_for_aut(
                        aut_name=str(run_item["aut"]),
                        env=aut_env,
                        profile=run_profile,
                    ),
                    run_item,
                )
            )

    run_infos = {
        str(spec.get("run_key") or spec.get("aut") or ""): _run_info_from_spec(spec)
        for spec in run_specs
    }
    manifest = {
        "group_id": group_id,
        "launch_mode": launch_mode,
        "ablation_profiles": selected_profiles,
        "ablation_repeats": matrix_repeats,
        "planned_runs": [
            {
                "run_key": info["run_key"],
                "aut": info["aut"],
                "profile": info["profile"],
                "repeat_index": info["repeat_index"],
                "repeat_total": info["repeat_total"],
                "display_name": info["display_name"],
            }
            for info in run_infos.values()
        ],
    }
    (group_dir / "manifest.json").write_text(json.dumps(manifest, indent=2, ensure_ascii=True), encoding="utf-8")

    procs: dict[str, subprocess.Popen[str]] = {}
    log_handles: list[Any] = []
    pending_specs: list[dict[str, Any]] = []
    current_run_key = ""
    run_order = [str(spec.get("run_key") or spec.get("aut") or "") for spec in run_specs]
    if launch_mode in {"sequential", "ablation-sequential"}:
        pending_specs = list(run_specs)
        if pending_specs:
            first = pending_specs.pop(0)
            run_key, proc, log_handle, started_at = _launch_run_spec(
                spec=first,
                group_dir=group_dir,
                group_id=group_id,
            )
            procs[run_key] = proc
            log_handles.append(log_handle)
            current_run_key = run_key
            if run_key in run_infos:
                run_infos[run_key]["started_at"] = started_at
            label = str(run_infos.get(run_key, {}).get("display_name") or first.get("display_name") or first["aut"])
            print(
                f"Sequential Launcher | starting {label} (1/{max(1, len(run_order))})",
                flush=True,
            )
    else:
        for idx, spec in enumerate(run_specs):
            run_key, proc, log_handle, started_at = _launch_run_spec(
                spec=spec,
                group_dir=group_dir,
                group_id=group_id,
            )
            log_handles.append(log_handle)
            procs[run_key] = proc
            if run_key in run_infos:
                run_infos[run_key]["started_at"] = started_at
            if len(run_specs) > 1 and idx < (len(run_specs) - 1):
                time.sleep(PARALLEL_LAUNCH_STAGGER_SEC)

    return {
        "launch_mode": launch_mode,
        "group_id": group_id,
        "group_dir": group_dir,
        "snapshot_log": snapshot_log,
        "procs": procs,
        "run_infos": run_infos,
        "log_handles": log_handles,
        "pending_specs": pending_specs,
        "run_order": run_order,
        "completed_runs": [],
        "current_run_key": current_run_key,
        "previous_cov": {},
        "started_at": time.time(),
        "refresh_sec": refresh_sec,
        "ablation_profiles": selected_profiles,
        "ablation_repeats": matrix_repeats,
    }


def run_parallel(args: argparse.Namespace) -> int:
    targeted_testable = bool(getattr(args, "targeted_testable", getattr(args, "temac_testable", False)))
    targeted_stable_only = bool(getattr(args, "targeted_stable_only", getattr(args, "temac_stable_only", False)))
    targeted_batch_size = int(getattr(args, "targeted_batch_size", getattr(args, "temac_batch_size", 2)) or 2)
    targeted_batch_index = int(getattr(args, "targeted_batch_index", getattr(args, "temac_batch_index", 0)) or 0)
    if bool(getattr(args, "list_targeted_batches", getattr(args, "list_temac_batches", False))):
        groups = _targeted_batch_groups(
            batch_size=targeted_batch_size,
            include_experimental=not targeted_stable_only,
        )
        if not groups:
            print("No local benchmark AUT batches are currently runnable.", flush=True)
            return 0
        for idx, group in enumerate(groups, start=1):
            print(f"{idx}: {' '.join(group)}", flush=True)
        return 0

    if args.auts and (targeted_testable or targeted_batch_index):
        raise SystemExit("Choose explicit AUT names or a benchmark batch selector, not both.")

    if targeted_batch_index:
        groups = _targeted_batch_groups(
            batch_size=targeted_batch_size,
            include_experimental=not targeted_stable_only,
        )
        if not groups:
            raise SystemExit("No local benchmark AUT batches are currently runnable.")
        batch_index = targeted_batch_index
        if batch_index < 1 or batch_index > len(groups):
            raise SystemExit(f"Benchmark batch index must be between 1 and {len(groups)}.")
        auts = groups[batch_index - 1]
    elif targeted_testable:
        auts = _targeted_testable_auts(include_experimental=not targeted_stable_only)
    else:
        auts = args.auts or list(AUTS.keys())
    unknown = [aut for aut in auts if aut not in AUTS]
    if unknown:
        raise SystemExit(f"Unknown AUT(s): {' '.join(unknown)}")
    ablation_profiles = _parse_ablation_profiles(getattr(args, "ablation_profiles", None))
    if ablation_profiles:
        unknown_profiles = [name for name in ablation_profiles if name not in GUI_PRESETS]
        if unknown_profiles:
            raise SystemExit(f"Unknown ablation profile(s): {', '.join(unknown_profiles)}")
    ablation_repeats = max(1, int(getattr(args, "ablation_repeats", 1) or 1))

    if (
        not args.enable_supervisor_tool
        and (
            args.enable_supervisor_candidate_queue
            or args.enable_supervisor_structured_candidates
        )
    ):
        print(
            "WARNING: Supervisor candidate/structured settings are inactive because "
            "--enable-supervisor-tool was not provided.",
            flush=True,
        )

    run_state = _launch_parallel_group(
        auts,
        launch_mode=args.launch_mode,
        profile=args.profile,
        rule_min=args.rule_min,
        planning_min=args.planning_min,
        deep_min=args.deep_min,
        max_steps=args.max_steps,
        refresh_sec=args.refresh_sec,
        slow_mo=args.slow_mo,
        llm_model=args.llm_model,
        group_id=args.group_id or f"{args.launch_mode}_{time.strftime('%Y%m%d_%H%M%S')}",
        headed=args.headed,
        enable_seed_urls=args.enable_seed_urls,
        enable_knowledge_persistence=args.enable_knowledge_persistence,
        enable_action_failure_memory=args.enable_action_failure_memory,
        enable_similarity_route_throttling=args.enable_similarity_route_throttling,
        enable_actionability_aware_exploration=args.enable_actionability_aware_exploration,
        enable_family_local_exploration_mode=args.enable_family_local_exploration_mode,
        enable_periodic_family_audit=args.enable_periodic_family_audit,
        enable_llm_family_audit_reviewer=args.enable_llm_family_audit_reviewer,
        enable_workflow_commitment_policy=args.enable_workflow_commitment_policy,
        enable_workflow_opportunity_actions=args.enable_workflow_opportunity_actions,
        workflow_opportunity_min_stall_steps=args.workflow_opportunity_min_stall_steps,
        workflow_opportunity_min_elapsed_seconds=args.workflow_opportunity_min_elapsed_seconds,
        workflow_opportunity_outcome_window_steps=args.workflow_opportunity_outcome_window_steps,
        workflow_opportunity_no_gain_cooldown_steps=args.workflow_opportunity_no_gain_cooldown_steps,
        enable_role_cycle_exploration=args.enable_role_cycle_exploration,
        role_cycle_mode=args.role_cycle_mode,
        role_cycle_roles=args.role_cycle_roles,
        role_cycle_min_step=args.role_cycle_min_step,
        role_cycle_min_stall_steps=args.role_cycle_min_stall_steps,
        role_cycle_min_elapsed_seconds=args.role_cycle_min_elapsed_seconds,
        role_cycle_max_switches=args.role_cycle_max_switches,
        role_cycle_admin_first_task_seconds=args.role_cycle_admin_first_task_seconds,
        enable_adaptive_exploration_profile=args.enable_adaptive_exploration_profile,
        enable_frontier_priority_policy=args.enable_frontier_priority_policy,
        frontier_priority_early_min=args.frontier_priority_early_min,
        frontier_priority_early_steps=args.frontier_priority_early_steps,
        frontier_priority_stall_steps=args.frontier_priority_stall_steps,
        frontier_priority_cooldown_steps=args.frontier_priority_cooldown_steps,
        enable_stuck_form_submit_guard=args.enable_stuck_form_submit_guard,
        enable_large_form_submit_first=args.enable_large_form_submit_first,
        enable_adaptive_candidate_scoring=args.enable_adaptive_candidate_scoring,
        enable_preseed=args.enable_preseed,
        enable_depth_probe_tool=args.enable_depth_probe_tool,
        depth_probe_budget_min=args.depth_probe_budget_min,
        depth_probe_global_budget_min=args.depth_probe_global_budget_min,
        depth_probe_max_calls=args.depth_probe_max_calls,
        depth_probe_min_stall_steps=args.depth_probe_min_stall_steps,
        depth_probe_min_score=args.depth_probe_min_score,
        depth_probe_min_gain=args.depth_probe_min_gain,
        depth_probe_cooldown_steps=args.depth_probe_cooldown_steps,
        depth_probe_failed_cooldown_steps=args.depth_probe_failed_cooldown_steps,
        depth_probe_gate_mode=args.depth_probe_gate_mode,
        enable_verified_probe=args.enable_verified_probe,
        verified_probe_budget_sec=args.verified_probe_budget_sec,
        verified_probe_micro_deep_sec=args.verified_probe_micro_deep_sec,
        verified_probe_max_global=args.verified_probe_max_global,
        verified_probe_max_per_family=args.verified_probe_max_per_family,
        verified_probe_success_min_signal=args.verified_probe_success_min_signal,
        verified_probe_failure_cooldown_steps=args.verified_probe_failure_cooldown_steps,
        verified_probe_enable_scout=args.verified_probe_enable_scout,
        verified_probe_scout_min_candidate_score=args.verified_probe_scout_min_candidate_score,
        verified_probe_scout_min_signal=args.verified_probe_scout_min_signal,
        verified_probe_promote_to_depth=args.verified_probe_promote_to_depth,
        verified_probe_promote_min_gain=args.verified_probe_promote_min_gain,
        verified_probe_promote_depth_sec=args.verified_probe_promote_depth_sec,
        enable_supervisor_tool=args.enable_supervisor_tool,
        supervisor_min_stall_steps=args.supervisor_min_stall_steps,
        supervisor_max_calls=args.supervisor_max_calls,
        supervisor_min_confidence=args.supervisor_min_confidence,
        supervisor_cooldown_steps=args.supervisor_cooldown_steps,
        enable_supervisor_strict_verdict=args.enable_supervisor_strict_verdict,
        enable_supervisor_recovery_policy=args.enable_supervisor_recovery_policy,
        enable_supervisor_llm_escalation=args.enable_supervisor_llm_escalation,
        enable_supervisor_recovery_navigate=args.enable_supervisor_recovery_navigate,
        supervisor_escalate_repeat=args.supervisor_escalate_repeat,
        supervisor_recovery_cooldown_steps=args.supervisor_recovery_cooldown_steps,
        supervisor_navigate_repeat=args.supervisor_navigate_repeat,
        supervisor_navigate_stall=args.supervisor_navigate_stall,
        enable_supervisor_noop_navigate=args.enable_supervisor_noop_navigate,
        enable_supervisor_candidate_queue=args.enable_supervisor_candidate_queue,
        supervisor_candidate_ttl_steps=args.supervisor_candidate_ttl_steps,
        enable_supervisor_structured_candidates=args.enable_supervisor_structured_candidates,
        supervisor_structured_max_candidates=args.supervisor_structured_max_candidates,
        ablation_profiles=ablation_profiles,
        ablation_repeats=ablation_repeats,
        stop_existing=args.stop_existing,
    )
    procs = run_state["procs"]
    log_handles = run_state["log_handles"]
    started_at = run_state["started_at"]
    group_id = run_state["group_id"]
    group_dir = run_state["group_dir"]
    snapshot_log = run_state["snapshot_log"]
    try:
        while True:
            _maybe_advance_sequential_group(run_state)
            snapshots = _gather_run_snapshots(run_state)
            _print_dashboard(group_id, started_at, snapshots)
            _write_snapshot_log(snapshot_log, snapshots)
            if _run_state_complete(run_state):
                _finalize_summary(group_dir, snapshots)
                _write_ablation_report(group_dir, run_state, snapshots)
                break
            time.sleep(args.refresh_sec)
    finally:
        for handle in log_handles:
            handle.close()

    failed = [run_key for run_key, proc in procs.items() if proc.returncode not in (0, None)]
    final_snaps = _gather_run_snapshots(run_state)
    print()
    print("Final results:")
    for snap in final_snaps:
        label = snap.get("label") or snap.get("display_name") or snap["aut"]
        print(f"{label}: exit={snap['exit_code']} result={snap['results_dir'] or '-'}")
    return 1 if failed else 0


class ParallelLauncherGUI(tk.Tk):
    BG = "#1e1e2e"
    BG_CARD = "#282840"
    BG_INPUT = "#313244"
    FG = "#cdd6f4"
    FG_DIM = "#a6adc8"
    ACCENT = "#89b4fa"
    ACCENT_HVR = "#74c7ec"
    GREEN = "#a6e3a1"
    RED = "#f38ba8"
    YELLOW = "#f9e2af"
    SURFACE = "#45475a"
    OVERLAY = "#585b70"

    def __init__(self) -> None:
        super().__init__()
        self.title("AI Guide — Parallel Launcher")
        self.configure(bg=self.BG)
        self.geometry("1180x860")
        self.minsize(960, 720)
        self.resizable(True, True)

        self._wheel_canvas: tk.Canvas | None = None
        self._monitor_refresh_id: str | None = None
        self._run_state: dict[str, Any] | None = None
        self._launching: bool = False
        self._launch_thread: threading.Thread | None = None
        self._cards: dict[str, dict[str, tk.Label]] = {}

        self._setup_fonts()
        self._setup_styles()
        self._build_ui()
        self._restore_gui_state()
        self._render_cards()
        self._update_command_preview()
        self.after(50, self._init_canvas_width)
        self.protocol("WM_DELETE_WINDOW", self._on_close)
        # After the UI is ready, detect AUT runs left alive by a previous
        # launcher session and offer to re-attach/monitor them.
        self.after(300, self._reattach_active_runs)

    def _setup_fonts(self) -> None:
        self._font_title = tkfont.Font(family="Helvetica", size=16, weight="bold")
        self._font_section = tkfont.Font(family="Helvetica", size=11, weight="bold")
        self._font_body = tkfont.Font(family="Helvetica", size=10)
        self._font_small = tkfont.Font(family="Helvetica", size=9)
        self._font_mono = tkfont.Font(family="Courier", size=9)
        self._font_btn = tkfont.Font(family="Helvetica", size=10, weight="bold")

    def _setup_styles(self) -> None:
        style = ttk.Style(self)
        style.theme_use("clam")
        style.configure("TFrame", background=self.BG)
        style.configure("Card.TFrame", background=self.BG_CARD)
        style.configure("TLabel", background=self.BG, foreground=self.FG, font=self._font_body)
        style.configure("Card.TLabel", background=self.BG_CARD, foreground=self.FG, font=self._font_body)
        style.configure("Dim.TLabel", background=self.BG, foreground=self.FG_DIM, font=self._font_small)
        style.configure("Title.TLabel", background=self.BG, foreground=self.FG, font=self._font_title)
        style.configure("Section.TLabel", background=self.BG, foreground=self.ACCENT, font=self._font_section)
        style.configure(
            "Accent.TButton",
            background=self.ACCENT,
            foreground=self.BG,
            font=self._font_btn,
            padding=(16, 8),
        )
        style.map("Accent.TButton", background=[("active", self.ACCENT_HVR)])
        style.configure(
            "Outline.TButton",
            background=self.BG_CARD,
            foreground=self.FG,
            font=self._font_body,
            padding=(12, 6),
        )
        style.map("Outline.TButton", background=[("active", self.SURFACE)], foreground=[("active", self.ACCENT)])
        style.configure(
            "Preset.TButton",
            background=self.SURFACE,
            foreground=self.FG,
            font=self._font_small,
            padding=(8, 4),
        )
        style.map("Preset.TButton", background=[("active", self.OVERLAY)], foreground=[("active", self.ACCENT)])
        style.configure("TCombobox", fieldbackground=self.BG_INPUT, background=self.BG_INPUT, foreground=self.FG)
        style.configure("TSpinbox", fieldbackground=self.BG_INPUT, background=self.BG_INPUT, foreground=self.FG)

    def _build_ui(self) -> None:
        container = ttk.Frame(self)
        container.pack(fill="both", expand=True)

        canvas = tk.Canvas(container, bg=self.BG, highlightthickness=0)
        vscroll = ttk.Scrollbar(container, orient="vertical", command=canvas.yview)
        canvas.configure(yscrollcommand=vscroll.set)
        vscroll.pack(side="right", fill="y")
        canvas.pack(side="left", fill="both", expand=True)

        outer = ttk.Frame(canvas, padding=16)
        self._scroll_canvas = canvas
        self._canvas_window = canvas.create_window((0, 0), window=outer, anchor="nw")
        canvas.bind("<Configure>", lambda event: canvas.itemconfig(self._canvas_window, width=event.width))
        outer.bind("<Configure>", lambda _event: canvas.configure(scrollregion=canvas.bbox("all")))
        outer.bind("<Enter>", lambda _event: self._activate_mousewheel(canvas))
        outer.bind("<Leave>", lambda _event: self._deactivate_mousewheel(canvas))

        hdr = ttk.Frame(outer)
        hdr.pack(fill="x", pady=(0, 12))
        ttk.Label(hdr, text="Parallel Batch Launcher", style="Title.TLabel").pack(side="left")
        self._status_lbl = ttk.Label(hdr, text="Ready", style="Dim.TLabel")
        self._status_lbl.pack(side="right")

        ttk.Separator(outer, orient="horizontal").pack(fill="x", pady=(0, 12))

        self._init_config_vars()

        notebook = ttk.Notebook(outer)
        notebook.pack(fill="both", expand=True, pady=(0, 12))

        setup_tab = ttk.Frame(notebook, padding=8)
        modules_tab = ttk.Frame(notebook, padding=8)
        monitor_tab = ttk.Frame(notebook, padding=8)
        notebook.add(setup_tab, text="1 Setup")
        notebook.add(modules_tab, text="2 Modules")
        notebook.add(monitor_tab, text="3 Monitor")

        self._build_aut_section(setup_tab)
        self._build_control_section(setup_tab)
        self._build_preset_section(setup_tab)
        self._build_module_section(modules_tab)
        self._build_monitor_section(monitor_tab)
        self._build_command_section(monitor_tab)
        self._build_action_bar(outer)

    def _init_config_vars(self) -> None:
        self.rule_min_var = tk.IntVar(value=120)
        self.planning_min_var = tk.IntVar(value=60)
        self.deep_min_var = tk.IntVar(value=30)
        self.max_steps_var = tk.IntVar(value=3000)
        self.refresh_sec_var = tk.IntVar(value=5)
        self.slow_mo_var = tk.IntVar(value=300)
        self.launch_mode_var = tk.StringVar(value="parallel")
        self.llm_model_var = tk.StringVar(value=DEFAULT_LLM_MODEL)
        self.stop_existing_var = tk.BooleanVar(value=True)
        self.ablation_repeats_var = tk.IntVar(value=1)
        # Per-run memory guard (MB, agent process-tree RSS). Default is derived
        # from free RAM at startup; the GUI also enforces it live (red + kill).
        self.mem_guard_var = tk.IntVar(value=_default_mem_guard_mb())
        self.mem_autoexit_var = tk.BooleanVar(value=True)
        self.ablation_profile_vars = {
            name: tk.BooleanVar(value=False)
            for name in KEY_ABLATION_PRESETS
        }
        self.frontier_priority_enabled_var = tk.BooleanVar(value=False)
        self.frontier_priority_early_min_var = tk.IntVar(value=15)
        self.frontier_priority_early_steps_var = tk.IntVar(value=80)
        self.frontier_priority_stall_steps_var = tk.IntVar(value=6)
        self.frontier_priority_cooldown_steps_var = tk.IntVar(value=2)
        self.workflow_opp_stall_var = tk.IntVar(value=2)
        self.workflow_opp_elapsed_var = tk.IntVar(value=60)
        self.workflow_opp_window_var = tk.IntVar(value=4)
        self.workflow_opp_cooldown_var = tk.IntVar(value=40)
        self.role_cycle_enabled_var = tk.BooleanVar(value=False)
        self.role_cycle_mode_var = tk.StringVar(value="admin_first")
        self.role_cycle_roles_var = tk.StringVar(value="account")
        self.role_cycle_min_step_var = tk.IntVar(value=120)
        self.role_cycle_min_stall_var = tk.IntVar(value=6)
        self.role_cycle_min_elapsed_var = tk.IntVar(value=300)
        self.role_cycle_max_switches_var = tk.IntVar(value=1)
        self.role_cycle_admin_task_var = tk.IntVar(value=180)
        self.depth_probe_enabled_var = tk.BooleanVar(value=False)
        self.depth_probe_budget_min_var = tk.IntVar(value=20)
        self.depth_probe_global_budget_min_var = tk.IntVar(value=20)
        self.depth_probe_max_calls_var = tk.IntVar(value=1)
        self.depth_probe_min_stall_steps_var = tk.IntVar(value=4)
        self.depth_probe_min_score_var = tk.DoubleVar(value=6.0)
        self.depth_probe_min_gain_var = tk.DoubleVar(value=0.05)
        self.depth_probe_cooldown_steps_var = tk.IntVar(value=20)
        self.depth_probe_failed_cooldown_steps_var = tk.IntVar(value=120)
        self.depth_probe_gate_mode_var = tk.StringVar(value="score_and_stall")
        self.verified_probe_enabled_var = tk.BooleanVar(value=False)
        self.verified_probe_budget_sec_var = tk.IntVar(value=60)
        self.verified_probe_micro_deep_sec_var = tk.IntVar(value=180)
        self.verified_probe_max_global_var = tk.IntVar(value=20)
        self.verified_probe_max_per_family_var = tk.IntVar(value=1)
        self.verified_probe_success_min_signal_var = tk.DoubleVar(value=1.0)
        self.verified_probe_failure_cooldown_steps_var = tk.IntVar(value=120)
        self.verified_probe_scout_enabled_var = tk.BooleanVar(value=True)
        self.verified_probe_scout_candidate_score_var = tk.DoubleVar(value=6.5)
        self.verified_probe_scout_signal_var = tk.DoubleVar(value=4.0)
        self.verified_probe_promote_to_depth_var = tk.BooleanVar(value=False)
        self.verified_probe_promote_min_gain_var = tk.DoubleVar(value=0.05)
        self.verified_probe_promote_depth_sec_var = tk.IntVar(value=600)
        self.supervisor_tool_var = tk.BooleanVar(value=False)
        self.supervisor_strict_verdict_var = tk.BooleanVar(value=True)
        self.supervisor_recovery_policy_var = tk.BooleanVar(value=True)
        self.supervisor_llm_escalation_var = tk.BooleanVar(value=True)
        self.supervisor_recovery_navigate_var = tk.BooleanVar(value=True)
        self.supervisor_escalate_repeat_var = tk.IntVar(value=2)
        self.supervisor_recovery_cooldown_steps_var = tk.IntVar(value=36)
        self.supervisor_navigate_repeat_var = tk.IntVar(value=2)
        self.supervisor_navigate_stall_var = tk.IntVar(value=5)
        self.supervisor_noop_navigate_var = tk.BooleanVar(value=False)
        self.supervisor_candidate_queue_var = tk.BooleanVar(value=True)
        self.supervisor_candidate_ttl_steps_var = tk.IntVar(value=24)
        self.supervisor_structured_candidates_var = tk.BooleanVar(value=True)
        self.supervisor_structured_max_candidates_var = tk.IntVar(value=4)
        self._init_feature_vars()

    def _init_feature_vars(self) -> None:
        self.feat_vars: dict[str, tk.BooleanVar] = {}
        for env_var, _label, default in GUI_FEATURES:
            if env_var == "ENABLE_SUPERVISOR_TOOL":
                var = self.supervisor_tool_var
            elif env_var == "ENABLE_FRONTIER_PRIORITY_POLICY":
                var = self.frontier_priority_enabled_var
            else:
                var = tk.BooleanVar(value=default)
            self.feat_vars[env_var] = var

    def _build_control_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="RUN BUDGET", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE, highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        row1 = tk.Frame(card, bg=self.BG_CARD)
        row1.pack(fill="x", pady=(0, 8))
        for idx, (label, var) in enumerate(
            (
                ("Rule (min)", self.rule_min_var),
                ("Task Plan (min)", self.planning_min_var),
                ("Deep (min)", self.deep_min_var),
                ("Max Steps", self.max_steps_var),
                ("Refresh (s)", self.refresh_sec_var),
                ("Slow Mo", self.slow_mo_var),
            ),
            start=0,
        ):
            base_col = 2 + idx * 2
            tk.Label(row1, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=0, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                row1,
                from_=0 if "Slow" in label else 1,
                to=99999,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=0, column=base_col + 1, padx=(6, 18), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        row2 = tk.Frame(card, bg=self.BG_CARD)
        row2.pack(fill="x")
        tk.Label(row2, text="Launch Mode:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).pack(side="left")
        mode_select = ttk.Combobox(
            row2,
            textvariable=self.launch_mode_var,
            values=("parallel", "sequential", "ablation-sequential"),
            state="readonly",
            width=20,
        )
        mode_select.pack(side="left", padx=(6, 16))
        mode_select.bind("<<ComboboxSelected>>", lambda _e: self._update_command_preview())
        tk.Label(row2, text="LLM Model:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).pack(side="left")
        model_select = ttk.Combobox(
            row2,
            textvariable=self.llm_model_var,
            values=("gpt-4o", "gpt-4o-mini"),
            state="readonly",
            width=15,
        )
        model_select.pack(side="left", padx=(6, 16))
        model_select.bind("<<ComboboxSelected>>", lambda _e: self._update_command_preview())
        tk.Label(
            row2,
            text="GPT-4o matches targeted planning agents.",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(side="left", fill="x", expand=True)
        cb = tk.Checkbutton(
            row2,
            text="Stop Existing AUTs First",
            variable=self.stop_existing_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        )
        cb.pack(side="right")

        memrow = tk.Frame(card, bg=self.BG_CARD)
        memrow.pack(fill="x", pady=(8, 0))
        tk.Label(memrow, text="Mem Guard (MB/run):", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).pack(side="left")
        mem_spin = ttk.Spinbox(
            memrow,
            from_=512,
            to=64000,
            increment=100,
            textvariable=self.mem_guard_var,
            width=8,
            command=self._update_command_preview,
        )
        mem_spin.pack(side="left", padx=(6, 8))
        mem_spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
        ttk.Button(memrow, text="Auto", style="Outline.TButton", width=5,
                   command=self._reset_mem_guard_default).pack(side="left", padx=(0, 12))
        mem_auto = tk.Checkbutton(
            memrow,
            text="Red + exit AUT on overflow",
            variable=self.mem_autoexit_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
        )
        mem_auto.pack(side="left")
        self._free_ram_lbl = tk.Label(memrow, text=f"Free RAM: {_free_ram_mb()} MB", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small, anchor="e")
        self._free_ram_lbl.pack(side="right")

        row3 = tk.Frame(card, bg=self.BG_CARD)
        row3.pack(fill="x", pady=(8, 0))
        tk.Checkbutton(
            row3,
            text="Visible Browser (single sequential run)",
            variable=self.feat_vars["HEADED_MODE"],
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        ).pack(side="left")
        tk.Label(
            row3,
            text="Repeats:",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
        ).pack(side="left", padx=(18, 6))
        repeats_spin = ttk.Spinbox(
            row3,
            from_=1,
            to=99,
            textvariable=self.ablation_repeats_var,
            width=5,
            command=self._update_command_preview,
        )
        repeats_spin.pack(side="left")
        repeats_spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
        repeats_spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
        repeats_spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())
        tk.Label(
            row3,
            text="Sequential repeats rerun the detected preset; ablation-sequential uses the checked presets below.",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(side="left", padx=(12, 0), fill="x", expand=True)

    def _build_module_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="EXPERIMENT MODULES", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE, highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        tk.Label(
            card,
            text="Optional tools that can spend budget differently from the baseline crawler.",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(fill="x", pady=(0, 8))

        frontier_row = tk.Frame(card, bg=self.BG_CARD)
        frontier_row.pack(fill="x", pady=(2, 8))
        tk.Checkbutton(
            frontier_row,
            text="Enable Early Frontier Priority",
            variable=self.frontier_priority_enabled_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        ).grid(row=0, column=0, sticky="w", padx=(0, 18))
        frontier_fields = (
            ("Early (min)", self.frontier_priority_early_min_var, 0, 999),
            ("Early Steps", self.frontier_priority_early_steps_var, 0, 9999),
            ("Stall Escape", self.frontier_priority_stall_steps_var, 1, 999),
            ("Cooldown", self.frontier_priority_cooldown_steps_var, 0, 999),
        )
        for idx, (label, var, low, high) in enumerate(frontier_fields):
            base_col = 2 + idx * 2
            tk.Label(frontier_row, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=0, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                frontier_row,
                from_=low,
                to=high,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=0, column=base_col + 1, padx=(6, 14), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        workflow_row = tk.Frame(card, bg=self.BG_CARD)
        workflow_row.pack(fill="x", pady=(8, 0))
        tk.Label(
            workflow_row,
            text="Workflow Opportunity:",
            bg=self.BG_CARD,
            fg=self.ACCENT,
            font=self._font_small,
        ).grid(row=0, column=0, sticky="w", padx=(0, 18))
        workflow_fields = (
            ("Min Stall", self.workflow_opp_stall_var, 1, 100),
            ("Min Elapsed (s)", self.workflow_opp_elapsed_var, 0, 3600),
            ("Outcome Window", self.workflow_opp_window_var, 1, 100),
            ("No-Gain CD", self.workflow_opp_cooldown_var, 0, 9999),
        )
        for idx, (label, var, low, high) in enumerate(workflow_fields):
            base_col = 2 + idx * 2
            tk.Label(workflow_row, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=0, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                workflow_row,
                from_=low,
                to=high,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=0, column=base_col + 1, padx=(6, 14), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        role_row = tk.Frame(card, bg=self.BG_CARD)
        role_row.pack(fill="x", pady=(8, 0))
        tk.Checkbutton(
            role_row,
            text="Role Cycle:",
            variable=self.role_cycle_enabled_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        ).grid(row=0, column=0, sticky="w", padx=(0, 18))
        tk.Label(role_row, text="Mode:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=0, column=2, sticky="w")
        role_mode_combo = ttk.Combobox(
            role_row,
            textvariable=self.role_cycle_mode_var,
            values=("admin_first", "stall"),
            width=14,
            state="readonly",
        )
        role_mode_combo.grid(row=0, column=3, padx=(6, 14), sticky="w")
        role_mode_combo.bind("<<ComboboxSelected>>", lambda _e: self._update_command_preview())
        tk.Label(role_row, text="Roles:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=0, column=4, sticky="w")
        roles_entry = ttk.Entry(role_row, textvariable=self.role_cycle_roles_var, width=18)
        roles_entry.grid(row=0, column=5, padx=(6, 14), sticky="w")
        roles_entry.bind("<KeyRelease>", lambda _e: self._update_command_preview())
        role_fields = (
            ("Min Step", self.role_cycle_min_step_var, 0, 99999),
            ("Min Stall", self.role_cycle_min_stall_var, 0, 999),
            ("Min Elapsed (s)", self.role_cycle_min_elapsed_var, 0, 99999),
            ("Max Switch", self.role_cycle_max_switches_var, 0, 20),
            ("Admin Task (s)", self.role_cycle_admin_task_var, 0, 9999),
        )
        for idx, (label, var, low, high) in enumerate(role_fields):
            field_row = 1 + idx // 3
            base_col = (idx % 3) * 2
            tk.Label(role_row, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=field_row, column=base_col, sticky="w", pady=(4, 0))
            spin = ttk.Spinbox(
                role_row,
                from_=low,
                to=high,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=field_row, column=base_col + 1, padx=(6, 14), pady=(4, 0), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        row3 = tk.Frame(card, bg=self.BG_CARD)
        row3.pack(fill="x", pady=(10, 0))
        depth_cb = tk.Checkbutton(
            row3,
            text="Enable Depth Probe Tool",
            variable=self.depth_probe_enabled_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        )
        depth_cb.grid(row=0, column=0, sticky="w", padx=(0, 18))

        probe_fields = (
            ("Probe (min)", self.depth_probe_budget_min_var, 1, 999),
            ("Global (min)", self.depth_probe_global_budget_min_var, 1, 999),
            ("Max Calls", self.depth_probe_max_calls_var, 1, 20),
            ("Min Stall", self.depth_probe_min_stall_steps_var, 0, 100),
            ("Min Score (DEPTH_PROBE_MIN_SCORE)", self.depth_probe_min_score_var, 0, 100),
            ("Min Gain", self.depth_probe_min_gain_var, 0, 100),
            ("Cooldown", self.depth_probe_cooldown_steps_var, 0, 999),
            ("Fail CD", self.depth_probe_failed_cooldown_steps_var, 0, 999),
        )
        for idx, (label, var, low, high) in enumerate(probe_fields):
            field_row = idx // 4
            base_col = 2 + (idx % 4) * 2
            tk.Label(row3, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=field_row, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                row3,
                from_=low,
                to=high,
                increment=0.05 if "Gain" in label else 0.5 if "Score" in label else 1,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=field_row, column=base_col + 1, padx=(6, 14), pady=(0, 3), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        row4 = tk.Frame(card, bg=self.BG_CARD)
        row4.pack(fill="x", pady=(8, 0))
        ttk.Button(
            row4,
            text="2h / 20m Probe",
            style="Preset.TButton",
            command=self._apply_2h_20m_probe_preset,
        ).pack(side="left")
        tk.Label(row4, text="Gate:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).pack(side="left", padx=(16, 6))
        gate_combo = ttk.Combobox(
            row4,
            textvariable=self.depth_probe_gate_mode_var,
            values=("score_and_stall", "score_or_stall", "score_only", "stall_only"),
            width=16,
            state="readonly",
        )
        gate_combo.pack(side="left")
        gate_combo.bind("<<ComboboxSelected>>", lambda _e: self._update_command_preview())

        row5 = tk.Frame(card, bg=self.BG_CARD)
        row5.pack(fill="x", pady=(8, 0))
        tk.Checkbutton(
            row5,
            text="Enable Verified Probe",
            variable=self.verified_probe_enabled_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        ).grid(row=0, column=0, sticky="w", padx=(0, 18))
        verified_fields = (
            ("Budget (s)", self.verified_probe_budget_sec_var, 1, 999),
            ("Micro Deep (s)", self.verified_probe_micro_deep_sec_var, 0, 999),
            ("Max Global", self.verified_probe_max_global_var, 0, 999),
            ("Max/Family", self.verified_probe_max_per_family_var, 0, 20),
            ("Min Signal", self.verified_probe_success_min_signal_var, 0, 100),
            ("Fail CD", self.verified_probe_failure_cooldown_steps_var, 0, 999),
        )
        for idx, (label, var, low, high) in enumerate(verified_fields):
            field_row = idx // 3
            base_col = 2 + (idx % 3) * 2
            tk.Label(row5, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=field_row, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                row5,
                from_=low,
                to=high,
                increment=0.5 if "Signal" in label else 1,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=field_row, column=base_col + 1, padx=(6, 14), pady=(0, 3), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        row6 = tk.Frame(card, bg=self.BG_CARD)
        row6.pack(fill="x", pady=(8, 0))
        tk.Checkbutton(
            row6,
            text="Scout Near-Gate Candidates",
            variable=self.verified_probe_scout_enabled_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        ).grid(row=0, column=0, sticky="w", padx=(0, 18))
        tk.Checkbutton(
            row6,
            text="Promote Scout Gain To Depth",
            variable=self.verified_probe_promote_to_depth_var,
            bg=self.BG_CARD,
            fg=self.FG,
            selectcolor=self.BG_INPUT,
            activebackground=self.BG_CARD,
            activeforeground=self.ACCENT,
            font=self._font_body,
            highlightthickness=0,
            bd=0,
            command=self._update_command_preview,
        ).grid(row=0, column=1, sticky="w", padx=(0, 18))
        scout_fields = (
            ("Scout Score", self.verified_probe_scout_candidate_score_var, 0, 100),
            ("Scout Signal", self.verified_probe_scout_signal_var, 0, 100),
            ("Promote Gain", self.verified_probe_promote_min_gain_var, 0, 100),
            ("Promote Sec", self.verified_probe_promote_depth_sec_var, 0, 9999),
        )
        for idx, (label, var, low, high) in enumerate(scout_fields):
            field_row = 1 + (idx // 4)
            base_col = (idx % 4) * 2
            tk.Label(row6, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=field_row, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                row6,
                from_=low,
                to=high,
                increment=0.05 if "Gain" in label else 0.5 if "Score" in label or "Signal" in label else 30,
                textvariable=var,
                width=7,
                command=self._update_command_preview,
            )
            spin.grid(row=field_row, column=base_col + 1, padx=(6, 14), pady=(3, 0), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

        row7 = tk.Frame(card, bg=self.BG_CARD)
        row7.pack(fill="x", pady=(8, 0))
        row7_header = tk.Frame(row7, bg=self.BG_CARD)
        row7_header.pack(fill="x", pady=(0, 4))
        tk.Label(
            row7_header,
            text="Supervisor Recovery:",
            bg=self.BG_CARD,
            fg=self.ACCENT,
            font=self._font_small,
        ).pack(side="left", padx=(0, 8))
        ttk.Button(
            row7_header,
            text="Safe 8/2",
            style="Preset.TButton",
            command=self._apply_safe_supervisor_recovery_preset,
        ).pack(side="left", padx=(0, 6))
        ttk.Button(
            row7_header,
            text="Aggressive 24/4",
            style="Preset.TButton",
            command=self._apply_aggressive_supervisor_recovery_preset,
        ).pack(side="left", padx=(0, 10))
        tk.Label(
            row7_header,
            text="Safe keeps recovery from dominating BFS; Aggressive matches the previous experiment.",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
        ).pack(side="left", fill="x", expand=True)

        row7_checks = tk.Frame(row7, bg=self.BG_CARD)
        row7_checks.pack(fill="x")
        for idx, (label, var) in enumerate(
            (
                ("Supervisor Tool", self.supervisor_tool_var),
                ("Supervisor Strict Verdict", self.supervisor_strict_verdict_var),
                ("Deterministic Recovery", self.supervisor_recovery_policy_var),
                ("LLM Escalation", self.supervisor_llm_escalation_var),
                ("Recovery Navigate", self.supervisor_recovery_navigate_var),
                ("Noop First Nav", self.supervisor_noop_navigate_var),
                ("Candidate Queue", self.supervisor_candidate_queue_var),
                ("Structured Cand", self.supervisor_structured_candidates_var),
            )
        ):
            check_row, check_col = divmod(idx, 4)
            tk.Checkbutton(
                row7_checks,
                text=label,
                variable=var,
                bg=self.BG_CARD,
                fg=self.FG,
                selectcolor=self.BG_INPUT,
                activebackground=self.BG_CARD,
                activeforeground=self.ACCENT,
                font=self._font_body,
                highlightthickness=0,
                bd=0,
                command=self._update_command_preview,
            ).grid(row=check_row, column=check_col, sticky="w", padx=(0, 18), pady=(0, 2))

        row7_fields = tk.Frame(row7, bg=self.BG_CARD)
        row7_fields.pack(fill="x", pady=(4, 0))
        supervisor_fields = (
            ("Esc Repeat", self.supervisor_escalate_repeat_var, 1, 20),
            ("Recovery CD", self.supervisor_recovery_cooldown_steps_var, 1, 999),
            ("Nav Repeat", self.supervisor_navigate_repeat_var, 1, 20),
            ("Nav Stall", self.supervisor_navigate_stall_var, 1, 99),
            ("Recovery TTL", self.supervisor_candidate_ttl_steps_var, 1, 999),
            ("Structured Max", self.supervisor_structured_max_candidates_var, 1, 20),
        )
        for idx, (label, var, low, high) in enumerate(supervisor_fields):
            field_row = idx // 3
            base_col = (idx % 3) * 2
            tk.Label(row7_fields, text=f"{label}:", bg=self.BG_CARD, fg=self.FG_DIM, font=self._font_small).grid(row=field_row, column=base_col, sticky="w")
            spin = ttk.Spinbox(
                row7_fields,
                from_=low,
                to=high,
                textvariable=var,
                width=6,
                command=self._update_command_preview,
            )
            spin.grid(row=field_row, column=base_col + 1, padx=(6, 18), pady=(0, 3), sticky="w")
            spin.bind("<KeyRelease>", lambda _e: self._update_command_preview())
            spin.bind("<<Increment>>", lambda _e: self._update_command_preview())
            spin.bind("<<Decrement>>", lambda _e: self._update_command_preview())

    def _build_preset_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="PROFILE PRESETS", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        row = ttk.Frame(parent)
        row.pack(fill="x", pady=(0, 12))
        for column in range(3):
            row.columnconfigure(column, weight=1, uniform="preset")
        for index, name in enumerate(KEY_ABLATION_PRESETS):
            ttk.Button(
                row,
                text=name,
                style="Preset.TButton",
                command=lambda preset_name=name: self._apply_preset(preset_name),
            ).grid(
                row=index // 3,
                column=index % 3,
                sticky="ew",
                padx=(0 if index % 3 == 0 else 3, 0 if index % 3 == 2 else 3),
                pady=(0, 6),
            )

        queue_card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE, highlightthickness=1, padx=16, pady=12)
        queue_card.pack(fill="x", pady=(0, 12))
        tk.Label(
            queue_card,
            text="Ablation Sequential Queue",
            bg=self.BG_CARD,
            fg=self.ACCENT,
            font=self._font_small,
            anchor="w",
        ).pack(anchor="w", pady=(0, 6))
        tk.Label(
            queue_card,
            text="勾選要跑的 preset。若勾選超過一個，會依照下面顯示順序逐一執行。",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(fill="x", pady=(0, 8))
        checks = tk.Frame(queue_card, bg=self.BG_CARD)
        checks.pack(fill="x")
        for idx, name in enumerate(KEY_ABLATION_PRESETS):
            r, c = divmod(idx, 3)
            tk.Checkbutton(
                checks,
                text=name,
                variable=self.ablation_profile_vars[name],
                bg=self.BG_CARD,
                fg=self.FG,
                selectcolor=self.BG_INPUT,
                activebackground=self.BG_CARD,
                activeforeground=self.ACCENT,
                font=self._font_body,
                highlightthickness=0,
                bd=0,
                command=self._update_command_preview,
            ).grid(row=r, column=c, sticky="w", padx=(0, 18), pady=(0, 4))

    def _build_feature_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="ADVANCED ABLATION TOGGLES", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE, highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        tk.Label(
            card,
            text="Low-level ablation switches. The Setup and Modules tabs are the normal path.",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(fill="x", pady=(0, 8))

        feature_meta = {env_var: (label, default) for env_var, label, default in GUI_FEATURES}
        assigned: set[str] = set()
        grouped_specs: list[tuple[str, list[str]]] = []
        for group_name, env_vars in GUI_FEATURE_GROUPS:
            present = [env_var for env_var in env_vars if env_var in feature_meta]
            if present:
                grouped_specs.append((group_name, present))
                assigned.update(present)
        remaining = [env_var for env_var, _label, _default in GUI_FEATURES if env_var not in assigned]
        if remaining:
            grouped_specs.append(("Other", remaining))

        groups_wrap = tk.Frame(card, bg=self.BG_CARD)
        groups_wrap.pack(fill="x")

        group_cols = 2
        for group_idx, (group_name, env_vars) in enumerate(grouped_specs):
            group = tk.Frame(
                groups_wrap,
                bg=self.BG_CARD,
                highlightbackground=self.SURFACE,
                highlightthickness=1,
                padx=12,
                pady=10,
            )
            r, c = divmod(group_idx, group_cols)
            group.grid(row=r, column=c, sticky="nsew", padx=(0, 12) if c == 0 else (0, 0), pady=(0, 10))
            groups_wrap.grid_columnconfigure(c, weight=1)

            tk.Label(
                group,
                text=group_name,
                bg=self.BG_CARD,
                fg=self.ACCENT,
                font=self._font_small,
                anchor="w",
            ).pack(anchor="w", pady=(0, 6))

            for env_var in env_vars:
                label, _default = feature_meta[env_var]
                var = self.feat_vars[env_var]
                cb = tk.Checkbutton(
                    group,
                    text=label,
                    variable=var,
                    bg=self.BG_CARD,
                    fg=self.FG,
                    selectcolor=self.BG_INPUT,
                    activebackground=self.BG_CARD,
                    activeforeground=self.ACCENT,
                    font=self._font_body,
                    anchor="w",
                    highlightthickness=0,
                    bd=0,
                    command=self._update_command_preview,
                )
                cb.pack(anchor="w", fill="x", pady=2)

    def _build_aut_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="AUT SELECTION", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE, highlightthickness=1, padx=16, pady=12)
        card.pack(fill="x", pady=(0, 12))

        desc = tk.Label(
            card,
            text="Select multiple AUTs and launch them in parallel. The UI below will track each run in its own card.",
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        )
        desc.pack(fill="x", pady=(0, 8))
        tk.Label(
            card,
            text=_targeted_target_status_text(),
            bg=self.BG_CARD,
            fg=self.FG_DIM,
            font=self._font_small,
            anchor="w",
        ).pack(fill="x", pady=(0, 8))

        grid_frame = tk.Frame(card, bg=self.BG_CARD)
        grid_frame.pack(fill="x", pady=(0, 8))
        self.aut_vars: dict[str, tk.BooleanVar] = {}
        cols = 4
        for idx, aut_name in enumerate(AUTS):
            var = tk.BooleanVar(value=False)
            self.aut_vars[aut_name] = var
            cb = tk.Checkbutton(
                grid_frame,
                text=f"{aut_name}",
                variable=var,
                bg=self.BG_CARD,
                fg=self.FG,
                selectcolor=self.BG_INPUT,
                activebackground=self.BG_CARD,
                activeforeground=self.ACCENT,
                font=self._font_body,
                anchor="w",
                highlightthickness=0,
                bd=0,
                command=self._update_command_preview,
            )
            r, c = divmod(idx, cols)
            cb.grid(row=r, column=c, sticky="w", padx=(0, 28), pady=2)

        btn_row = tk.Frame(card, bg=self.BG_CARD)
        btn_row.pack(fill="x")
        ttk.Button(btn_row, text="Select All", style="Preset.TButton", command=self._select_all_auts).pack(side="left", padx=(0, 6))
        ttk.Button(btn_row, text="Deselect All", style="Preset.TButton", command=self._deselect_all_auts).pack(side="left")

    def _build_monitor_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="LIVE MONITOR", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        card = tk.Frame(parent, bg=self.BG_CARD, highlightbackground=self.SURFACE, highlightthickness=1, padx=16, pady=12)
        card.pack(fill="both", expand=True, pady=(0, 12))

        top = tk.Frame(card, bg=self.BG_CARD)
        top.pack(fill="x", pady=(0, 8))
        self._group_lbl = tk.Label(top, text="Group: —", bg=self.BG_CARD, fg=self.ACCENT, font=self._font_body, anchor="w")
        self._group_lbl.pack(side="left")
        self._elapsed_lbl = tk.Label(top, text="Elapsed: —", bg=self.BG_CARD, fg=self.FG, font=self._font_body, anchor="e")
        self._elapsed_lbl.pack(side="right")

        monitor_wrap = tk.Frame(card, bg=self.BG_CARD)
        monitor_wrap.pack(fill="both", expand=True)
        monitor_canvas = tk.Canvas(monitor_wrap, bg=self.BG_CARD, highlightthickness=0, height=420)
        monitor_scroll = ttk.Scrollbar(monitor_wrap, orient="vertical", command=monitor_canvas.yview)
        monitor_canvas.configure(yscrollcommand=monitor_scroll.set)
        monitor_scroll.pack(side="right", fill="y")
        monitor_canvas.pack(side="left", fill="both", expand=True)

        self._monitor_inner = tk.Frame(monitor_canvas, bg=self.BG_CARD)
        self._monitor_window = monitor_canvas.create_window((0, 0), window=self._monitor_inner, anchor="nw")
        monitor_canvas.bind("<Configure>", lambda event: monitor_canvas.itemconfig(self._monitor_window, width=event.width))
        self._monitor_inner.bind("<Configure>", lambda _event: monitor_canvas.configure(scrollregion=monitor_canvas.bbox("all")))
        monitor_canvas.bind("<Enter>", lambda _event: self._activate_mousewheel(monitor_canvas))
        monitor_canvas.bind("<Leave>", lambda _event: self._deactivate_mousewheel(monitor_canvas))
        self._monitor_canvas = monitor_canvas

    def _build_command_section(self, parent: ttk.Frame) -> None:
        ttk.Label(parent, text="COMMAND PREVIEW", style="Section.TLabel").pack(anchor="w", pady=(0, 6))
        self.cmd_text = tk.Text(
            parent,
            height=5,
            width=100,
            wrap="word",
            state="disabled",
            bg=self.BG_INPUT,
            fg=self.FG,
            insertbackground=self.FG,
            font=self._font_mono,
            relief="flat",
            highlightbackground=self.SURFACE,
            highlightthickness=1,
            padx=10,
            pady=8,
        )
        self.cmd_text.pack(fill="x", pady=(0, 12))

    def _build_action_bar(self, parent: ttk.Frame) -> None:
        bar = ttk.Frame(parent)
        bar.pack(fill="x")
        ttk.Button(bar, text="Preview", style="Outline.TButton", command=self._update_command_preview).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Refresh Cards", style="Outline.TButton", command=self._refresh_once).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Detect Running", style="Outline.TButton", command=self._detect_running_now).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Stop All AUTs", style="Outline.TButton", command=self._stop_all_now).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Early Finish", style="Outline.TButton", command=self._early_finish_active_run).pack(side="left", padx=(0, 8))
        ttk.Button(bar, text="Launch Batch", style="Accent.TButton", command=self._launch_from_gui).pack(side="right")

    def _init_canvas_width(self) -> None:
        try:
            self.update_idletasks()
            width = self._scroll_canvas.winfo_width() or self.winfo_width() or 1200
            self._scroll_canvas.itemconfig(self._canvas_window, width=width)
        except Exception:
            pass

    def _activate_mousewheel(self, canvas: tk.Canvas) -> None:
        self._wheel_canvas = canvas
        try:
            if sys.platform.startswith("linux"):
                self.bind_all("<Button-4>", self._on_mousewheel)
                self.bind_all("<Button-5>", self._on_mousewheel)
            else:
                self.bind_all("<MouseWheel>", self._on_mousewheel)
        except Exception:
            pass

    def _deactivate_mousewheel(self, canvas: tk.Canvas) -> None:
        if self._wheel_canvas is canvas:
            self._wheel_canvas = None
        try:
            if sys.platform.startswith("linux"):
                self.unbind_all("<Button-4>")
                self.unbind_all("<Button-5>")
            else:
                self.unbind_all("<MouseWheel>")
        except Exception:
            pass

    def _on_mousewheel(self, event: tk.Event) -> None:
        canvas = self._wheel_canvas
        if canvas is None:
            return
        try:
            if sys.platform.startswith("linux"):
                delta = -1 if getattr(event, "num", None) == 4 else 1
            else:
                raw = getattr(event, "delta", 0)
                delta = int(-1 * (raw / 120)) if raw else 0
            if delta:
                canvas.yview_scroll(delta, "units")
        except Exception:
            pass

    def _selected_auts(self) -> list[str]:
        return [name for name, var in self.aut_vars.items() if var.get()]

    def _selected_ablation_profiles(self) -> list[str]:
        profiles = [
            name for name in KEY_ABLATION_PRESETS
            if self.ablation_profile_vars.get(name) and self.ablation_profile_vars[name].get()
        ]
        return profiles or [self._detected_profile()]

    def _effective_profiles_for_launch(self) -> list[str]:
        if str(self.launch_mode_var.get() or "parallel") == "ablation-sequential":
            return self._selected_ablation_profiles()
        # Prefer the clicked preset when feature-flag detection can't distinguish it: the
        # -broad+role/+config/+auto variants share -broad's GUI feature flags (they differ
        # only by profile-name-keyed env), so detection collapses them to online-attention-
        # broad and the button choice is lost. If the current flags still detect as
        # online-attention-broad and the user clicked one of those variants, honor it;
        # once the user hand-edits flags away from that baseline, fall back to detection.
        active = str(getattr(self, "_active_preset_name", "") or "")
        detected = self._detected_profile()
        _broad_variants = ("online-attention-broad", "online-attention-broad+role",
                           "online-attention-broad+config", "online-attention-broad+auto")
        if active in _broad_variants and detected == "online-attention-broad":
            return [active]
        return [detected]

    def _effective_repeat_count(self) -> int:
        if str(self.launch_mode_var.get() or "parallel") in {"sequential", "ablation-sequential"}:
            return max(1, self.ablation_repeats_var.get())
        return 1

    def _planned_run_items(self) -> list[dict[str, Any]]:
        auts = self._selected_auts() or list(AUTS.keys())
        return _build_run_plan(auts, self._effective_profiles_for_launch(), self._effective_repeat_count())

    def _build_gui_state_payload(self) -> dict[str, Any]:
        return {
            "rule_min": self.rule_min_var.get(),
            "planning_min": self.planning_min_var.get(),
            "deep_min": self.deep_min_var.get(),
            "max_steps": self.max_steps_var.get(),
            "refresh_sec": self.refresh_sec_var.get(),
            "slow_mo": self.slow_mo_var.get(),
            "launch_mode": self.launch_mode_var.get(),
            "llm_model": self.llm_model_var.get(),
            "stop_existing": self.stop_existing_var.get(),
            "ablation_repeats": self.ablation_repeats_var.get(),
            "ablation_profiles_selected": {
                name: var.get()
                for name, var in self.ablation_profile_vars.items()
            },
            "frontier_priority_enabled": self.frontier_priority_enabled_var.get(),
            "frontier_priority_early_min": self.frontier_priority_early_min_var.get(),
            "frontier_priority_early_steps": self.frontier_priority_early_steps_var.get(),
            "frontier_priority_stall_steps": self.frontier_priority_stall_steps_var.get(),
            "frontier_priority_cooldown_steps": self.frontier_priority_cooldown_steps_var.get(),
            "workflow_opp_stall": self.workflow_opp_stall_var.get(),
            "workflow_opp_elapsed": self.workflow_opp_elapsed_var.get(),
            "workflow_opp_window": self.workflow_opp_window_var.get(),
            "workflow_opp_cooldown": self.workflow_opp_cooldown_var.get(),
            "role_cycle_enabled": self.role_cycle_enabled_var.get(),
            "role_cycle_mode": self.role_cycle_mode_var.get(),
            "role_cycle_roles": self.role_cycle_roles_var.get(),
            "role_cycle_min_step": self.role_cycle_min_step_var.get(),
            "role_cycle_min_stall": self.role_cycle_min_stall_var.get(),
            "role_cycle_min_elapsed": self.role_cycle_min_elapsed_var.get(),
            "role_cycle_max_switches": self.role_cycle_max_switches_var.get(),
            "role_cycle_admin_task": self.role_cycle_admin_task_var.get(),
            "depth_probe_enabled": self.depth_probe_enabled_var.get(),
            "depth_probe_budget_min": self.depth_probe_budget_min_var.get(),
            "depth_probe_global_budget_min": self.depth_probe_global_budget_min_var.get(),
            "depth_probe_max_calls": self.depth_probe_max_calls_var.get(),
            "depth_probe_min_stall_steps": self.depth_probe_min_stall_steps_var.get(),
            "depth_probe_min_score": self.depth_probe_min_score_var.get(),
            "depth_probe_min_gain": self.depth_probe_min_gain_var.get(),
            "depth_probe_cooldown_steps": self.depth_probe_cooldown_steps_var.get(),
            "depth_probe_failed_cooldown_steps": self.depth_probe_failed_cooldown_steps_var.get(),
            "depth_probe_gate_mode": self.depth_probe_gate_mode_var.get(),
            "verified_probe_enabled": self.verified_probe_enabled_var.get(),
            "verified_probe_budget_sec": self.verified_probe_budget_sec_var.get(),
            "verified_probe_micro_deep_sec": self.verified_probe_micro_deep_sec_var.get(),
            "verified_probe_max_global": self.verified_probe_max_global_var.get(),
            "verified_probe_max_per_family": self.verified_probe_max_per_family_var.get(),
            "verified_probe_success_min_signal": self.verified_probe_success_min_signal_var.get(),
            "verified_probe_failure_cooldown_steps": self.verified_probe_failure_cooldown_steps_var.get(),
            "verified_probe_scout_enabled": self.verified_probe_scout_enabled_var.get(),
            "verified_probe_scout_candidate_score": self.verified_probe_scout_candidate_score_var.get(),
            "verified_probe_scout_signal": self.verified_probe_scout_signal_var.get(),
            "verified_probe_promote_to_depth": self.verified_probe_promote_to_depth_var.get(),
            "verified_probe_promote_min_gain": self.verified_probe_promote_min_gain_var.get(),
            "verified_probe_promote_depth_sec": self.verified_probe_promote_depth_sec_var.get(),
            "supervisor_strict_verdict": self.supervisor_strict_verdict_var.get(),
            "supervisor_recovery_policy": self.supervisor_recovery_policy_var.get(),
            "supervisor_llm_escalation": self.supervisor_llm_escalation_var.get(),
            "supervisor_recovery_navigate": self.supervisor_recovery_navigate_var.get(),
            "supervisor_escalate_repeat": self.supervisor_escalate_repeat_var.get(),
            "supervisor_recovery_cooldown_steps": self.supervisor_recovery_cooldown_steps_var.get(),
            "supervisor_navigate_repeat": self.supervisor_navigate_repeat_var.get(),
            "supervisor_navigate_stall": self.supervisor_navigate_stall_var.get(),
            "supervisor_noop_navigate": self.supervisor_noop_navigate_var.get(),
            "supervisor_candidate_queue": self.supervisor_candidate_queue_var.get(),
            "supervisor_candidate_ttl_steps": self.supervisor_candidate_ttl_steps_var.get(),
            "supervisor_structured_candidates": self.supervisor_structured_candidates_var.get(),
            "supervisor_structured_max_candidates": self.supervisor_structured_max_candidates_var.get(),
            "features": self._current_feature_flags(),
            "auts": {
                aut_name: var.get()
                for aut_name, var in self.aut_vars.items()
            },
        }

    def _save_gui_state(self) -> None:
        try:
            GUI_STATE_PATH.write_text(
                json.dumps(self._build_gui_state_payload(), indent=2, ensure_ascii=True),
                encoding="utf-8",
            )
        except Exception:
            pass

    def _restore_gui_state(self) -> None:
        if not GUI_STATE_PATH.exists():
            return
        try:
            payload = json.loads(GUI_STATE_PATH.read_text(encoding="utf-8"))
        except Exception:
            return

        scalar_vars = {
            "rule_min": self.rule_min_var,
            "planning_min": self.planning_min_var,
            "deep_min": self.deep_min_var,
            "max_steps": self.max_steps_var,
            "refresh_sec": self.refresh_sec_var,
            "slow_mo": self.slow_mo_var,
            "launch_mode": self.launch_mode_var,
            "llm_model": self.llm_model_var,
            "stop_existing": self.stop_existing_var,
            "ablation_repeats": self.ablation_repeats_var,
            "frontier_priority_enabled": self.frontier_priority_enabled_var,
            "frontier_priority_early_min": self.frontier_priority_early_min_var,
            "frontier_priority_early_steps": self.frontier_priority_early_steps_var,
            "frontier_priority_stall_steps": self.frontier_priority_stall_steps_var,
            "frontier_priority_cooldown_steps": self.frontier_priority_cooldown_steps_var,
            "workflow_opp_stall": self.workflow_opp_stall_var,
            "workflow_opp_elapsed": self.workflow_opp_elapsed_var,
            "workflow_opp_window": self.workflow_opp_window_var,
            "workflow_opp_cooldown": self.workflow_opp_cooldown_var,
            "role_cycle_enabled": self.role_cycle_enabled_var,
            "role_cycle_mode": self.role_cycle_mode_var,
            "role_cycle_roles": self.role_cycle_roles_var,
            "role_cycle_min_step": self.role_cycle_min_step_var,
            "role_cycle_min_stall": self.role_cycle_min_stall_var,
            "role_cycle_min_elapsed": self.role_cycle_min_elapsed_var,
            "role_cycle_max_switches": self.role_cycle_max_switches_var,
            "role_cycle_admin_task": self.role_cycle_admin_task_var,
            "depth_probe_enabled": self.depth_probe_enabled_var,
            "depth_probe_budget_min": self.depth_probe_budget_min_var,
            "depth_probe_global_budget_min": self.depth_probe_global_budget_min_var,
            "depth_probe_max_calls": self.depth_probe_max_calls_var,
            "depth_probe_min_stall_steps": self.depth_probe_min_stall_steps_var,
            "depth_probe_min_score": self.depth_probe_min_score_var,
            "depth_probe_min_gain": self.depth_probe_min_gain_var,
            "depth_probe_cooldown_steps": self.depth_probe_cooldown_steps_var,
            "depth_probe_failed_cooldown_steps": self.depth_probe_failed_cooldown_steps_var,
            "depth_probe_gate_mode": self.depth_probe_gate_mode_var,
            "verified_probe_enabled": self.verified_probe_enabled_var,
            "verified_probe_budget_sec": self.verified_probe_budget_sec_var,
            "verified_probe_micro_deep_sec": self.verified_probe_micro_deep_sec_var,
            "verified_probe_max_global": self.verified_probe_max_global_var,
            "verified_probe_max_per_family": self.verified_probe_max_per_family_var,
            "verified_probe_success_min_signal": self.verified_probe_success_min_signal_var,
            "verified_probe_failure_cooldown_steps": self.verified_probe_failure_cooldown_steps_var,
            "verified_probe_scout_enabled": self.verified_probe_scout_enabled_var,
            "verified_probe_scout_candidate_score": self.verified_probe_scout_candidate_score_var,
            "verified_probe_scout_signal": self.verified_probe_scout_signal_var,
            "verified_probe_promote_to_depth": self.verified_probe_promote_to_depth_var,
            "verified_probe_promote_min_gain": self.verified_probe_promote_min_gain_var,
            "verified_probe_promote_depth_sec": self.verified_probe_promote_depth_sec_var,
            "supervisor_strict_verdict": self.supervisor_strict_verdict_var,
            "supervisor_recovery_policy": self.supervisor_recovery_policy_var,
            "supervisor_llm_escalation": self.supervisor_llm_escalation_var,
            "supervisor_recovery_navigate": self.supervisor_recovery_navigate_var,
            "supervisor_escalate_repeat": self.supervisor_escalate_repeat_var,
            "supervisor_recovery_cooldown_steps": self.supervisor_recovery_cooldown_steps_var,
            "supervisor_navigate_repeat": self.supervisor_navigate_repeat_var,
            "supervisor_navigate_stall": self.supervisor_navigate_stall_var,
            "supervisor_noop_navigate": self.supervisor_noop_navigate_var,
            "supervisor_candidate_queue": self.supervisor_candidate_queue_var,
            "supervisor_candidate_ttl_steps": self.supervisor_candidate_ttl_steps_var,
            "supervisor_structured_candidates": self.supervisor_structured_candidates_var,
            "supervisor_structured_max_candidates": self.supervisor_structured_max_candidates_var,
        }
        for key, var in scalar_vars.items():
            if key in payload:
                try:
                    var.set(payload[key])
                except Exception:
                    pass

        selected_ablation_profiles = payload.get("ablation_profiles_selected", {})
        if isinstance(selected_ablation_profiles, dict):
            for name, enabled in selected_ablation_profiles.items():
                if name in self.ablation_profile_vars:
                    self.ablation_profile_vars[name].set(bool(enabled))
        else:
            legacy_profiles = _parse_ablation_profiles(payload.get("ablation_profiles", ""))
            for name in legacy_profiles:
                if name in self.ablation_profile_vars:
                    self.ablation_profile_vars[name].set(True)

        for env_var, enabled in payload.get("features", {}).items():
            if env_var in self.feat_vars:
                self.feat_vars[env_var].set(bool(enabled))

        for aut_name, enabled in payload.get("auts", {}).items():
            if aut_name in self.aut_vars:
                self.aut_vars[aut_name].set(bool(enabled))

    def _current_feature_flags(self) -> dict[str, bool]:
        return {
            env_var: self.feat_vars[env_var].get()
            for env_var, _label, _default in GUI_FEATURES
        }

    def _detected_profile(self) -> str:
        return _detect_profile_from_feature_flags(self._current_feature_flags())

    def _apply_2h_20m_probe_preset(self) -> None:
        self.rule_min_var.set(120)
        self.planning_min_var.set(0)
        self.deep_min_var.set(0)
        self.max_steps_var.set(3000)
        self.depth_probe_enabled_var.set(True)
        self.depth_probe_budget_min_var.set(10)
        self.depth_probe_global_budget_min_var.set(20)
        self.depth_probe_max_calls_var.set(2)
        self.depth_probe_min_stall_steps_var.set(4)
        self.depth_probe_min_score_var.set(6.0)
        self.depth_probe_min_gain_var.set(0.05)
        self.depth_probe_cooldown_steps_var.set(20)
        self.depth_probe_failed_cooldown_steps_var.set(120)
        self.depth_probe_gate_mode_var.set("score_and_stall")
        self.verified_probe_enabled_var.set(True)
        self.verified_probe_budget_sec_var.set(60)
        self.verified_probe_micro_deep_sec_var.set(180)
        self.verified_probe_max_global_var.set(20)
        self.verified_probe_max_per_family_var.set(1)
        self.verified_probe_success_min_signal_var.set(4.5)
        self.verified_probe_failure_cooldown_steps_var.set(120)
        self.verified_probe_scout_enabled_var.set(True)
        self.verified_probe_scout_candidate_score_var.set(6.5)
        self.verified_probe_scout_signal_var.set(4.0)
        self.verified_probe_promote_to_depth_var.set(True)
        self.verified_probe_promote_min_gain_var.set(0.05)
        self.verified_probe_promote_depth_sec_var.set(600)
        self.supervisor_strict_verdict_var.set(True)
        self.supervisor_recovery_policy_var.set(True)
        self.supervisor_llm_escalation_var.set(True)
        self.supervisor_recovery_navigate_var.set(True)
        self.supervisor_escalate_repeat_var.set(2)
        self.supervisor_recovery_cooldown_steps_var.set(36)
        self.supervisor_navigate_repeat_var.set(2)
        self.supervisor_navigate_stall_var.set(5)
        self.supervisor_noop_navigate_var.set(False)
        self.supervisor_candidate_queue_var.set(True)
        self.supervisor_candidate_ttl_steps_var.set(24)
        self.supervisor_structured_candidates_var.set(True)
        self.supervisor_structured_max_candidates_var.set(4)
        for env_var in (
            "ENABLE_FAMILY_LOCAL_EXPLORATION_MODE",
            "ENABLE_PERIODIC_FAMILY_AUDIT",
            "ENABLE_LLM_FAMILY_AUDIT_REVIEWER",
            "ENABLE_WORKFLOW_COMMITMENT_POLICY",
            "ENABLE_SUPERVISOR_TOOL",
        ):
            if env_var in self.feat_vars:
                self.feat_vars[env_var].set(env_var == "ENABLE_SUPERVISOR_TOOL")
        if "ENABLE_DEEP_AUDIT_V2" in self.feat_vars:
            self.feat_vars["ENABLE_DEEP_AUDIT_V2"].set(True)
        self._update_command_preview()

    def _apply_safe_supervisor_recovery_preset(self) -> None:
        self.supervisor_tool_var.set(True)
        self.supervisor_strict_verdict_var.set(True)
        self.supervisor_recovery_policy_var.set(True)
        self.supervisor_llm_escalation_var.set(True)
        self.supervisor_recovery_navigate_var.set(True)
        self.supervisor_noop_navigate_var.set(False)
        self.supervisor_candidate_queue_var.set(True)
        self.supervisor_candidate_ttl_steps_var.set(8)
        self.supervisor_structured_candidates_var.set(True)
        self.supervisor_structured_max_candidates_var.set(2)
        self.supervisor_recovery_cooldown_steps_var.set(72)
        self.supervisor_navigate_repeat_var.set(1)
        self.supervisor_navigate_stall_var.set(6)
        self.supervisor_escalate_repeat_var.set(2)
        if "ENABLE_SUPERVISOR_TOOL" in self.feat_vars:
            self.feat_vars["ENABLE_SUPERVISOR_TOOL"].set(True)
        self._update_command_preview()

    def _apply_aggressive_supervisor_recovery_preset(self) -> None:
        self.supervisor_tool_var.set(True)
        self.supervisor_strict_verdict_var.set(True)
        self.supervisor_recovery_policy_var.set(True)
        self.supervisor_llm_escalation_var.set(True)
        self.supervisor_recovery_navigate_var.set(True)
        self.supervisor_noop_navigate_var.set(False)
        self.supervisor_candidate_queue_var.set(True)
        self.supervisor_candidate_ttl_steps_var.set(24)
        self.supervisor_structured_candidates_var.set(True)
        self.supervisor_structured_max_candidates_var.set(4)
        self.supervisor_recovery_cooldown_steps_var.set(36)
        self.supervisor_navigate_repeat_var.set(2)
        self.supervisor_navigate_stall_var.set(5)
        self.supervisor_escalate_repeat_var.set(2)
        if "ENABLE_SUPERVISOR_TOOL" in self.feat_vars:
            self.feat_vars["ENABLE_SUPERVISOR_TOOL"].set(True)
        self._update_command_preview()

    def _apply_preset_gui_overrides(self, name: str) -> None:
        overrides = _key_ablation_gui_overrides(name)
        if not overrides:
            return
        scalar_vars = {
            "rule_min": self.rule_min_var,
            "planning_min": self.planning_min_var,
            "deep_min": self.deep_min_var,
            "max_steps": self.max_steps_var,
            "refresh_sec": self.refresh_sec_var,
            "slow_mo": self.slow_mo_var,
            "launch_mode": self.launch_mode_var,
            "llm_model": self.llm_model_var,
            "stop_existing": self.stop_existing_var,
        }
        for key, value in overrides.items():
            var = scalar_vars.get(key)
            if var is not None:
                var.set(value)

    def _apply_preset(self, name: str) -> None:
        overrides = GUI_PRESETS.get(name, {})
        for env_var, _label, default in GUI_FEATURES:
            self.feat_vars[env_var].set(default)
        for env_var, value in overrides.items():
            if env_var in self.feat_vars:
                self.feat_vars[env_var].set(value)
        self._apply_preset_gui_overrides(name)
        self._apply_comparison_profile_modules(name)
        # Remember the clicked preset. Variants that differ only by profile-name-keyed env
        # (online-attention-broad+role/+config/+auto share -broad's GUI feature flags) are
        # otherwise collapsed to a single detected profile at launch — the button choice
        # would be lost. Cleared when the user hand-edits a feature flag (→ back to detect).
        self._active_preset_name = name
        self._update_command_preview()

    def _apply_comparison_profile_modules(self, name: str) -> None:
        """Synchronize module-level controls for the three comparison presets.

        GUI_FEATURES covers env toggles, but several expensive tools are driven
        by separate module checkboxes/spinboxes.  Keep those aligned so the
        quick preset buttons actually change the launched run.
        """
        if name not in {"dom-baseline", "guided-lite", "guided-heavy", "logic-template", "reflective-workflow", "role-value", "aligned-planning", "online-attention", "online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto", "state-transition", "resource-chain"}:
            return

        # Comparison runs should not be slowed down by display delay unless the
        # user changes it after applying the preset.
        self.slow_mo_var.set(0)

        if name == "dom-baseline":
            self.frontier_priority_enabled_var.set(False)
            self.role_cycle_enabled_var.set(False)
            self.depth_probe_enabled_var.set(False)
            self.verified_probe_enabled_var.set(False)
            self.supervisor_tool_var.set(False)
            self.workflow_opp_stall_var.set(2)
            self.workflow_opp_elapsed_var.set(60)
            self.workflow_opp_window_var.set(4)
            self.workflow_opp_cooldown_var.set(40)
            return

        if name in {"guided-lite", "logic-template", "reflective-workflow", "role-value", "aligned-planning", "online-attention", "online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto", "state-transition", "resource-chain"}:
            self.frontier_priority_enabled_var.set(True)
            self.frontier_priority_early_min_var.set(30)
            self.frontier_priority_early_steps_var.set(240)
            self.frontier_priority_stall_steps_var.set(4)
            self.frontier_priority_cooldown_steps_var.set(1)
            self.role_cycle_enabled_var.set(name in {"role-value", "aligned-planning", "online-attention", "online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto", "state-transition", "resource-chain"})
            if name in {"role-value", "aligned-planning", "online-attention", "online-attention-broad", "online-attention-broad+role", "online-attention-broad+config", "online-attention-broad+auto", "state-transition", "resource-chain"}:
                self.role_cycle_mode_var.set("stall")
                self.role_cycle_roles_var.set("account,admin")
                self.role_cycle_min_step_var.set(80)
                self.role_cycle_min_stall_var.set(5)
                self.role_cycle_min_elapsed_var.set(180)
                self.role_cycle_max_switches_var.set(0)
            self.depth_probe_enabled_var.set(False)
            self.verified_probe_enabled_var.set(False)
            self.supervisor_tool_var.set(False)
            self.workflow_opp_stall_var.set(1)
            self.workflow_opp_elapsed_var.set(0)
            self.workflow_opp_window_var.set(3)
            self.workflow_opp_cooldown_var.set(80)
            return

        # guided-heavy: keep the fuller agent stack available for direct
        # comparison against the cheap guided-lite path.
        self.frontier_priority_enabled_var.set(True)
        self.frontier_priority_early_min_var.set(15)
        self.frontier_priority_early_steps_var.set(80)
        self.frontier_priority_stall_steps_var.set(6)
        self.frontier_priority_cooldown_steps_var.set(2)
        self.role_cycle_enabled_var.set(True)
        self.role_cycle_mode_var.set("admin_first")
        self.role_cycle_roles_var.set("account")
        self.role_cycle_min_step_var.set(120)
        self.role_cycle_min_stall_var.set(6)
        self.role_cycle_min_elapsed_var.set(300)
        self.role_cycle_max_switches_var.set(1)
        self.depth_probe_enabled_var.set(False)
        self.verified_probe_enabled_var.set(True)
        self.verified_probe_budget_sec_var.set(60)
        self.verified_probe_micro_deep_sec_var.set(180)
        self.verified_probe_max_global_var.set(20)
        self.verified_probe_max_per_family_var.set(1)
        self.verified_probe_success_min_signal_var.set(1.0)
        self.supervisor_tool_var.set(True)
        self.supervisor_strict_verdict_var.set(True)
        self.supervisor_recovery_policy_var.set(True)
        self.supervisor_llm_escalation_var.set(True)
        self.supervisor_recovery_navigate_var.set(True)
        self.supervisor_candidate_queue_var.set(True)
        self.supervisor_structured_candidates_var.set(True)
        self.supervisor_structured_max_candidates_var.set(4)
        self.supervisor_recovery_cooldown_steps_var.set(36)
        self.workflow_opp_stall_var.set(2)
        self.workflow_opp_elapsed_var.set(60)
        self.workflow_opp_window_var.set(4)
        self.workflow_opp_cooldown_var.set(40)

    def _build_run_specs_from_gui(self, auts: list[str]) -> list[dict[str, Any]]:
        feature_flags = self._current_feature_flags()
        launch_mode = str(self.launch_mode_var.get() or "parallel")
        profiles = self._effective_profiles_for_launch()
        repeats = self._effective_repeat_count()
        run_plan = _build_run_plan(auts, profiles, repeats)
        run_specs: list[dict[str, Any]] = []
        for run_item in run_plan:
            aut = str(run_item["aut"])
            profile_name = str(run_item["profile"])
            if launch_mode == "ablation-sequential":
                profile_flags = dict(feature_flags) if profile_name == "custom" else _feature_flags_for_profile(profile_name)
            else:
                profile_flags = dict(feature_flags)
            if self.feat_vars["HEADED_MODE"].get():
                profile_flags["HEADED_MODE"] = True
            env = _build_gui_parallel_env(
                aut_name=aut,
                feature_flags=profile_flags,
                rule_min=self.rule_min_var.get(),
                planning_min=self.planning_min_var.get(),
                deep_min=self.deep_min_var.get(),
                max_steps=self.max_steps_var.get(),
                slow_mo=self.slow_mo_var.get(),
                llm_model=self.llm_model_var.get(),
                enable_depth_probe_tool=self.depth_probe_enabled_var.get(),
                depth_probe_budget_min=self.depth_probe_budget_min_var.get(),
                depth_probe_global_budget_min=self.depth_probe_global_budget_min_var.get(),
                depth_probe_max_calls=self.depth_probe_max_calls_var.get(),
                depth_probe_min_stall_steps=self.depth_probe_min_stall_steps_var.get(),
                depth_probe_min_score=self.depth_probe_min_score_var.get(),
                depth_probe_min_gain=self.depth_probe_min_gain_var.get(),
                depth_probe_cooldown_steps=self.depth_probe_cooldown_steps_var.get(),
                depth_probe_failed_cooldown_steps=self.depth_probe_failed_cooldown_steps_var.get(),
                depth_probe_gate_mode=self.depth_probe_gate_mode_var.get(),
                enable_verified_probe=self.verified_probe_enabled_var.get(),
                verified_probe_budget_sec=self.verified_probe_budget_sec_var.get(),
                verified_probe_micro_deep_sec=self.verified_probe_micro_deep_sec_var.get(),
                verified_probe_max_global=self.verified_probe_max_global_var.get(),
                verified_probe_max_per_family=self.verified_probe_max_per_family_var.get(),
                verified_probe_success_min_signal=self.verified_probe_success_min_signal_var.get(),
                verified_probe_failure_cooldown_steps=self.verified_probe_failure_cooldown_steps_var.get(),
                verified_probe_enable_scout=self.verified_probe_scout_enabled_var.get(),
                verified_probe_scout_min_candidate_score=self.verified_probe_scout_candidate_score_var.get(),
                verified_probe_scout_min_signal=self.verified_probe_scout_signal_var.get(),
                verified_probe_promote_to_depth=self.verified_probe_promote_to_depth_var.get(),
                verified_probe_promote_min_gain=self.verified_probe_promote_min_gain_var.get(),
                verified_probe_promote_depth_sec=self.verified_probe_promote_depth_sec_var.get(),
                frontier_priority_early_min=self.frontier_priority_early_min_var.get(),
                frontier_priority_early_steps=self.frontier_priority_early_steps_var.get(),
                frontier_priority_stall_steps=self.frontier_priority_stall_steps_var.get(),
                frontier_priority_cooldown_steps=self.frontier_priority_cooldown_steps_var.get(),
                workflow_opportunity_min_stall_steps=self.workflow_opp_stall_var.get(),
                workflow_opportunity_min_elapsed_seconds=self.workflow_opp_elapsed_var.get(),
                workflow_opportunity_outcome_window_steps=self.workflow_opp_window_var.get(),
                workflow_opportunity_no_gain_cooldown_steps=self.workflow_opp_cooldown_var.get(),
                enable_role_cycle_exploration=self.role_cycle_enabled_var.get(),
                role_cycle_mode=self.role_cycle_mode_var.get(),
                role_cycle_roles=self.role_cycle_roles_var.get(),
                role_cycle_min_step=self.role_cycle_min_step_var.get(),
                role_cycle_min_stall_steps=self.role_cycle_min_stall_var.get(),
                role_cycle_min_elapsed_seconds=self.role_cycle_min_elapsed_var.get(),
                role_cycle_max_switches=self.role_cycle_max_switches_var.get(),
                role_cycle_admin_first_task_seconds=self.role_cycle_admin_task_var.get(),
                enable_supervisor_tool=profile_flags.get("ENABLE_SUPERVISOR_TOOL", False),
                enable_supervisor_strict_verdict=self.supervisor_strict_verdict_var.get(),
                enable_supervisor_recovery_policy=self.supervisor_recovery_policy_var.get(),
                enable_supervisor_llm_escalation=self.supervisor_llm_escalation_var.get(),
                enable_supervisor_recovery_navigate=self.supervisor_recovery_navigate_var.get(),
                supervisor_escalate_repeat=self.supervisor_escalate_repeat_var.get(),
                supervisor_recovery_cooldown_steps=self.supervisor_recovery_cooldown_steps_var.get(),
                supervisor_navigate_repeat=self.supervisor_navigate_repeat_var.get(),
                supervisor_navigate_stall=self.supervisor_navigate_stall_var.get(),
                enable_supervisor_noop_navigate=self.supervisor_noop_navigate_var.get(),
                enable_supervisor_candidate_queue=self.supervisor_candidate_queue_var.get(),
                supervisor_candidate_ttl_steps=self.supervisor_candidate_ttl_steps_var.get(),
                enable_supervisor_structured_candidates=self.supervisor_structured_candidates_var.get(),
                supervisor_structured_max_candidates=self.supervisor_structured_max_candidates_var.get(),
            )
            env["ABLATION_PROFILE"] = profile_name
            env["STRATEGY_NAME"] = profile_name
            # Memory guard: user-configurable per-run RSS ceiling. The agent
            # self-trims at the soft limit; the GUI also enforces it live.
            try:
                _mem_soft = max(512, int(self.mem_guard_var.get()))
            except Exception:
                _mem_soft = _default_mem_guard_mb()
            env["ENABLE_MEMORY_GUARD"] = "1"
            env["MEMORY_GUARD_TREE_RSS_MB"] = str(_mem_soft)
            # Hard (kill/rebuild) ceiling floored at 4096 MB (4 GB) per user request:
            # the machine can spare that much, so avoid premature hard-kills that
            # truncated heavy AUTs (e.g. gadael) mid-exploration.
            env["MEMORY_GUARD_HARD_TREE_RSS_MB"] = str(max(4096, int(_mem_soft * 1.15)))
            run_specs.append(
                _spec_with_run_metadata(
                    _build_run_spec_for_aut(
                        aut_name=aut,
                        env=env,
                        profile=profile_name,
                    ),
                    run_item,
                )
            )
        return run_specs

    def _select_all_auts(self) -> None:
        for var in self.aut_vars.values():
            var.set(True)
        self._update_command_preview()

    def _deselect_all_auts(self) -> None:
        for var in self.aut_vars.values():
            var.set(False)
        self._update_command_preview()

    def _reset_mem_guard_default(self) -> None:
        """Recompute the memory-guard default from current free RAM."""
        self.mem_guard_var.set(_default_mem_guard_mb())
        _free_lbl = getattr(self, "_free_ram_lbl", None)
        if _free_lbl is not None:
            _free_lbl.config(text=f"Free RAM: {_free_ram_mb()} MB")
        self._update_command_preview()

    def _kill_run_for_memory(self, run_key: str, proc: "subprocess.Popen[str]", rss: int, limit: int) -> None:
        """Terminate a run (and its process tree) that exceeded the memory ceiling."""
        try:
            if psutil is not None and proc and proc.pid:
                parent = psutil.Process(proc.pid)
                for child in parent.children(recursive=True):
                    try:
                        child.terminate()
                    except Exception:
                        pass
                parent.terminate()
                _gone, alive = psutil.wait_procs([parent], timeout=5) if hasattr(psutil, "wait_procs") else ([], [])
                for p in alive:
                    try:
                        p.kill()
                    except Exception:
                        pass
            elif proc:
                proc.terminate()
        except Exception:
            try:
                proc.terminate()
            except Exception:
                pass
        try:
            self._status_lbl.config(
                text=f"{run_key}: stopped — memory {rss} MB exceeded {limit} MB ceiling",
                foreground=self.RED,
            )
        except Exception:
            pass

    # ---- alive-run detection / detachment (survive launcher close) ----
    def _persist_active_runs(self) -> None:
        """Record still-running runs (pid + identity) so a future launcher
        session can re-attach to them. Runs are spawned start_new_session=True,
        so they already survive the launcher closing; this file lets the GUI
        find and monitor them again."""
        state = self._run_state
        if not state:
            return
        procs: dict[str, subprocess.Popen[str]] = state.get("procs", {})
        run_infos: dict[str, dict[str, Any]] = state.get("run_infos", {})
        group_id = str(state.get("group_id") or "")
        runs = []
        for run_key, proc in procs.items():
            try:
                if proc.poll() is not None:
                    continue
            except Exception:
                continue
            info = run_infos.get(run_key, {})
            runs.append(
                {
                    "run_key": run_key,
                    "aut": str(info.get("aut") or run_key),
                    "display_name": str(info.get("display_name") or run_key),
                    "profile": str(info.get("profile") or ""),
                    "pid": int(getattr(proc, "pid", 0) or 0),
                    "run_tag": f"{group_id}_{run_key}",
                    "started_at": info.get("started_at"),
                }
            )
        try:
            if runs:
                ACTIVE_RUNS_PATH.write_text(
                    json.dumps(
                        {
                            "group_id": group_id,
                            "group_dir": str(state.get("group_dir") or ""),
                            "launch_mode": str(state.get("launch_mode") or "parallel"),
                            "started_at": state.get("started_at"),
                            "runs": runs,
                        },
                        ensure_ascii=False,
                    ),
                    encoding="utf-8",
                )
            else:
                self._clear_active_runs()
        except Exception:
            pass

    def _clear_active_runs(self) -> None:
        try:
            ACTIVE_RUNS_PATH.unlink()
        except Exception:
            pass

    def _scan_live_agent_runs(self) -> list[dict[str, Any]]:
        """Scan the process table for live agent runs (python main.py under this
        repo) and describe each from its environment (AUT_NAME / RUN_TAG /
        profile). Catches runs the launcher did not itself start."""
        out: list[dict[str, Any]] = []
        if psutil is None:
            return out
        seen: set[int] = set()
        repo = SCRIPT_DIR.resolve()
        for p in psutil.process_iter(["pid", "cmdline"]):
            try:
                cmd = p.info.get("cmdline") or []
                if not any("main.py" in str(c) for c in cmd):
                    continue
                if p.pid in seen:
                    continue
                env = p.environ()
                aut = env.get("AUT_NAME")
                if not aut:
                    continue
                try:
                    cwd = Path(p.cwd()).resolve()
                    under_repo = (cwd == repo) or (repo in cwd.parents)
                except Exception:
                    under_repo = False
                if not under_repo and str(repo) not in str(env.get("OUTPUT_DIR") or ""):
                    continue
                seen.add(p.pid)
                profile = env.get("ABLATION_PROFILE") or env.get("STRATEGY_NAME") or ""
                out.append(
                    {
                        "run_key": aut,
                        "aut": aut,
                        "display_name": f"{aut} | {profile}" if profile else aut,
                        "profile": profile,
                        "pid": p.pid,
                        "run_tag": env.get("RUN_TAG") or aut,
                        "started_at": p.create_time(),
                    }
                )
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                continue
            except Exception:
                continue
        return out

    def _detect_running_now(self) -> None:
        """Manual trigger: re-scan for live AUT runs and attach to them."""
        if self._run_state:
            messagebox.showinfo("Detect Running", "Already monitoring a run. Stop or finish it first.")
            return
        self._reattach_active_runs()
        if not self._run_state:
            messagebox.showinfo("Detect Running", "No live AUT runs detected.")

    def _reattach_active_runs(self) -> None:
        """On startup (or on demand), detect runs left alive by a previous
        session OR started elsewhere, and — if the user agrees — rebuild the
        monitor to track them (memory guard, coverage, role status all resume).
        Does not resume a sequential queue; only currently-alive runs."""
        if self._run_state:
            return
        data: dict[str, Any] = {}
        candidates: dict[int, dict[str, Any]] = {}
        # (a) runs this launcher persisted (started here in a previous session)
        if ACTIVE_RUNS_PATH.exists():
            try:
                data = json.loads(ACTIVE_RUNS_PATH.read_text(encoding="utf-8"))
                for r in data.get("runs", []):
                    pid = int(r.get("pid") or 0)
                    if pid and _pid_alive_for_run(pid, str(r.get("run_tag") or "")):
                        candidates[pid] = r
            except Exception:
                data = {}
        # (b) live agent processes started anywhere (scan the process table)
        for r in self._scan_live_agent_runs():
            candidates.setdefault(int(r["pid"]), r)
        alive = list(candidates.values())
        if not alive:
            self._clear_active_runs()
            return
        names = ", ".join(str(r.get("display_name") or r.get("run_key")) for r in alive)
        try:
            resume = messagebox.askyesno(
                "Re-attach to running AUTs",
                f"Detected {len(alive)} AUT run(s) still alive from a previous session:\n\n{names}\n\nRe-attach and monitor them?",
            )
        except Exception:
            resume = True
        if not resume:
            return
        procs: dict[str, subprocess.Popen[str]] = {}
        run_infos: dict[str, dict[str, Any]] = {}
        run_order: list[str] = []
        for r in alive:
            rk = str(r.get("run_key"))
            procs[rk] = _ReattachedProc(int(r.get("pid")))
            run_infos[rk] = {
                "run_key": rk,
                "aut": str(r.get("aut") or rk),
                "profile": str(r.get("profile") or ""),
                "repeat_index": 1,
                "repeat_total": 1,
                "display_name": str(r.get("display_name") or rk),
                "started_at": r.get("started_at") or time.time(),
                "final_snapshot": None,
            }
            run_order.append(rk)
        group_dir = Path(str(data.get("group_dir") or (PARALLEL_RUNS_ROOT / str(data.get("group_id") or "reattached"))))
        self._run_state = {
            "group_id": str(data.get("group_id") or "reattached"),
            "group_dir": group_dir,
            "launch_mode": "parallel",
            "procs": procs,
            "run_infos": run_infos,
            "run_order": run_order,
            "previous_cov": {},
            "pending_specs": [],
            "completed_runs": [],
            "started_at": data.get("started_at") or time.time(),
            "snapshot_log": group_dir / "snapshots.jsonl",
            "log_handles": [],
        }
        self._render_cards()
        try:
            self._status_lbl.config(text=f"Re-attached to {len(alive)} running AUT(s)", foreground=self.GREEN)
        except Exception:
            pass
        self._schedule_refresh()

    def _truncate(self, value: str, limit: int = 88) -> str:
        if len(value) <= limit:
            return value
        return value[: limit - 3] + "..."

    def _render_cards(self) -> None:
        if self._run_state and self._run_state.get("run_infos"):
            card_items = [
                self._run_state["run_infos"][run_key]
                for run_key in self._run_state.get("run_order", [])
                if run_key in self._run_state["run_infos"]
            ]
        else:
            card_items = self._planned_run_items()
        for child in self._monitor_inner.winfo_children():
            child.destroy()
        self._cards.clear()

        for item in card_items:
            aut = str(item.get("aut") or "")
            run_key = str(item.get("run_key") or aut)
            display_name = str(item.get("display_name") or aut)
            card = tk.Frame(self._monitor_inner, bg=self.BG_INPUT, highlightbackground=self.SURFACE, highlightthickness=1, padx=12, pady=10)
            card.pack(fill="x", pady=(0, 8))

            hdr = tk.Frame(card, bg=self.BG_INPUT)
            hdr.pack(fill="x")
            title = tk.Label(hdr, text=display_name, bg=self.BG_INPUT, fg=self.ACCENT, font=self._font_section, anchor="w")
            title.pack(side="left")
            exit_lbl = tk.Label(hdr, text="WAIT", bg=self.BG_INPUT, fg=self.YELLOW, font=self._font_small, anchor="e")
            exit_lbl.pack(side="right")

            info1 = tk.Label(card, text="PID: -   Step: -   Pages: -   States: -   Stall: -", bg=self.BG_INPUT, fg=self.FG, font=self._font_body, anchor="w")
            info1.pack(fill="x", pady=(4, 0))
            info2 = tk.Label(card, text="Line: -   Branch: -", bg=self.BG_INPUT, fg=self.FG, font=self._font_body, anchor="w")
            info2.pack(fill="x", pady=(2, 0))
            info3 = tk.Label(card, text="Phase: -   Stage: -", bg=self.BG_INPUT, fg=self.FG, font=self._font_body, anchor="w")
            info3.pack(fill="x", pady=(2, 0))
            info4 = tk.Label(card, text="Elapsed: -   Remaining: -   History: -   dLine: -   dBranch: -", bg=self.BG_INPUT, fg=self.FG, font=self._font_body, anchor="w")
            info4.pack(fill="x", pady=(2, 0))
            url_lbl = tk.Label(card, text="URL: -", bg=self.BG_INPUT, fg=self.FG_DIM, font=self._font_small, anchor="w")
            url_lbl.pack(fill="x", pady=(2, 0))
            res_lbl = tk.Label(card, text="Result: -", bg=self.BG_INPUT, fg=self.FG_DIM, font=self._font_small, anchor="w")
            res_lbl.pack(fill="x", pady=(2, 0))
            mem_lbl = tk.Label(card, text="Mem: -", bg=self.BG_INPUT, fg=self.FG, font=self._font_body, anchor="w")
            mem_lbl.pack(fill="x", pady=(2, 0))
            role_lbl = tk.Label(card, text="", bg=self.BG_INPUT, fg=self.ACCENT, font=self._font_small, anchor="w")
            # role row is only shown (packed) when the run reports role cycling
            config_lbl = tk.Label(card, text="", bg=self.BG_INPUT, fg=self.ACCENT, font=self._font_small, anchor="w")
            # config-mode row is only shown when the run reports config switching / agentic levers

            self._cards[run_key] = {
                "exit": exit_lbl,
                "info1": info1,
                "info2": info2,
                "info3": info3,
                "info4": info4,
                "url": url_lbl,
                "result": res_lbl,
                "mem": mem_lbl,
                "role": role_lbl,
                "config": config_lbl,
                "_mem_killed": False,
            }

    def _build_cli_preview(self) -> str:
        auts = self._selected_auts()
        aut_part = ", ".join(auts) if auts else "<select AUTs>"
        feature_flags = self._current_feature_flags()
        detected_profile = _detect_profile_from_feature_flags(feature_flags)
        planned_profiles = self._effective_profiles_for_launch()
        repeats = self._effective_repeat_count()
        planned_runs = self._planned_run_items()
        enabled = [label for env_var, label, _default in GUI_FEATURES if feature_flags.get(env_var)]
        disabled = [label for env_var, label, _default in GUI_FEATURES if not feature_flags.get(env_var)]
        supervisor_enabled = bool(feature_flags.get("ENABLE_SUPERVISOR_TOOL", False))
        supervisor_candidate_inactive = (
            not supervisor_enabled
            and (
                self.supervisor_candidate_queue_var.get()
                or self.supervisor_structured_candidates_var.get()
            )
        )
        supervisor_preview_env: dict[str, str] = {}
        apply_registry_env(
            supervisor_preview_env,
            _supervisor_registry_overrides(
                enable_supervisor_tool=supervisor_enabled,
                enable_supervisor_strict_verdict=self.supervisor_strict_verdict_var.get(),
                enable_supervisor_recovery_policy=self.supervisor_recovery_policy_var.get(),
                enable_supervisor_llm_escalation=self.supervisor_llm_escalation_var.get(),
                enable_supervisor_recovery_navigate=self.supervisor_recovery_navigate_var.get(),
                enable_supervisor_noop_navigate=self.supervisor_noop_navigate_var.get(),
                enable_supervisor_candidate_queue=self.supervisor_candidate_queue_var.get(),
                supervisor_candidate_ttl_steps=self.supervisor_candidate_ttl_steps_var.get(),
                enable_supervisor_structured_candidates=self.supervisor_structured_candidates_var.get(),
                supervisor_structured_max_candidates=self.supervisor_structured_max_candidates_var.get(),
                supervisor_escalate_repeat=self.supervisor_escalate_repeat_var.get(),
                supervisor_recovery_cooldown_steps=self.supervisor_recovery_cooldown_steps_var.get(),
                supervisor_navigate_repeat=self.supervisor_navigate_repeat_var.get(),
                supervisor_navigate_stall=self.supervisor_navigate_stall_var.get(),
            ),
        )
        config_health = format_config_health(supervisor_preview_env)
        lines = [
            f"AUTs: {aut_part}",
            f"Launch mode: {self.launch_mode_var.get()}",
            f"Detected preset: {detected_profile}",
            f"Run profiles: {', '.join(planned_profiles)} | repeats={repeats}",
            f"Planned runs: {len(planned_runs)}",
            f"Budgets: rule={self.rule_min_var.get()}m planning={self.planning_min_var.get()}m deep={self.deep_min_var.get()}m",
            f"LLM model: {self.llm_model_var.get()} (targeted planning agents: gpt-4o)",
            (
                "Frontier priority: "
                f"{'on' if self.frontier_priority_enabled_var.get() else 'off'} "
                f"early={self.frontier_priority_early_min_var.get()}m/"
                f"{self.frontier_priority_early_steps_var.get()}steps "
                f"stall_escape={self.frontier_priority_stall_steps_var.get()} "
                f"cooldown={self.frontier_priority_cooldown_steps_var.get()}"
            ),
            (
                "Depth probe: "
                f"{'on' if self.depth_probe_enabled_var.get() else 'off'} "
                f"probe={self.depth_probe_budget_min_var.get()}m "
                f"global={self.depth_probe_global_budget_min_var.get()}m "
                f"max_calls={self.depth_probe_max_calls_var.get()} "
                f"DEPTH_PROBE_MIN_SCORE={self.depth_probe_min_score_var.get()} "
                f"DEPTH_PROBE_GATE_MODE={self.depth_probe_gate_mode_var.get()}"
            ),
            (
                "Workflow opportunity: "
                f"{'on' if self.feat_vars.get('ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS') and self.feat_vars['ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS'].get() else 'off'} "
                f"stall={self.workflow_opp_stall_var.get()} "
                f"elapsed={self.workflow_opp_elapsed_var.get()}s "
                f"window={self.workflow_opp_window_var.get()} "
                f"no_gain_cd={self.workflow_opp_cooldown_var.get()}"
            ),
            (
                "Role cycle: "
                f"{'on' if self.role_cycle_enabled_var.get() else 'off'} "
                f"mode={self.role_cycle_mode_var.get()} "
                f"roles={self.role_cycle_roles_var.get()} "
                f"min_step={self.role_cycle_min_step_var.get()} "
                f"min_stall={self.role_cycle_min_stall_var.get()} "
                f"min_elapsed={self.role_cycle_min_elapsed_var.get()}s "
                f"max_switch={self.role_cycle_max_switches_var.get()} "
                f"admin_task={self.role_cycle_admin_task_var.get()}s"
            ),
            (
                "Verified probe: "
                f"{'on' if self.verified_probe_enabled_var.get() else 'off'} "
                f"budget={self.verified_probe_budget_sec_var.get()}s "
                f"micro={self.verified_probe_micro_deep_sec_var.get()}s "
                f"max={self.verified_probe_max_global_var.get()} "
                f"per_family={self.verified_probe_max_per_family_var.get()} "
                f"min_signal={self.verified_probe_success_min_signal_var.get()} "
                f"scout={'on' if self.verified_probe_scout_enabled_var.get() else 'off'} "
                f"scout_score={self.verified_probe_scout_candidate_score_var.get()} "
                f"scout_signal={self.verified_probe_scout_signal_var.get()} "
                f"promote={'on' if self.verified_probe_promote_to_depth_var.get() else 'off'} "
                f"promote_sec={self.verified_probe_promote_depth_sec_var.get()}"
            ),
            (
                "Supervisor recovery: "
                f"tool={'on' if supervisor_enabled else 'off'} "
                f"strict={'on' if self.supervisor_strict_verdict_var.get() else 'off'} "
                f"recovery={'on' if self.supervisor_recovery_policy_var.get() else 'off'} "
                f"nav={'on' if self.supervisor_recovery_navigate_var.get() else 'off'} "
                f"noop_nav={'on' if self.supervisor_noop_navigate_var.get() else 'off'} "
                f"cand_queue={'on' if self.supervisor_candidate_queue_var.get() else 'off'} "
                f"structured={'on' if self.supervisor_structured_candidates_var.get() else 'off'} "
                f"cand_ttl={self.supervisor_candidate_ttl_steps_var.get()} "
                f"cand_max={self.supervisor_structured_max_candidates_var.get()} "
                f"nav_repeat={self.supervisor_navigate_repeat_var.get()} "
                f"nav_stall={self.supervisor_navigate_stall_var.get()} "
                f"llm_escalate={'on' if self.supervisor_llm_escalation_var.get() else 'off'} "
                f"esc_repeat={self.supervisor_escalate_repeat_var.get()} "
                f"recovery_cd={self.supervisor_recovery_cooldown_steps_var.get()}"
            ),
            f"Max steps: {self.max_steps_var.get()} | Refresh: {self.refresh_sec_var.get()}s | Slow-mo: {self.slow_mo_var.get()}ms",
            f"Stop existing AUTs first: {'yes' if self.stop_existing_var.get() else 'no'}",
            f"ON: {', '.join(enabled) if enabled else '-'}",
            f"OFF: {', '.join(disabled) if disabled else '-'}",
        ]
        if supervisor_candidate_inactive:
            lines.append(
                "WARNING: Supervisor candidate/structured settings are inactive because "
                "Supervisor Verifier Tool is OFF."
            )
        for line in config_health:
            lines.append(f"CONFIG: {line}")
        if auts:
            launch_mode = (
                f"Launch path: run_ablation preset '{detected_profile}'"
                if detected_profile != "custom"
                else "Launch path: direct custom env + run_aiguide_python.sh"
            )
            if self.launch_mode_var.get() == "ablation-sequential":
                launch_mode = "Launch path: sequential AUT x ablation matrix"
            elif self.launch_mode_var.get() == "sequential" and repeats > 1:
                launch_mode = f"Launch path: sequential detected preset x {repeats} repeats"
            lines.append(launch_mode)
        return "\n".join(lines)

    def _update_command_preview(self) -> None:
        self._render_cards()
        text = self._build_cli_preview()
        self.cmd_text.config(state="normal")
        self.cmd_text.delete("1.0", "end")
        self.cmd_text.insert("1.0", text)
        self.cmd_text.config(state="disabled")
        self._save_gui_state()

    def _launch_from_gui(self) -> None:
        if self._launching:
            messagebox.showinfo("Batch Launch", "Launch is already in progress.")
            return
        auts = self._selected_auts()
        if not auts:
            messagebox.showwarning("Batch Launch", "Select at least one AUT.")
            return
        launch_mode = str(self.launch_mode_var.get() or "parallel")
        if self._run_state and any(proc.poll() is None for proc in self._run_state["procs"].values()):
            if not messagebox.askyesno("Batch Launch", "A launcher run is already active. Stop it and start a new one?"):
                return
            self._stop_active_run()

        conflicting = _find_existing_aut_containers(auts)
        if conflicting:
            detail = "\n".join(
                f"- {item['aut']}: {item['container']} ({item['status']})"
                for item in conflicting
            )
            should_kill = messagebox.askyesno(
                "Existing AUT Containers",
                "Found existing containers for selected AUTs.\n\n"
                f"{detail}\n\n"
                "Kill these containers before launching?",
            )
            if not should_kill:
                self._status_lbl.config(text="Launch cancelled: existing containers kept", foreground=self.YELLOW)
                return
            _stop_aut_containers([item["aut"] for item in conflicting])

        feature_flags = self._current_feature_flags()
        planned_profiles = self._effective_profiles_for_launch()
        repeats = self._effective_repeat_count()
        planned_runs = self._planned_run_items()
        supervisor_enabled = bool(feature_flags.get("ENABLE_SUPERVISOR_TOOL", False))
        supervisor_candidate_inactive = (
            not supervisor_enabled
            and (
                self.supervisor_candidate_queue_var.get()
                or self.supervisor_structured_candidates_var.get()
            )
        )
        supervisor_warning = (
            "\nWARNING: Supervisor candidate/structured settings are inactive because "
            "Supervisor Verifier Tool is OFF.\n"
            if supervisor_candidate_inactive else ""
        )
        confirm = messagebox.askyesno(
            "Launch Batch",
            f"Launch {launch_mode} batch?\n\n"
            f"AUTs: {', '.join(auts)}\n"
            f"Mode: {launch_mode}\n"
            f"Detected preset: {self._detected_profile()}\n"
            f"Run profiles: {', '.join(planned_profiles)}\n"
            f"Repeats: {repeats}\n"
            f"Planned runs: {len(planned_runs)}\n"
            f"Budgets: {self.rule_min_var.get()}/{self.planning_min_var.get()}/{self.deep_min_var.get()} min\n"
            f"LLM Model: {self.llm_model_var.get()} (targeted planning agents: gpt-4o)\n"
            f"Max Steps: {self.max_steps_var.get()}\n"
            f"Frontier Priority: {'Yes' if self.frontier_priority_enabled_var.get() else 'No'}"
            f" | Early {self.frontier_priority_early_min_var.get()}m/{self.frontier_priority_early_steps_var.get()} steps"
            f" | Stall {self.frontier_priority_stall_steps_var.get()}"
            f" | Cooldown {self.frontier_priority_cooldown_steps_var.get()}\n"
            f"Depth Probe: {'Yes' if self.depth_probe_enabled_var.get() else 'No'}"
            f" | Probe {self.depth_probe_budget_min_var.get()}m"
            f" | Global {self.depth_probe_global_budget_min_var.get()}m"
            f" | Max Calls {self.depth_probe_max_calls_var.get()}"
            f" | Gate {self.depth_probe_gate_mode_var.get()}\n"
            f"Workflow Opportunity: {'Yes' if self.feat_vars['ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS'].get() else 'No'}"
            f" | Stall {self.workflow_opp_stall_var.get()}"
            f" | Elapsed {self.workflow_opp_elapsed_var.get()}s"
            f" | Window {self.workflow_opp_window_var.get()}"
            f" | No-gain CD {self.workflow_opp_cooldown_var.get()}\n"
            f"Role Cycle: {'Yes' if self.role_cycle_enabled_var.get() else 'No'}"
            f" | mode={self.role_cycle_mode_var.get()}"
            f" | roles={self.role_cycle_roles_var.get()}"
            f" | min step={self.role_cycle_min_step_var.get()}"
            f" | min stall={self.role_cycle_min_stall_var.get()}"
            f" | min elapsed={self.role_cycle_min_elapsed_var.get()}s"
            f" | max switch={self.role_cycle_max_switches_var.get()}"
            f" | admin task={self.role_cycle_admin_task_var.get()}s\n"
            f"Verified Probe: {'Yes' if self.verified_probe_enabled_var.get() else 'No'}"
            f" | Budget {self.verified_probe_budget_sec_var.get()}s"
            f" | Micro {self.verified_probe_micro_deep_sec_var.get()}s"
            f" | Max {self.verified_probe_max_global_var.get()}\n"
            f" | Min Signal {self.verified_probe_success_min_signal_var.get()}"
            f" | Scout {'Yes' if self.verified_probe_scout_enabled_var.get() else 'No'}"
            f" | Promote {'Yes' if self.verified_probe_promote_to_depth_var.get() else 'No'}"
            f" | Promote Sec {self.verified_probe_promote_depth_sec_var.get()}\n"
            f"Supervisor Recovery: tool={'Yes' if supervisor_enabled else 'No'}"
            f" | strict={'Yes' if self.supervisor_strict_verdict_var.get() else 'No'}"
            f" | recovery={'Yes' if self.supervisor_recovery_policy_var.get() else 'No'}"
            f" | nav={'Yes' if self.supervisor_recovery_navigate_var.get() else 'No'}"
            f" | noop nav={'Yes' if self.supervisor_noop_navigate_var.get() else 'No'}"
            f" | cand queue={'Yes' if self.supervisor_candidate_queue_var.get() else 'No'}"
            f" | structured={'Yes' if self.supervisor_structured_candidates_var.get() else 'No'}"
            f" | cand ttl={self.supervisor_candidate_ttl_steps_var.get()}"
            f" | cand max={self.supervisor_structured_max_candidates_var.get()}"
            f" | nav repeat={self.supervisor_navigate_repeat_var.get()}"
            f" | nav stall={self.supervisor_navigate_stall_var.get()}"
            f" | llm escalate={'Yes' if self.supervisor_llm_escalation_var.get() else 'No'}"
            f" | esc repeat={self.supervisor_escalate_repeat_var.get()}"
            f" | recovery cd={self.supervisor_recovery_cooldown_steps_var.get()}\n"
            f"Visible Browser: {'Yes' if self.feat_vars['HEADED_MODE'].get() else 'No'}\n"
            f"Seed URLs: {'Yes' if self.feat_vars['ENABLE_SEED_URLS'].get() else 'No'}\n"
            f"Failure Memory: {'Yes' if self.feat_vars['ENABLE_ACTION_FAILURE_MEMORY'].get() else 'No'}\n"
            f"Similarity Route Throttling: {'Yes' if self.feat_vars['ENABLE_SIMILARITY_ROUTE_THROTTLING'].get() else 'No'}\n"
            f"Actionability-Aware Exploration: {'Yes' if self.feat_vars['ENABLE_ACTIONABILITY_AWARE_EXPLORATION'].get() else 'No'}\n"
            f"Family-Local Exploration Mode: {'Yes' if self.feat_vars['ENABLE_FAMILY_LOCAL_EXPLORATION_MODE'].get() else 'No'}\n"
            f"Periodic Family Audit: {'Yes' if self.feat_vars['ENABLE_PERIODIC_FAMILY_AUDIT'].get() else 'No'}\n"
            f"LLM Family Audit Reviewer: {'Yes' if self.feat_vars['ENABLE_LLM_FAMILY_AUDIT_REVIEWER'].get() else 'No'}\n"
            f"Workflow Commitment Policy: {'Yes' if self.feat_vars['ENABLE_WORKFLOW_COMMITMENT_POLICY'].get() else 'No'}\n"
            f"Adaptive Exploration Profile: {'Yes' if self.feat_vars['ENABLE_ADAPTIVE_EXPLORATION_PROFILE'].get() else 'No'}\n"
            f"Stuck Form Submit Guard: {'Yes' if self.feat_vars['ENABLE_STUCK_FORM_SUBMIT_GUARD'].get() else 'No'}\n"
            f"Large-Form Submit-First: {'Yes' if self.feat_vars['ENABLE_LARGE_FORM_SUBMIT_FIRST'].get() else 'No'}\n"
            f"Stop Existing: {'Yes' if self.stop_existing_var.get() else 'No'}"
            f"{supervisor_warning}"
        )
        if not confirm:
            return

        group_id = f"{launch_mode}_{time.strftime('%Y%m%d_%H%M%S')}"
        run_specs = None if launch_mode == "ablation-sequential" else self._build_run_specs_from_gui(auts)
        launch_kwargs = {
            "auts": auts,
            "launch_mode": launch_mode,
            "profile": self._detected_profile(),
            "rule_min": self.rule_min_var.get(),
            "planning_min": self.planning_min_var.get(),
            "deep_min": self.deep_min_var.get(),
            "max_steps": self.max_steps_var.get(),
            "refresh_sec": self.refresh_sec_var.get(),
            "slow_mo": self.slow_mo_var.get(),
            "group_id": group_id,
            "headed": self.feat_vars["HEADED_MODE"].get(),
            "enable_seed_urls": self.feat_vars["ENABLE_SEED_URLS"].get(),
            "enable_action_failure_memory": self.feat_vars["ENABLE_ACTION_FAILURE_MEMORY"].get(),
            "enable_similarity_route_throttling": self.feat_vars["ENABLE_SIMILARITY_ROUTE_THROTTLING"].get(),
            "enable_actionability_aware_exploration": self.feat_vars["ENABLE_ACTIONABILITY_AWARE_EXPLORATION"].get(),
            "enable_family_local_exploration_mode": self.feat_vars["ENABLE_FAMILY_LOCAL_EXPLORATION_MODE"].get(),
            "enable_periodic_family_audit": self.feat_vars["ENABLE_PERIODIC_FAMILY_AUDIT"].get(),
            "enable_llm_family_audit_reviewer": self.feat_vars["ENABLE_LLM_FAMILY_AUDIT_REVIEWER"].get(),
            "enable_workflow_commitment_policy": self.feat_vars["ENABLE_WORKFLOW_COMMITMENT_POLICY"].get(),
            "enable_workflow_opportunity_actions": self.feat_vars["ENABLE_WORKFLOW_OPPORTUNITY_ACTIONS"].get(),
            "workflow_opportunity_min_stall_steps": self.workflow_opp_stall_var.get(),
            "workflow_opportunity_min_elapsed_seconds": self.workflow_opp_elapsed_var.get(),
            "workflow_opportunity_outcome_window_steps": self.workflow_opp_window_var.get(),
            "workflow_opportunity_no_gain_cooldown_steps": self.workflow_opp_cooldown_var.get(),
            "enable_role_cycle_exploration": self.role_cycle_enabled_var.get(),
            "role_cycle_mode": self.role_cycle_mode_var.get(),
            "role_cycle_roles": self.role_cycle_roles_var.get(),
            "role_cycle_min_step": self.role_cycle_min_step_var.get(),
            "role_cycle_min_stall_steps": self.role_cycle_min_stall_var.get(),
            "role_cycle_min_elapsed_seconds": self.role_cycle_min_elapsed_var.get(),
            "role_cycle_max_switches": self.role_cycle_max_switches_var.get(),
            "role_cycle_admin_first_task_seconds": self.role_cycle_admin_task_var.get(),
            "enable_adaptive_exploration_profile": self.feat_vars["ENABLE_ADAPTIVE_EXPLORATION_PROFILE"].get(),
            "enable_frontier_priority_policy": self.feat_vars["ENABLE_FRONTIER_PRIORITY_POLICY"].get(),
            "frontier_priority_early_min": self.frontier_priority_early_min_var.get(),
            "frontier_priority_early_steps": self.frontier_priority_early_steps_var.get(),
            "frontier_priority_stall_steps": self.frontier_priority_stall_steps_var.get(),
            "frontier_priority_cooldown_steps": self.frontier_priority_cooldown_steps_var.get(),
            "enable_stuck_form_submit_guard": self.feat_vars["ENABLE_STUCK_FORM_SUBMIT_GUARD"].get(),
            "enable_large_form_submit_first": self.feat_vars["ENABLE_LARGE_FORM_SUBMIT_FIRST"].get(),
            "enable_depth_probe_tool": self.depth_probe_enabled_var.get(),
            "depth_probe_budget_min": self.depth_probe_budget_min_var.get(),
            "depth_probe_global_budget_min": self.depth_probe_global_budget_min_var.get(),
            "depth_probe_max_calls": self.depth_probe_max_calls_var.get(),
            "depth_probe_min_stall_steps": self.depth_probe_min_stall_steps_var.get(),
            "depth_probe_min_score": self.depth_probe_min_score_var.get(),
            "depth_probe_min_gain": self.depth_probe_min_gain_var.get(),
            "depth_probe_cooldown_steps": self.depth_probe_cooldown_steps_var.get(),
            "depth_probe_failed_cooldown_steps": self.depth_probe_failed_cooldown_steps_var.get(),
            "depth_probe_gate_mode": self.depth_probe_gate_mode_var.get(),
            "enable_verified_probe": self.verified_probe_enabled_var.get(),
            "verified_probe_budget_sec": self.verified_probe_budget_sec_var.get(),
            "verified_probe_micro_deep_sec": self.verified_probe_micro_deep_sec_var.get(),
            "verified_probe_max_global": self.verified_probe_max_global_var.get(),
            "verified_probe_max_per_family": self.verified_probe_max_per_family_var.get(),
            "verified_probe_success_min_signal": self.verified_probe_success_min_signal_var.get(),
            "verified_probe_failure_cooldown_steps": self.verified_probe_failure_cooldown_steps_var.get(),
            "verified_probe_enable_scout": self.verified_probe_scout_enabled_var.get(),
            "verified_probe_scout_min_candidate_score": self.verified_probe_scout_candidate_score_var.get(),
            "verified_probe_scout_min_signal": self.verified_probe_scout_signal_var.get(),
            "verified_probe_promote_to_depth": self.verified_probe_promote_to_depth_var.get(),
            "verified_probe_promote_min_gain": self.verified_probe_promote_min_gain_var.get(),
            "verified_probe_promote_depth_sec": self.verified_probe_promote_depth_sec_var.get(),
            "enable_supervisor_tool": self.feat_vars["ENABLE_SUPERVISOR_TOOL"].get(),
            "enable_supervisor_strict_verdict": self.supervisor_strict_verdict_var.get(),
            "enable_supervisor_recovery_policy": self.supervisor_recovery_policy_var.get(),
            "enable_supervisor_llm_escalation": self.supervisor_llm_escalation_var.get(),
            "enable_supervisor_recovery_navigate": self.supervisor_recovery_navigate_var.get(),
            "supervisor_escalate_repeat": self.supervisor_escalate_repeat_var.get(),
            "supervisor_recovery_cooldown_steps": self.supervisor_recovery_cooldown_steps_var.get(),
            "supervisor_navigate_repeat": self.supervisor_navigate_repeat_var.get(),
            "supervisor_navigate_stall": self.supervisor_navigate_stall_var.get(),
            "enable_supervisor_noop_navigate": self.supervisor_noop_navigate_var.get(),
            "enable_supervisor_candidate_queue": self.supervisor_candidate_queue_var.get(),
            "supervisor_candidate_ttl_steps": self.supervisor_candidate_ttl_steps_var.get(),
            "enable_supervisor_structured_candidates": self.supervisor_structured_candidates_var.get(),
            "supervisor_structured_max_candidates": self.supervisor_structured_max_candidates_var.get(),
            "ablation_profiles": planned_profiles,
            "ablation_repeats": repeats,
            "stop_existing": self.stop_existing_var.get(),
        }
        if run_specs is not None:
            launch_kwargs["run_specs"] = run_specs
        self._launching = True
        self._group_lbl.config(text=f"Group: {group_id}")
        self._status_lbl.config(text=f"Launching {launch_mode} batch ({len(planned_runs)} runs)…", foreground=self.YELLOW)
        self._render_cards()
        self._save_gui_state()
        self.update_idletasks()
        self._launch_thread = threading.Thread(
            target=self._launch_from_gui_worker,
            args=(launch_kwargs,),
            name="parallel-launch-worker",
            daemon=True,
        )
        self._launch_thread.start()

    def _launch_from_gui_worker(self, launch_kwargs: dict[str, Any]) -> None:
        try:
            run_state = _launch_parallel_group(**launch_kwargs)
        except Exception as exc:
            self.after(0, lambda exc=exc: self._on_launch_failed(exc))
            return
        self.after(0, lambda run_state=run_state: self._on_launch_ready(run_state))

    def _on_launch_ready(self, run_state: dict[str, Any]) -> None:
        self._launching = False
        self._run_state = run_state
        mode = str(run_state.get("launch_mode") or "parallel")
        total = len(run_state.get("run_order") or run_state["procs"])
        current_run_key = str(run_state.get("current_run_key") or "")
        current = str(run_state.get("run_infos", {}).get(current_run_key, {}).get("display_name") or "")
        if mode in {"sequential", "ablation-sequential"}:
            current_index = max(1, len(run_state["procs"]))
            label = f"Running {mode} {current_index}/{total}"
            if current:
                label += f": {current}"
        else:
            label = f"Running {len(run_state['procs'])} run(s)"
        self._status_lbl.config(text=label, foreground=self.GREEN)
        self._render_cards()
        self._schedule_refresh()

    def _on_launch_failed(self, exc: Exception) -> None:
        self._launching = False
        self._status_lbl.config(text=f"Launch failed: {exc}", foreground=self.RED)
        messagebox.showerror("Launch failed", str(exc))

    def _schedule_refresh(self) -> None:
        if self._monitor_refresh_id:
            self.after_cancel(self._monitor_refresh_id)
        self._refresh_once()
        refresh_ms = max(1, self.refresh_sec_var.get()) * 1000
        self._monitor_refresh_id = self.after(refresh_ms, self._schedule_refresh)

    def _refresh_once(self) -> None:
        if not self._run_state:
            return
        _maybe_advance_sequential_group(self._run_state)
        procs: dict[str, subprocess.Popen[str]] = self._run_state["procs"]
        started_at: float = self._run_state["started_at"]

        snapshots = _gather_run_snapshots(self._run_state)
        _write_snapshot_log(self._run_state["snapshot_log"], snapshots)
        self._elapsed_lbl.config(text=f"Elapsed: {_format_duration(time.time() - started_at)}")
        _free_lbl = getattr(self, "_free_ram_lbl", None)
        if _free_lbl is not None:
            _free_lbl.config(text=f"Free RAM: {_free_ram_mb()} MB")
        self._persist_active_runs()
        snapshot_map = {str(snap.get("run_key") or snap["aut"]): snap for snap in snapshots}

        for snap in snapshots:
            run_key = str(snap.get("run_key") or snap["aut"])
            labels = self._cards.get(run_key)
            if not labels:
                continue
            status = snap["status"]
            exit_code = snap["exit_code"]
            exit_text = "RUN" if exit_code is None else f"EXIT {exit_code}"
            exit_color = self.YELLOW if exit_code is None else (self.GREEN if exit_code == 0 else self.RED)
            labels["exit"].config(text=exit_text, fg=exit_color)
            pages = status.get("unique_urls", status.get("pages", "-"))
            states = status.get("raw_states", "-")
            labels["info1"].config(
                text=(
                    f"PID: {snap['pid']}   Step: {status.get('step', '-')}   "
                    f"Pages: {pages}   States: {states}   Stall: {status.get('stall', '-')}"
                )
            )
            labels["info2"].config(
                text=_format_coverage_display(
                    snap.get("covered_lines"),
                    snap.get("total_lines"),
                    snap.get("line_pct"),
                    "Line",
                )
                + "   "
                + _format_coverage_display(
                    snap.get("covered_branches"),
                    snap.get("total_branches"),
                    snap.get("branch_pct"),
                    "Branch",
                )
            )
            labels["info3"].config(text=f"Phase: {status.get('phase', '-')}   Stage: {self._truncate(str(status.get('stage', '-')), 72)}")
            labels["info4"].config(
                text=(
                    f"Elapsed: {status.get('elapsed', '-')}   Remaining: {status.get('remaining', '-')}   "
                    f"History: {snap.get('history_points', 0)}   "
                    f"{f'dLine: {snap['line_delta']:+.2f}' if snap['line_delta'] is not None else 'dLine: -'}   "
                    f"{f'dBranch: {snap['branch_delta']:+.2f}' if snap['branch_delta'] is not None else 'dBranch: -'}"
                )
            )
            labels["url"].config(text=f"URL: {self._truncate(str(status.get('url', '-')), 120)}")
            labels["result"].config(text=f"Result: {self._truncate(snap.get('results_dir') or '-', 120)}")

            # --- live per-AUT memory guard (GUI enforcement) ---
            try:
                mem_limit = max(1, int(self.mem_guard_var.get()))
            except Exception:
                mem_limit = _default_mem_guard_mb()
            proc = procs.get(run_key)
            running = bool(proc and proc.poll() is None)
            if labels.get("_mem_killed"):
                labels["mem"].config(text=f"Mem: STOPPED — exceeded {mem_limit} MB ceiling", fg=self.RED)
            elif running and snap.get("pid"):
                rss = _process_tree_rss_mb(snap["pid"])
                over = rss > mem_limit
                labels["mem"].config(
                    text=f"Mem: {rss} MB / {mem_limit} MB" + ("   ⚠ OVER LIMIT" if over else ""),
                    fg=(self.RED if over else self.FG),
                )
                if over and self.mem_autoexit_var.get():
                    self._kill_run_for_memory(run_key, proc, rss, mem_limit)
                    labels["_mem_killed"] = True
                    labels["exit"].config(text="MEM-KILL", fg=self.RED)
            elif not running and not labels.get("_mem_killed"):
                labels["mem"].config(text="Mem: -", fg=self.FG_DIM)

            # --- role status (only when the run reports role cycling enabled) ---
            rc = status.get("role_cycle") if isinstance(status, dict) else None
            if isinstance(rc, dict) and rc.get("enabled"):
                cur = rc.get("current_role") or "-"
                roles = rc.get("configured_roles") or []
                switches = rc.get("switches", 0)
                labels["role"].config(
                    text=f"Role: {cur}    [roles: {', '.join(map(str, roles)) or '-'} | switches: {switches}]"
                )
                if not labels["role"].winfo_ismapped():
                    labels["role"].pack(fill="x", pady=(2, 0))
            elif labels["role"].winfo_ismapped():
                labels["role"].pack_forget()

            # --- config-mode status (parallel to role; shown when config switching is on) ---
            cs = status.get("config_switch") if isinstance(status, dict) else None
            if isinstance(cs, dict) and cs.get("enabled") and labels.get("config") is not None:
                cur = cs.get("current_mode") or {}
                seen = cs.get("modes_seen") or {}
                cur_txt = ", ".join(f"{k}={v}" for k, v in cur.items()) or "(no mode committed yet)"
                seen_txt = " | ".join(f"{k}:{'/'.join(v)}" for k, v in seen.items())
                labels["config"].config(
                    text=f"Config: {cur_txt}    [tried: {seen_txt or '-'} | sweeps: {cs.get('lever_uses', 0)} | forms: {cs.get('capable_forms', 0)}]"
                )
                if not labels["config"].winfo_ismapped():
                    labels["config"].pack(fill="x", pady=(2, 0))
            elif labels.get("config") is not None and labels["config"].winfo_ismapped():
                labels["config"].pack_forget()

        if self._run_state.get("launch_mode") in {"sequential", "ablation-sequential"}:
            pending_runs = [str(spec.get("run_key") or spec.get("aut") or "") for spec in self._run_state.get("pending_specs", [])]
            completed_runs = set(self._run_state.get("completed_runs", []))
            current_run_key = str(self._run_state.get("current_run_key") or "")
            total = len(self._run_state.get("run_order") or [])
            completed = len(completed_runs)
            active = (
                current_run_key
                if current_run_key and procs.get(current_run_key) and procs[current_run_key].poll() is None
                else ""
            )
            if active:
                active_index = min(total, completed + 1)
                active_label = str(self._run_state.get("run_infos", {}).get(active, {}).get("display_name") or active)
                self._status_lbl.config(
                    text=f"Running {self._run_state['launch_mode']} {active_index}/{max(1, total)}: {active_label}",
                    foreground=self.GREEN,
                )
            elif pending_runs:
                self._status_lbl.config(
                    text=f"Preparing next run ({completed}/{max(1, total)} done)",
                    foreground=self.YELLOW,
                )
            for run_key in self._cards:
                if run_key in snapshot_map:
                    continue
                labels = self._cards[run_key]
                if run_key in pending_runs:
                    labels["exit"].config(text="QUEUED", fg=self.YELLOW)
                elif run_key in completed_runs:
                    labels["exit"].config(text="DONE", fg=self.GREEN)

        if _run_state_complete(self._run_state):
            _finalize_summary(self._run_state["group_dir"], snapshots)
            _write_ablation_report(self._run_state["group_dir"], self._run_state, snapshots)
            failed = [run_key for run_key, proc in procs.items() if proc.returncode not in (0, None)]
            self._status_lbl.config(
                text=f"Finished: {self._run_state['group_id']}",
                foreground=self.RED if failed else self.GREEN,
            )
            self._close_log_handles()
            self._clear_active_runs()
            if self._monitor_refresh_id:
                self.after_cancel(self._monitor_refresh_id)
                self._monitor_refresh_id = None

    def _close_log_handles(self) -> None:
        if not self._run_state:
            return
        for handle in self._run_state.get("log_handles", []):
            try:
                handle.close()
            except Exception:
                pass
        self._run_state["log_handles"] = []

    def _early_finish_active_run(self) -> None:
        if not self._run_state:
            messagebox.showinfo("Early Finish", "No active parallel run to finish.")
            return

        procs: dict[str, subprocess.Popen[str]] = self._run_state["procs"]
        running = [
            str(self._run_state.get("run_infos", {}).get(run_key, {}).get("display_name") or run_key)
            for run_key, proc in procs.items()
            if proc.poll() is None
        ]
        if not running:
            self._refresh_once()
            self._status_lbl.config(text="Run already finished", foreground=self.YELLOW)
            messagebox.showinfo("Early Finish", "The current parallel run has already finished.")
            return

        confirm = messagebox.askyesno(
            "Early Finish",
            "Finish the active parallel run early?\n\n"
            f"AUTs: {', '.join(running)}\n"
            f"Group: {self._run_state['group_id']}\n\n"
            "This sends SIGTERM to the launched run group, waits for final coverage/log flush, "
            "writes summary.json, and then stops the selected AUT containers.",
        )
        if not confirm:
            return

        self._status_lbl.config(text="Requesting early finish…", foreground=self.YELLOW)
        self.update_idletasks()

        stop_stats = _terminate_run_processes(procs, timeout_s=20)
        time.sleep(1.5)

        snapshots = _gather_run_snapshots(self._run_state)
        _write_snapshot_log(self._run_state["snapshot_log"], snapshots)
        _finalize_summary(self._run_state["group_dir"], snapshots)
        _write_ablation_report(self._run_state["group_dir"], self._run_state, snapshots)

        auts_to_stop = sorted(
            {
                str(info.get("aut") or "")
                for info in self._run_state.get("run_infos", {}).values()
                if info.get("aut")
            }
        )
        _stop_aut_containers(auts_to_stop)
        self._close_log_handles()
        if self._monitor_refresh_id:
            self.after_cancel(self._monitor_refresh_id)
            self._monitor_refresh_id = None

        self._refresh_once()
        failed = [run_key for run_key, proc in procs.items() if proc.returncode not in (0, None)]
        detail = f"SIGTERM={stop_stats['terminated']}"
        if stop_stats["killed"]:
            detail += f", SIGKILL={stop_stats['killed']}"
        self._status_lbl.config(
            text=f"Early finished: {self._run_state['group_id']} ({detail})",
            foreground=self.RED if failed else self.YELLOW,
        )

    def _stop_active_run(self) -> None:
        if not self._run_state:
            return
        _terminate_run_processes(self._run_state["procs"], timeout_s=5)
        time.sleep(1)
        auts_to_stop = sorted(
            {
                str(info.get("aut") or "")
                for info in self._run_state.get("run_infos", {}).values()
                if info.get("aut")
            }
        )
        _stop_aut_containers(auts_to_stop)
        self._close_log_handles()
        if self._monitor_refresh_id:
            self.after_cancel(self._monitor_refresh_id)
            self._monitor_refresh_id = None
        self._status_lbl.config(text="Stopped active run", foreground=self.YELLOW)

    def _stop_all_now(self) -> None:
        if not messagebox.askyesno("Stop All", "Stop all known AUT containers and launcher processes now?"):
            return
        self._stop_active_run()
        agents = _find_running_agents()
        if agents:
            _terminate_agents(agents)
        _stop_all_aut_containers()
        self._status_lbl.config(text="Stopped all AUTs", foreground=self.YELLOW)

    def _on_close(self) -> None:
        # Closing the launcher must NOT kill live AUT runs — they are detached
        # (start_new_session=True) and keep running. Persist their pids so the
        # next launcher session can detect and re-attach to them.
        self._save_gui_state()
        self._persist_active_runs()
        self.destroy()


def main() -> int:
    parser = argparse.ArgumentParser(description="AUT launcher with parallel or sequential live monitoring.")
    parser.add_argument("auts", nargs="*", help="AUTs to run; default is all")
    parser.add_argument("--launch-mode", choices=["parallel", "sequential", "ablation-sequential"], default="parallel")
    parser.add_argument("--profile", default="full+audit")
    parser.add_argument("--ablation-profiles", default="", help="Comma-separated preset list for ablation-sequential mode")
    parser.add_argument("--ablation-repeats", type=int, default=1, help="Repeat each AUT/profile run this many times")
    parser.add_argument("--rule-min", type=int, default=120)
    parser.add_argument("--planning-min", type=int, default=60)
    parser.add_argument("--deep-min", type=int, default=30)
    parser.add_argument("--max-steps", type=int, default=3000)
    parser.add_argument("--refresh-sec", type=int, default=5)
    parser.add_argument("--slow-mo", type=int, default=0)
    parser.add_argument("--llm-model", default=DEFAULT_LLM_MODEL)
    parser.add_argument("--group-id", default="")
    parser.add_argument("--headed", action="store_true")
    parser.add_argument("--enable-seed-urls", action="store_true")
    parser.add_argument("--targeted-testable", "--temac-testable", dest="targeted_testable", action="store_true")
    parser.add_argument("--targeted-stable-only", "--temac-stable-only", dest="targeted_stable_only", action="store_true")
    parser.add_argument("--targeted-batch-size", "--temac-batch-size", dest="targeted_batch_size", type=int, default=2)
    parser.add_argument("--targeted-batch-index", "--temac-batch-index", dest="targeted_batch_index", type=int, default=0)
    parser.add_argument("--list-targeted-batches", "--list-temac-batches", dest="list_targeted_batches", action="store_true")
    parser.add_argument("--disable-knowledge-persistence", dest="enable_knowledge_persistence", action="store_false")
    parser.add_argument("--disable-action-failure-memory", dest="enable_action_failure_memory", action="store_false")
    parser.add_argument("--disable-similarity-route-throttling", dest="enable_similarity_route_throttling", action="store_false")
    parser.add_argument("--disable-actionability-aware-exploration", dest="enable_actionability_aware_exploration", action="store_false")
    parser.add_argument("--disable-family-local-exploration-mode", dest="enable_family_local_exploration_mode", action="store_false")
    parser.add_argument("--disable-periodic-family-audit", dest="enable_periodic_family_audit", action="store_false")
    parser.add_argument("--enable-llm-family-audit-reviewer", dest="enable_llm_family_audit_reviewer", action="store_true")
    parser.add_argument("--disable-llm-family-audit-reviewer", dest="enable_llm_family_audit_reviewer", action="store_false")
    parser.add_argument("--enable-workflow-commitment-policy", dest="enable_workflow_commitment_policy", action="store_true")
    parser.add_argument("--disable-workflow-commitment-policy", dest="enable_workflow_commitment_policy", action="store_false")
    parser.add_argument("--enable-workflow-opportunity-actions", dest="enable_workflow_opportunity_actions", action="store_true")
    parser.add_argument("--workflow-opportunity-min-stall-steps", type=int, default=2)
    parser.add_argument("--workflow-opportunity-min-elapsed-seconds", type=int, default=60)
    parser.add_argument("--workflow-opportunity-outcome-window-steps", type=int, default=4)
    parser.add_argument("--workflow-opportunity-no-gain-cooldown-steps", type=int, default=40)
    parser.add_argument("--enable-role-cycle-exploration", dest="enable_role_cycle_exploration", action="store_true")
    parser.add_argument("--disable-role-cycle-exploration", dest="enable_role_cycle_exploration", action="store_false")
    parser.add_argument("--role-cycle-mode", default="admin_first", choices=["admin_first", "stall"])
    parser.add_argument("--role-cycle-roles", default="account")
    parser.add_argument("--role-cycle-min-step", type=int, default=120)
    parser.add_argument("--role-cycle-min-stall-steps", type=int, default=6)
    parser.add_argument("--role-cycle-min-elapsed-seconds", type=int, default=300)
    parser.add_argument("--role-cycle-max-switches", type=int, default=1)
    parser.add_argument("--role-cycle-admin-first-task-seconds", type=int, default=180)
    parser.add_argument("--disable-adaptive-exploration-profile", dest="enable_adaptive_exploration_profile", action="store_false")
    parser.add_argument("--enable-frontier-priority-policy", dest="enable_frontier_priority_policy", action="store_true")
    parser.add_argument("--frontier-priority-early-min", type=int, default=15)
    parser.add_argument("--frontier-priority-early-steps", type=int, default=80)
    parser.add_argument("--frontier-priority-stall-steps", type=int, default=6)
    parser.add_argument("--frontier-priority-cooldown-steps", type=int, default=2)
    parser.add_argument("--disable-stuck-form-submit-guard", dest="enable_stuck_form_submit_guard", action="store_false")
    parser.add_argument("--disable-large-form-submit-first", dest="enable_large_form_submit_first", action="store_false")
    parser.add_argument("--disable-adaptive-candidate-scoring", dest="enable_adaptive_candidate_scoring", action="store_false")
    parser.add_argument("--enable-preseed", action="store_true")
    parser.add_argument("--enable-depth-probe-tool", action="store_true")
    parser.add_argument("--depth-probe-budget-min", type=int, default=20)
    parser.add_argument("--depth-probe-global-budget-min", type=int, default=20)
    parser.add_argument("--depth-probe-max-calls", type=int, default=1)
    parser.add_argument("--depth-probe-min-stall-steps", type=int, default=4)
    parser.add_argument("--depth-probe-min-score", type=float, default=6.0)
    parser.add_argument("--depth-probe-min-gain", type=float, default=0.05)
    parser.add_argument("--depth-probe-cooldown-steps", type=int, default=20)
    parser.add_argument("--depth-probe-failed-cooldown-steps", type=int, default=120)
    parser.add_argument(
        "--depth-probe-gate-mode",
        default="score_and_stall",
        choices=["score_and_stall", "score_or_stall", "score_only", "stall_only", "legacy"],
    )
    parser.add_argument("--enable-verified-probe", action="store_true")
    parser.add_argument("--verified-probe-budget-sec", type=int, default=60)
    parser.add_argument("--verified-probe-micro-deep-sec", type=int, default=180)
    parser.add_argument("--verified-probe-max-global", type=int, default=20)
    parser.add_argument("--verified-probe-max-per-family", type=int, default=1)
    parser.add_argument("--verified-probe-success-min-signal", type=float, default=1.0)
    parser.add_argument("--verified-probe-failure-cooldown-steps", type=int, default=120)
    parser.add_argument("--disable-verified-probe-scout", dest="verified_probe_enable_scout", action="store_false")
    parser.add_argument("--verified-probe-scout-min-candidate-score", type=float, default=6.5)
    parser.add_argument("--verified-probe-scout-min-signal", type=float, default=4.0)
    parser.add_argument("--enable-verified-probe-promote-to-depth", dest="verified_probe_promote_to_depth", action="store_true")
    parser.add_argument("--verified-probe-promote-min-gain", type=float, default=0.05)
    parser.add_argument("--verified-probe-promote-depth-sec", type=int, default=600)
    parser.add_argument("--enable-supervisor-tool", action="store_true")
    parser.add_argument("--supervisor-min-stall-steps", type=int, default=2)
    parser.add_argument("--supervisor-max-calls", type=int, default=60)
    parser.add_argument("--supervisor-min-confidence", type=float, default=0.65)
    parser.add_argument("--supervisor-cooldown-steps", type=int, default=12)
    parser.add_argument("--disable-supervisor-strict-verdict", dest="enable_supervisor_strict_verdict", action="store_false")
    parser.add_argument("--disable-supervisor-recovery-policy", dest="enable_supervisor_recovery_policy", action="store_false")
    parser.add_argument("--disable-supervisor-llm-escalation", dest="enable_supervisor_llm_escalation", action="store_false")
    parser.add_argument("--disable-supervisor-recovery-navigate", dest="enable_supervisor_recovery_navigate", action="store_false")
    parser.add_argument("--enable-supervisor-noop-navigate", dest="enable_supervisor_noop_navigate", action="store_true")
    parser.add_argument("--disable-supervisor-candidate-queue", dest="enable_supervisor_candidate_queue", action="store_false")
    parser.add_argument("--supervisor-candidate-ttl-steps", type=int, default=24)
    parser.add_argument("--disable-supervisor-structured-candidates", dest="enable_supervisor_structured_candidates", action="store_false")
    parser.add_argument("--supervisor-structured-max-candidates", type=int, default=4)
    parser.add_argument("--supervisor-escalate-repeat", type=int, default=2)
    parser.add_argument("--supervisor-recovery-cooldown-steps", type=int, default=36)
    parser.add_argument("--supervisor-navigate-repeat", type=int, default=2)
    parser.add_argument("--supervisor-navigate-stall", type=int, default=5)
    parser.add_argument("--gui", action="store_true", help="Open the Tk GUI instead of running CLI mode")
    parser.add_argument("--no-stop-existing", dest="stop_existing", action="store_false")
    parser.set_defaults(
        stop_existing=True,
        enable_knowledge_persistence=False,
        enable_action_failure_memory=True,
        enable_similarity_route_throttling=True,
        enable_actionability_aware_exploration=True,
        enable_family_local_exploration_mode=True,
        enable_periodic_family_audit=True,
        enable_llm_family_audit_reviewer=False,
        enable_workflow_commitment_policy=False,
        enable_role_cycle_exploration=False,
        enable_adaptive_exploration_profile=True,
        enable_frontier_priority_policy=False,
        enable_stuck_form_submit_guard=True,
        enable_large_form_submit_first=True,
        enable_adaptive_candidate_scoring=True,
        verified_probe_enable_scout=True,
        verified_probe_promote_to_depth=False,
        enable_supervisor_strict_verdict=True,
        enable_supervisor_recovery_policy=True,
        enable_supervisor_llm_escalation=True,
        enable_supervisor_recovery_navigate=True,
        enable_supervisor_noop_navigate=False,
        enable_supervisor_candidate_queue=True,
        enable_supervisor_structured_candidates=True,
    )
    args = parser.parse_args()
    if args.gui or len(sys.argv) == 1:
        app = ParallelLauncherGUI()
        app.mainloop()
        return 0
    return run_parallel(args)


if __name__ == "__main__":
    raise SystemExit(main())
