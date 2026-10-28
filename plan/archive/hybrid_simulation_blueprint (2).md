# Master Architecture Specification: Three-Tier Hybrid Simulation Framework

## 1. Executive Summary & Core Concept

### Simple Language
Imagine a game like *Mount & Blade* or *Skyrim*, but on a massive scale. If you try to run 10,000 active characters at the same time using Godot's default system, the game will lag and crash. 

This plugin fixes that problem using **Intelligent State Degradation**. It creates a hidden boundary (a "bubble") around the player:
* **Inside the Bubble (On-Screen):** Characters are fully realized 3D objects that walk, animate, and fight.
* **Outside the Bubble (Off-Screen):** The characters' 3D bodies are completely deleted from the game world to save memory. Instead, they are turned into pure numeric text data. The computer moves them across the world map using incredibly fast, simple math formulas (`Position + Velocity = New Position`). If the player gets close to them again, the system instantly transforms the text data back into a 3D character.

### Technical Language
This framework implements an optimized high-density entity manager for **Godot 4** via GDExtension. It leverages an **Entity Component System (ECS)** architecture to separate raw gameplay data from Godot’s heavy `Node` object tree hierarchy, mitigating main-thread `SceneTree` iteration overhead. 

The system relies on a **Proximity Bubble Algorithm**. Entities within the activation radius are dynamically instanced into the `SceneTree` using an object pool wrapper. Entities outside the radius have their `Node3D` representations freed, falling back to a thread-safe, linear algebraic kinematic simulation loop executed natively via GDExtension.

---

## 2. The Three Architectural Profiles

You can build this plugin in three different configurations depending on your project needs. **Profile 1 runs out-of-the-box by default.**

### Profile 1: Multi-Language Hybrid (DEFAULT Mode)
* **Simple Language:** C++ and Rust work together as a tag-team. C++ acts as the engine driver, managing the graphics, the 3D character models, and talking directly to Godot. Rust acts as the brains, safely running the heavy background math and character logic across all your computer's CPU cores without causing system crashes.
* **Technical Language:** C++ serves as the engine-facing GDExtension layer, allocating contiguous, SIMD-aligned structures to guarantee high CPU cache locality. It directly calls the `RenderingServer` and handles object lifecycle allocation. Rust acts as the computational worker core, safely processing the multi-threaded simulation slices using standard Foreign Function Interface (`extern "C"`) bindings. Rust leverages its strict compile-time `Send` and `Sync` invariants to eliminate multi-threaded data races across Godot’s native `WorkerThreadPool`.

### Profile 2: Monolithic C++ Override (Option 2)
* **Simple Language:** The entire plugin is compiled strictly in C++. 
* **Technical Language:** Triggered via conditional compilation (`#define ACTIVE_PROFILE CONFIG_PROFILE_CPP`). The entire data storage layer and multi-threaded simulation pipeline execute natively within the `godot-cpp` workspace. Thread synchronization across the worker pools falls entirely under manual developer orchestration (using `std::atomic` operations and mutex synchronization locks).

### Profile 3: Monolithic Rust Override (Option 3)
* **Simple Language:** The entire plugin is compiled strictly in Rust.
* **Technical Language:** Triggered via conditional compilation (`#define ACTIVE_PROFILE CONFIG_PROFILE_RUST`). The framework hooks entirely into the `godot-rust` (`gdext`) library ecosystem. Engine object interactions are safely abstracted via `Gd<T>` smart pointer tracks, and array manipulation relies on internal memory arena/slot-map allocators to preserve safety invariants.

---

## 3. Data Layout & Memory Architecture

### Simple Language
Instead of creating a giant, heavy folder of data for every individual character, we line up all the characters' core variables (like ID, coordinates, health, and speed) side-by-side in a flat, tightly packed memory list. This makes it incredibly easy and lightning-fast for the computer's CPU to read and update them in sequence.

### Technical Language
To ensure data is laid out sequentially for aggressive hardware pre-fetching and potential SIMD vectorization, the data structure is explicitly aligned to 32-byte cache boundaries.

```cpp
// Explicitly packed layout for cache pre-fetching and data streaming
#if defined(__cplusplus)
struct alignas(32) SimEntity {
#else
#[repr(C, align(32))]
struct SimEntity {
#endif
    uint64_t entity_id;         // Unique identification handle
    Vector3 position;          // Global X, Y, Z coordinates
    Vector3 velocity;          // Directional movement vector
    uint8_t current_state;      // Status: 0 = Off-screen (Text Math), 1 = On-screen (Live Node)
    void* godot_node_ptr;       // Memory pointer to active Node3D instance (Null if state == 0)
    
    // Condensed gameplay state components
    uint16_t health;
    uint32_t current_target_id;
};
```
* **Storage Interface:** Contained within a flat `std::vector<SimEntity>` (C++) or a packed vector array (Rust) wrapped inside a global GDExtension Singleton manager class.

---

## 4. The Processing Pipeline (Dual-Path Logic)

### Simple Language
Every single frame, the system checks the distance between the player and every single hidden character. 
* If a character is far away, the system ignores all animations and physical walls, running only a basic math equation to update their position.
* If a character enters the player's view radius, the system instantly grabs a pre-built 3D model out of a storage box (Object Pool), moves it to the character's exact math coordinates, and shows it to the player.

### Technical Language
```
                [ Godot 4 Scene Tree / Main Thread ]
                                |
                 [ C++ GDExtension Entry Wrapper ]
                                |
         ____[ Allocates Contiguous SimEntity Data Array ]____

        |                                                     |
        v                                                     v
 [ C++ Rendering Loop ]                             [ Rust Logic Bridge ]
 - Checks Proximity Bubble                          - Maps C++ data via FFI
 - Talks to RenderingServer                         - Spawns multi-threaded loops
 - Recycles 3D Node Pools                           - Runs thread-safe Text Math
```

1. **The Parallel Proximity Vector Matrix:** Every frame, the array is partitioned across Godot’s multi-threaded `WorkerThreadPool`. The algorithm calculates distances using squared vectors (`distance_to_squared`) to avoid expensive square-root operations.
2. **Path A (Off-Screen Text Math Core):** If `distance > 150.0m`, `current_state` evaluates to `0`. The processing loop bypasses visual frustum culling, navigation servers, and physical collisions entirely. The processing thread executes basic kinematic integration: 
   \[\text{position} += \text{velocity} \times \text{delta\_time}\]
3. **Path B (The OWDB Handoff System):** If `distance <= 150.0m`, `current_state` switches to `1`. 
   * **Spawning Sequence:** The manager fetches a pre-allocated instance of the entity's scene resource (e.g., `Soldier.tscn`) from a recycled Object Pool. The raw `Vector3 position` coordinates are injected directly into the Node's global transform matrix, its pointer address is mapped to `godot_node_ptr`, and it is appended back onto the live `SceneTree`.
   * **Despawning Sequence:** When moving out-of-bounds, the manager reads the final updated entity parameters (health variations, positional shift data) directly from the node, writes them back to overwrite the raw memory struct, ejects the node from the `SceneTree`, cleanses its values, and recycles it back into the Object Pool. The pointer is reset to `nullptr`.

---

## 5. Architectural Compilation Switching Setup

The system uses conditional header controls to seamlessly alternate between its processing backends without breaking front-facing Godot scripts.

```cpp
// hybrid_config.h
#define CONFIG_PROFILE_HYBRID 0  // Default: C++ Memory Layout + Rust Thread-safe Math Core
#define CONFIG_PROFILE_CPP    1  // Monolithic C++ Override
#define CONFIG_PROFILE_RUST   2  // Monolithic Rust Override

// Explicit Compilation Target Definition
#define ACTIVE_PROFILE CONFIG_PROFILE_HYBRID

#if ACTIVE_PROFILE == CONFIG_PROFILE_HYBRID
    // Binds C++ memory arrays dynamically across the C-FFI pipeline to the Rust crate library
    extern "C" {
        void rust_process_simulation_step(SimEntity* data_array, size_t entity_count, float delta_time);
    }
#elif ACTIVE_PROFILE == CONFIG_PROFILE_CPP
    void cpp_process_simulation_step(SimEntity* data_array, size_t entity_count, float delta_time);
#endif
```

---

## 6. Open-Source Foundations & Modification Strategy

### High-Performance Swarm Integration
* **Core Retained:** GDExtension boilerplate, multi-threaded array processing structures, and native `WorkerThreadPool` configuration mappings.
* **Component Wiped Out:** Heavy visual boids, flocking structures, and steering math behaviors that group active screen objects.
* **Value Injection:** Custom multi-threaded background array steps using optimized linear kinematic displacement.

### GECS Structural Optimization
* **Core Retained:** Highly cache-efficient component allocation frameworks, contiguous array queries, and sequential registry indexes.
* **Component Wiped Out:** Homogeneous iteration loops that execute logic identically without accounting for camera viewport metrics.
* **Value Injection:** An automated thread-safe `ProximitySystem` filtering off-screen indices out of global update pools.

### OWDB Asset Streaming Optimization
* **Core Retained:** Fast 3D node pooling allocators, runtime instancing pools, and object property synchronization scripts.
* **Component Wiped Out:** Deep thread-freezing constraints that completely halt computational transformations when chunks change states.
* **Value Injection:** Dynamic field data routing, forwarding persistent parameter shifts natively back into the computational C++/Rust background loops.

---

## 7. Time & Effort Reduction Matrix

| Development Phase Infrastructure | Building From Scratch Layout | Modifying Existing Open-Source Foundations | Net Velocity Saved | Core Engineering Advantage Provided |
| :--- | :--- | :--- | :--- | :--- |
| **GDExtension Core & Thread Pools** | 6–8 Weeks <br> *High risk of unstable engine bindings.* | 2–3 Days <br> *Zero risk boilerplate implementation.* | **~5 Weeks Saved** | Hooks immediately into Godot's `WorkerThreadPool` without memory registry errors. |
| **High-Density ECS Cache Layout** | 10–12 Weeks <br> *Requires testing CPU cache lines manually.* | 1 Week <br> *Uses structural query array logic.* | **~9 Weeks Saved** | Guarantees data remains tightly packed in sequential memory blocks for SIMD vector calculations. |
| **Node Pooling & Variable Syncing** | 6–8 Weeks <br> *Prone to runtime lag spikes.* | 1 Week <br> *Uses production-tested recycling pools.* | **~6 Weeks Saved** | Bypasses memory allocation stutters completely when instancing 3D characters back to the Scene Tree. |
| **TOTAL ECOSYSTEM ENGINE TRACK** | **~6 to 8 Months** | **~2 to 3 Weeks** | **SAVED: ~6 Months** | **You strictly code the distance tracking mechanics and your custom linear off-screen text math formulas.** |
