#ifndef BUBBLE_LOD_CONFIG_H
#define BUBBLE_LOD_CONFIG_H

// Simulation backend profile seam.
//
// BUBBLE_LOD_PROFILE_CPP (1):
//   Default. The simulation tick is implemented in C++ inside bubble_lod_manager.cpp.
//
// BUBBLE_LOD_PROFILE_RUSTCORE (2):
//   Optional "hybrid" build. rust/Cargo.toml is compiled as a static library
//   and linked into the extension; the simulation tick calls into it through
//   the flat extern "C" contract below. Select with:
//       scons simulation_profile=hybrid
//
// SConstruct defines BUBBLE_LOD_ACTIVE_PROFILE=2 for the hybrid profile. The
// default below keeps plain C++ builds (and IDE tooling) working without any
// extra defines.

#define BUBBLE_LOD_PROFILE_CPP 1
#define BUBBLE_LOD_PROFILE_RUSTCORE 2

#ifndef BUBBLE_LOD_ACTIVE_PROFILE
#define BUBBLE_LOD_ACTIVE_PROFILE BUBBLE_LOD_PROFILE_CPP
#endif

#if BUBBLE_LOD_ACTIVE_PROFILE == BUBBLE_LOD_PROFILE_RUSTCORE
#include <cstdint>

extern "C" {
// Implemented in rust/src/lib.rs (statically linked when profile=hybrid).
// pos:   count * 3 interleaved floats, writable.
// vel:   count * 3 interleaved floats, read-only.
// state: count bytes; 0 = FROZEN (integrate), 1 = ACTIVE (skip), 2 = UNSYNCED (skip).
void sim_tick(float *pos, const float *vel, const uint8_t *state, uint64_t count, float dt);

// ABI probe: returns the linked core generation (currently 1).
uint32_t sim_core_version();
}

#define BUBBLE_LOD_CALL_RUST sim_tick
#endif

#endif // BUBBLE_LOD_CONFIG_H
