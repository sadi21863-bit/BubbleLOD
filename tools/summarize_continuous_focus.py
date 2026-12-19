#!/usr/bin/env python3
"""Summarize continuous-focus far-band benchmark logs.

Reads one or more raw console logs containing `[continuous-focus-json] {...}`
records produced by demo/test/benchmark_continuous_focus.gd, aggregates repeated
trials by (label, count, archetype), and writes machine-readable JSON plus a
Markdown report. Tick-time percentiles use the same nearest-rank definition as
the benchmark script.
"""
import argparse
import json
import math
from collections import defaultdict
from pathlib import Path


def parse_logs(paths):
    records = []
    for path in paths:
        for line in Path(path).read_text(encoding="utf-8", errors="replace").splitlines():
            marker = "[continuous-focus-json] "
            if marker not in line:
                continue
            records.append(json.loads(line.split(marker, 1)[1]))
    return records


def percentile(sorted_values, pct):
    if not sorted_values:
        return 0.0
    index = max(0, min(len(sorted_values) - 1, int(math.ceil(pct / 100.0 * len(sorted_values))) - 1))
    return sorted_values[index]


def aggregate_group(trials):
    samples = []
    for trial in trials:
        samples.extend(float(v) for v in trial["tick_ms_samples"])
    ordered = sorted(samples)
    trial_means = [float(t["tick_ms"]["mean"]) for t in trials]
    trial_p50 = [float(t["tick_ms"]["p50"]) for t in trials]
    trial_p95 = [float(t["tick_ms"]["p95"]) for t in trials]
    trial_p99 = [float(t["tick_ms"]["p99"]) for t in trials]
    counters = {}
    counter_keys = [
        "full_rebuild_ticks",
        "clean_ticks",
        "incremental_ticks",
        "slots_scanned",
        "dirty_entities",
        "far_entities",
        "far_layers",
        "transforms_written",
        "multi_mesh_uploads",
        "buffer_upload_bytes",
        "aabb_updates",
        "visibility_writes",
        "visibility_changes",
    ]
    for key in counter_keys:
        counters[key] = 0
    counter_ticks = 0
    visibility_present = False
    for trial in trials:
        c = trial["counters"]
        counter_ticks += int(trial["config"]["counter_ticks"])
        counters["full_rebuild_ticks"] += int(c["full_rebuild_ticks"])
        counters["clean_ticks"] += int(c["clean_ticks"])
        counters["incremental_ticks"] += int(c.get("incremental_ticks", 0))
        totals = c["totals"]
        for key in [
            "slots_scanned",
            "dirty_entities",
            "far_entities",
            "far_layers",
            "transforms_written",
            "multi_mesh_uploads",
            "buffer_upload_bytes",
            "aabb_updates",
        ]:
            counters[key] += int(totals[key])
        for key in ["visibility_writes", "visibility_changes"]:
            if key in totals and totals[key] is not None:
                counters[key] += int(totals[key])
                visibility_present = True
    per_tick = {}
    for key in [
        "slots_scanned",
        "dirty_entities",
        "far_entities",
        "far_layers",
        "transforms_written",
        "multi_mesh_uploads",
        "buffer_upload_bytes",
        "aabb_updates",
        "visibility_writes",
        "visibility_changes",
    ]:
        if key in ("visibility_writes", "visibility_changes") and not visibility_present:
            per_tick[key] = None
        else:
            per_tick[key] = counters[key] / float(counter_ticks) if counter_ticks else 0.0
    return {
        "trials": len(trials),
        "samples": len(ordered),
        "tick_ms": {
            "mean": sum(ordered) / len(ordered) if ordered else 0.0,
            "p50": percentile(ordered, 50.0),
            "p95": percentile(ordered, 95.0),
            "p99": percentile(ordered, 99.0),
            "min": ordered[0] if ordered else 0.0,
            "max": ordered[-1] if ordered else 0.0,
            "trial_mean_range": [min(trial_means), max(trial_means)],
            "trial_p50_range": [min(trial_p50), max(trial_p50)],
            "trial_p95_range": [min(trial_p95), max(trial_p95)],
            "trial_p99_range": [min(trial_p99), max(trial_p99)],
        },
        "counter_ticks": counter_ticks,
        "full_rebuild_ticks": counters["full_rebuild_ticks"],
        "clean_ticks": counters["clean_ticks"],
        "incremental_ticks": counters["incremental_ticks"],
        "totals": {k: counters[k] for k in per_tick},
        "per_tick": per_tick,
        "counter_sources": sorted(set(str(t["counters"]["source"]) for t in trials)),
        "visibility_counter_source": "measured" if visibility_present else "not_instrumented_in_baseline",
        "build_configs": sorted(set((str(t.get("build", {}).get("config", "unknown")), str(t.get("build", {}).get("profile", "unknown")), str(t.get("build", {}).get("runtime", "unknown"))) for t in trials)),
        "profile_means_ms": {
            "far_collect": sum(float(t["counters"].get("profiled_far_collect_ms_mean", 0.0)) for t in trials) / len(trials),
            "far_transform_bounds": sum(float(t["counters"].get("profiled_far_transform_bounds_ms_mean", 0.0)) for t in trials) / len(trials),
            "far_upload": sum(float(t["counters"].get("profiled_far_upload_ms_mean", 0.0)) for t in trials) / len(trials),
            "profiled_tick_total": sum(float(t["counters"].get("profiled_tick_total_ms_mean", 0.0)) for t in trials) / len(trials),
        },
    }


def format_num(value, digits=3):
    if value >= 1_000_000:
        return f"{value:,.0f}"
    if value >= 1000:
        return f"{value:,.0f}" if abs(value - round(value)) < 1e-9 else f"{value:,.1f}"
    return f"{value:.{digits}f}"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("logs", nargs="+")
    parser.add_argument("--out-json", default=None)
    parser.add_argument("--out-md", default=None)
    args = parser.parse_args()

    records = parse_logs(args.logs)
    if not records:
        raise SystemExit("no [continuous-focus-json] records found")
    invalid = [r for r in records if r.get("status") != "ok" or not r.get("validation", {}).get("ok")]
    groups = defaultdict(list)
    for record in records:
        key = (int(record["config"]["count"]), str(record["config"]["archetype"]), str(record["label"]))
        groups[key].append(record)
    summary_groups = {f"{count}|{arch}|{label}": aggregate_group(trials) for (count, arch, label), trials in groups.items()}
    metadata = records[0].get("environment", {})
    labels_order = sorted(set(str(r["label"]) for r in records))
    summary = {
        "records": len(records),
        "invalid_records": len(invalid),
        "labels": labels_order,
        "environment": metadata,
        "groups": summary_groups,
    }
    if args.out_json:
        Path(args.out_json).write_text(json.dumps(summary, indent=2, sort_keys=True), encoding="utf-8")

    lines = []
    lines.append("# Continuous-focus far-band benchmark summary")
    lines.append("")
    lines.append(
        "Each process runs `benchmark_continuous_focus.gd`: a constant far-band population on a "
        "300-340 m ring with focus moving along a deterministic 20 m circle every tick, so focus "
        "changes every tick and Phase 2B-3 intentionally takes the full-rebuild path. Tick timing "
        "is measured with profiling disabled; counters come from a separate profiling-enabled "
        "window of the same workload. Baseline records derive equivalent counters from the "
        "baseline's per-tick `far_entities`/`far_layers` and simulator capacity schedule."
    )
    lines.append("")
    lines.append(f"- Records: {len(records)} (invalid/failed validation: {len(invalid)})")
    lines.append(f"- Godot: {metadata.get('godot_version')} build={metadata.get('godot_build')}")
    lines.append(f"- OS: {metadata.get('os')} {metadata.get('os_version')} ({metadata.get('os_distribution')})")
    lines.append(f"- CPU: {metadata.get('processor')} logical_cpus={metadata.get('logical_cpus')}")
    lines.append(f"- Display driver: {metadata.get('display_driver')} host={metadata.get('machine')} UTC={metadata.get('utc_datetime')}")
    lines.append(f"- Labels: {', '.join(labels_order)}")
    build_configs = sorted(set(b for g in summary_groups.values() for b in g.get("build_configs", [])))
    lines.append(f"- Build configurations: {build_configs}")
    lines.append("")
    lines.append("## Tick time (normal path, profiling disabled)")
    lines.append("")
    lines.append("| Count | Archetype | Label | Trials | Samples | Mean ms | p50 ms | p95 ms | p99 ms | Min/Max ms | Per-trial mean range | Per-trial p99 range |")
    lines.append("|---:|---|---|---:|---:|---:|---:|---:|---:|---|---|---|")
    for key in sorted(summary_groups.keys(), key=lambda k: (int(k.split('|')[0]), k.split('|')[1], labels_order.index(k.split('|')[2]) if k.split('|')[2] in labels_order else 99)):
        count, arch, label = key.split("|")
        g = summary_groups[key]
        t = g["tick_ms"]
        lines.append(
            f"| {count} | {arch} | {label} | {g['trials']} | {g['samples']} | {t['mean']:.3f} | {t['p50']:.3f} | "
            f"{t['p95']:.3f} | {t['p99']:.3f} | {t['min']:.3f}/{t['max']:.3f} | "
            f"{t['trial_mean_range'][0]:.3f}-{t['trial_mean_range'][1]:.3f} | "
            f"{t['trial_p99_range'][0]:.3f}-{t['trial_p99_range'][1]:.3f} |"
        )
    lines.append("")
    lines.append("## Far-band work counters (profiling pass, per tick average)")
    lines.append("")
    lines.append("| Count | Archetype | Label | Counter ticks | Full rebuilds | Clean | Slots scanned | Dirty entities | Transform writes | Uploads | Upload bytes | AABB updates | Visibility changes | Far layers | Source |")
    lines.append("|---:|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|")
    for key in sorted(summary_groups.keys(), key=lambda k: (int(k.split('|')[0]), k.split('|')[1], labels_order.index(k.split('|')[2]) if k.split('|')[2] in labels_order else 99)):
        count, arch, label = key.split("|")
        g = summary_groups[key]
        pt = g["per_tick"]
        visibility_text = "n/a" if pt["visibility_changes"] is None else format_num(pt["visibility_changes"])
        lines.append(
            f"| {count} | {arch} | {label} | {g['counter_ticks']} | {g['full_rebuild_ticks']} | {g['clean_ticks']} | "
            f"{format_num(pt['slots_scanned'])} | {format_num(pt['dirty_entities'])} | {format_num(pt['transforms_written'])} | "
            f"{format_num(pt['multi_mesh_uploads'])} | {format_num(pt['buffer_upload_bytes'])} | "
            f"{format_num(pt['aabb_updates'])} | {visibility_text} | {format_num(pt['far_layers'])} | {', '.join(g['counter_sources'])} |"
        )
    text = "\n".join(lines) + "\n"
    if args.out_md:
        Path(args.out_md).write_text(text, encoding="utf-8")
    print(text)


if __name__ == "__main__":
    main()
