# Master Architecture Specification: Three-Tier Hybrid Simulation Framework

## 1. Executive Summary & Core Concept

### Simple Language
Imagine a game like Mount & Blade or Skyrim, but on a massive scale. If you try to run 10,000 active characters at the same time using Godot's default system, the game will lag and crash. 

This plugin fixes that problem using **Intelligent State Degradation**. It creates a hidden boundary (a "bubble") around the player:
* **Inside the Bubble (On-Screen):** Characters are fully realized 3D objects that walk, animate, and fight.
* **Outside the Bubble (Off-Screen):** The characters' 3D bodies are completely deleted from the game world to save memory. Instead, they are turned into pure numeric text data. The computer moves them across the world map using incredibly fast, simple math formulas (Position + Velocity = New Position). If the player gets close to them again, the system instantly transforms the text data back into a 3D character.

### Technical Language
This framework implements an optimized high-density entity manager for **Godot 4** via GDExtension. It leverages an **Entity Component System (ECS)** architecture to separate raw gameplay data from Godot’s heavy Node object tree hierarchy, mitigating main-thread SceneTree iteration overhead. 

The system relies on a **Proximity Bubble Algorithm**. Entities within the activation radius are dynamically instanced into the SceneTree using an object pool wrapper. Entities outside the radius have their Node3D representations freed, falling back to a thread-safe, linear algebraic kinematic simulation loop executed natively via GDExtension.

---

## 2. Unified Multi-Language Directory Tree Layout
Save this workspace mapping as a reference layout to prevent pathing and cross-compilation errors:

```text
godot-hybrid-sim-plugin/
├── .github/
│   └── workflows/
│       └── build.yml               # Automated multi-platform cloud releases
├── scons/                          # Build system configurations
├── cargo/                          # Rust processing core sub-workspace
│   ├── src/
│   │   └── lib.rs                  # Hyper-optimized parallel simulation loops
│   └── Cargo.toml                  # Lock-free dependencies & compiler profiles
├── src/                            # C++ engine binding frontend workspace
│   ├── hybrid_config.h             # 32-byte cache-aligned entity definitions
│   ├── hybrid_simulation_manager.cpp # Main loop proximity bubble system
│   └── register_types.cpp          # Automated macro-driven engine registration
├── demo/                           # Testing sandbox Godot project files
│   ├── bin/                        # Output folder where unified .dll/.so is placed
│   │   └── hybrid_sim.gdextension  # Engine configuration bridge file
│   ├── project.godot
│   └── Soldier.tscn                # Pre-instantiated target object pool asset
└── SConstruct                      # Master build system configuration script
```

---

## 3. Open-Source Foundations & Modification Strategy

### 1. High-Performance Swarm Framework
* **What to Keep:** Keep their GDExtension boilerplate, their multi-threaded data array looping structure, and their connection layout for Godot's WorkerThreadPool.
* **What to Cut/Change:** Strip out the screen-space visual flocking behaviors to isolate raw background position increments (position += velocity * delta).

### 2. GECS (Godot Entity Component System)
* **What to Keep:** Keep the framework's strict layout for separating data properties (components) from operational calculations (systems).
* **What to Cut/Change:** Overwrite uniform looping architectures by injecting your custom, distance-based ProximitySystem to partition active vs. passive arrays.

### 3. OWDB (Open World Database)
* **What to Keep:** Keep the node recycling/pooling logic wrapper and the automatic serialization function that translates a live 3D Node’s current attributes back into raw variables.
* **What to Cut/Change:** Overwrite the default chunk sleep/freeze behaviors to pass entity positions continuously back down to the C++/Rust arrays.

---

## 4. The Three Architectural Profiles

### Profile 1: Multi-Language Hybrid (DEFAULT Mode)
* **Technical Language:** C++ serves as the engine-facing GDExtension layer, allocating contiguous, SIMD-aligned structures to guarantee high CPU cache locality. It directly calls the RenderingServer and handles object lifecycle allocation. Rust acts as the computational worker core, safely processing the multi-threaded simulation slices using standard Foreign Function Interface (extern "C") bindings. Rust leverages its strict compile-time Send and Sync invariants to eliminate multi-threaded data races across Godot’s native WorkerThreadPool.

### Profile 2: Monolithic C++ Override (Option 2)
* **Technical Language:** Triggered via conditional compilation (#define ACTIVE_PROFILE CONFIG_PROFILE_CPP). The entire data storage layer and multi-threaded simulation pipeline execute natively within the godot-cpp workspace. Thread synchronization across the worker pools falls entirely under manual developer orchestration (using std::atomic operations and mutex synchronization locks).

### Profile 3: Monolithic Rust Override (Option 3)
* **Technical Language:** Triggered via conditional compilation (#define ACTIVE_PROFILE CONFIG_PROFILE_RUST). The framework hooks entirely into the godot-rust (gdext) library ecosystem. Engine object interactions are safely abstracted via Gd<T> smart pointer tracks, and array manipulation relies on internal memory arena/slot-map allocators to preserve safety invariants.

---

## 5. Ultimate Automation & Time-Savings Strategy

* **Multi-Platform Build Systems:** Clone the [Official Godot C++ Template](https://github.com/godotengine/godot-cpp-template) with cloud GitHub Actions workflows to save **3–4 weeks**.
* **Engine API Registrations:** Integrate macro parsing injection arrays from [haraldwer/GDExtensionTemplate](https://github.com/haraldwer/GDExtensionTemplate) to save **2 weeks** using `REG_CLASS()` macros.
* **Thread-Safe Memory Management:** Direct library dependency integration of lock-free [Opool vectors](https://github.com/fereidani/opool) to save **2 weeks** by eliminating thread blocking.

---

## 6. Concrete Architecture Source Files

### File 1: `src/hybrid_config.h` (C++ FFI Header Interface)
```cpp
#pragma once
#include <godot_cpp/core/defs.hpp>
#include <godot_cpp/variant/vector3.hpp>
#include <cstdint>
#include <cstddef>

#define CONFIG_PROFILE_HYBRID 0
#define CONFIG_PROFILE_CPP    1
#define CONFIG_PROFILE_RUST   2

#define ACTIVE_PROFILE CONFIG_PROFILE_HYBRID

namespace godot {
struct alignas(32) SimEntity {
    uint64_t entity_id;
    Vector3 position;
    Vector3 velocity;
    uint8_t current_state; // 0 = Text Math, 1 = Live Node
    void* godot_node_ptr;  // Raw pointer tracking asset allocations
    uint16_t health;
    uint32_t current_target_id;
};
}

extern "C" {
    void rust_process_simulation_step(godot::SimEntity* data_array, size_t entity_count, float delta_time);
}
```

### File 2: `cargo/src/lib.rs` (Hyper-Optimized Rust Core Logic)
```rust
use std::os::raw::c_void;
use rayon::prelude::*;

#[repr(C, align(32))]
pub struct SimEntity {
    pub entity_id: u64,
    pub position_x: f32,
    pub position_y: f32,
    pub position_z: f32,
    pub velocity_x: f32,
    pub velocity_y: f32,
    pub velocity_z: f32,
    pub current_state: u8,
    pub godot_node_ptr: *mut c_void,
    pub health: u16,
    pub current_target_id: u32,
}

unsafe impl Send for SimEntity {}
unsafe impl Sync for SimEntity {}

#[no_mangle]
pub extern "C" fn rust_process_simulation_step(
    data_array: *mut SimEntity,
    entity_count: usize,
    delta_time: f32,
) {
    if data_array.is_null() || entity_count == 0 { return; }
    let entities = unsafe { std::slice::from_raw_parts_mut(data_array, entity_count) };
    
    entities.par_iter_mut().for_each(|entity| {
        if entity.current_state == 0 {
            entity.position_x += entity.velocity_x * delta_time;
            entity.position_y += entity.velocity_y * delta_time;
            entity.position_z += entity.velocity_z * delta_time;
        }
    });
}
```

### File 3: `cargo/Cargo.toml` (Rust Dependency Manifest Configuration)
```toml
[package]
name = "hybrid_simulation_core"
version = "0.1.0"
edition = "2024"

[lib]
crate-type = ["cdylib"]

[dependencies]
opool = "0.1.0"
rayon = "1.10.0"

[profile.release]
opt-level = 3
lto = true
codegen-units = 1
```

### File 4: `src/hybrid_simulation_manager.cpp` (C++ Proximity Bubble Calculation Engine)
```cpp
#include "hybrid_config.h"
#include <godot_cpp/classes/node3d.hpp>
#include <vector>

namespace godot {
class HybridSimulationManager {
    std::vector<SimEntity> global_entities;
    Vector3 player_position;
    float active_radius_squared = 22500.0f; // 150m squared, avoids slow sqrt ops

public:
    void evaluate_proximity_states() {
        for (auto& entity : global_entities) {
            float dist_sq = entity.position.distance_to_squared(player_position);
            
            if (dist_sq <= active_radius_squared) {
                if (entity.current_state == 0) {
                    entity.current_state = 1;
                    // Trigger OWDB Node allocation pooling logic here
                } else if (entity.godot_node_ptr != nullptr) {
                    entity.position = ((Node3D*)entity.godot_node_ptr)->get_global_position();
                }
            } else {
                if (entity.current_state == 1) {
                    entity.current_state = 0;
                    if (entity.godot_node_ptr != nullptr) {
                        entity.position = ((Node3D*)entity.godot_node_ptr)->get_global_position();
                        // Trigger OWDB serialization & node recycling mechanics here
                        entity.godot_node_ptr = nullptr;
                    }
                }
            }
        }
    }

    void execution_step(float delta) {
        evaluate_proximity_states();
        #if ACTIVE_PROFILE == CONFIG_PROFILE_HYBRID
            rust_process_simulation_step(global_entities.data(), global_entities.size(), delta);
        #endif
    }
};
}
```

### File 5: `SConstruct` (Polyglot Automation Build Script)
```python
import subprocess
from SCons.Script import *

Import("env")

opts = Variables()
opts.Add(EnumVariable("simulation_profile", "Execution Profile", "hybrid", allowed_values=("hybrid", "cpp")))
opts.Update(env)

if env["simulation_profile"] == "hybrid":
    print("[Polyglot Core Engine Initiated]: Compiling Rust math bridge dependencies...")
    subprocess.run(["cargo", "build", "--release", "--manifest-path=./cargo/Cargo.toml"], check=True)
    env.Append(LIBPATH=["./cargo/target/release/"])
    env.Append(LIBS=["hybrid_simulation_core"])
    env.Append(CPPDEFINES=["ACTIVE_PROFILE=0"])
```

---

## 7. Future Next Steps & Continuous Verification Infrastructure

### File 6: `.github/workflows/build.yml` (Cloud Multi-Platform Compilation Pipeline)
```yaml
name: GDExtension Continuous Compilation Pipeline
on: [push, pull_request]

jobs:
  build:
    runs-on: ${{ matrix.os }}
    strategy:
      matrix:
        os: [ubuntu-latest, windows-latest, macos-latest]
    steps:
      - uses: actions/checkout@v4
      - name: Set up Python for SCons
        uses: actions/setup-python@v5
        with:
          python-version: '3.x'
      - name: Install SCons
        run: pip install scons
      - name: Install Stable Rust Toolchain
        uses: dtolnay/rust-toolchain@stable
      - name: Compile Unified Multi-Language Shared Libraries
        run: scons simulation_profile=hybrid target=template_release
```

### File 7: `demo/performance_tracker.gd` (Godot Telemetry Testing Framework)
```gdscript
extends Node

@export var total_entities: int = 10000
var sim_manager # Injected GDExtension Instance Handle

func _ready() -> void:
    # Initialize the GDExtension entity collection
    for i in range(total_entities):
        sim_manager.register_entity(i, Vector3(randf_range(-1000, 1000), 0, randf_range(-1000, 1000)))

func _process(delta: float) -> void:
    var start_time = Time.get_ticks_usec()
    
    # Process proximity checks and parallel off-screen kinematic loops
    sim_manager.execution_step(delta)
    
    var execution_time = Time.get_ticks_usec() - start_time
    Engine.set_meta("hybrid_sim_time_usec", execution_time)
    
    # Telemetry logging to verify processing bounds remain below 16.6ms frame budgets
    if Engine.get_frames_drawn() % 60 == 0:
        print("Performance Metric: 10k entities processed in ", execution_time / 1000.0, " ms")
```
