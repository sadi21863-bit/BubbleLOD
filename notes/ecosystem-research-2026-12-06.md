# BubbleLOD ecosystem research — Godot 4.7/4.8, GDExtension, MultiMesh, publishing

**Date:** 2026-12-06  
**Scope:** Godot engine and GDExtension status; the projects BubbleLOD took inspiration from; similar/competing Godot addons; technical constraints that affect BubbleLOD's design; and the concrete implications for shipping it.  
**Method:** Primary sources first: official Godot docs/release notes/download pages, GitHub repositories/releases/issues/PRs, the Godot Asset Store and Asset Library, and the BubbleLOD source tree. Repository metadata came from the GitHub API until the unauthenticated rate limit was hit; remaining status checks used `raw.githubusercontent.com` and GitHub HTML pages. Every source URL is in the source table; all were accessed **2026-12-06**.

**Evidence legend:** ✅ = primary source verified; ◐ = project's own claim, not independently reproduced; ○ = inference from verified facts; ? = could not verify.

**One-paragraph summary.** Godot 4.7.2 is still the current stable release, but 4.8 RC 2 shipped on 2026-12-04 and 4.8 stable is imminent. The biggest practical changes for BubbleLOD are not engine APIs: they are publishing (the Asset Library has been superseded by the Asset Store, with different packaging and review rules), a cold-start headless-import crash that affects the release checklist, a web-export threading mismatch, and a MultiMesh update path that is several times more expensive than it needs to be. The core architecture — pooled `Node3D`s inside a bubble, SoA arrays outside, optional MultiMesh band — is well aligned with official Godot guidance and still has no direct competitor on the Asset Store.

---

## 1. Godot current state (December 2026)

### 1.1 Releases and cadence

| Version | Release date | Status on 2026-12-06 | Notes |
|---|---|---|---|
| Godot 4.8 | not released | **RC 2, 2026-12-04** | 4.8 is in feature freeze; 4.8 stable is expected Q4 2026 [S3][S4][S5] |
| Godot 4.7.2 | **2026-08-18** | **current stable** | The Windows download page still offers 4.7.2 as “Godot 4” [S1] |
| Godot 4.7 | 2026-06-18 | supported | “Lights, Camera, Action!”; Asset Store, HDR, AreaLight3D [S2][S6] |
| Godot 4.6 | 2026-01 | supported | GECS's minimum; BubbleLOD's declared compatibility floor [S5][S51] |
| Godot 4.5 | 2025-09 | partial support | Security/platform fixes only [S5] |

**Cadence.** Godot's release policy describes a move to faster minor releases (4.1 four months after 4.0, 4.2 four months after 4.1) and “maintenance (patch) releases … as needed” [S5]. The recent observed interval is roughly 4–6 months per minor: 4.5 (Sep 2025) → 4.6 (Jan 2026) → 4.7 (Jun 2026) → 4.8 (Q4 2026) [S5]. Patch releases are backwards compatible and “strongly recommended” [S5].

**Godot 5.0.** No 5.0 release or branch exists. The 4.7 release policy says verbatim: “Since Godot 5.0 hasn't been branched off yet, we currently discourage making compatibility-breaking changes of this kind” [S5]. No official 5.0 date or announcement was found in the release policy or release notes. Treat “5.0” as out of planning scope.

**What this means for BubbleLOD:** the plan's “4.7.2-stable (current stable, Aug 2026)” is still true today, but it is about to be one minor behind. A 4.8 compatibility pass is a near-term release task, not a future one.

### 1.2 GDExtension status: compatibility, ABI, reload, build/export

**How it works.** A GDExtension is a shared library plus a `.gdextension` manifest. The engine loads it through `gdextension_interface.h` / `gdextension_interface.json`, and the manifest's `[libraries]` section selects a binary by feature tags (OS, architecture, debug/release, single/double, editor) [S7][S8].

**Compatibility guarantees (what is actually promised).**

- **Minor-version direction:** “GDExtensions targeting an earlier version of Godot should work in later minor versions, but not vice-versa.” The one exception is 4.0-targeted extensions, which do not work in 4.1+ [S10].
- **Precision must match:** a single-precision extension will not load in a double-precision engine build, and custom engine builds should generate their own `extension_api.json` [S10].
- **C interface is additive by policy:** “Even though we may add new types and interface functions with each minor release of Godot, we strive to **never** change them in a backwards incompatible way, or remove them.” Each function carries a `since` version, so bindings can target an older API and ignore newer functions [S9].
- **Method signature changes require compatibility bindings:** Godot's release policy says a GDExtension compatibility method must be created when a bound method's signature changes, “so that users don't have to recompile them” [S5][S12].
- **Not a blanket frozen ABI.** The promise is about the C interface surface and source compatibility, not a guarantee that every internal layout or behavior is frozen. The practical contract is: target an older `api_version`, declare the real floor in `compatibility_minimum`, and test the engine versions you claim.

**Manifest fields.**

| Field | Meaning | Notes |
|---|---|---|
| `entry_symbol` | C entry function name | Required [S8] |
| `compatibility_minimum` | Oldest engine version allowed to load the extension | Godot 4.1+ [S8] |
| `compatibility_maximum` | Newest engine version allowed to load it | Godot 4.3+; useful when a release is untested on a newer minor [S8] |
| `reloadable` | Reload the library when it is recompiled | godot-cpp reload is supported in 4.2+; the docs say it is “mainly used for developing or debugging” [S8] |
| `[libraries]` | Feature-tag → binary path | Entries are evaluated top-to-bottom; more specific keys first [S8] |
| `[dependencies]` | Shared libraries to export alongside | macOS requires `Contents/Frameworks` [S8] |

**Recommended build/export practice.**

- godot-cpp v10 is versioned independently of Godot: “Using the `api_version` parameter … godot-cpp v10 can target Godot 4.3 or later” [S37]. The README recommends extension authors pin a default target API version in `SConstruct`; use the lowest Godot you intend to support [S37].
- Provide binaries for every configuration listed in the godot-cpp-template `.gdextension` file if you publish the extension; the SCons docs explicitly recommend this [S11].
- Build `target=template_debug` for editor use and `target=template_release` for exported games. The stock editor is a single-precision debug build, so it resolves keys such as `windows.x86_64.single.debug`; a double or release-only library will not load in the editor (BubbleLOD already documents this) [S80].
- For exported games, the `.gdextension` `[libraries]` keys are matched against the export's feature tags; libraries that do not match are not exported, and a key that points at a missing file fails at load time [S8].
- Use `scons api_version=4.3` or a custom `custom_api_file` for a custom engine build [S11][S37].
- `reloadable=false` is the right release default; `reloadable=true` is a dev-loop convenience, not a shipping feature [S8].

**4.7 / 4.8 changes relevant to C++ extensions.**

| Change | Version | Impact |
|---|---|---|
| GDExtensions are listed in a dedicated Project Settings section | 4.7 | Discoverability only; no ABI change [S6] |
| GDExtension classes may no longer shadow superclass members (register a member with the same name without `GDVIRTUAL`) | **4.8** | A real behavior break. Error: “Object 'X' already has member 'Y'”. Use `GDVIRTUAL` or rename [S13] |
| macOS official binaries are distributed as separate architectures by default | 4.8 | Official editor/template downloads split arm64/x86_64; a universal `.dylib` remains valid, but packaging/size assumptions change [S4] |
| `ScriptServer` fallbacks removed from `ClassDB` | 4.8 | Only affects extensions that implement scripting languages; not BubbleLOD [S4] |
| `Variant.to<Type>()`, unified `GDType` property maps | 4.8 | Core API changes; no required C++ change for BubbleLOD [S4] |

No GDExtension ABI-floor change was found in the 4.7 or 4.8 migration guides [S13][S14]. The 4.7 guide does list a few extension-class changes — a `PhysicsServer2DExtension` method parameter, an `OpenXRExtensionWrapper` callback parameter, and `EditorSceneFormatImporter` constant moves — none of which affect BubbleLOD [S14].

**BubbleLOD's current position.** The repo builds godot-cpp at commit `507ed9d` (v10 master, 2026-09-15) with `api_version=4.3`, while the manifest declares `compatibility_minimum = "4.6"` [S83][S84]. That is *safe* (4.3-targeted code runs on 4.6+), but it is internally inconsistent: the extension refuses to load on 4.3–4.5 anyway, so building against 4.3 gives up every API added in 4.4–4.6 for no audience benefit. Examples include `MultiMesh.set_buffer_interpolated()` and the physics-interpolation methods, which are absent from the 4.3 class description (verified: the 4.3 `MultiMesh.xml` does not contain `set_buffer_interpolated`) [S89]. Align `api_version` with the floor (4.6), or lower the floor to 4.3; do not leave the two numbers unrelated.

### 1.3 Official docs map

| Topic | Primary page | Why it matters |
|---|---|---|
| What GDExtension is | https://docs.godotengine.org/en/4.7/engine_details/engine_api/gdextension/what_is_gdextension.html | Mechanism and version-compatibility pointer [S7] |
| `.gdextension` file | https://docs.godotengine.org/en/4.7/engine_details/engine_api/gdextension/gdextension_file.html | All manifest fields, feature tags, dependencies [S8] |
| C interface JSON | https://docs.godotengine.org/en/4.7/engine_details/engine_api/gdextension/gdextension_interface_json_file.html | Additive-ABI policy and `since` tags [S9] |
| godot-cpp compatibility | https://docs.godotengine.org/en/4.7/tutorials/scripting/cpp/about_godot_cpp.html | Earlier-target/later-engine rule; precision rule [S10] |
| SCons build | https://docs.godotengine.org/en/4.7/tutorials/scripting/cpp/build_system/scons.html | `api_version`, all-platform guidance [S11] |
| MultiMesh | https://docs.godotengine.org/en/4.7/classes/class_multimesh.html | Buffer/count/format semantics [S15] |
| MultiMeshInstance3D | https://docs.godotengine.org/en/4.7/classes/class_multimeshinstance3d.html | Node wrapper [S16] |
| GeometryInstance3D | https://docs.godotengine.org/en/4.7/classes/class_geometryinstance3d.html | Visibility ranges, shadows, GI, custom AABB [S17] |
| MultiMesh performance | https://docs.godotengine.org/en/4.7/tutorials/performance/using_multimesh.html | “Millions”, all-or-none culling, bulk buffer [S18] |
| Servers performance | https://docs.godotengine.org/en/4.7/tutorials/performance/using_servers.html | Nodes vs servers trade-offs [S19] |
| HLOD / visibility ranges | https://docs.godotengine.org/en/4.7/tutorials/3d/visibility_ranges.html | Official manual-LOD technique [S20] |
| Fish tutorial | https://docs.godotengine.org/en/4.7/tutorials/performance/vertex_animation/animating_thousands_of_fish.html | MultiMesh + vertex animation reference [S21] |
| Command line / headless | https://docs.godotengine.org/en/4.7/tutorials/editor/command_line_tutorial.html | `--headless`, `--script`, `--export-release` [S22] |
| Web export | https://docs.godotengine.org/en/4.7/tutorials/export/exporting_for_web.html | Extension Support, threads, COI headers [S23] |
| Feature tags | https://docs.godotengine.org/en/4.7/tutorials/export/feature_tags.html | `threads` / `nothreads` and platform tags [S24] |
| Asset Store | https://docs.godotengine.org/en/4.7/community/asset_store/what_is_asset_store.html | Successor to Asset Library; beta [S25] |
| Submitting to Asset Store | https://docs.godotengine.org/en/4.7/community/asset_store/submitting_to_asset_store.html | Fields, versions, 1 GB limit, AI disclosure [S26] |
| Asset Store guidelines | https://store.godotengine.org/guidelines/ | Review requirements, including “all listed shared libraries must be present” [S27] |
| Legacy Asset Library submission | https://docs.godotengine.org/en/stable/community/asset_library/submitting_to_assetlib.html | Repo+commit model, square icon, one engine version [S28] |

### 1.4 Headless GDExtension discovery and headless-editor issues

This is the least-documented area and the one that has already cost BubbleLOD CI time.

**The mechanism.** The engine loads project extensions from `res://.godot/extension_list.cfg`, a plain list of `.gdextension` paths. That file is written by the editor's first filesystem scan. On Linux, a headless `--script` run does not perform that scan; if the file does not exist, nothing loads — and in the common case nothing is printed, because there is no error to report (○, consistent with the upstream issues below and the project's own CI observation) [S76][S77][S78]. The project's Windows CI has passed without seeding the file, so the exact trigger is platform/state dependent; seeding it everywhere is the deterministic choice [S86].

Evidence:

- Godot issue #77478: if `extension_list.cfg` is missing, GDExtensions are loaded after `GDScriptLanguage::init`, and the global script class cache is not regenerated correctly [S77].
- Godot issue #81478: a project with a GDExtension can crash when `.godot/extension_list.cfg` is absent and scripts are compiled before the native class is registered [S78].
- gdext issue #1711: on Windows, a fresh headless `--import` with a class-registering extension crashes at exit; the workaround is to pre-write `res://<name>.gdextension` into `.godot/extension_list.cfg` so the extension loads at startup instead of during the scan [S76].
- Godot issue #124853: macOS `godot --import --headless` SIGSEGVs when a GDExtension is actually loaded; `--headless --path` game mode is fine; the issue was closed by its reporter after an AI-policy discussion, not because a fix landed [S75].
- Godot issue #97900: the editor can delete `extension_list.cfg` on alternating project opens, a regression in the file-system scan [S79].

**The underlying cold-import crash is still open upstream.** The root cause is deferred editor documentation callbacks (`EditorHelp::_gen_extensions_docs`) running after `EditorHelp::cleanup_doc()` has freed the documentation. The fix PR is **godotengine/godot#123658**, opened 2026-09-20, still **open** as of 2026-12-06; it is not in 4.7.2, and no evidence was found that it is in 4.8 RC 2 [S72][S73][S74]. The crash path is exactly:

```
godot --headless --import            # cold project, no .godot/
godot --headless --editor --quit     # same editor-doc path
```

when the extension registers a class that is discovered during the first scan. A null guard in `_gen_extensions_docs` avoids the reported crash but not the second form (stale editor doc cache) [S74].

**BubbleLOD's current workaround.** The Linux CI smoke job creates `demo/.godot/extension_list.cfg` manually before `--script`, because “the headless editor itself aborts on some runners” [S86]. The Windows smoke job does not seed it and passes, so the platform behavior is not uniform [S86]. The README documents the Linux-only recipe [S80].

**Recommendation.** Seed `extension_list.cfg` on **all** platforms and in every cold CI job, not just Linux. It is deterministic and harmless. Also avoid `--headless --editor --quit` as a release step until #123658 lands; if the class-reference generation is required, run it on a project whose `.godot/extension_list.cfg` already lists the extension, or accept the known upstream crash and document it. BubbleLOD's release checklist currently uses `godot --headless --editor --quit` to regenerate `doc_data.gen.cpp` [S81] — that is the crash path.

### 1.5 Asset Library vs Asset Store: the rules changed

**The Asset Store is the successor to the Asset Library.** The 4.7 release notes say the Asset Library “did its job” but “it's now time for it to make way for the new Asset Store” [S6]. The docs are explicit: “The Asset Store is the successor to the Asset Library. For now the library remains online and accessible. Assets have **not** been moved over to the new Asset Store automatically. All authors must re-upload their assets to the new store” [S25]. The Store is in **beta** [S25].

This is a direct contradiction of BubbleLOD's publishing doc, which says to “submit the same zip to the Godot Asset Library” [S81]. The two systems do not take the same artifact.

| Dimension | Legacy Asset Library | Asset Store (beta, successor) |
|---|---|---|
| Artifact | **Repository + commit**; the library computes a download URL | **Zip upload** per version [S26] |
| Hosting | Third-party Git host (GitHub/GitLab/Bitbucket) [S28] | Store-hosted; source link field [S26] |
| Layout | `addons/asset_name/` recommended [S28] | `addons/asset_name/` **required** [S27] |
| Icon | Square 1:1, minimum 128×128, PNG/JPG [S28] | 16:9 thumbnail required [S27] |
| Screenshots | Up to 3 image/video previews [S28] | Media tab: thumbnail, screenshots, optional featured image/YouTube [S26] |
| Compatibility | **One Godot version per asset entry**; multiple entries needed for multiple versions [S28] | Min and max Godot version **per uploaded version** [S26] |
| Size | Repo-dependent | 1 GB per version [S26] |
| License | Must match repo; `LICENSE` or `LICENSE.md` with copyright statement [S28] | Same, plus the file must accompany the download [S27] |
| AI disclosure | Not mentioned in the legacy form | **Mandatory** if AI is used [S26] |
| Review | Manual, may take days [S28] | Manual review queue [S26] |
| Native libraries | Not specified in the legacy form | “Any shared library files listed in a `.gdextension` file must be present” [S27] |

**Legacy submission process (still documented).** Log in → “Submit Assets” → asset name, category (Addons vs Projects), Godot version, version number, repository host/URL, issues URL, download commit, square icon URL, license, plain-text description, up to three previews → submit → manual review [S28].

**Asset Store submission process.** Register/log in → “Upload Asset” → publisher name, publisher slug, asset name, asset URL → accept terms → management page → Settings (summary, description, tags, type, license, source link, **AI usage disclosure**), Media (thumbnail, screenshots), Versions (name, changelog, min/max Godot version, 1 GB max), Pricing (free for now; donations link) → Submit → review queue [S26].

**Store review blockers that apply to BubbleLOD.**

1. **Missing shared libraries.** The Store guideline is unambiguous: every library listed in the `.gdextension` must be present [S27]. BubbleLOD's manifest lists macOS, iOS, Windows x86_32/arm64/x86_64, Linux x86_32/arm32/arm64/rv64/x86_64, Android x86_32/arm32/arm64/x86_64, and Web wasm32, each with single/double × debug/release variants [S83]. CI builds only one variant per platform: Linux/Windows/macOS/Android `template_debug` single, Web `template_release` double [S80][S86]. The package script copies only the files that exist while copying the full manifest unchanged [S85]. This is either a rejection risk or a broken install on the listed-but-missing targets. **P0.**
2. **Thumbnail and screenshots.** The package has no icon, thumbnail, or screenshots; the Store requires a 16:9 thumbnail and provides a Media tab for screenshots/video [S26][S27][S85].
3. **AI disclosure.** BubbleLOD appears to be AI-assisted; if so, the Store requires disclosure [S26]. The listing must say so.
4. **License text.** `LICENSE.md` is MIT with a copyright statement, which satisfies the Store's license rule for BubbleLOD's own code [S80][S27]. It does **not** include godot-cpp's MIT notice (see §4.6).

---

## 2. Projects BubbleLOD took inspiration from

### 2.1 godotengine/godot-cpp-template

| Fact | Value |
|---|---|
| URL | https://github.com/godotengine/godot-cpp-template |
| License | **Unlicense** (public domain), not MIT [S42] |
| Stars / archived | ~504 / no [S39] |
| Releases/tags | None [S39] |
| Latest commit | `5d4da57`, 2026-11-17 (CMake version) [S39] |
| godot-cpp pin | Updated to `v10.0.0-stable` on 2026-09-16 [S39] |
| CI workflows | `ci.yml`, `make_build.yml` [S39] |

**CI.** `ci.yml` builds a five-leg matrix: Linux x86_64 double `template_debug`, Windows x86_64 single `template_release`, macOS universal single debug, Android arm64 single debug, Web wasm32 double release. It uses godot-cpp's setup action with Emscripten `3.1.62` and SCons caches [S40]. It **builds only**; it does not run Godot or a smoke test. `make_build.yml` is the manual all-platform job: 14 targets (Linux x86_64/x86_32/arm64/arm32, Windows x86_64/x86_32/arm64, macOS universal, Android x86_64/x86_32/arm64/arm32, iOS arm64, Web wasm32) × `template_debug`/`template_release`, single precision [S41].

**Template changes worth noting.** The template still declares `compatibility_minimum = "4.1"`; its web entries use `.nothreads` names, matching a no-thread web build [S43]. It includes iOS in the full build matrix; BubbleLOD's manifest includes iOS but its CI does not build it [S41][S83][S86]. The template's `LICENSE.md` is the Unlicense, so reusing its SConstruct/CI scaffolding imposes no attribution requirement [S42].

**Takeaway.** BubbleLOD's CI is stronger than the template's (it actually runs the T1–T18 suite on Ubuntu and Windows) [S80][S86]. The template is still the best reference for the all-platform packaging matrix, and its web `.nothreads` convention is a warning sign for BubbleLOD's web leg.

### 2.2 Official “Animating thousands of fish with MultiMeshInstance3D” tutorial

| Fact | Value |
|---|---|
| URL | https://docs.godotengine.org/en/4.7/tutorials/performance/vertex_animation/animating_thousands_of_fish.html |
| Status | Live, but flagged: “Work in progress … not yet updated for Godot 4.7 and may be outdated” [S21] |

**Technique.** Vertex-shader cosine motions (side-to-side, pivot, spine wave, twist) driven by `TIME`; one `MultiMeshInstance3D`; per-instance phase passed through `INSTANCE_CUSTOM`; all fish drawn in one instanced draw. The tutorial explicitly says using bones for thousands of fish is impractical because bones animate on the CPU [S21].

**Limitations it states or implies.**

- Per-instance transform updates every frame are possible but “it'll still likely be slow”; the follow-up tutorial uses `GPUParticles3D` to move fish on the GPU [S21].
- MultiMesh has no per-instance frustum culling; instances are spatially indexed as one object, so all render or none render; the visibility AABB must be supplied by the user [S15][S18].
- MultiMesh ignores blend shapes and shares the per-object maximum-light limit [S15].
- The tutorial itself says “if performance is an issue, try running the scene with fewer fish” [S21].

**Relevance.** The fish technique is for *GPU-side animation of a static instance set*. BubbleLOD's far band is the opposite: CPU simulation changes instance transforms, and the visual is a plain mesh. The fish tutorial is a good reference for `INSTANCE_CUSTOM`-based variation and single-draw budgeting, not for the handoff itself.

### 2.3 viksl/Godot-Navigation-Agents-Demo

| Fact | Value |
|---|---|
| URL | https://github.com/viksl/Godot-Navigation-Agents-Demo |
| License | **Apache 2.0 with Commons Clause** [S45] |
| Stars / last push | ~41 / 2025-10-09 [S44] |
| Releases | None [S44] |
| Claim | “15k agents with 600+ fps” on the author's machine; Godot 4.5+ [S44] |

**Approach.** Built-in navigation agents with avoidance, rendered through a single MultiMesh; the author calls it a study project, not a general-purpose navigation demo, and says “many more optimizations can be done” [S44].

**Overlap.** High agent counts, MultiMesh rendering, nav/avoidance for crowds. No simulation LOD, no node/array handoff, no save/load, no packaging.

**Licensing caution.** The Commons Clause adds: “the grant of rights … will not include … the right to Sell the Software” [S45]. BubbleLOD is MIT and may be sold; copying viksl code into it would import that restriction. Treat it as **inspiration only**.

### 2.4 DigitallyTailored/Godot-Open-World-Database (OWDB)

| Fact | Value |
|---|---|
| URL | https://github.com/DigitallyTailored/Godot-Open-World-Database |
| License | **MIT** [S46] |
| Version | **0.6h** (`plugin.cfg`) [S47] |
| Stars / last commit | ~421 / 2026-12-01 [S46] |
| Asset Library | 0.6h, 3D Tools, Godot 4.4, submitted 2025-11-26 [S49] |
| Status | Active, but the README still carries a warning [S48] |

**Architecture.** `OpenWorldDatabase` root chunks content by object size; `OWDBPosition` nodes (player/camera) trigger load/unload; a batch processor spreads loading across frames with a time budget; a `.owdb` file persists world state; an optional `OWDBSync`/Syncer layer adds chunk-based multiplayer visibility [S48].

**Known risk (verbatim).** “⚠️ Warning: This project is under active development. Load/unload functionality may cause unexpected node deletion. Back up your data regularly” [S48]. This is exactly the risk BubbleLOD's plan cited. The manifest version is still 0.6h despite commits through 2026-12-01, so the Asset Library entry may lag the repo [S47][S49].

**Overlap and role.** Both stream content by proximity, but OWDB streams *authored scenes/nodes*; BubbleLOD keeps *simulation state* for entities that have no node. OWDB is a **complement/adapter**, never an owner of BubbleLOD state. Its node-deletion warning reinforces the “own your serialization” decision.

### 2.5 csprance/gecs

| Fact | Value |
|---|---|
| URL | https://github.com/csprance/gecs |
| License | **CC0-1.0** [S50] |
| Version | **9.3.4**, 2026-09-19 [S50][S52] |
| Stars | ~632 [S50] |
| Engine floor | **Godot 4.6+** (4.5 and earlier cannot parse the per-system performance monitor) [S51] |

**Approach.** GDScript, node-based ECS: `Entity extends Node`; components are Resource-based; `System` classes with `QueryBuilder`; editor integration, debug viewer, step debugger, relationships, observers, multiplayer module [S51]. This is not a data-oriented SoA ECS; it is a Godot-native composition/query layer.

**Suitability as an optional adapter.** Good: BubbleLOD can expose signals (`entity_activated`, `entity_deactivated`, `pool_exhausted`) and let GECS systems observe/attach behavior to the pooled nodes inside the bubble. Bad: making GECS the owner of simulation state would create the triple-source-of-truth problem the plan warns about [S51][S80]. Keep it signals-only; do not import GECS code into the extension.

**Minor doc staleness.** The README's git-submodule command still says `release-v8.0.0` while the plugin is 9.3.4 [S51][S52]. Not a functional issue.

### 2.6 godot-rust/gdext

| Fact | Value |
|---|---|
| URL | https://github.com/godot-rust/gdext |
| License | **MPL-2.0** [S55] |
| Version | **0.5.6**, 2026-11-22 [S54] |
| Stars | ~5.4k [S53] |
| Platforms | Desktop mature; “experimental support for Wasm, Android and iOS” [S55] |

**Capabilities.** Broad mapping of Godot APIs to Rust; `#[derive(GodotClass)]`, `#[godot_api]`, typed signals, `OnReady` node injection, editor plugins, hot reload tested in CI, memory sanitizers, integration tests. The changelog for 0.5.6 includes compile-time monomorphization reductions, cheaper Variant marshalling, `unbind()`, object-destruction fixes, and test adaptations for Godot 4.8 [S56]. gdext 0.5.x uses API-version features such as `api-4-7`; the gdext #1711 repro used 0.5.5 with `api-4-7` [S76].

**Does it change the case for the optional Rust staticlib seam?** **No.** BubbleLOD's Rust core is a pure-compute `staticlib` with a hand-written `extern "C"` ABI (`sim_tick`, `sim_core_version`), `panic = "abort"`, and no Godot types [S87]. gdext is for a *full Rust extension* that registers classes and owns the Godot boundary. Adopting it would add a second binding ecosystem, MPL-2.0 file-level obligations, and a duplicate boundary for no MVP benefit. It does make a future pure-Rust phase more credible; park it, as the plan already does.

### 2.7 Inspiration summary

| Project | What to take | What not to take |
|---|---|---|
| godot-cpp-template | All-platform build matrix, web `.nothreads` convention, Unlicense scaffolding | Its build-only CI (no runtime smoke) |
| Fish tutorial | Single-draw budgeting, `INSTANCE_CUSTOM` variation, GPU-side animation | Per-frame CPU transform updates at scale |
| viksl demo | MultiMesh crowd rendering, nav-agent scale | Code (Commons Clause) |
| OWDB | Chunk/batch streaming UX, position-driven loading | Ownership of entity state; node-deletion risk |
| GECS | Signals/observers for in-bubble gameplay | GDScript ECS as the simulation owner |
| gdext | Future pure-Rust option, type-safe API | MPL obligations and a second boundary now |

---

## 3. Similar / competing projects

**Search method.** Asset Store queries for `LOD`, `streaming`, and `ECS`; legacy Asset Library query `filter=LOD&godot_version=4.7`; GitHub repository searches for “godot simulation lod”, “godot proximity simulation”, “godot open world streaming”, “godot multimesh crowd”, “godot hlod”, “godot impostor”, and “godot ecs entity component system” [S68][S69][S70][S71]. GitHub API rate limiting interrupted the metadata pass; statuses below were verified via the API where available and via raw files/HTML otherwise.

**Classification.** *Competitor* = does the same job (simulation LOD / entity handoff). *Complement* = adjacent layer that could be used with BubbleLOD. *Inspiration* = technique or benchmark, not a shipping substitute.

| # | Project | URL | License | Last activity | Core approach | Overlap with BubbleLOD | Role |
|---|---|---|---|---|---|---|---|
| 1 | **Kaharan Simulation Core** | https://github.com/Kimhauta/kaharan-simulation-core | **No LICENSE file found** | Push 2026-11-25 | C++20 SoA registry + zero-copy MultiMesh + distance-based 3-tier simulation LOD; thesis benchmark suite | Very high: SoA, simulation LOD, MultiMesh, 100k benchmarks | **Direct competitor / prior art**, but no Node3D handoff, no plugin packaging, no license grant [S57] |
| 2 | **OWDB** | https://github.com/DigitallyTailored/Godot-Open-World-Database | MIT | v0.6h; commit 2026-12-01 | Chunk streaming of authored scenes; position-driven load/unload; optional multiplayer | Medium: proximity streaming, persistence | **Complement** (chunk layer) [S46][S47][S48] |
| 3 | **Chunx** | https://github.com/SlashScreen/chunx | MIT | 2024-12 (9 commits) | Editor-authored world chunking; stream chunks by camera position; “allows for HLOD” | Medium: proximity chunk streaming | **Complement**, stale/alpha [S58] |
| 4 | **GECS** | https://github.com/csprance/gecs | CC0-1.0 | v9.3.4, 2026-09-19 | GDScript node ECS; queries, systems, relationships, debugger | Low: gameplay composition for pooled nodes | **Complement / adapter** [S50][S51] |
| 5 | **godot-ecs (godothub)** | https://github.com/godothub/godot-ecs | MIT | Push 2026-08-21 | Lightweight Godot 4 ECS framework | Low: gameplay layer | **Complement** [S59] |
| 6 | **Stagehand** | https://github.com/60k41p/Stagehand | **BSD-2-Clause + Commons Clause** | Push 2026-09-21 | Flecs ECS as a GDExtension; C++ hot path; `MultiMeshRenderer3D`, `InstancedRenderer3D` | Medium-high on the rendering bridge; low on simulation LOD | **Complement**, license blocks code reuse [S60][S61] |
| 7 | **VortarisECS** | https://store.godotengine.org/asset/asdf-studio/vortaris-ecs/ | MIT | v0.4.1, 2026-08-22 | C++ GDExtension ECS for Godot 4.7+; SoA archetypes, 64-bit handles, binary snapshots, network sync | Medium: same GDExtension + SoA + snapshot architecture | **Complement / closest architecture peer** [S62] |
| 8 | **Rust Crowd Manager** | https://github.com/aleksandrovskoye/godot-rust-crowd-manager | MIT | Push 2026-12-05 | Rust `gdext` + rayon + spatial hash + `MultiMeshInstance3D` crowd | Medium: high-count MultiMesh crowd, native compute | **Competitor in crowd niche / complement** [S63] |
| 9 | **Octahedral Impostor LOD** | https://godotengine.org/asset-library/asset/5528 | **Proprietary** (custom: free with credit) | v1.0.0, 2026-10-15 | Bakes 144-view octahedral impostors; switches via visibility ranges; MultiMesh supported | Low-medium: far-visual LOD only | **Complement / inspiration** [S64] |
| 10 | **Godot-Octahedral-Impostors** | https://github.com/wojtekpil/Godot-Octahedral-Impostors | MIT | 2021 | Godot 3-era octahedral impostor implementation | Low: visual far LOD | **Inspiration**, outdated [S65] |
| 11 | **Visibility Ranges (HLOD) Demo** | https://store.godotengine.org/asset/godot-foundation/visibility-ranges-hlod-demo/ | MIT | Official, current | Official HLOD demo using `GeometryInstance3D.visibility_range_*` and `visibility_parent` | Low-medium: manual LOD/HLOD technique | **Inspiration / complement** [S66] |
| 12 | **viksl Navigation Agents Demo** | https://github.com/viksl/Godot-Navigation-Agents-Demo | Apache-2.0 + Commons Clause | 2025-10 | 15k nav agents, MultiMesh rendering, avoidance | Medium: crowd scale | **Inspiration**, license-restricted [S44][S45] |
| 13 | **godot-lod** | https://github.com/godot-extended-libraries/godot-lod | MIT | v1.0.0, 2023-03-13 | Godot 3.x visual LOD for meshes/lights/particles | Low: visual LOD only | **Inspiration**, not 4.x [S67] |

**Interpretation.**

- **No store asset does simulation LOD.** The Asset Store `LOD` search returns visual LOD, terrain LOD, impostors, and the official HLOD demo; the legacy Library `LOD` search returns 8 items, none of which is proximity simulation [S68][S69]. The plan's claim that the niche is unclaimed is still supported by the store searches (○: absence of evidence, and the Store is beta with limited search).
- **Kaharan is the only direct conceptual match.** It has SoA, distance-based LOD tiers, zero-copy MultiMesh, and 100k benchmarks. But it is a thesis project with **no license file** in the repository root, no `Node3D` bubble, no gameplay handoff, no save/load described, and no packaging. It is prior art to cite and differentiate from, not a shipping competitor [S57].
- **ECS frameworks are complements, not substitutes.** GECS, godot-ecs, Stagehand, and VortarisECS all own gameplay composition; none owns "which entities have nodes right now." BubbleLOD's differentiator is exactly that ownership boundary.
- **Streaming addons are complements.** OWDB and Chunx stream authored scenes; BubbleLOD streams simulation state for entities that never had a scene. They combine naturally: OWDB for terrain/props, BubbleLOD for agents.
- **Crowd managers overlap the far visual.** Rust Crowd Manager and viksl prove MultiMesh can draw tens of thousands of agents; they do not hand off to real nodes when the player approaches. That handoff is BubbleLOD's niche.
- **Impostors are the natural T2 beyond the far band.** If 450 m is not enough, baked octahedral impostors are cheaper than meshes at distance; the official HLOD/visibility-range system is the glue [S20][S64][S66].

**Explicitly unverified.** Kaharan's license status is “no grant found,” not “public domain.” Octahedral Impostor LOD's full license text was not retrievable; the Asset Library labels it Proprietary, and its GitHub repo reports `NOASSERTION`. OWDB's Asset Library entry may lag the repository because the manifest version is unchanged. Store search coverage is incomplete because the Store is beta.

---

## 4. Technical findings useful to BubbleLOD

### 4.1 MultiMesh: update costs, limits, and suitability for 100k entities

**Verified API facts.**

| Fact | Source |
|---|---|
| MultiMesh is “a single draw primitive” and can draw “up to millions of objects in one go” | [S18] |
| Drawing thousands of `MeshInstance3D` nodes is slow because each is submitted and drawn individually; MultiMesh uses one draw call | [S15] |
| There is **no per-instance frustum/screen culling**; instances are spatially indexed as one object; visibility is all-or-none for the whole MultiMesh | [S15][S18] |
| The visibility AABB “must be provided by the user”; `custom_aabb` “prevents costly runtime AABB recalculations” | [S15] |
| The whole MultiMesh shares the per-object maximum-light limit; blend shapes are ignored | [S15] |
| `instance_count` “clears and (re)sizes the buffers”; data format flags cannot be changed afterward | [S15] |
| `use_colors` / `use_custom_data` can only be set while `instance_count` is 0 or less | [S15] |
| `visible_instance_count` limits drawn instances without resizing buffers; `-1` draws all | [S15] |
| `RenderingServer.multimesh_set_buffer` takes the entire instance buffer at once; a 3D transform is **12 floats**; the buffer size must equal instance count × per-instance size or “nothing is rendered” | [S31] |
| The docs recommend a GDExtension + `multimesh_set_buffer()` for setting “the entire state for all objects using linear memory”, potentially built on multiple threads | [S18] |

**Cost model (○ arithmetic, based on the verified 12-float layout).**

- One 3D transform = 12 × 4 B = **48 B**.
- 10k instances = 480 KB; **100k = 4.8 MB**; 1M = 48 MB, before colors/custom data.
- Uploading 4.8 MB per simulation tick at 30 Hz is ~144 MB/s; at 60 Hz, ~288 MB/s. That is not automatically a problem on desktop, but it is real bandwidth and a real CPU copy if the buffer is rebuilt from SoA every tick.
- A per-instance `set_instance_transform()` loop makes 100k calls per tick; a bulk `multimesh_set_buffer()` makes one call plus one interleave pass. Which wins depends on call overhead vs the interleave; **measure both at 10k/50k/100k** rather than assuming.

**Suitability for 100k.** The renderer can handle 100k simple instances; the risks are (a) the CPU cost of updating transforms, (b) the all-or-none AABB and shadow pass, and (c) memory bandwidth. Kaharan's self-reported benchmark is directional evidence: 100k linear entities at ~214 µs/tick, 100k steering at ~2.31 ms/tick, and ~1.48 ms with its 3-tier simulation LOD; a rendered 5-mesh 10k scene at ~704 FPS and a rendered ramp-up ceiling of ~294k entities at 60 FPS on a GTX 1070 with cube meshes and shadows disabled [S57]. Caveats: self-reported, Godot 4.6.3, MSVC/CMake, no license, and a different workload (no `Node3D` bubble). Treat it as a sanity bound, not a validation of BubbleLOD.

**BubbleLOD's current far-band implementation (verified in source).**

| Observation | Location | Consequence |
|---|---|---|
| One `MultiMeshInstance3D` + `MultiMesh` per archetype | `bubble_lod_manager.h/.cpp` | Simple, but one giant AABB per archetype; all-or-none culling |
| `set_instance_count(count)` on growth | `bubble_lod_manager.cpp:405-406` | `instance_count` clears/resizes buffers; every growth reallocates and rewrites |
| `set_visible_instance_count(count)` | `:408` | Good: shrink is cheap |
| Per-instance `set_instance_transform(j, …)` loop | `:410-415` | The slow path; no bulk buffer, no multithreaded interleave |
| No `custom_aabb` set | (search: no match) | Runtime AABB recalculation on transform changes; docs call this costly [S15] |
| No `cast_shadow` set | (search: no match) | Default is `SHADOW_CASTING_SETTING_ON`; 100k far instances can double draw cost [S17] |
| No `gi_mode` set | (search: no match) | Default is `GI_MODE_STATIC`; a moving far band should be `GI_MODE_DISABLED` [S17] |
| Far band updated from the 30 Hz sim tick | `run_tick` / far update | At 60+ FPS the band moves in 30 Hz steps; visible stepping at 150–450 m is plausible (○) |
| No `visibility_range_*` on the far instance | (search: no match) | No built-in distance fade/cull beyond the manual far radius |

**API footguns to keep in mind.**

- `MultiMesh.transform_format` defaults to `TRANSFORM_2D` (0); always set `TRANSFORM_3D` before `instance_count` [S15].
- `instance_count` resets the buffers, so set `use_colors`/`use_custom_data` first [S15].
- The `buffer` property getter returns a **copy**; do not read it per frame [S15].
- `multimesh_set_buffer` prints an error and renders nothing if the length is wrong; validate `12 * count` [S31].
- MultiMesh is one object for lighting; a huge far band can exhaust the per-object light limit [S15].

**Recommendations.** (1) Set `custom_aabb` to the band's world-space bounds. (2) Set `cast_shadow = OFF` and `gi_mode = DISABLED` on the far instance. (3) Use a simplified far material (no normal map/rim/clearcoat/anisotropy/SSS) as the visibility-range docs advise [S20]. (4) Benchmark `set_instance_transform` vs `multimesh_set_buffer`; if bulk wins, keep a persistent `PackedFloat32Array` and interleave from SoA in one pass. (5) Allocate capacity with hysteresis (e.g., powers of two) and use `visible_instance_count` for the live count. (6) Partition the band into spatial cells or angular sectors if profiling shows the all-or-none AABB or shadow pass dominating. (7) Address 30 Hz stepping: either interpolate far transforms per frame, or raise `api_version` to 4.6 and use `set_buffer_interpolated` (available in 4.7; not in the 4.3 API) [S15][S89].

### 4.2 Thousands of nodes vs MultiMesh vs servers

**Official guidance.**

- Nodes are convenient but have “an extra layer of complexity,” lower performance, cannot be controlled from multiple threads, and need more memory; “dealing with tens of thousands of instances for something that needs to be processed every frame can be a bottleneck” [S19].
- Servers bypass the scene tree entirely; they are the recommended path for large amounts of constantly processed instances, but they use manual `RID`s and manual lifetime management [S18][S19].
- MultiMesh is the middle path: one draw primitive, GPU instancing, no per-instance culling, best when instances are spatially coherent or simple [S15][S18].
- “Try to **never** request any information from `RenderingServer` … unless you know what you are doing. These servers will often run asynchronously … calling any function that returns a value will stall them” [S19]. This is a direct warning against per-frame `multimesh_get_buffer()` or AABB queries.

**BubbleLOD's hybrid is the correct shape.** Nodes exist only for the small active bubble (gameplay, animation, physics, navigation); the bulk population is SoA; the optional far band is one MultiMesh per archetype. The design avoids both failure modes: thousands of nodes everywhere, or a pure MultiMesh world with no gameplay nodes. The remaining work is to make the far band use the *server-friendly* path rather than the per-instance node-like path.

**Relevant `RenderingServer` APIs.** `multimesh_create`, `multimesh_allocate_data`, `multimesh_set_buffer`, `multimesh_set_visible_instances`, `instance_create`, `instance_set_base`, `instance_set_scenario`, `instance_set_transform`, `instance_set_ignore_culling` [S19][S31]. The scene-tree `MultiMeshInstance3D` wrapper is fine for ownership; the bulk data path should go through `RenderingServer.multimesh_set_buffer` if profiling justifies it.

### 4.3 GDExtension ABI/build issues

**MSVC vs MinGW.**

- godot-cpp's Windows tool defaults to MSVC; `use_mingw=yes` is an official option: “Use the MinGW compiler instead of MSVC - only effective on Windows” [S38].
- The template's Windows CI uses MSVC; BubbleLOD's Windows CI uses MinGW, and the MSVC build path is still unverified in the repo [S40][S80][S82].
- MinGW is configured with `-Wl,--no-undefined` for shared-library links [S38], which makes a missing symbol fail the link early. A load-time smoke test is still needed for symbols resolved at runtime.

**Rust GNU vs MSVC staticlib.**

- Rust ships both `x86_64-pc-windows-gnu` (MinGW) and `x86_64-pc-windows-msvc` (MSVC), both Tier 1 [S35].
- A Rust `staticlib` does **not** bundle a C runtime; the final link must use a matching CRT/toolchain. Mixing a GNU-built Rust staticlib into an MSVC link produces unresolved GNU runtime symbols; mixing an MSVC-built staticlib into a MinGW link produces `__imp_*`/`__chkstk`-class failures (○, standard static-link behavior; matches the project's observed failure).
- The project observed exactly this: the MSVC staticlib failed with `__imp_WaitOnAddress` and `__chkstk`; CI switched to `stable-x86_64-pc-windows-gnu` and added MinGW's `synchronization` import library [S82].
- `WaitOnAddress` is documented as requiring `Synchronization.lib` on Windows [S34]. So the alternative fix is to link `synchronization.lib` and use the MSVC Rust target/CRT consistently; the current fix (GNU Rust + MinGW) is coherent and simpler for the hybrid profile.

**Symbol visibility.**

- The GDExtension entry symbol must be exported (`GDE_EXPORT` in godot-cpp; `extern "C"` + `__declspec(dllexport)` on Windows) [S8][S37].
- The Rust seam uses `#[unsafe(no_mangle)] pub extern "C"` and `panic = "abort"`, which is the right shape: no unwinding across FFI, no C++ name mangling, no Rust types in the ABI [S87].
- If the C++ build ever adds `-fvisibility=hidden`, the entry symbol and any Rust seam symbols referenced by C++ must remain visible; godot-cpp's macros handle the entry, but the Rust seam is the project's responsibility.

**Export templates.**

- `template_debug` is for editor/template_debug loads; `template_release` is for exported games. The stock editor is single-precision debug, so a release-only or double library will not load in the editor [S80].
- The `.gdextension` `[libraries]` keys are matched against export feature tags; a missing file under the matching key fails at load, and a non-matching key is simply not exported [S8].
- `[dependencies]` is the mechanism for shared libraries that must ship beside the extension; macOS requires `Contents/Frameworks` [S8].

**macOS universal.**

- The 4.7 official macOS build is universal (arm64 + x86_64) [S2]. The template's `make_build.yml` builds `macos` with `arch=universal` [S41].
- 4.8 changes official distribution to separate architectures by default, while keeping universal packages as an option [S4]. A universal `.dylib` remains valid for both; only the engine download size/packaging changes. BubbleLOD's arch-less `macos.*` keys are compatible with both (a universal dylib matches either arch) [S83].

**Android / Web / iOS.**

- Android: CI builds `android` `arm64` only [S86]; the manifest lists x86_32, arm32, arm64, x86_64 [S83]. The hybrid Rust staticlib is host-only, so Android hybrid is not built [S80].
- Web: the template pins Emscripten `3.1.62` [S40]; BubbleLOD builds `web` `wasm32` with default threads=yes [S83]. The default Godot 4 web export is **single-threaded** (“preferred and now default”), uses the `nothreads` feature tag, and requires “Extension Support” plus COI headers for extensions [S23][S24]. The template ships `.nothreads` web binaries for this reason [S43]. BubbleLOD's manifest has no `.nothreads` keys and its web library is built threaded, so a default web export is likely to fail to load the extension (○, high confidence; needs a test). **P0.**
- iOS: the manifest lists `ios.arm64.*` but neither CI nor the packaging script builds iOS [S83][S85][S86]. The template's full matrix does build iOS [S41]. Either build it or remove the entries.

**Manifest/package overclaim (verified).** The manifest lists these library families: macOS (single/double), iOS arm64, Windows x86_32/arm64/x86_64, Linux x86_32/arm32/arm64/rv64/x86_64, Android x86_32/arm32/arm64/x86_64, Web wasm32 — each with debug/release and single/double variants [S83]. CI builds only one variant per platform: Linux/Windows/macOS/Android `template_debug` single, Web `template_release` double [S80][S86]. The packaging script copies the **full** manifest and only the files that exist [S85]. On any listed-but-missing target, Godot will match a key and fail to load the library. The Asset Store guideline that “any shared library files listed in a `.gdextension` file must be present” makes this a review risk as well as a runtime bug [S27].

### 4.4 Save/load options

Godot's own save-game guidance is to serialize *data* and reconstruct objects on load, not to persist a live scene graph; it shows JSON for simple state and points to binary serialization for larger/complex state [S29]. BubbleLOD's “serialize the world, not the nodes” approach matches that guidance.

**`FileAccess` binary.**

- `store_buffer`/`get_buffer` are the raw byte path; `store_var`/`get_var` use Godot's Variant binary format [S30].
- `get_var(allow_objects = true)` can execute code from untrusted data; the docs warn about remote code execution [S30].
- `get_real`/`store_real` are **precision-dependent**: 4 bytes on a single-precision build, 8 on a double build [S30]. A save format that uses `store_real` is not portable between single and double engines. BubbleLOD's explicit float32 planes avoid this trap.
- `FileAccess` flushes on close; `flush()` exists for crash-safety but is expensive if called constantly [S30].
- There is **no atomic-write API**. The practical pattern is: write to a temp path, `flush()`, close, then `DirAccess.rename(temp, target)`; `rename` overwrites an existing destination if it is not access-protected [S32]. True `fsync` is not exposed (○); rename gives atomic replacement on the same filesystem, not guaranteed durability across power loss.

**`ResourceSaver`.**

- `ResourceSaver.save()` uses registered `ResourceFormatSaver`s to write text (`.tres`/`.tscn`) or binary (`.res`/`.scn`) resources [S33].
- It is the right tool for `Resource` graphs (materials, scenes, custom `Resource` data), not for a flat SoA blob. It brings resource caching, external references, and text/binary format concerns that BubbleLOD does not need.
- If BubbleLOD ever exposes a `Resource` wrapper for editor-authored archetype configs, `ResourceSaver` is appropriate there; keep the world snapshot in the custom binary format.

**Compression.**

- `FileAccess.open_compressed()` supports FastLZ, DEFLATE, Zstd, and gzip for read/write; Brotli is decompression-only [S30].
- `open_compressed` can only read files written by Godot, not third-party compression formats [S30].
- For an in-memory blob, `PackedByteArray.compress()`/`decompress()` (the `Compression` class) is the alternative; for a save file, stream compression avoids a second full copy.
- For a large SoA snapshot, Zstd is a reasonable default if size matters; FastLZ is fastest; DEFLATE is the compatibility choice (○ recommendation, not a measured result here).

**Versioning patterns.**

- Minimum viable header: magic, format version, payload size, engine/build precision tag, checksum (CRC32 or FNV-1a), then the sections. BubbleLOD already has magic `HYSM`, version 1, payload size, and FNV-1a 64 [S82].
- Validate the entire file (size, checksum, per-section bounds) **before** mutating live state; BubbleLOD does this [S82].
- Keep a forward-only migration policy: reject unknown newer versions with a clear error; migrate older versions explicitly. BubbleLOD currently rejects version mismatches; that is acceptable for v1 but should be documented as “no migration yet.”
- Add an endianness/precision field if the format is ever read on a different build; BubbleLOD's float32 planes are stable across single/double engines, but the header does not record it.
- Atomicity gap: `save_world()` writes directly to the target path with `FileAccess::WRITE`, then closes [S82]. A crash mid-write destroys the previous save. Use temp + rename. This is a real reliability issue for a plugin that advertises versioned save/load.

### 4.5 CI, testing, and publishing validation

**Headless Godot.**

- `--headless` is equivalent to `--display-driver headless --audio-driver Dummy`; it is “useful for servers and with `--script`” [S22].
- `--script` runs a script as the main loop; `--quit-after N` exits after N frames; `--export-release` performs a headless export [S22].
- A `MainLoop._initialize()` runs before the `SceneTree` root enters the tree; BubbleLOD already hit this and waits one `process_frame` in its suite [S82]. Keep that pattern for any new test harness.

**Extension discovery on Linux.**

- Pre-write `demo/.godot/extension_list.cfg` with `res://bin/bubble_lod.gdextension` before `--script` [S80][S86].
- The same is advisable on Windows/macOS CI for determinism, even though the Windows smoke currently passes without it [S86].
- Do not rely on `--headless --editor --quit` on a cold project until #123658 lands [S74].

**Exported-project smoke tests.**

- Export with `godot --headless --export-release "<preset>" <path>` [S22], then run the exported binary with `--headless --quit-after N` and assert a known log line/exit code (○: the command-line docs document export and headless separately; this composition is standard but not spelled out in one page).
- At minimum, export one desktop preset per OS in CI and check that the `.gdextension` library is inside the package and that the class registers.
- For Web, export with Extension Support enabled and serve with the COOP/COEP headers; a default single-threaded export will not exercise the threaded wasm [S23].

**Asset Store validation.**

- There is no CLI validator documented. Review is manual, through the Store queue [S26][S28].
- A local pre-flight script can check the objective rules: `addons/bubble_lod/` prefix, `LICENSE`/`LICENSE.md` with copyright, 16:9 thumbnail present, each `[libraries]` path exists, zip under 1 GB, no `.git`/`.github`/`Thumbs.db`/`.DS_Store`, English description, AI disclosure filled [S27][S26].
- Legacy Asset Library validation is also manual and repository-based; the form checks the repo/commit, square icon, license, and description [S28].

### 4.6 Licensing compatibility

| Component | License | Obligations / compatibility |
|---|---|---|
| Godot Engine | MIT [S88] | Include copyright/permission notice in substantial copies; no copyleft |
| godot-cpp | **MIT** [S36] | Same; the compiled extension embeds godot-cpp code, so ship its notice |
| godot-cpp-template | **Unlicense** [S42] | Public domain; no attribution required |
| GECS | **CC0-1.0** [S50] | No conditions; safe to adapt |
| OWDB | **MIT** [S46] | Notice required if code is copied; adapter-only is cleaner |
| gdext | **MPL-2.0** [S55] | File-level copyleft: modifications to MPL files must be published; larger works may be distributed under other terms. Not used by BubbleLOD |
| viksl demo | **Apache-2.0 + Commons Clause** [S45] | Commons Clause forbids selling; **do not copy** |
| Stagehand | **BSD-2-Clause + Commons Clause** [S61] | Same selling restriction; **do not copy** |
| Kaharan | **No license found** [S57] | No grant; all rights reserved by default; **do not copy** |
| Octahedral Impostor LOD | Proprietary/custom [S64] | Free with credit per the Asset Library text; not OSI-licensed; do not vendor |
| BubbleLOD | MIT [S80] | Compatible with MIT/CC0/Unlicense dependencies |

**Practical conclusion.** BubbleLOD's core dependency chain (Godot MIT, godot-cpp MIT, template Unlicense, GECS CC0, OWDB MIT) is compatible with its MIT license. The gaps are (a) the addon zip does not include godot-cpp's MIT notice, and (b) viksl/Stagehand/Kaharan are not safe to copy. This is not legal advice; have a lawyer review the final distribution if the plugin is sold.

---

## 5. Implications for BubbleLOD

### 5.1 What this research confirms

1. **The hybrid architecture is right.** Official guidance says nodes are convenient but expensive at tens of thousands, servers/MultiMesh are the scale path, and per-frame server queries stall [S18][S19]. BubbleLOD's “nodes only in the bubble, flat arrays outside, MultiMesh optional” is exactly that split.
2. **MultiMesh is the right far band, but the current update path is the slow one.** Per-instance `set_instance_transform` in a loop, no `custom_aabb`, default shadows, default static GI, and 30 Hz updates are all fixable and all matter at 100k [S15][S17][S31].
3. **godot-cpp v10 + `api_version` is the right toolchain.** No need for gdext; the pure-C staticlib seam is simpler and avoids MPL obligations [S37][S55].
4. **The custom binary save format is right.** Magic/version/size/checksum and validate-before-commit are better than `ResourceSaver` for a flat SoA blob [S30][S33][S82].
5. **The T1–T18 headless suite is stronger than the official template's CI**, which only builds [S40][S80].
6. **The niche is still open.** No store asset does simulation LOD; the closest is an unlicensed thesis project [S57][S68][S69].

### 5.2 Contradictions and corrections to current assumptions

| Current assumption (repo) | What the sources say | Action |
|---|---|---|
| “4.7.2 is the current stable” | True on 2026-12-06, but **4.8 RC 2 shipped 2026-12-04**; 4.8 stable is imminent [S1][S3][S5] | Add a 4.8 RC 2 test leg; decide whether to claim 4.8 or set `compatibility_maximum = "4.7"` |
| “Submit the same zip to the Godot Asset Library” [S81] | Legacy Library uses **repo + commit**, not a zip; the Store is the successor and takes zips [S25][S26][S28] | Rewrite publishing docs; target the Store; use the Library only if a separate repo-based entry is wanted |
| “Compatibility 4.6–4.7, icon/screenshots” [S81] | Legacy cannot express a range in one entry (one Godot version per entry); Store uses min/max per version; Store thumbnail is **16:9**, Legacy icon is **1:1 ≥128** [S26][S27][S28] | Produce both assets or choose one channel; add a 16:9 thumbnail and screenshots |
| “Web is built with the default threads=yes” [S83] | The default Godot 4 web export is **single-threaded**; template ships `.nothreads` [S23][S43] | Build `threads=no` web and add `.nothreads` keys, or document “requires Thread Support + COI headers” and test it |
| “godot-cpp 4.3 API is the right baseline” [S84] | Safe, but the manifest floor is 4.6; 4.4–4.6 APIs (e.g., `set_buffer_interpolated`) are unavailable for no audience benefit [S15][S83] | Align `api_version` with 4.6 (or lower the floor to 4.3) |
| “gdext v0.4.0” [S90] | gdext is **v0.5.6** (2026-11-22), MPL-2.0, experimental Wasm/Android/iOS [S54][S55] | Update the plan; still park it |
| “OWDB v0.6h, dev warning” [S90] | Still 0.6h, warning still present, repo active through 2026-12-01 [S47][S48] | Keep as adapter only |
| “GECS requires 4.6+” [S90] | True; v9.3.4, CC0 [S51][S52] | Keep as adapter only |
| “MSVC validation is open” [S80] | Still open; CI uses MinGW; `use_mingw` is official [S38][S82] | Validate MSVC or document MinGW-only |
| “Linux-only extension_list workaround” [S80] | The cold-import crash is upstream and cross-platform (#111645/#123658); Windows CI happens to pass without seeding [S74][S76][S86] | Seed on all OSes; treat the Linux-only recipe as incidental |
| “Manifest lists iOS/32-bit/ARM32/RV64” [S83] | Those binaries are not built or packaged, and only one target/precision variant per built platform exists [S85][S86] | Build the full matrix or generate a per-package manifest |
| “Asset Store is not mentioned” | 4.7 shipped the Store; it is the successor [S6][S25] | Add Store listing to M6 |

### 5.3 Prioritized actions

**P0 — release blockers**

1. **Fix the manifest/package platform overclaim.** Either build every architecture and target/precision variant listed in `demo/bin/bubble_lod.gdextension`, or generate the packaged manifest from the libraries actually shipped. The template's 14-target `make_build` matrix is a starting point, but it builds single precision only; add the double builds or drop the double keys. The Store explicitly requires every listed shared library to be present [S27][S41][S83][S85]. This is both a review rejection risk and a runtime failure on listed targets.
2. **Fix the Web threading mismatch.** Add a `threads=no` Web build, add `.nothreads` keys to the manifest, and smoke-test a default (single-threaded) web export with Extension Support enabled. Alternatively, document that Web requires Thread Support and COI headers, and test that path. Do not ship a threaded wasm under keys that a default export will match [S23][S24][S43].
3. **Add the Asset Store listing assets and metadata.** 16:9 thumbnail, screenshots, English description, min/max Godot version, AI usage disclosure, license file with copyright, and a zip under 1 GB with `addons/bubble_lod/` at the root [S26][S27].
4. **Make the release checklist cold-import safe.** Pre-seed `.godot/extension_list.cfg` before any `--headless --editor --quit` or `--import` on a fresh checkout; note that upstream fix #123658 is still open as of 2026-12-06 [S74][S81].
5. **Test against 4.8 RC 2 before publishing.** At minimum: class registration, the T1–T18 suite, and a 4.8 export. Check the new no-shadowing rule; BubbleLOD's 11 methods and 9 properties do not collide with `Node3D`/`Node` names (○ by inspection), but a registration smoke test is cheap [S13][S83].
6. **Validate MSVC.** Build `cpp` and `hybrid` with MSVC 2022, or explicitly document that Windows binaries are MinGW-built and MSVC is unsupported. If hybrid MSVC is desired, use the MSVC Rust target + MSVC CRT, or link `synchronization.lib`; do not mix GNU Rust with MSVC [S34][S38][S82].

**P1 — correctness and performance**

7. **Optimize the far band.** Set `custom_aabb`, `cast_shadow = OFF`, `gi_mode = DISABLED`, and a simplified far material; benchmark per-instance vs `multimesh_set_buffer`; use capacity hysteresis + `visible_instance_count`; partition the band if the all-or-none AABB or shadow pass dominates [S15][S17][S31].
8. **Address 30 Hz visual stepping.** Either interpolate far transforms per frame, or raise `api_version` to 4.6 and use `set_buffer_interpolated`; verify the visual result at 150–450 m [S15][S89].
9. **Make saves atomic.** Write to a temp path, flush/close, then `DirAccess.rename` over the target; keep the existing validate-before-commit load path [S30][S32][S82].
10. **Add third-party notices.** Include godot-cpp's MIT notice (and Godot's, if not already covered) in the addon zip; the current package only includes BubbleLOD's LICENSE/README/docs [S36][S85].
11. **Add a manifest/package consistency test.** Parse `[libraries]`, assert every path exists in the staged zip, and fail the build otherwise. This one test would have caught the iOS/32-bit/ARM32/RV64 overclaim [S83][S85].
12. **Strengthen CI.** Add a 4.8 RC 2 leg, a cold-`.godot` import test (expected to crash until #123658 lands; assert the workaround), a Web `nothreads` smoke test, an exported-project smoke test, and a license/thumbnail pre-flight [S22][S23][S74].

**P2 — polish and opportunities**

13. **Align `api_version` and `compatibility_minimum`.** Document the rule “api_version ≤ compatibility_minimum”; add a CI check. This prevents a future 4.7 API from silently loading on a 4.6 engine [S10][S37].
14. **Use `reloadable=true` only in dev builds.** It is a development convenience; release should stay `false` [S8].
15. **Consider official HLOD/visibility ranges as a complement.** `visibility_range_begin/end` + `visibility_parent` can switch between near `MeshInstance3D`s, the far MultiMesh, and impostors; it is camera-distance based, so it complements (not replaces) BubbleLOD's focus-point hysteresis [S17][S20][S66].
16. **Consider impostors as a T2 beyond 450 m.** Octahedral impostors are the cheapest credible visual for very distant crowds; the official HLOD demo and the Octahedral Impostor LOD asset are references [S64][S66].
17. **Position against Kaharan, not against ECS/streaming.** BubbleLOD's differentiator is the *handoff to real gameplay nodes* plus save/load and a tested plugin. Kaharan has no license, no Node3D bubble, and no packaging; cite it as prior art, not as a competitor to beat [S57].
18. **Publish a benchmark methodology, not just a number.** The current “0.5–1.5 ms per tick for 10k” is a repo claim (◐) [S80]. Add a reproducible headless benchmark for tick time, far-band upload, activation churn, and 100k entities; this is both a sales asset and a regression gate.
19. **Keep adapters signals-only.** GECS/OWDB/VortarisECS observe state; they never own it. This preserves the single-source-of-truth rule and avoids the OWDB node-deletion class of bugs [S48][S51][S62].

### 5.4 Suggested acceptance tests

| Test | What it asserts |
|---|---|
| `T19_FarBandBulkParity` | Bulk-buffer update produces the same transforms as the per-instance path for a fixed seed |
| `T20_FarBandRenderFlags` | `custom_aabb` is set and covers all band instances; `cast_shadow == OFF`; `gi_mode == DISABLED` |
| `T21_ManifestPackageConsistency` | Every `[libraries]` path exists in the staged addon zip; fails on iOS/32-bit/ARM32/RV64 gaps |
| `T22_WebNoThreadsLoad` | A `threads=no` wasm loads in a default (single-threaded) web export with Extension Support |
| `T23_SaveAtomicity` | Simulated crash/truncation mid-write leaves the previous save intact and loadable |
| `T24_Godot48Registration` | `BubbleLODManager` registers and the T1–T18 suite passes on 4.8 RC 2 |
| `T25_FarBand100kBudget` | 100k far instances stay under a declared tick/upload budget on a reference machine |
| `T26_ColdImport` | Documented behavior on a fresh `.godot/`; the seeded workaround passes, the unseeded path is either fixed upstream or explicitly skipped |
| `T27_StorePreflight` | Zip layout, license, 16:9 thumbnail, screenshots, AI disclosure, under 1 GB |

### 5.5 Positioning and opportunities

- **The niche is real but narrow.** “Simulation LOD with a Node3D handoff” is not on the Asset Store or the legacy Library. The nearest neighbors are chunk streaming (OWDB/Chunx), visual LOD/impostors, ECS frameworks, and crowd managers. Among the projects found here, BubbleLOD is the only one that answers “which entities are real nodes right now, and how do they hand off without losing state?” [S57][S68][S69].
- **The best early-adopter profiles** are open-world/city-builder/RTS/crowd-sim projects that need thousands of agents but only a few hundred interactive ones. The Store listing should lead with the handoff, the save/load round-trip, and the 10k demo, not with “ECS” or “streaming.”
- **The 4.8 window is an opportunity.** A 4.8-ready release while most addons still target 4.7 is a visible compatibility signal; conversely, shipping a 4.7-only binary with no `compatibility_maximum` and no 4.8 test is a support risk [S3][S13].
- **The Asset Store is beta and under-populated.** Early, well-presented simulation tooling can own the category; the Store's search currently returns visual LOD and terrain, not simulation LOD [S69]. The trade-off is beta instability and manual review [S25][S26].
- **Do not copy the Commons Clause projects.** viksl and Stagehand are excellent references but their licenses prohibit selling; BubbleLOD is MIT and can be sold. Use them for ideas, not code [S45][S61].

---

## Sources

All URLs accessed **2026-12-06**. IDs are referenced in the text as `[S#]`.

| ID | Source | URL |
|---|---|---|
| S1 | Godot download (Windows), 4.7.2, 18 Aug 2026 | https://godotengine.org/download/windows/ |
| S2 | Godot 4.7 stable archive, 18 Jun 2026 | https://godotengine.org/download/archive/4.7-stable |
| S3 | Godot 4.8 RC 2 announcement, 4 Dec 2026 | https://godotengine.org/article/release-candidate-godot-4-8-rc-2/ |
| S4 | Godot 4.8 beta 1 announcement, 15 Oct 2026 | https://godotengine.org/article/dev-snapshot-godot-4-8-beta-1/ |
| S5 | Godot release policy (4.7 docs) | https://docs.godotengine.org/en/4.7/about/release_policy.html |
| S6 | Godot 4.7 release notes | https://godotengine.org/releases/4.7/ |
| S7 | What is GDExtension? (4.7 docs) | https://docs.godotengine.org/en/4.7/engine_details/engine_api/gdextension/what_is_gdextension.html |
| S8 | The `.gdextension` file (4.7 docs) | https://docs.godotengine.org/en/4.7/engine_details/engine_api/gdextension/gdextension_file.html |
| S9 | The C interface JSON file (4.7 docs) | https://docs.godotengine.org/en/4.7/engine_details/engine_api/gdextension/gdextension_interface_json_file.html |
| S10 | About godot-cpp / version compatibility (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/scripting/cpp/about_godot_cpp.html |
| S11 | godot-cpp SCons build docs (4.7) | https://docs.godotengine.org/en/4.7/tutorials/scripting/cpp/build_system/scons.html |
| S12 | Handling compatibility breakages (4.7 docs) | https://docs.godotengine.org/en/4.7/engine_details/development/handling_compatibility_breakages.html |
| S13 | Upgrading from Godot 4.7 to 4.8 | https://docs.godotengine.org/en/latest/tutorials/migrating/upgrading_to_godot_4.8.html |
| S14 | Upgrading from Godot 4.6 to 4.7 | https://docs.godotengine.org/en/4.7/tutorials/migrating/upgrading_to_godot_4.7.html |
| S15 | MultiMesh class reference (4.7) | https://docs.godotengine.org/en/4.7/classes/class_multimesh.html |
| S16 | MultiMeshInstance3D class reference (4.7) | https://docs.godotengine.org/en/4.7/classes/class_multimeshinstance3d.html |
| S17 | GeometryInstance3D class reference (4.7) | https://docs.godotengine.org/en/4.7/classes/class_geometryinstance3d.html |
| S18 | Optimization using MultiMeshes (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/performance/using_multimesh.html |
| S19 | Optimization using Servers (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/performance/using_servers.html |
| S20 | Visibility ranges (HLOD) (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/3d/visibility_ranges.html |
| S21 | Animating thousands of fish with MultiMeshInstance3D (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/performance/vertex_animation/animating_thousands_of_fish.html |
| S22 | Command line tutorial (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/editor/command_line_tutorial.html |
| S23 | Exporting for the Web (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/export/exporting_for_web.html |
| S24 | Feature tags (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/export/feature_tags.html |
| S25 | About the Asset Store (4.7 docs) | https://docs.godotengine.org/en/4.7/community/asset_store/what_is_asset_store.html |
| S26 | Submitting to the Asset Store (4.7 docs) | https://docs.godotengine.org/en/4.7/community/asset_store/submitting_to_asset_store.html |
| S27 | Godot Asset Store guidelines | https://store.godotengine.org/guidelines/ |
| S28 | Submitting to the Asset Library (stable docs) | https://docs.godotengine.org/en/stable/community/asset_library/submitting_to_assetlib.html |
| S29 | Saving games (4.7 docs) | https://docs.godotengine.org/en/4.7/tutorials/io/saving_games.html |
| S30 | FileAccess class reference (4.7) | https://docs.godotengine.org/en/4.7/classes/class_fileaccess.html |
| S31 | RenderingServer `multimesh_set_buffer` (4.7 XML) | https://raw.githubusercontent.com/godotengine/godot/4.7-stable/doc/classes/RenderingServer.xml |
| S32 | DirAccess `rename` (4.7 XML) | https://raw.githubusercontent.com/godotengine/godot/4.7-stable/doc/classes/DirAccess.xml |
| S33 | ResourceSaver (4.7 XML) | https://raw.githubusercontent.com/godotengine/godot/4.7-stable/doc/classes/ResourceSaver.xml |
| S34 | WaitOnAddress (Microsoft Learn) | https://learn.microsoft.com/en-us/windows/win32/api/synchapi/nf-synchapi-waitonaddress |
| S35 | Rust platform support | https://doc.rust-lang.org/rustc/platform-support.html |
| S36 | godot-cpp 10.0.0-stable release | https://github.com/godotengine/godot-cpp/releases/tag/10.0.0-stable |
| S37 | godot-cpp README (v10) | https://raw.githubusercontent.com/godotengine/godot-cpp/10.0.0-stable/README.md |
| S38 | godot-cpp Windows build tool (`use_mingw`) | https://raw.githubusercontent.com/godotengine/godot-cpp/10.0.0-stable/tools/windows.py |
| S39 | godot-cpp-template repository | https://github.com/godotengine/godot-cpp-template |
| S40 | godot-cpp-template `ci.yml` | https://raw.githubusercontent.com/godotengine/godot-cpp-template/main/.github/workflows/ci.yml |
| S41 | godot-cpp-template `make_build.yml` | https://raw.githubusercontent.com/godotengine/godot-cpp-template/main/.github/workflows/make_build.yml |
| S42 | godot-cpp-template `LICENSE.md` (Unlicense) | https://raw.githubusercontent.com/godotengine/godot-cpp-template/main/LICENSE.md |
| S43 | godot-cpp-template `example.gdextension` | https://raw.githubusercontent.com/godotengine/godot-cpp-template/main/project/bin/example.gdextension |
| S44 | viksl/Godot-Navigation-Agents-Demo | https://github.com/viksl/Godot-Navigation-Agents-Demo |
| S45 | viksl demo LICENSE (Apache + Commons Clause) | https://raw.githubusercontent.com/viksl/Godot-Navigation-Agents-Demo/main/LICENSE |
| S46 | DigitallyTailored/Godot-Open-World-Database | https://github.com/DigitallyTailored/Godot-Open-World-Database |
| S47 | OWDB `plugin.cfg` (0.6h) | https://raw.githubusercontent.com/DigitallyTailored/Godot-Open-World-Database/main/addons/open-world-database/plugin.cfg |
| S48 | OWDB `readme.md` (warning + architecture) | https://raw.githubusercontent.com/DigitallyTailored/Godot-Open-World-Database/main/readme.md |
| S49 | OWDB Asset Library page (0.6h, 4.4) | https://godotengine.org/asset-library/asset/4166 |
| S50 | csprance/gecs | https://github.com/csprance/gecs |
| S51 | GECS README (4.6+, features) | https://raw.githubusercontent.com/csprance/gecs/main/README.md |
| S52 | GECS `plugin.cfg` (9.3.4) | https://raw.githubusercontent.com/csprance/gecs/main/addons/gecs/plugin.cfg |
| S53 | godot-rust/gdext | https://github.com/godot-rust/gdext |
| S54 | gdext v0.5.6 release | https://github.com/godot-rust/gdext/releases/tag/v0.5.6 |
| S55 | gdext README (MPL-2.0, experimental platforms) | https://raw.githubusercontent.com/godot-rust/gdext/master/ReadMe.md |
| S56 | gdext Changelog (v0.5.6, 4.8 tracking) | https://raw.githubusercontent.com/godot-rust/gdext/master/Changelog.md |
| S57 | Kimhauta/kaharan-simulation-core | https://github.com/Kimhauta/kaharan-simulation-core |
| S58 | SlashScreen/chunx | https://github.com/SlashScreen/chunx |
| S59 | godothub/godot-ecs | https://github.com/godothub/godot-ecs |
| S60 | 60k41p/Stagehand | https://github.com/60k41p/Stagehand |
| S61 | Stagehand LICENSE (BSD-2 + Commons Clause) | https://raw.githubusercontent.com/60k41p/Stagehand/main/LICENSE |
| S62 | VortarisECS Asset Store page (v0.4.1, MIT) | https://store.godotengine.org/asset/asdf-studio/vortaris-ecs/ |
| S63 | aleksandrovskoye/godot-rust-crowd-manager | https://github.com/aleksandrovskoye/godot-rust-crowd-manager |
| S64 | Octahedral Impostor LOD, Asset Library | https://godotengine.org/asset-library/asset/5528 |
| S65 | wojtekpil/Godot-Octahedral-Impostors | https://github.com/wojtekpil/Godot-Octahedral-Impostors |
| S66 | Visibility Ranges (HLOD) Demo, Asset Store | https://store.godotengine.org/asset/godot-foundation/visibility-ranges-hlod-demo/ |
| S67 | godot-extended-libraries/godot-lod | https://github.com/godot-extended-libraries/godot-lod |
| S68 | Asset Library search: LOD, Godot 4.7 | https://godotengine.org/asset-library/asset?filter=LOD&godot_version=4.7 |
| S69 | Asset Store search: LOD | https://store.godotengine.org/search/?query=LOD |
| S70 | Asset Store search: streaming | https://store.godotengine.org/search/?query=streaming |
| S71 | Asset Store search: ECS | https://store.godotengine.org/search/?query=ECS |
| S72 | Godot issue #111645 (headless import crash) | https://github.com/godotengine/godot/issues/111645 |
| S73 | Godot issue #111048 (headless editor doc crash) | https://github.com/godotengine/godot/issues/111048 |
| S74 | Godot PR #123658 (fix, still open) | https://github.com/godotengine/godot/pull/123658 |
| S75 | Godot issue #124853 (macOS headless import SIGSEGV) | https://github.com/godotengine/godot/issues/124853 |
| S76 | gdext issue #1711 (Windows headless import crash/workaround) | https://github.com/godot-rust/gdext/issues/1711 |
| S77 | Godot issue #77478 (`extension_list.cfg` / class cache) | https://github.com/godotengine/godot/issues/77478 |
| S78 | Godot issue #81478 (missing extension list crash) | https://github.com/godotengine/godot/issues/81478 |
| S79 | Godot issue #97900 (`extension_list.cfg` deleted) | https://github.com/godotengine/godot/issues/97900 |
| S80 | BubbleLOD README (status, CI, build/test claims) | https://github.com/sadi21863-bit/BubbleLOD/blob/main/README.md |
| S81 | BubbleLOD `docs/publishing.md` (local) | `docs/publishing.md` |
| S82 | BubbleLOD `notes/static-verification.md` (local) | `notes/static-verification.md` |
| S83 | BubbleLOD `demo/bin/bubble_lod.gdextension` (local) | `demo/bin/bubble_lod.gdextension` |
| S84 | BubbleLOD `SConstruct` (local, `api_version=4.3`) | `SConstruct` |
| S85 | BubbleLOD `scripts/package_addon.ps1` (local) | `scripts/package_addon.ps1` |
| S86 | BubbleLOD `.github/workflows/ci.yml` (local) | `.github/workflows/ci.yml` |
| S87 | BubbleLOD `rust/Cargo.toml` and `rust/src/lib.rs` (local) | `rust/Cargo.toml`, `rust/src/lib.rs` |
| S88 | Godot Engine license (MIT) | https://raw.githubusercontent.com/godotengine/godot/master/LICENSE.txt |
| S89 | Godot 4.3 `MultiMesh.xml` (API baseline check) | https://raw.githubusercontent.com/godotengine/godot/4.3-stable/doc/classes/MultiMesh.xml |
| S90 | BubbleLOD `plan/bubble_lod_plan_v2.md` (local assumptions) | `plan/bubble_lod_plan_v2.md` |

---

*End of report. No source code or other project files were modified.*
