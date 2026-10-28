# Static verification — hybrid_sim

Date: 2026-10-29
Scope: static audit of `src/` against godot-cpp 4.3 bindings (target runtime Godot 4.7.2).
No C++ compiler, Godot binary, cargo, SCons, or CMake was available; this is not a build result.

## Verdict

- Confirmed compile blockers: **0**
- Include mismatches: **0** (22 distinct `godot_cpp/...` paths)
- API mismatches: **0**
- Not verified: compilation, linking, Godot 4.7 runtime, GDScript suite, Rust hybrid profile, ABI.

## How the API was checked

godot-cpp's generated headers were produced from the checked-in 4.3 API description:

```shell
python -c "import sys; sys.path.insert(0, 'godot-cpp'); from binding_generator import generate_bindings; generate_bindings(api_filepath='godot-cpp/gdextension/extension_api-4-3.json', interface_filepath='godot-cpp/gdextension/gdextension_interface.json', use_template_get_node=True, bits='64', precision='single', output_dir='godot-cpp', hooks_path='')"
```

1903 generated files (935 class headers). Every symbol used by `src/` was checked against the generated headers, including `PackedScene::instantiate`, `Node3D` transforms/top-level, `Node::reparent`, `ObjectDB::get_instance`, `Callable::bind`, `callable_mp`, `ClassDB::bind_method`, `ADD_PROPERTY`/`ADD_SIGNAL`, `MethodInfo`/`PropertyInfo`, `PROPERTY_HINT_NODE_TYPE`, `memnew`/`memdelete`, `ERR_PRINT`, `ERR_UNAVAILABLE`, `Basis::rotated`, and the `_ready`/`_physics_process`/`_notification` virtual rules.

Two details confirmed explicitly:

- `Wrapped::_notification(int)` is non-virtual, so `HybridSimulationManager::_notification` correctly omits `override`.
- `Error` is a valid bound return type (`VARIANT_ENUM_CAST(Error)` is pulled in by the binder).

## Findings and disposition

### 1. Dangling raw node pointers in the archetype pool — FIXED

`ArchetypeRuntime::pool` held `Node3D *`. A parked node freed externally (for example a script deleting `PoolRoot` children) left a dangling pointer that `acquire_node()` would later dereference.

Fix: the pool now stores `ObjectID`. `acquire_node()` resolves each ID through `ObjectDB::get_instance()`, discards stale entries, and skips nodes queued for deletion. `release_node()` and `register_archetype()` push IDs.

### 2. Watchdog callback exposed to GDScript — FIXED

`_on_node_tree_exiting` was registered with `ClassDB::bind_method`, making a private callback callable from scripts. `callable_mp` captures the member pointer directly and does not need the registration.

Fix: removed the `bind_method` call; the method is now private to C++.

### 3. Index-only watchdog connection could corrupt recycled slots — FIXED

The `tree_exiting` Callable was bound only to the slot index. A stale or late connection could mark a new entity in a recycled slot as `UNSYNCED`. The watchdog maps were also not cleared in every defensive path.

Fix: the Callable now binds `(index, generation)`, validates the generation before acting, and uses `CONNECT_ONE_SHOT`. `pull_active_positions()` and `despawn()` clear `watchdog_by_index_` on their null-node paths.

Known constraint (documented): gameplay must not reparent active nodes. Leaving the tree is treated as external deletion; the old node survives under its new parent while the slot becomes `UNSYNCED`.

### 4. Reentrant `run_tick()` from synchronous signals — FIXED

A handler connected to `entity_activated` / `entity_deactivated` / `pool_exhausted` could call `debug_force_tick()`, recursively clearing the scratch vectors the outer tick was iterating.

Fix: `ticking_` guard at the top of `run_tick()`; the activation loop also re-checks each candidate's state, because a synchronous handler may despawn a slot after the candidate list was built.

### 5. Activation replaced the whole basis — FIXED (delta yaw)

The old code built a fresh yaw × scale basis, discarding pitch/roll and sampling the node's current scale.

Fix: the slot's yaw is applied as a delta on the node's current basis (`Basis::rotated(Vector3::UP, delta)`), preserving pitch/roll and scale. `docs/architecture.md` was updated. Note that pooled nodes are not reset to their archetype-authored basis; gameplay-driven pitch/roll/scale changes persist on the node.

## Additional observations (not blockers)

- `SimState` uses `float` planes even in a `precision=double` build; positions narrow to float. Documented in `docs/architecture.md`.
- `debug_force_tick()` bypasses `pull_active_positions()` and does not clamp `delta`; documented in `docs/api.md`.
- No `-Werror`/`/WX` flags, so warnings are not fatal.
- `godot-cpp/gen` is regenerated locally and is not committed.
