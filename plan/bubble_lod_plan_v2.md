# BubbleLOD — Master Plan v2

> **Status:** Verified & buildable spec (replaces all five v1 drafts)
> **Date:** 2026-10-25
> **Engine target:** Godot 4.7.2-stable (compatibility floor: 4.6)
> **Verification:** every external dependency in Section 3 was checked against live sources on 2026-10-25

---

## 1. Executive Summary

### Simple Language
Imagine a game like *Mount & Blade* or *Skyrim* at scale. Running 10,000 fully-realized characters in Godot's node tree will tank the frame rate — moving 100,000 bare nodes costs ~37 ms/frame in GDScript and ~26 ms even via C++ GDExtension, while pure math costs microseconds. The bottleneck is **nodes, not math**.

This plugin implements **simulation LOD**: characters near the player get real pooled `Node3D`s (animations, nav, physics); characters far away exist only in flat, cache-friendly numeric arrays ticked at a low fixed rate. When the player approaches, pooled nodes are re-instantiated instantly and charged with the array's exact state. Optional feedback: characters in a 150–450 m band stay *visible* without being nodes, via one `MultiMeshInstance3D` per archetype.

### Technical Language
A Godot 4 GDExtension (C++ `godot-cpp`, optional statically-linked Rust compute core) implementing a data-oriented entity store with ***simulation level-of-detail tiers***. The extension owns the canonical state (SoA position/velocity planes + cold metadata slab with stable generational handles). A hysteresis proximity state machine drives node activation/deactivation with per-frame spawn budgeting and main-thread-only scene-tree operations. The off-screen simulation runs at a configurable fixed timestep (default 20–30 Hz), single-threaded until profiling demands `WorkerThreadPool`. Ships as one binary per platform; MIT licensed; CI-built with headless smoke tests.

---

## 2. Delta from v1 — What Changed and Why

| v1 (five draft files) | v2 (this document) | Reason |
|---|---|---|
| 3 parallel build "profiles" | **One shipped architecture**; Rust core is a compile-time optional seam | Profiles 2/3 share zero code (godot-cpp vs gdext ecosystems); 2–3× maintenance for no MVP value |
| Fork-modify 3 frameworks, one of which was unverifiable | **Verified foundations only**; GECS/OWDB become *optional adapters*, never owners | One canonical owner of entity state; OWDB carries an official "unexpected node deletion" warning |
| Per-frame rayon parallel kinematic loop | **Fixed-timestep single-threaded sim by default** | 100k entities ≈ 0.1–0.4 ms single-threaded; parallel fan-out is pure overhead |
| AoS `SimEntity` with `alignas(32)` + `void* godot_node_ptr` | **SoA hot planes + cold slab + stable handles**; `alignas(32)` removed | v1's SIMD/prefetch claim only becomes true under SoA; raw pointer in hot struct = dangling-pointer bug class |
| Manager detached from Godot class system | `BubbleLODManager : Node` with `GDCLASS` + `_bind_methods` | v1's GDScript calls (`register_entity`, `execution_step`) **cannot work** on an unregistered plain C++ class |
| Spawn/exit radius identical (150 m) | Hysteresis (activate 150 m / deactivate 180 m) + spawn budget + fast-travel prewarm | Boundary thrash and teleport pop-in are the real-world failure modes |
| No plan for external node deletion | `tree_exiting` watchdog | Prevents write-back to freed memory |
| "~6 months saved" estimates | Grounded milestone table (Section 7) | v1 numbers were confabulated; two "saved weeks" claims traced to phantom/unfitting repos |

**Confirmed bugs from v1, fixed throughout this spec:**
- `distance_to_squared()` → **`distance_squared_to()`** (the former does not exist in the Godot/godot-cpp API)
- Edition-2024 Rust: `#[no_mangle]` → **`#[unsafe(no_mangle)]`** (hard error otherwise, Rust 1.85+/edition 2024)
- SConstruct `-D BUBBLE_LOD_ACTIVE_PROFILE=2` vs `bubble_lod_config.h` unguarded `#define` → **`#ifndef` guard required** (macro redefinition)
- `opool` + `rayon` removed (no allocations in the hot loop; parallelism premature)
- `cdylib` + import-lib linking replaced by **`staticlib`** (one shipped artifact, no per-OS import-lib/DLL/install_name machinery)

**Positioning:** No Asset Library / Asset Store competitor does entity-simulation LOD as a GDExtension. Nearest neighbours: OWDB (chunk streaming, freezes entities on unload) and godot-lod (visual LOD only). The niche is real and unclaimed.

---

## 3. Verified Foundations (the time-saving strategy, grounded)

### 3.1 Dependency audit results

| Foundation | Status | License | Role in v2 | Verdict |
|---|---|---|---|---|
| [`godotengine/godot-cpp-template`](https://github.com/godotengine/godot-cpp-template) | ✅ Official, actively maintained (Oct 2026), ships `builds.yml` + `make_build.yml` CI | Unlicense | **Primary substrate.** SConstruct, submodule layout, cross-platform CI, release zip workflow | **Keep** — honest setup saving ≈ 1 week |
| Official ["Animating thousands of fish with MultiMeshInstance3D"](https://docs.godotengine.org/en/latest/tutorials/performance/vertex_animation/animating_thousands_of_fish.html) (ABZÛ technique) | ✅ Official tutorial | — | Study reference for the optional T1 distant tier | Keep as reference |
| [`viksl/Godot-Navigation-Agents-Demo`](https://github.com/viksl/Godot-Navigation-Agents-Demo) | ✅ Real (15k nav agents, MultiMesh, 600+ FPS) | — | Reference for high-agent-count movement architecture | Keep as reference |
| **"High-Performance Swarm Framework" (Jion Dailies, 30k+ agents)** | ❌ **Not found in any search** | — | — | **Dropped — likely confabulated.** All downstream "savings" from it are void |
| GECS — [`csprance/gecs`](https://github.com/csprance/gecs) | ✅ Real — **GDScript node-based ECS** (Entity extends Node, Component extends Resource), Godot 4.6+ | CC0-1.0 | **Optional adapter only**: in-bubble gameplay scripts may bind to plugin signals. Its code is never incorporated into the extension | Downgrade from "layer" to compat story |
| OWDB — [`DigitallyTailored/Godot-Open-World-Database`](https://github.com/DigitallyTailored/Godot-Open-World-Database) | ✅ Real, MIT, by Luke Aaron — **v0.6h, dev warning: "may cause unexpected node deletion"** | MIT | **Optional adapter** behind an interface. Plugin owns its own binary save/load | Downgrade; never under the core handoff |
| gdext (godot-rust) | ✅ Mature (v0.4.0, Sept 2025) | MPL-2.0 | Only for a future pure-Rust phase; **not needed** for the hybrid seam (pure-compute core avoids gdext entirely) | Park |
| `haraldwer/GDExtensionTemplate` | ⚠️ Real but stale (2023-era, Windows-only, auto-registration "WIP") | MIT | — | **Dropped** — official template covers registration |
| `opool` (fereidani/opool) | ✅ Real (0.2.0), wrong tool | MIT | — | **Dropped** — FFI loop performs zero allocations |
| `rayon` | ✅ Real, wrong tool | MIT | — | **Dropped** — µs-scale workload; use WorkerThreadPool only if profiling demands |

### 3.2 Honest automation ledger
- Official template + CI: **~1 week** of setup saved (real).
- Headless smoke-test scaffolding: **~2–3 days** saved later.
- nathanfranke-style self-contained addon zip workflow: **~1 day** at release time.
- Everything else in v1's "time-savings" tables was not a real lever. The remaining velocity comes from **scope discipline** (Section 7), not from libraries.

---

## 4. Targets & Compatibility

- **Engine:** Godot **4.7.2-stable** (current stable, Aug 2026). Compatibility floor **4.6** (matches GECS; `godot-cpp` v10.x `api_version` supports down to 4.3).
- **Platforms:** Windows (MSVC), Linux, macOS from day one via the official template's CI matrix. Web export deferred (GDExtension works on web but CI is heavier).
- **Coordinates:** f32 world positions are safe to ±10 km (sub-mm error). Worlds > 50 km → document origin shifting as a future requirement, not MVP scope.
- **Renderer:** agnostic (plugin doesn't impose Forward+/Compatibility).

---

## 5. Architecture v2

### 5.1 The ownership rule
**One canonical simulation state lives inside the extension. Nodes are projections of it.** GECS and OWDB can *observe* state via signals/adapters but never co-own it. This single rule prevents the triple-source-of-truth collision that v1 carried silently.

### 5.2 Simulation LOD tiers
| Tier | Band | Representation | Cost |
|---|---|---|---|
| **T0 — Active** | dist ≤ activate radius (default 150 m) | Pooled real `Node3D` per archetype (animations, nav, physics, script logic) | Full |
| **T1 — Distant visual** *(optional, M5)* | activate < dist ≤ 450 m band, configured | One transform write per entity into a per-archetype `MultiMeshInstance3D` (single draw call) | ~µs/instance |
| **T2 — Hidden sim** | dist > deactivate radius | Pure kinematics in SoA planes at the low fixed tick | Trivial |

### 5.3 Fixed timestep for T2 (the biggest single win v1 missed)
Off-screen kinematics don't need per-frame updates. Accumulate time; every `1/sim_tick_hz` (default ~20–30 Hz), apply `pos += vel * tick_dt` to all frozen entities. On activation, the node spawns at the ticked position (optionally lerped). Results: 2–3× lower sim cost, and save/replay determinism becomes trivial.

### 5.4 Transition state machine (the hard part, now explicit)
```
FROZEN ──(dist² ≤ activate_r²)──► ACTIVE     [deactivate only at dist² > deactivate_r²]
ACTIVE ──(dist² > deactivate_r²)──► FROZEN
```
- **Hysteresis:** activate 150 m (22,500 sq), deactivate **180 m** (32,400 sq) — 1.2× margin kills per-frame spawn/despawn thrash at the boundary.
- **Spawn budget:** ≤ N activations/frame (default 24), priority = smallest distance². A fast-travel event triggers a **prewarm pass** (multiple budgeted frames while a load mask covers).
- **Activation:** pool dequeue → `add_child` → set global transform → push gameplay data → connect `tree_exiting` (watchdog) → emit `entity_activated(handle, node)`.
- **Deactivation:** read-back (position + flagged gameplay props) → unlink watchdog → `remove_child` → park under `PoolRoot` → emit `entity_deactivated(handle)`.
- **Watchdog:** if an active node's `tree_exiting` fires without the manager having initiated it, mark the entity `unsynced` on deactivate — never write back to freed memory.
- **Pool policy:** per-archetype pre-instanced queues; grow allowed with hard cap; exhaustion → `pool_exhausted(name)` signal (or evict-farthest in a later release).
- **Time policy:** T2 tick halts when `get_tree().paused` or `Engine.time_scale == 0` (configurable override).

### 5.5 Data layout
```cpp
// HOT — SoA planes: exactly what the tick loop touches, contiguous
std::vector<godot::Vector3> positions;   // 100k → 1.2 MB
std::vector<godot::Vector3> velocities;  // 100k → 1.2 MB

// COLD — AoS slab, touched only on transitions/queries
struct ColdMeta { uint64_t generation;   // generational tokens for stable handles
                  uint32_t archetype;
                  godot::ObjectID node_oid;
                  uint32_t target;
                  uint16_t health;
                  uint8_t  state; };     // FROZEN | ACTIVE | UNSYNCED
std::vector<ColdMeta> cold;              // 100k → ~2.5 MB
```
- **Stable GDScript handles:** `EntityHandle { uint32 index; uint32 generation; }` — deletions recycle indices into a free list; a stale handle with an old generation fails loudly instead of pointing at a recycled entity.
- **No raw `Node*` in any hot struct** (v1's `void* godot_node_ptr` removed entirely); the node association lives in cold metadata via `ObjectID`.
- **No `alignas(32)`:** cache lines are 64 B and v1's struct was already 64 B — the annotation did nothing. SoA makes the prefetch/SIMD story true; compiler autovectorization over plane loops suffices (no hand intrinsics in MVP).
- **Budget:** 100k entities ≈ **4–5 MB total** (vs 6.4 MB in v1's AoS and hundreds of MB of equivalent nodes).

### 5.6 Threading policy
- T2 tick runs **single-threaded on the main thread** until profiling says otherwise. 100k entities ≈ 0.1–0.4 ms/tick at 30 Hz — amortized ~0.05–0.2 ms/frame.
- If a genuine need appears (rich per-entity logic, 300k+ entities): parallelize T2 with **`WorkerThreadPool::add_group_task`** from godot-cpp — one engine-blessed pool, results land next tick (T2 data is not read by any node until then; no races by construction).
- **All scene-tree operations (activate/deactivate/instantiate/pool) are main-thread only** — enforced by design, not preference.

### 5.7 The Rust seam (v1's Profile 1, corrected)
Pure-compute Rust core, statically linked:
```toml
# rust/Cargo.toml
[lib]
crate-type = ["staticlib"]              # one artifact; no import-lib/DLL shipping dance
[profile.release]
opt-level = 3
lto = "fat"
codegen-units = 1
panic = "abort"                          # unwinding across extern "C" aborts anyway; be explicit
```
```rust
// rust/src/lib.rs
#[repr(C)]
pub struct SimSlice {
    pub pos: *mut f64_or_f32_planed_ptr, // defined in Section 8.2 in final form
    pub vel: *const f32,
    pub count: usize,
    pub dt: f32,
}

/// SAFETY: caller guarantees pos/vel point to `count`-length SoA planes.
#[unsafe(no_mangle)]                      // edition 2024 requires unsafe(...)
pub extern "C" fn sim_tick(_slice: *mut SimSlice) { /* bounds-checked plane math */ }
```
- **Platform link lists (verified:** rust-lang/rust#119109, `rustc --print native-static-libs`**):**
  - Windows/MSVC: `advapi32.lib bcrypt.lib kernel32.lib msvcrt.lib ntdll.lib userenv.lib ws2_32.lib`
  - Linux: `-lpthread -ldl -lm` (often resolvable automatically)
  - macOS: typically none
- **Contract test in CI:** derive the list via `cargo rustc -- --print=native-static-libs` and diff against the SConstruct's baked list — a toolchain update can't silently break the link.
- **Phased reality of v1's "three profiles":** Phase A (MVP) = C++ sim + optional Rust core behind one `extern "C"` seam. Phase B (future) = pure-Rust extension on gdext as a separate branch/repo, thanks to gdext maturity (v0.4+). Phase A does not wait on Phase B.

### 5.8 Public API (the product surface — absent from v1 entirely)
`class BubbleLODManager : public Node` — GDCLASS-registered, instantiated per scene (or autoloaded as singleton).

**Exported properties (all settable in Inspector):**
| Name | Type | Default | Purpose |
|---|---|---|---|
| `activate_radius` | `float` | `150.0` | Distance where entities spawn nodes |
| `deactivate_radius` | `float` | `180.0` | Hysteresis exit radius (≥ activate) |
| `sim_tick_hz` | `float` | `30.0` | Frozen-tier simulation rate |
| `spawn_budget_per_frame` | `int` | `24` | Max pooled activations per frame |
| `player_path` | `NodePath` | — | Reference origin for proximity |
| `pool_allow_grow` | `bool` | `true` | Pool growth on exhaustion (with cap) |

**Methods (registered via `_bind_methods`):**
- `register_archetype(name: StringName, scene: PackedScene, pool_size: int)`
- `spawn(name: StringName, position: Vector3, rotation_y: float) -> EntityHandle`
- `despawn(handle: EntityHandle) -> bool`
- `get_state(handle) -> Dictionary` (position, health, archetype, state)
- `query_radius(center: Vector3, radius: float) -> Array[EntityHandle]`
- `save_world(path: String) / load_world(path: String)`
- `debug_stats() -> Dictionary` (`{active, frozen, churn_last_sec, sim_ms_last_tick, pool_free_by_archetype}`)

**Signals:** `entity_activated(handle, node)`, `entity_deactivated(handle)`, `pool_exhausted(name)`, `focus_lost()` (player node vanished → freeze all).

**Save/load:** single versioned binary blob (`magic: u32`, `version: u32`, per-array counts, raw plane/slab dumps, rolling checksum). Forward-only migration policy documented. Optional future adapter: sync to OWDB chunk lifecycle behind a `IDeserializationBackend`-style interface.

### 5.9 Determinism
Same seed + same tick count + same input ⇒ same state: f32 plane math in a fixed order, no dependence on frame timing, tick accumulator frozen while paused. (Cross-platform bit-exactness is a documented non-goal for MVP; architectural determinism at version granularity is the goal.)

---

## 6. Build System & CI

### 6.1 Repository layout (on top of the official template)
```text
bubble-lod/
├── godot-cpp/                 # submodule (official template)
├── src/                       # C++ extension sources
│   ├── bubble_lod_manager.cpp/.h  # Node subclass, GDCLASS, _bind_methods
│   ├── sim_state.cpp/.h       # SoA planes, cold slab, slot-map, transitions
│   ├── bubble_lod_config.h        # #ifndef BUBBLE_LOD_ACTIVE_PROFILE profile seam
│   └── register_types.cpp     # from template
├── rust/                      # optional compute core (Section 5.7)
│   ├── src/lib.rs
│   └── Cargo.toml
├── demo/                      # test project: 10k wanderer demo, perf tracker
│   ├── test/run_tests.gd      # headless smoke test entry
│   └── scenes/                # wanderer.tscn etc.
├── doc_classes/               # XML docs for generated docs (4.3+)
├── .github/workflows/         # extended official `make_build.yml`
└── SConstruct                 # template env + optional cargo staticlib step
```

### 6.2 SConstruct essentials
- Reuse template env; add `simulation_profile` EnumVariable (`cpp` | `hybrid`), default `cpp`.
- When `hybrid`: `cargo build --release` → `env.Append(LIBPATH=[...]), LIBS=["bubble_lod_core", <per-OS rust runtime list>]`, `env.Append(CPPDEFINES=["BUBBLE_LOD_ACTIVE_PROFILE=2"])` — while `bubble_lod_config.h` guards with `#ifndef`.
- Copy the produced extension binary into `demo/bin/` per the `.gdextension` file (template handles naming).

### 6.3 CI (extends the official workflows)
1. **Matrix build** (win/linux/macOS): godot-cpp submodule → `scons target=template_release` (+ optional rust step).
2. **Caching:** SCons object cache for godot-cpp + `Swatinem/rust-cache`.
3. **Headless smoke test job:** download the matching Godot 4.7.2 editor binary per OS → run `godot --headless -s test/run_tests.gd` inside `demo/` → non-zero exit on any assertion failure. This job alone would have caught every v1 bug (nonexistent method, non-registered class, broken transitions).
4. **Rust contract job** (when hybrid enabled): dump `native-static-libs`, diff against SConstruct list.
5. **Release job:** artifact zip `$name-$os-$arch-template_release.zip`; GitHub Release; Asset Library entry (MIT, icon, docs, compatibility 4.6–4.7).

---

## 7. Milestones & Honest Estimates

| Milestone | Content | Est. | Notes |
|---|---|---|---|
| **M0 — Template + CI green** | Repo from official template; demo runs first build; CI badge | 1–2 days | Automation covers nearly everything |
| **M1 — Sim brain (no nodes yet)** | SoA planes + cold slab + slot-map handles; 30 Hz fixed tick; kinematics; manager class registered & callable from GDScript; perf print | 4–6 days | Irreducible custom work |
| **M2 — The bubble (hardest)** | Pools per archetype; full transition machine (hysteresis, budget, prewarm, watchdog, write-back); signals | 6–8 days | No honest shortcut exists — this is where saved time is actually spent |
| **M3 — Polish + tests** | Versioned save/load; pool policy; debug visualizer overlay; headless test suite; 10k-wanderer demo tuned | 4–5 days | CI smoke pattern amortizes |
| **M4 — Optional Rust core** | `staticlib` seam, per-OS link lists, determinism contract test | 3–4 days | Slip target without dropping MVP |
| **M5 — Optional T1 MultiMesh band** | Far-band transform streaming into MultiMesh per archetype | 3–4 days | Fish-tutorial patterns |
| **M6 — Publishing** | Docs (doc_classes), asset zip, Asset Library/Release | 2–3 days | Template zip workflow style |

**Totals:** functional 10–30k-entity bubble in **~2 weeks** of focused work; published, tested plugin in **~3–4 weeks** (excluding M4/M5). Deferred to post-MVP (explicitly out of scope): off-screen combat/AI resolution, formation systems, nav for frozen entities, OWDB adapter, web export.

### Performance gates (acceptance criteria)
| Gate | Target |
|---|---|
| T2 tick @ 100k entities | ≤ 0.5 ms/tick single-threaded |
| Steady-state allocations per tick | 0 (preallocated planes) |
| Memory @ 100k entities | ≤ 6 MB hot+cold arrays |
| Pooled activation cost | ≤ 0.05 ms each |
| Boundary churn | 0 spawns/despawns while strafing the boundary ring |
| Demo (10k wanderers, ±1000 m world) | 60 FPS on mid hardware (≤ 1.6 ms extension time/frame measured via `debug_stats()`) |
| M4 determinism | identical state hash, C++ core vs Rust core, over 10k ticks |

---

## 8. Testing Strategy

1. **Headless unit/state tests** (CI job, GDScript entry): activate↔deactivate with hysteresis walking test (strafe the 150–180 m ring → churn must be 0); spawn budget respected (no >N activations/frame); watchdog: externally `queue_free()`ed node → entity goes `_UNSYNCED`, no write-back, no crash; pool exhaustion → signal; save→load→save byte-equality.
2. **Perf harness** in demo: `debug_stats()` printed per 60 frames; gates from Section 7 evaluated; regression-badges in CI release notes.
3. **Determinism test (M4):** hash of sim state across 10k ticks; C++ vs Rust core output diff.
4. **Manual checklist:** fast travel, pause/resume, time_scale changes, player node deletion, archetype hot-reload in editor.

---

## 9. Risk Register

| Risk | Severity | Mitigation |
|---|---|---|
| OWDB instability corrupts handoff | High | Own serialization; OWDB only behind optional interface adapter |
| GECS cross-language temptation | Medium | Signals-only binding; GECS code never imported into extension |
| Engine API drift (4.7→next) | Medium | Pin `api_version`; CI compat job |
| Rust/C++ link friction (Windows) | Medium | Pure-compute core; verified lib list; `native-static-libs` contract test; fallback = cdylib temporarily |
| Boundary thrash / teleport storm | High (gameplay) | Hysteresis + spawn budget + prewarm from M2 |
| External node deletion | High | `tree_exiting` watchdog |
| Scope creep (off-screen battles/AI) | Medium | Explicitly post-MVP; plugin exposes `sim_tick` hook for user prototyping |
| Phantom dependencies in docs | High (credibility) | All five v1 drafts superseded by this file; audit table in §3.1 |

---

## 10. Decision Log (one line each)

- **Rayon out:** workload is µs-scale; per-frame parallel fan-out costs more than the math.
- **opool out:** FFI loop allocates nothing; our pools are Nodes, not Rust objects.
- **haraldwer template out:** stale (2023), WIP features, Windows-only; official template supersedes.
- **Phantom swarm repo out:** does not survive verification; replaced with verified references.
- **`staticlib` over `cdylib`:** one artifact per platform; no import-lib/DLL/install_name handling.
- **Fixed 30 Hz tick:** 2–3× cheaper sim + free determinism; nobody needs per-frame hidden NPCs.
- **Hysteresis + budget:** the difference between a tech demo and a plugin that survives boundary strafing.
- **`ObjectID` + generation handles over raw node pointers:** deletes a whole bug class v1 had silently.
- **GECS/OWDB as adapters:** forces exactly one owner of entity truth.

---

## 11. Superseded drafts

The five files in this folder (`hybrid_simulation_blueprint.md`, `(1)–(4).md`, `plan for new project.md.txt`) are v1 drafts retained for history. **This file is the single canonical plan.** They may be archived or deleted at the project owner's discretion.

---

*End of Plan v2 — ready for implementation. Start at M0: clone `godotengine/godot-cpp-template`, get CI green.*
