#!/usr/bin/env python3
"""Run the BubbleLOD windowed rendered benchmark reproducibly.

Each trial launches a fresh Godot process, sequentially (no parallel GPU
contention), captures combined stdout/stderr, and writes:

  raw-output.txt   complete raw output of every verification/measurement run
  runs.jsonl       one JSON record per run (metadata + parsed [render-json])
  verify-output.txt  built-in parity/transition verification output

The benchmark itself lives in demo/test/rendered_benchmark.gd. It requires a
desktop rendering context (Vulkan or OpenGL Compatibility); do not run headless.
"""
from __future__ import annotations

import argparse
import json
import os
import shlex
import subprocess
import sys
import time
from datetime import datetime, timezone
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
RESOLUTION = "1280x720"
RENDER_METHOD = {
    "forward_plus": "forward_plus",
    "mobile": "mobile",
    "gl_compatibility": "gl_compatibility",
}


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=os.environ.get("GODOT_BIN", ""),
                        help="Path to a windowed Godot 4.6/4.7.2/4.8 console executable (or set GODOT_BIN)")
    parser.add_argument("--backend", choices=sorted(RENDER_METHOD), default="forward_plus")
    parser.add_argument("--counts", default="10000,25000,50000,100000")
    parser.add_argument("--archetypes", default="single,multi")
    parser.add_argument("--scenarios", default="active_only,frozen_no_far,frozen_far,mixed")
    parser.add_argument("--far-geometry", choices=["source", "proxy"], default="source",
                        help="Far visuals use the source mesh (source) or authored proxy meshes (proxy)")
    parser.add_argument("--trials", type=int, default=3)
    parser.add_argument("--warmup", type=float, default=1.5)
    parser.add_argument("--duration", type=float, default=3.0)
    parser.add_argument("--min-samples", type=int, default=5)
    parser.add_argument("--max-duration", type=float, default=15.0)
    parser.add_argument("--timeout", type=float, default=240.0,
                        help="Per-process timeout in seconds (default 240; 100k active multi-mesh needs ~60-90s)")
    parser.add_argument("--out-dir", default="rendered-benchmark-output")
    parser.add_argument("--verify-only", action="store_true",
                        help="Run the benchmark's built-in verification and exit")
    parser.add_argument("--skip-verify", action="store_true",
                        help="Skip the verification preflight before measuring")
    parser.add_argument("--trial-start", type=int, default=1)
    parser.add_argument("--benchmark-commit", default="",
                        help="Commit recorded in run JSON/output (use the benchmark harness commit when the runner changed later)")
    parser.add_argument("--resume", action="store_true",
                        help="Skip successful (count, archetype, scenario, trial) keys already in runs.jsonl and append to output files")
    return parser.parse_args()


def run_command(cmd: list[str], timeout: float) -> tuple[int, str, float]:
    started = time.perf_counter()
    try:
        proc = subprocess.run(
            cmd,
            cwd=REPO_ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=timeout,
            encoding="utf-8",
            errors="replace",
        )
        return proc.returncode, proc.stdout or "", time.perf_counter() - started
    except subprocess.TimeoutExpired as exc:
        partial = exc.stdout or ""
        if isinstance(partial, bytes):
            partial = partial.decode("utf-8", "replace")
        return 124, partial + f"\n[runner-error] timeout after {timeout}s\n", time.perf_counter() - started


def extract_render_json(text: str) -> tuple[dict | None, str]:
    prefix = "[render-json] "
    payload = None
    for line in text.splitlines():
        if line.startswith(prefix):
            payload = line[len(prefix):].strip()
    if payload is None:
        return None, "missing [render-json] line"
    try:
        return json.loads(payload), ""
    except json.JSONDecodeError as exc:
        return None, f"invalid JSON: {exc}"


def git_info() -> tuple[str, bool, str]:
    try:
        sha = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=REPO_ROOT, text=True).strip()
        # Untracked evidence/output files do not change the tracked benchmark
        # source; only tracked modifications make the code SHA insufficient.
        status = subprocess.check_output(
            ["git", "status", "--porcelain", "--untracked-files=no"], cwd=REPO_ROOT, text=True
        )
        return sha, bool(status.strip()), status.strip()
    except Exception as exc:  # pragma: no cover - environment dependent
        return "unknown", True, f"git unavailable: {exc}"


def main() -> int:
    args = parse_args()
    if not args.godot:
        print("error: --godot <path> or GODOT_BIN is required", file=sys.stderr)
        return 2
    godot = Path(args.godot)
    if not godot.exists():
        print(f"error: Godot executable not found: {godot}", file=sys.stderr)
        return 2

    counts = [int(v) for v in args.counts.split(",") if v.strip()]
    archetypes = [v.strip() for v in args.archetypes.split(",") if v.strip()]
    scenarios = [v.strip() for v in args.scenarios.split(",") if v.strip()]
    if any(c < 1 for c in counts):
        print("error: counts must be positive", file=sys.stderr)
        return 2
    method = RENDER_METHOD[args.backend]
    head_sha, dirty, dirty_status = git_info()
    commit = args.benchmark_commit or head_sha

    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = REPO_ROOT / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    base_cmd = [
        str(godot),
        "--path", "demo",
        "--rendering-method", method,
        "--resolution", RESOLUTION,
        "--audio-driver", "Dummy",
        "--script", "res://test/rendered_benchmark.gd",
        "--",
    ]

    metadata = {
        "runner": "tools/run_rendered_benchmark.py",
        "started_utc": datetime.now(timezone.utc).isoformat(),
        "backend": args.backend,
        "render_method": method,
        "godot": str(godot),
        "commit": commit,
        "runner_head": head_sha,
        "worktree_dirty_at_start": dirty,
        "worktree_status": dirty_status,
        "counts": counts,
        "archetypes": archetypes,
        "scenarios": scenarios,
        "far_geometry": args.far_geometry,
        "trials": args.trials,
        "trial_start": args.trial_start,
        "warmup_s": args.warmup,
        "duration_s": args.duration,
        "min_samples": args.min_samples,
        "max_duration_s": args.max_duration,
        "resolution": RESOLUTION,
    }
    print(f"[runner] backend={args.backend} commit={commit} dirty={dirty} out={out_dir}", flush=True)
    if dirty:
        print("[runner] warning: worktree is not clean; commit SHA does not identify the full benchmark source", flush=True)

    runs_path = out_dir / "runs.jsonl"
    raw_path = out_dir / "raw-output.txt"
    existing_records: list[dict] = []
    if args.resume and runs_path.exists():
        with runs_path.open(encoding="utf-8") as fh:
            for line in fh:
                if line.strip():
                    existing_records.append(json.loads(line))
    completed_keys = {
        (r.get("far_geometry", "source"), int(r["count"]), r["archetype"], r["scenario"], int(r["trial"]))
        for r in existing_records
        if r.get("exit_code") == 0 and (r.get("result") or {}).get("ok")
    }
    if existing_records:
        metadata["started_utc"] = existing_records[0].get("runner_started_utc", metadata["started_utc"])
        metadata["resumed_utc"] = datetime.now(timezone.utc).isoformat()
        metadata["resumed_after_existing_runs"] = len(existing_records)
        metadata["resume"] = True
    verify_output_path = out_dir / "verify-output.txt"
    reused_verify = False

    # Verification preflight is done once per invocation in a fresh process.
    if not args.skip_verify:
        verify_text = (verify_output_path.read_text(encoding="utf-8", errors="replace")
                       if verify_output_path.exists() else "")
        verify_pass_marker = ("FAR_PROXY_PARITY_SUMMARY PASS"
                              if args.far_geometry == "proxy" else "[verify-summary] PASS")
        if (args.resume and (
                verify_pass_marker in verify_text
                or ("[verify-summary] PASS" in verify_text and args.far_geometry == "source"))):
            reused_verify = True
            print("[runner] reusing existing verification PASS output", flush=True)
        elif args.far_geometry == "proxy":
            verify_cmd = [
                str(godot),
                "--path", "demo",
                "--rendering-method", method,
                "--resolution", RESOLUTION,
                "--audio-driver", "Dummy",
                "--script", "res://test/far_proxy_parity.gd",
            ]
            code, output, elapsed = run_command(verify_cmd, args.timeout)
            header = (
                f"===== VERIFY_PROXY backend={args.backend} commit={commit} =====\n"
                f"COMMAND: {shlex.join(verify_cmd)}\n"
                f"exit_code={code} wall_seconds={elapsed:.2f}\n\n"
            )
            verify_output_path.write_text(header + output, encoding="utf-8")
            if code != 0 or "FAR_PROXY_PARITY_SUMMARY PASS" not in output:
                print(f"[runner] proxy verification FAILED (exit {code}); see verify-output.txt", flush=True)
                return 1
            print(f"[runner] proxy verification PASS ({elapsed:.1f}s)", flush=True)
        else:
            verify_cmd = base_cmd + ["--verify-only", f"--commit={commit}"]
            code, output, elapsed = run_command(verify_cmd, args.timeout)
            header = (
                f"===== VERIFY backend={args.backend} commit={commit} =====\n"
                f"COMMAND: {shlex.join(verify_cmd)}\n"
                f"exit_code={code} wall_seconds={elapsed:.2f}\n\n"
            )
            verify_output_path.write_text(header + output, encoding="utf-8")
            if code != 0 or "[verify-summary] PASS" not in output:
                print(f"[runner] verification FAILED (exit {code}); see verify-output.txt", flush=True)
                return 1
            print(f"[runner] verification PASS ({elapsed:.1f}s)", flush=True)
        if args.verify_only:
            return 0
    elif args.verify_only:
        print("error: --verify-only conflicts with --skip-verify", file=sys.stderr)
        return 2

    run_index = max((int(r.get("run_index", 0)) for r in existing_records), default=0)
    skipped = 0
    runs_mode = "a" if args.resume and runs_path.exists() else "w"
    raw_mode = "a" if args.resume and raw_path.exists() else "w"
    if existing_records:
        metadata["resumed_after_existing_runs"] = len(existing_records)
        metadata["resume"] = True
        metadata["resumed_utc"] = metadata.get("resumed_utc", datetime.now(timezone.utc).isoformat())
    with runs_path.open(runs_mode, encoding="utf-8") as runs_file, raw_path.open(raw_mode, encoding="utf-8") as raw_file:
        for count in counts:
            for archetype in archetypes:
                for scenario in scenarios:
                    for trial in range(args.trial_start, args.trial_start + args.trials):
                        key = (args.far_geometry, int(count), archetype, scenario, int(trial))
                        if args.resume and key in completed_keys:
                            skipped += 1
                            continue
                        run_index += 1
                        cmd = base_cmd + [
                            "--verify=0",
                            f"--scenario={scenario}",
                            f"--archetype={archetype}",
                            f"--far-geometry={args.far_geometry}",
                            f"--count={count}",
                            f"--warmup={args.warmup}",
                            f"--duration={args.duration}",
                            f"--min-samples={args.min_samples}",
                            f"--max-duration={args.max_duration}",
                            f"--commit={commit}",
                            f"--trial={trial}",
                        ]
                        print(
                            f"[runner] {run_index} backend={args.backend} far_geometry={args.far_geometry} "
                            f"count={count} archetype={archetype} scenario={scenario} trial={trial}",
                            flush=True,
                        )
                        code, output, elapsed = run_command(cmd, args.timeout)
                        parsed, parse_error = extract_render_json(output)
                        if parsed is not None:
                            parsed["ok"] = bool(parsed.get("ok", False)) and code == 0
                        record = {
                            "runner_started_utc": metadata["started_utc"],
                            "run_index": run_index,
                            "backend": args.backend,
                            "render_method": method,
                            "commit": commit,
                            "worktree_dirty_at_start": dirty,
                            "count": count,
                            "archetype": archetype,
                            "scenario": scenario,
                            "far_geometry": args.far_geometry,
                            "trial": trial,
                            "command": shlex.join(cmd),
                            "exit_code": code,
                            "wall_seconds": elapsed,
                            "parse_error": parse_error,
                            "result": parsed,
                        }
                        runs_file.write(json.dumps(record) + "\n")
                        runs_file.flush()
                        header = (
                            f"===== RUN {run_index} backend={args.backend} count={count} "
                            f"archetype={archetype} scenario={scenario} trial={trial} =====\n"
                            f"COMMAND: {shlex.join(cmd)}\n"
                            f"exit_code={code} wall_seconds={elapsed:.2f} parse_error={parse_error or 'none'}\n\n"
                        )
                        raw_file.write(header + output)
                        if not output.endswith("\n"):
                            raw_file.write("\n")
                        raw_file.write("\n")
                        raw_file.flush()
                        if parsed is not None:
                            counts_info = parsed.get("counts", {})
                            frame = parsed.get("frame_time", {}).get("ms", {})
                            print(
                                f"[runner]   exit={code} wall={elapsed:.1f}s ok={parsed.get('ok')} "
                                f"samples={parsed.get('workload', {}).get('samples')} "
                                f"active={counts_info.get('active_entities')} far={counts_info.get('far_visual_entities')} "
                                f"mean_ms={frame.get('mean')} draws={counts_info.get('draw_calls')}",
                                flush=True,
                            )
                        else:
                            print(f"[runner]   exit={code} wall={elapsed:.1f}s PARSE_ERROR={parse_error}", flush=True)

    all_records = []
    if runs_path.exists():
        with runs_path.open(encoding="utf-8") as fh:
            all_records = [json.loads(line) for line in fh if line.strip()]
    failures = sum(
        1 for r in all_records
        if r.get("exit_code") != 0 or not (r.get("result") or {}).get("ok")
    )
    meta_path = out_dir / "run-set.json"
    metadata["finished_utc"] = datetime.now(timezone.utc).isoformat()
    metadata["runs"] = len(all_records)
    metadata["failures"] = failures
    metadata["skipped_existing_ok"] = skipped
    metadata["reused_verify"] = reused_verify
    meta_path.write_text(json.dumps(metadata, indent=2) + "\n", encoding="utf-8")
    print(f"[runner] finished runs={len(all_records)} skipped={skipped} failures={failures} out={out_dir}", flush=True)
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
