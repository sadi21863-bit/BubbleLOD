#!/usr/bin/env python3
"""Summarize BubbleLOD rendered benchmark runs.jsonl files.

Reads one or more runner output directories (or runs.jsonl paths), groups
successful runs by (backend, count, archetype, scenario), computes medians
across independent trial processes, and writes summary.json + summary.md.
"""
from __future__ import annotations

import argparse
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any


def median(values: list[Any]) -> Any:
    clean = [v for v in values if v is not None]
    if not clean:
        return None
    return statistics.median(clean)


def value_range(values: list[Any]) -> list[Any]:
    clean = [v for v in values if v is not None]
    if not clean:
        return [None, None]
    return [min(clean), max(clean)]


def get_path(data: dict, path: str) -> Any:
    cur: Any = data
    for part in path.split("."):
        if not isinstance(cur, dict) or part not in cur:
            return None
        cur = cur[part]
    return cur


METRICS = {
    "samples": "workload.samples",
    "measurement_s": "workload.measurement_elapsed_seconds",
    "warmup_s": "workload.warmup_seconds_actual",
    "register_ms": "workload.register_ms",
    "spawn_ms": "workload.spawn_ms",
    "setup_tick_ms": "workload.setup_tick_ms",
    "setup_total_ms": "workload.setup_total_ms",
    "average_fps": "frame_time.average_fps",
    "one_percent_low_fps": "frame_time.one_percent_low_fps",
    "frame_mean_ms": "frame_time.ms.mean",
    "frame_p50_ms": "frame_time.ms.p50",
    "frame_p95_ms": "frame_time.ms.p95",
    "frame_p99_ms": "frame_time.ms.p99",
    "frame_max_ms": "frame_time.ms.max",
    "cpu_mean_ms": "cpu_frame_time.ms.mean",
    "cpu_p50_ms": "cpu_frame_time.ms.p50",
    "cpu_p95_ms": "cpu_frame_time.ms.p95",
    "cpu_p99_ms": "cpu_frame_time.ms.p99",
    "cpu_max_ms": "cpu_frame_time.ms.max",
    "cpu_process_mean_ms": "cpu_frame_time.process_to_pre_draw_ms.mean",
    "cpu_render_mean_ms": "cpu_frame_time.render_ms.mean",
    "sim_cpu_mean_ms": "cpu_frame_time.simulation_cpu_ms.mean",
    "sim_ticks_mean": "cpu_frame_time.simulation_ticks_per_frame.mean",
    "gpu_mean_ms": "gpu_frame_time.ms.mean",
    "gpu_p50_ms": "gpu_frame_time.ms.p50",
    "gpu_p95_ms": "gpu_frame_time.ms.p95",
    "gpu_p99_ms": "gpu_frame_time.ms.p99",
    "gpu_max_ms": "gpu_frame_time.ms.max",
}

COUNTS_METRICS = {
    "active": "counts.active_entities",
    "frozen": "counts.frozen_entities",
    "frozen_outside_far": "counts.frozen_outside_far_entities",
    "far_visual": "counts.far_visual_entities",
    "total": "counts.total_entities",
    "active_meshes": "counts.active_visible_mesh_instances",
    "visible_mm_layers": "counts.visible_multimesh_layers",
    "mm_layers_total": "counts.multimesh_layers_total",
    "visible_mm_instances": "counts.visible_multimesh_instances",
    "rendered_instances": "counts.rendered_instances",
    "visible_scene_objects": "counts.visible_scene_objects",
    "draw_calls": "counts.draw_calls",
    "primitives": "counts.primitives",
    "expected_primitives": "counts.primitives_expected",
    "renderer_objects_monitor": "counts.renderer_objects_monitor",
    "active_primitives_per_entity": "counts.active_primitives_per_entity",
    "far_primitives_per_entity": "counts.far_primitives_per_entity",
    "proxy_configured_layers": "counts.far_proxy_layers_configured",
    "proxy_verified_layers": "counts.far_proxy_layers_verified",
}

MEMORY_METRICS = {
    "static_end_bytes": "memory.at_measurement_end.static_bytes",
    "static_delta_bytes": "memory.static_delta_bytes",
    "static_peak_bytes": "memory.at_measurement_end.static_peak_bytes",
    "video_bytes": "memory.at_measurement_end.video_memory_bytes",
    "video_delta_bytes": "memory.video_delta_bytes",
    "node_count": "memory.at_measurement_end.node_count",
    "object_count": "memory.at_measurement_end.object_count",
    "orphan_node_count": "memory.at_measurement_end.orphan_node_count",
}


def backend_label(record: dict) -> str:
    result = record.get("result") or {}
    renderer = (result.get("environment") or {}).get("renderer") or {}
    method = renderer.get("method") or record.get("render_method") or record.get("backend")
    driver = renderer.get("driver") or ""
    return f"{method} ({driver})" if driver else str(method)


def load_records(paths: list[str]) -> list[dict]:
    records: list[dict] = []
    for raw in paths:
        path = Path(raw)
        if path.is_dir():
            path = path / "runs.jsonl"
        if not path.exists():
            raise FileNotFoundError(path)
        with path.open(encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if line:
                    records.append(json.loads(line))
    return records


def summarize(records: list[dict]) -> dict:
    # Resolve one display label per backend from any successful run so cells
    # whose runs all crashed/errored still group with their backend.
    backend_labels: dict[str, str] = {}
    for rec in records:
        result = rec.get("result") or {}
        renderer = (result.get("environment") or {}).get("renderer") or {}
        if renderer.get("method"):
            driver = renderer.get("driver") or ""
            backend_labels[rec["backend"]] = (
                f"{renderer['method']} ({driver})" if driver else str(renderer["method"])
            )
    groups: dict[tuple, list[dict]] = defaultdict(list)
    for rec in records:
        backend = rec["backend"]
        result = rec.get("result") or {}
        geometry = get_path(result, "workload.far_geometry") or rec.get("far_geometry") or "source"
        key = (backend, str(geometry), int(rec["count"]), rec["archetype"], rec["scenario"])
        groups[key].append(rec)

    cells: list[dict] = []
    geometry_order = {"source": 0, "proxy": 1}
    for key in sorted(groups, key=lambda k: (
            0 if k[0] == "forward_plus" else 1,
            k[0],
            geometry_order.get(k[1], 2),
            k[2], k[3], k[4])):
        backend, geometry, count, archetype, scenario = key
        recs = sorted(groups[key], key=lambda r: int(r["trial"]))
        successful = [r for r in recs if r.get("result") and r["result"].get("ok")]
        label = backend_labels.get(backend) or (
            recs[0].get("render_method") or backend
        )
        cell = {
            "backend_label": label,
            "backend": backend,
            "render_method": recs[0].get("render_method"),
            "commit": recs[0].get("commit"),
            "far_geometry": geometry,
            "count": count,
            "archetype": archetype,
            "scenario": scenario,
            "trials_requested": len(recs),
            "trials_ok": len(successful),
            "trial_numbers": [int(r["trial"]) for r in recs],
            "gpu_available": None,
            "proxy_verified": None,
            "metrics": {},
            "counts": {},
            "memory": {},
            "trial_values": [],
            "errors": [e for r in recs for e in ((r.get("result") or {}).get("errors") or [])],
            "warnings": [w for r in recs for w in ((r.get("result") or {}).get("warnings") or [])],
            "failed_runs": [
                {
                    "trial": int(r["trial"]),
                    "exit_code": r.get("exit_code"),
                    "parse_error": r.get("parse_error"),
                    "wall_seconds": r.get("wall_seconds"),
                    "result_errors": (r.get("result") or {}).get("errors") or [],
                }
                for r in recs
                if not (r.get("exit_code") == 0 and (r.get("result") or {}).get("ok"))
            ],
        }
        for rec in recs:
            if not rec.get("result"):
                continue
            res = rec["result"]
            if not res.get("ok"):
                continue
            gpu_available = bool(get_path(res, "gpu_frame_time.available"))
            cell["gpu_available"] = gpu_available if cell["gpu_available"] is None else (cell["gpu_available"] and gpu_available)
            proxy_ok = get_path(res, "counts.far_proxy_verification_passed")
            if proxy_ok is not None:
                proxy_ok = bool(proxy_ok)
                cell["proxy_verified"] = proxy_ok if cell["proxy_verified"] is None else (cell["proxy_verified"] and proxy_ok)
            tv = {
                "trial": int(rec["trial"]),
                "wall_s": rec.get("wall_seconds"),
            }
            for name, path in METRICS.items():
                val = get_path(res, path)
                tv[name] = val
                if name.startswith("gpu") and not gpu_available:
                    val = None
            cell["trial_values"].append(tv)

        if successful:
            results = [r["result"] for r in successful]
            for name, path in METRICS.items():
                vals = []
                for res in results:
                    if name.startswith("gpu") and not get_path(res, "gpu_frame_time.available"):
                        vals.append(None)
                    else:
                        vals.append(get_path(res, path))
                cell["metrics"][name] = {
                    "median": median(vals),
                    "range": value_range(vals),
                    "per_trial": vals,
                }
            for name, path in COUNTS_METRICS.items():
                vals = [get_path(res, path) for res in results]
                cell["counts"][name] = {"median": median(vals), "range": value_range(vals), "per_trial": vals}
            for name, path in MEMORY_METRICS.items():
                vals = [get_path(res, path) for res in results]
                cell["memory"][name] = {"median": median(vals), "range": value_range(vals), "per_trial": vals}
            cell["static_delta_mb"] = {
                "median": (median([get_path(r, MEMORY_METRICS["static_delta_bytes"]) for r in results]) or 0) / (1024 * 1024),
            }
            cell["video_delta_mb"] = {
                "median": (median([get_path(r, MEMORY_METRICS["video_delta_bytes"]) for r in results]) or 0) / (1024 * 1024),
            }
            cell["environment"] = results[0].get("environment", {})
            cell["renderer"] = results[0].get("environment", {}).get("renderer", {})
            cell["settings"] = results[0].get("settings", {})
            cell["workload_meta"] = {
                "setup_total_ms": median([get_path(r, "workload.setup_total_ms") for r in results]),
                "setup_tick_ms": median([get_path(r, "workload.setup_tick_ms") for r in results]),
                "spawn_ms": median([get_path(r, "workload.spawn_ms") for r in results]),
                "motion_mode": get_path(results[0], "workload.motion_mode"),
                "moving_entities_assigned": get_path(results[0], "workload.moving_entities_assigned"),
                "moving_far_candidate_count": get_path(results[0], "workload.moving_far_candidate_count"),
                "motion_horizon_seconds": get_path(results[0], "workload.motion_horizon_seconds"),
                "simulation_ticks_executed": median([
                    get_path(r, "workload.simulation_ticks_executed") for r in results
                ]),
            }
        cells.append(cell)
    return {
        "schema": "bubble_lod.rendered_benchmark.summary.v1",
        "cells": cells,
    }


def fmt_num(value: Any, digits: int = 2) -> str:
    if value is None:
        return "-"
    if isinstance(value, bool):
        return "yes" if value else "no"
    return f"{float(value):.{digits}f}"


def fmt_int(value: Any) -> str:
    if value is None:
        return "-"
    return f"{int(round(float(value))):,}"


def fmt_mb(value_bytes: Any) -> str:
    if value_bytes is None:
        return "-"
    return f"{float(value_bytes) / (1024 * 1024):.1f}"


def cell_median(cell: dict, section: str, name: str) -> Any:
    data = cell.get(section, {}).get(name)
    if isinstance(data, dict):
        return data.get("median")
    return data


def render_markdown(summary: dict) -> str:
    lines: list[str] = []
    lines.append("# BubbleLOD rendered benchmark summary")
    lines.append("")
    cells = summary["cells"]
    backends = []
    for cell in cells:
        label = cell["backend_label"]
        if label not in backends:
            backends.append(label)
    commits = sorted({c["commit"] for c in cells if c.get("commit")})
    lines.append(f"- Backends: {', '.join(backends)}")
    lines.append(f"- Benchmark commit(s): {', '.join(commits)}")
    lines.append(f"- Cells: {len(cells)} (medians across independent trial processes; see summary.json for trial ranges)")
    lines.append("- Frame/CPU/GPU values are milliseconds per presented frame. GPU `unavailable` means the backend exposes no GPU timer (JSON null, not zero).")
    lines.append("- Draw calls and object monitors are raw Godot renderer counters; rendered instances are validated visible geometry instances (active visible meshes + visible MultiMesh per-layer instances).")
    lines.append("- Geometry `source` = far visuals use original source meshes; `proxy` = far visuals use authored proxy meshes from the registered NodePath map (active nodes still use source meshes). `Reg ms`/`Setup ms` are one-time registration and world setup costs.")
    lines.append("")
    for label in backends:
        b_cells = [c for c in cells if c["backend_label"] == label]
        sample_env = next((c.get("environment") for c in b_cells if c.get("environment")), {}) or {}
        renderer = b_cells[0].get("renderer", {}) if b_cells else {}
        lines.append(f"## {label}")
        lines.append("")
        if renderer:
            lines.append(f"- Adapter: `{renderer.get('adapter')}`; API: `{renderer.get('api_version')}`")
        if sample_env:
            lines.append(f"- Godot: `{sample_env.get('godot_version')}`; OS: `{sample_env.get('os')} {sample_env.get('os_version')}`; CPU: `{sample_env.get('cpu')}`; logical cores: {sample_env.get('logical_cores')}")
        lines.append("")
        lines.append("### Frame timing and CPU/GPU")
        lines.append("")
        lines.append("| Count | Archetype | Geometry | Scenario | OK/N | Samples | Avg FPS | 1% low FPS | Frame p50 | Frame p95 | Frame p99 | Frame max | CPU mean | CPU render mean | Sim mean | GPU mean | GPU p95 | Reg ms | Setup ms |")
        lines.append("|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for c in b_cells:
            if c["trials_ok"] == 0:
                gpu_note = "-"
                gpu_p95 = "-"
            elif c.get("gpu_available") is True:
                gpu_note = fmt_num(cell_median(c, "metrics", "gpu_mean_ms"), 3)
                gpu_p95 = fmt_num(cell_median(c, "metrics", "gpu_p95_ms"), 3)
            elif c.get("gpu_available") is False:
                gpu_note = "unavailable"
                gpu_p95 = "unavailable"
            else:
                gpu_note = "-"
                gpu_p95 = "-"
            lines.append(
                f"| {c['count']} | {c['archetype']} | {c['far_geometry']} | {c['scenario']} | {c['trials_ok']}/{c['trials_requested']} | "
                f"{fmt_num(cell_median(c, 'metrics', 'samples'), 1)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'average_fps'), 2)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'one_percent_low_fps'), 2)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'frame_p50_ms'), 3)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'frame_p95_ms'), 3)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'frame_p99_ms'), 3)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'frame_max_ms'), 3)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'cpu_mean_ms'), 3)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'cpu_render_mean_ms'), 3)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'sim_cpu_mean_ms'), 3)} | "
                f"{gpu_note} | {gpu_p95} | "
                f"{fmt_num(cell_median(c, 'metrics', 'register_ms'), 2)} | "
                f"{fmt_num(cell_median(c, 'metrics', 'setup_total_ms'), 1)} |"
            )
        lines.append("")
        lines.append("### Population, draw calls, rendered instances and memory")
        lines.append("")
        lines.append("| Count | Archetype | Geometry | Scenario | Active | Far visual | Frozen outside | Active meshes | Visible MM layers | Visible MM instances | Rendered instances | Draw calls | Primitives | Expected primitives | Static delta MB | Video delta MB |")
        lines.append("|---:|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for c in b_cells:
            lines.append(
                f"| {c['count']} | {c['archetype']} | {c['far_geometry']} | {c['scenario']} | "
                f"{fmt_int(cell_median(c, 'counts', 'active'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'far_visual'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'frozen_outside_far'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'active_meshes'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'visible_mm_layers'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'visible_mm_instances'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'rendered_instances'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'draw_calls'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'primitives'))} | "
                f"{fmt_int(cell_median(c, 'counts', 'expected_primitives'))} | "
                f"{fmt_mb(cell_median(c, 'memory', 'static_delta_bytes'))} | "
                f"{fmt_mb(cell_median(c, 'memory', 'video_delta_bytes'))} |"
            )
        lines.append("")
        failed_cells = [c for c in b_cells if c["failed_runs"]]
        if failed_cells:
            lines.append("### Failed or partial runs")
            lines.append("")
            for c in failed_cells:
                for f in c["failed_runs"]:
                    detail = "; ".join(f["result_errors"]) if f["result_errors"] else (f["parse_error"] or "")
                    lines.append(
                        f"- {c['count']} / {c['archetype']} / {c['far_geometry']} / {c['scenario']} trial {f['trial']}: "
                        f"exit={f['exit_code']} wall={fmt_num(f['wall_seconds'], 1)}s"
                        + (f" ({detail})" if detail else "")
                    )
            lines.append("")
    return "\n".join(lines).rstrip("\n") + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("inputs", nargs="+", help="Runner output directories or runs.jsonl files")
    parser.add_argument("--json-out", default="", help="Write full summary JSON here")
    parser.add_argument("--md-out", default="", help="Write Markdown tables here")
    args = parser.parse_args()
    records = load_records(args.inputs)
    summary = summarize(records)
    if args.json_out:
        Path(args.json_out).write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    if args.md_out:
        Path(args.md_out).write_text(render_markdown(summary), encoding="utf-8")
    if not args.json_out and not args.md_out:
        sys.stdout.write(render_markdown(summary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
