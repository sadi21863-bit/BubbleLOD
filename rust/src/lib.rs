//! `hybrid_sim_core` — pure compute core for the Godot hybrid simulation.
//!
//! Statically linked into the C++ GDExtension when the build is configured
//! with `simulation_profile=hybrid`. Standard library only: no Godot crates,
//! no third-party dependencies, no allocation. Called once per simulation
//! tick from the C++ side.
//!
//! Per-entity state codes (one byte each in the `state` plane):
//! * `0` — `FROZEN`: integrate this entity (`pos += vel * dt`).
//! * `1` — `ACTIVE`: skip; state is owned by another simulation.
//! * `2` — `UNSYNCED`: skip; awaiting reconciliation from the C++ side.
//!
//! Exposed C ABI (exact symbols consumed by SConstruct / the C++ layer):
//! * `sim_tick`
//! * `sim_core_version`

/// Advance positions of `FROZEN` entities by one simulation tick.
///
/// * `pos`   — length `count * 3`, `(x, y, z)` interleaved per entity, writable.
/// * `vel`   — length `count * 3`, `(x, y, z)` interleaved per entity,
///             read-only.
/// * `state` — length `count`, one byte per entity: `0` == FROZEN (integrate),
///             `1` == ACTIVE (skip), `2` == UNSYNCED (skip).
/// * `dt`    — tick length in seconds.
///
/// For every entity `i` with `state[i] == 0`:
/// `pos[i*3 + k] += vel[i*3 + k] * dt` for `k in 0..3`. All other entities are
/// left untouched.
///
/// Null `pos`/`vel`/`state` or `count == 0` make this a no-op. The function
/// never panics: the only unsafe operations are the slice constructions below,
/// and every index used afterwards is provably in-bounds.
#[unsafe(no_mangle)]
pub extern "C" fn sim_tick(
    pos: *mut f32,
    vel: *const f32,
    state: *const u8,
    count: u64,
    dt: f32,
) {
    // Null-safe and count==0-safe: nothing to integrate.
    if count == 0 || pos.is_null() || vel.is_null() || state.is_null() {
        return;
    }

    let entities = count as usize;
    let floats = entities * 3;

    // SAFETY: caller contract — for the duration of this call, `pos` must be
    // valid for writes of `count * 3` f32 values and `vel` must be valid for
    // reads of `count * 3` f32 values (both `(x, y, z)`-interleaved per
    // entity), and `state` must be valid for reads of `count` initialized
    // bytes. The three planes are distinct caller-owned buffers, so the
    // resulting slices do not alias.
    let (pos, vel, state) = unsafe {
        (
            std::slice::from_raw_parts_mut(pos, floats),
            std::slice::from_raw_parts(vel, floats),
            std::slice::from_raw_parts(state, entities),
        )
    };

    // Integrate exactly the FROZEN entities (state == 0); skip everything
    // else. `i < entities == state.len()` and `i * 3 + k < entities * 3 ==
    // pos.len() == vel.len()`, so these indices cannot be out of bounds and
    // the indexing below cannot panic.
    for i in 0..entities {
        if state[i] == 0 {
            let base = i * 3;
            for k in 0..3 {
                let idx = base + k;
                pos[idx] += vel[idx] * dt;
            }
        }
    }
}

/// ABI probe for the CI contract test: the C++ side links against this symbol
/// and checks the return value to confirm the expected core generation is
/// linked before any real tick is issued.
#[unsafe(no_mangle)]
pub extern "C" fn sim_core_version() -> u32 {
    1
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn integrates_only_frozen_entities() {
        let mut pos = [0.0f32, 1.0, 2.0, 10.0, 20.0, 30.0, -1.0, -2.0, -3.0];
        let vel = [1.0f32, 2.0, 3.0, 100.0, 100.0, 100.0, -4.0, -5.0, -6.0];
        // FROZEN, ACTIVE, UNSYNCED.
        let state = [0u8, 1u8, 2u8];

        sim_tick(pos.as_mut_ptr(), vel.as_ptr(), state.as_ptr(), 3, 0.5);

        assert_eq!(&pos[0..3], &[0.5, 2.0, 3.5]);
        assert_eq!(&pos[3..6], &[10.0, 20.0, 30.0]);
        assert_eq!(&pos[6..9], &[-1.0, -2.0, -3.0]);
    }

    #[test]
    fn null_buffers_and_zero_count_are_noops() {
        let mut pos = [1.0f32, 2.0, 3.0];
        let vel = [4.0f32, 5.0, 6.0];
        let state = [0u8];

        sim_tick(std::ptr::null_mut(), vel.as_ptr(), state.as_ptr(), 1, 1.0);
        sim_tick(pos.as_mut_ptr(), std::ptr::null(), state.as_ptr(), 1, 1.0);
        sim_tick(pos.as_mut_ptr(), vel.as_ptr(), std::ptr::null(), 1, 1.0);
        sim_tick(pos.as_mut_ptr(), vel.as_ptr(), state.as_ptr(), 0, 1.0);

        assert_eq!(pos, [1.0, 2.0, 3.0]);
    }

    #[test]
    fn version_probe_matches_the_contract() {
        assert_eq!(sim_core_version(), 1);
    }
}
