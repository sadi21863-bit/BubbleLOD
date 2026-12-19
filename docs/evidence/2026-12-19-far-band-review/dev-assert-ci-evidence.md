# DEV_ASSERT / DEBUG_ENABLED / DEV_ENABLED evidence (2026-12-19)

## Macro definition

`godot-cpp/include/godot_cpp/core/error_macros.hpp:784-794`:

```cpp
#ifdef DEBUG_ENABLED
#define DEV_ASSERT(m_cond) \
    if (unlikely(!(m_cond))) { \
        ::godot::_err_print_error(FUNCTION_STR, __FILE__, __LINE__, "FATAL: DEV_ASSERT failed  \"" _STR(m_cond) "\" is false."); \
        ::godot::_err_flush_stdout(); \
        GENERATE_TRAP(); \
    } else \
        ((void)0)
#else
#define DEV_ASSERT(m_cond)
#endif
```

`DEV_ASSERT` is enabled by `DEBUG_ENABLED`, not by `DEV_ENABLED` and not affected by `NDEBUG`.

## SCons definitions

`godot-cpp/tools/godotcpp.py`:

- line 458: `env.debug_features = env["target"] in ["editor", "template_debug"]`
- lines 493-496: `if env.debug_features: ... env.Append(CPPDEFINES=["DEBUG_ENABLED"])`
- lines 498-503: `if env.dev_build: ... env.Append(CPPDEFINES=["DEV_ENABLED"]) else: env.Append(CPPDEFINES=["NDEBUG"])`
- `dev_build` default is `False` (line 397); default target is `template_debug` (line 261).

Local `python -m SCons -n verbose=yes target=template_debug precision=single` produced (cpp profile):

```text
g++ -o src\bubble_lod_manager.o -c -std=c++17 -fno-exceptions -Wwrite-strings -fvisibility=hidden -O2 -DWINDOWS_ENABLED -DTHREADS_ENABLED -DDEBUG_ENABLED -DNDEBUG -DGDEXTENSION -Igodot-cpp\include -Igodot-cpp\gen\include -Isrc src\bubble_lod_manager.cpp
```

The hybrid profile command adds `-DBUBBLE_LOD_ACTIVE_PROFILE=2` and links `-lbubble_lod_core -ladvapi32 -lbcrypt -lkernel32 -lntdll -lsynchronization -luserenv -lws2_32`. `DEV_ENABLED` is absent in both; `DEBUG_ENABLED` is present alongside `NDEBUG`.

## CMake definitions

- `godot-cpp/cmake/godotcpp.cmake:123-126`: default `GODOTCPP_TARGET` is `template_debug`.
- `godot-cpp/cmake/godotcpp.cmake:362`: `DEBUG_FEATURES` is true for targets other than `template_release`.
- `godot-cpp/cmake/common_compiler_flags.cmake:159-167`: `godot-cpp` publicly exports `$<${DEBUG_FEATURES}:DEBUG_ENABLED>` and `$<${IS_DEV_BUILD}:DEV_ENABLED>`. `GODOTCPP_DEV_BUILD` defaults OFF (line 185).

## CI configuration

`.github/workflows/ci.yml`:

- Build matrix lines 28-32: Linux, Windows, macOS and Android use `type: template_debug`; Web is the deliberate `template_release` exception.
- SCons steps lines 118/120 pass `target=${{ matrix.target.type }}`.
- MSVC job line 282 passes `target=template_debug`.
- CMake job line 492 runs `cmake -S . -B build-cmake -DCMAKE_BUILD_TYPE=Release` without overriding `GODOTCPP_TARGET`, so the default `template_debug` applies and `DEBUG_ENABLED` is defined even though CMake's Release build type adds `NDEBUG`.

## Conclusion

`DEV_ASSERT` executes in the CI/local template_debug C++ and hybrid test builds (including the Web release exception which intentionally omits debug assertions). No CI or build-config change was required.
