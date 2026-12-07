#!/usr/bin/env python
import os
import shutil
import subprocess
import sys

from methods import print_error
from SCons.Variables import EnumVariable


libname = "bubble_lod"
projectdir = "demo"

localEnv = Environment(tools=["default"], PLATFORM="")

# Build profiles can be used to decrease compile times.
# You can either specify "disabled_classes", OR
# explicitly specify "enabled_classes" which disables all other classes.
# Modify the example file as needed and uncomment the line below or
# manually specify the build_profile parameter when running SCons.

# localEnv["build_profile"] = "build_profile.json"

customs = ["custom.py"]
customs = [os.path.abspath(path) for path in customs]

opts = Variables(customs, ARGUMENTS)
opts.Add(
    EnumVariable(
        key="simulation_profile",
        help="Which simulation backend is linked into the library: 'cpp' builds"
        " the C++-only default profile, 'hybrid' additionally builds the Rust"
        " core in rust/Cargo.toml and links it statically.",
        default="cpp",
        allowed_values=["cpp", "hybrid"],
    )
)
opts.Update(localEnv)

Help(opts.GenerateHelpText(localEnv))

# `simulation_profile` is this project's option, not a godot-cpp option.
# Remove it from the shared ARGUMENTS before delegating to godot-cpp so its
# "unknown SCons variables" warning does not fire; localEnv keeps the value.
simulation_profile = localEnv["simulation_profile"]
ARGUMENTS.pop("simulation_profile", None)

env = localEnv.Clone()

if not (os.path.isdir("godot-cpp") and os.listdir("godot-cpp")):
    print_error("""godot-cpp is not available within this folder, as Git submodules haven't been initialized.
Run the following command to download godot-cpp:

    git submodule update --init --recursive""")
    sys.exit(1)

env = SConscript("godot-cpp/SConstruct", {"api_version": 4.3, "env": env, "customs": customs})
# `api_version` is the godot-cpp API description used to generate bindings.
# The manifest declares compatibility_minimum=4.6; targeting 4.3 is deliberate:
# the extension only uses 4.3-era APIs, and the same library loads on 4.7.2 and
# 4.8 RC 2. Raise this to 4.6 only when adopting a 4.4-4.6 API.

# Build the extension with a clone. Applying profile-specific defines or link
# libraries to the shared godot-cpp environment changes its object signatures
# and forces a full godot-cpp rebuild on every profile switch; the clone keeps
# godot-cpp's environment (and cache) stable.
app_env = env.Clone()
app_env.Append(CPPPATH=["src/"])

# Simulation profiles.
# "cpp" (default, profile value 1 as defined in the header): the C++ extension only.
# "hybrid" (profile value 2): additionally builds the Rust core static library
# from rust/Cargo.toml and links it into the extension together with the Rust
# runtime libraries required per platform.
if simulation_profile == "hybrid":
    cargo = shutil.which("cargo")
    if cargo is None:
        print_error("simulation_profile=hybrid requires the Rust toolchain, but 'cargo' was not found on PATH.")
        print_error("Install Rust 1.85+ (see https://rustup.rs) or build with the default simulation_profile=cpp.")
        sys.exit(1)

    cargo_cmd = [cargo, "build", "--release", "--manifest-path=rust/Cargo.toml"]
    print("Building Rust core static library: " + " ".join(cargo_cmd))
    # SConstruct is exec'd by SCons, so `__file__` is not defined; Dir("#") is
    # the top-level project directory regardless of the invocation directory.
    cargo_exit = subprocess.call(cargo_cmd, cwd=Dir("#").abspath)
    if cargo_exit != 0:
        print_error("cargo build failed with exit code {}.".format(cargo_exit))
        sys.exit(cargo_exit)

    app_env.Append(LIBPATH=["rust/target/release"])
    app_env.Append(LIBS=["bubble_lod_core"])

    # Runtime libraries required by the Rust standard library on each platform.
    rust_runtime_libs = {
        "windows": ["advapi32", "bcrypt", "kernel32", "ntdll", "synchronization", "userenv", "ws2_32"],
        "linux": ["pthread", "dl"],
        "macos": [],
    }
    app_env.Append(LIBS=rust_runtime_libs.get(app_env["platform"], []))

    # BUBBLE_LOD_ACTIVE_PROFILE: 1 = cpp (default), 2 = hybrid (Rust core linked in).
    app_env.Append(CPPDEFINES=["BUBBLE_LOD_ACTIVE_PROFILE=2"])

sources = Glob("src/*.cpp")

if app_env["target"] in ["editor", "template_debug"]:
    doc_sources = Glob("doc_classes/*.xml")
    if doc_sources:
        try:
            doc_data = app_env.GodotCPPDocData("src/gen/doc_data.gen.cpp", source=doc_sources)
            sources.append(doc_data)
        except AttributeError:
            print("Not including class reference as we're targeting a pre-4.3 baseline.")

# .dev doesn't inhibit compatibility, so we don't need to key it.
# .universal just means "compatible with all relevant arches" so we don't need to key it.
suffix = app_env['suffix'].replace(".dev", "").replace(".universal", "")

lib_filename = "{}{}{}{}".format(app_env.subst('$SHLIBPREFIX'), libname, suffix, app_env.subst('$SHLIBSUFFIX'))

library = app_env.SharedLibrary(
    "bin/{}/{}".format(app_env['platform'], lib_filename),
    source=sources,
)

copy = app_env.Install("{}/bin/{}/".format(projectdir, app_env["platform"]), library)

default_args = [library, copy]
Default(*default_args)
