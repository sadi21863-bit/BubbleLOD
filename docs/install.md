# Installing BubbleLOD

BubbleLOD ships as a GDExtension. There is nothing to compile and no editor plugin to enable: Godot loads the shared library when the project opens.

## Requirements

- **Godot 4.6 or newer.** Tested on 4.7.2-stable; also verified on 4.6-stable and 4.8-stable.
- A 3D project (`Node3D`). 2D scenes are not supported.
- One of the shipped platforms: Windows x86_64, Linux x86_64, macOS universal (x86_64 + arm64), Android arm64, Web wasm32 (single-threaded).

## Install from the release zip

1. Download `bubble_lod-addon.zip` from the [latest release](https://github.com/sadi21863-bit/BubbleLOD/releases/latest).
2. Unzip it. The archive contains a single top-level directory, `addons/bubble_lod`.
3. Copy that directory into your Godot project so the layout is:

   ```text
   your_project/
     project.godot
     addons/
       bubble_lod/
         bubble_lod.gdextension
         windows/  linux/  macos/  android/  web/
         docs/  LICENSE.md  README.md  THIRD_PARTY_NOTICES.md
   ```

4. Reload the project in Godot (**Project → Reload Current Project**), or restart the editor.
5. Verify: **Add Child Node** → search for `BubbleLODManager`.

The zip contains both `template_debug` and `template_release` libraries. The editor loads the debug library; exported games load the release library. You do not need to choose.

## Upgrading

Replace the whole `addons/bubble_lod` directory with the new one. The `.gdextension` manifest and the libraries must come from the same release; mixing them can leave Godot looking for a file that is not there.

## Uninstalling

Delete `addons/bubble_lod`. Any scene that still references a `BubbleLODManager` node will lose that node type, so remove the node first if you plan to reopen the scene.

## Building from source

If there is no prebuilt library for your platform, or you want the optional Rust core, see the [Building section](https://github.com/sadi21863-bit/BubbleLOD#building) in the repository README. Source builds are written to `demo/bin/<platform>/`, which is what `demo/bin/bubble_lod.gdextension` points at.

## Troubleshooting

- **`BubbleLODManager` does not appear in Create New Node.** Reload the project; Godot scans `.gdextension` files on project load. If it still does not appear, check the editor's Output panel for a load error and confirm the platform directory for your OS exists in `addons/bubble_lod/`.
- **The editor reports a missing library.** The editor is a single-precision debug build and resolves keys such as `windows.x86_64.single.debug`. A `double` or release-only build will not load; use the debug library from the zip.
- **The class works in the editor but not in an export.** Exports load the release library. Keep both variants in the project when you export.
- **Web export fails to load the extension.** The shipped web library is single-threaded (`.nothreads`). A threaded web export needs a separately built threaded library, which is not part of the release.
- **An entity's node disappears.** Active nodes are authoritative. Deleting or reparenting a pooled node is treated as external deletion; the entity returns to the frozen tier and is re-activated later from its stored transform.
