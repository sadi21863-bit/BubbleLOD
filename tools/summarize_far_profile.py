#!/usr/bin/env python3
"""Summarize BubbleLOD headless far-band profile logs.

Reads one or more raw `[far-profile-json]` logs (or directories containing
`run-*.txt` logs), groups cases by (scenario, archetype, entity_count), and
computes across-process medians/ranges for timing summaries and work counters.
Writes summary.json and summary.md.
"""
from __future__ import annotations

import argparse
import json
import statistics
from collections import defaultdict
from pathlib import Path
from typing import Any

TIMING_KEYS = [
    "total_ms", "integration_ms", "activation_scan_ms", "activation_sort_ms",
    "node_acquire_ms", "activation_ms", "deactivation_ms",
    "far_collect_ms", "far_transform_bounds_ms", "far_upload_ms",
    "far_reset_ms", "far_archetype_resolve_ms", "far_slot_collect_ms",
    "far_layer_prepare_ms", "far_transform_ms", "far_buffer_populate_ms",
    "far_bounds_ms", "far_buffer_grow_ms", "far_visible_count_ms",
    "far_buffer_upload_ms", "far_aabb_update_ms", "far_visibility_ms",
]
COUNTER_KEYS = [
    "slots_scanned", "frozen_slots_scanned", "far_entities", "dirty_entities",
    "far_layers", "far_layers_total", "transforms_written",
    "multi_mesh_uploads", "aabb_updates", "buffer_reallocations",
    "buffer_capacity", "buffer_upload_bytes", "visibility_writes",
    "visibility_changes",
]


def read_cases(path: Path) -> list[dict]:
    raw = path.read_bytes()
    if raw[:2] in (b"\xff\xfe", b"\xfe\xff"):
        text = raw.decode("utf-16")
    else:
        text = raw.decode("utf-8-sig", errors="replace")
    cases: list[dict] = []
    prefix = "[far-profile-json] "
    for line in text.splitlines():
        line = line.lstrip("\ufeff")
        if line.startswith(prefix):
            cases.append(json.loads(line[len(prefix):]))
    return cases


def load_logs(paths: list[str]) -> tuple[list[dict], list[str]]:
    logs: list[Path] = []
    for raw in paths:
        path = Path(raw)
        if path.is_dir():
            logs.extend(sorted([p for p in path.iterdir() if p.is_file() and p.suffix in (".txt", ".log")]))
        else:
            logs.append(path)
    cases: list[dict] = []
    names: list[str] = []
    for log in logs:
        parsed = read_cases(log)
        if parsed:
            cases.extend(parsed)
            names.append(str(log))
    return cases, names


def median_or_none(values: list[Any]) -> Any:
    clean = [v for v in values if v is not None]
    if not clean:
        return None
    return statistics.median(clean)


def values_range(values: list[Any]) -> list[Any]:
    clean = [v for v in values if v is not None]
    if not clean:
        return [None, None]
    return [min(clean), max(clean)]


def summarize(cases: list[dict], logs: list[str]) -> dict:
    groups: dict[tuple, list[dict]] = defaultdict(list)
    for case in cases:
        key = (str(case["scenario"]), str(case["archetype"]), int(case["entity_count"]))
        groups[key].append(case)
    cells = []
    scenario_order = {
        "frozen_far": 0, "frozen_far_sparse": 1, "frozen_far_moving": 2,
        "mixed": 3, "mixed_sparse": 4, "mixed_moving": 5, "transitions": 6,
    }
    for key in sorted(groups, key=lambda k: (scenario_order.get(k[0], 99), k[2], 0 if k[1] == "single" else 1)):
        scenario, archetype, count = key
        runs = groups[key]
        cell: dict[str, Any] = {
            "scenario": scenario,
            "archetype": archetype,
            "entity_count": count,
            "trials_ok": len(runs),
            "moving_entities_assigned": runs[0].get("moving_entities_assigned", 0),
            "far_candidate_entities": runs[0].get("far_candidate_entities", 0),
            "steady_ticks": runs[0].get("steady_ticks"),
            "radii": runs[0].get("radii"),
            "scenario_metadata": runs[0].get("scenario_metadata"),
            "stats_at_end": runs[0].get("stats_at_end"),
            "disabled_tick_ms": {},
            "steady_timing": {},
            "steady_counters": {},
        }
        disabled_medians = [r["disabled_steady_tick_ms"]["median"] for r in runs]
        disabled_means = [r["disabled_steady_tick_ms"]["mean"] for r in runs]
        disabled_max = [r["disabled_steady_tick_ms"]["max"] for r in runs]
        cell["disabled_tick_ms"] = {
            "median_trials": disabled_medians,
            "median_of_medians": median_or_none(disabled_medians),
            "range_of_medians": values_range(disabled_medians),
            "mean_trials": disabled_means,
            "max_trials": disabled_max,
        }
        for name in TIMING_KEYS:
            entry: dict[str, Any] = {}
            for stat in ("median", "mean", "p95", "p99", "min", "max"):
                vals = [r.get("steady_timing", {}).get(name, {}).get(stat) for r in runs]
                entry[stat] = {
                    "median": median_or_none(vals),
                    "range": values_range(vals),
                    "per_trial": vals,
                }
            cell["steady_timing"][name] = entry
        for name in COUNTER_KEYS:
            entry = {}
            for stat in ("median", "min", "max", "sum"):
                vals = [r.get("steady_counters", {}).get(name, {}).get(stat) for r in runs]
                entry[stat] = {
                    "median": median_or_none(vals),
                    "range": values_range(vals),
                    "per_trial": vals,
                }
            cell["steady_counters"][name] = entry
        cells.append(cell)
    return {
        "schema": "bubble_lod.far_band_profile.summary.v1",
        "source_logs": logs,
        "cells": cells,
    }


def fmt(value: Any, digits: int = 3) -> str:
    if value is None:
        return "-"
    return f"{float(value):.{digits}f}"


def fmt_int(value: Any) -> str:
    if value is None:
        return "-"
    return f"{int(round(float(value))):,}"


def timing(cell: dict, key: str, stat: str = "median") -> Any:
    return cell["steady_timing"].get(key, {}).get(stat, {}).get("median")


def counter(cell: dict, key: str, stat: str = "median") -> Any:
    return cell["steady_counters"].get(key, {}).get(stat, {}).get("median")


def render_markdown(summary: dict) -> str:
    lines = [
        "# Far-band headless profile summary",
        "",
        f"- Source logs: {len(summary['source_logs'])}",
        f"- Cases: {len(summary['cells'])}",
        "- Values are medians across independent processes for the per-tick timing summary statistics; "
        "see summary.json for trial ranges and raw per-stage data.",
        "",
        "| Scenario | Arch | Count | Moving | Disabled tick ms | Profiled total ms | Collect ms | Transform+bounds ms | Upload ms | Dirty med/max | Layers med/max | Uploads med/max | AABB max | Bytes med/max | Slots max |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for cell in summary["cells"]:
        lines.append(
            "| {scenario} | {arch} | {count} | {moving} | {disabled} | {total} | {collect} | {tb} | {upload} | {dirty_m}/{dirty_x} | {layers_m}/{layers_x} | {uploads_m}/{uploads_x} | {aabb_x} | {bytes_m}/{bytes_x} | {slots_x} |".format(
                scenario=cell["scenario"], arch=cell["archetype"], count=fmt_int(cell["entity_count"]),
                moving=fmt_int(cell.get("moving_entities_assigned", 0)),
                disabled=fmt(cell["disabled_tick_ms"].get("median_of_medians")),
                total=fmt(timing(cell, "total_ms")),
                collect=fmt(timing(cell, "far_collect_ms")),
                tb=fmt(timing(cell, "far_transform_bounds_ms")),
                upload=fmt(timing(cell, "far_upload_ms")),
                dirty_m=fmt_int(counter(cell, "dirty_entities", "median")),
                dirty_x=fmt_int(counter(cell, "dirty_entities", "max")),
                layers_m=fmt_int(counter(cell, "far_layers", "median")),
                layers_x=fmt_int(counter(cell, "far_layers", "max")),
                uploads_m=fmt_int(counter(cell, "multi_mesh_uploads", "median")),
                uploads_x=fmt_int(counter(cell, "multi_mesh_uploads", "max")),
                aabb_x=fmt_int(counter(cell, "aabb_updates", "max")),
                bytes_m=fmt_int(counter(cell, "buffer_upload_bytes", "median")),
                bytes_x=fmt_int(counter(cell, "buffer_upload_bytes", "max")),
                slots_x=fmt_int(counter(cell, "slots_scanned", "max")),
            )
        )
    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("logs", nargs="+", help="Raw run logs or directories containing them")
    parser.add_argument("--json-out", required=True)
    parser.add_argument("--md-out", required=True)
    args = parser.parse_args()
    cases, logs = load_logs(args.logs)
    summary = summarize(cases, logs)
    out_json = Path(args.json_out)
    out_md = Path(args.md_out)
    out_json.parent.mkdir(parents=True, exist_ok=True)
    out_md.parent.mkdir(parents=True, exist_ok=True)
    out_json.write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    out_md.write_text(render_markdown(summary), encoding="utf-8")
    print(f"[far-profile-summary] logs={len(logs)} cases={len(summary['cells'])} -> {out_json}, {out_md}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
