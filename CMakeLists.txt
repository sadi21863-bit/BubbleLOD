# Using the same minimum as the godot-cpp project
cmake_minimum_required(VERSION 3.17)

# Silence unused variable warning when specified from toolchain
if(CMAKE_C_COMPILER)
endif()

set(LIBNAME "bubble_lod") # "The name of the library"
set(GODOT_PROJECT_DIR "demo" CACHE STRING "The directory of a Godot project folder")

# NOTE: this CMake build only supports the default `simulation_profile=cpp` build
# (C++ extension only). The optional `hybrid` profile, which additionally builds
# the Rust core in rust/ and links it statically, is wired up in SConstruct only;
# use `scons simulation_profile=hybrid` to build it.

# Make sure all the dependencies are satisfied
find_package(Python3 3.4 REQUIRED)
find_program(GIT git REQUIRED)

# Keep the CMake path on the same conservative GDExtension API baseline as
# SConstruct's `api_version: 4.3`; godot-cpp's CMake generator has no default.
set(GODOTCPP_API_VERSION "4.3" CACHE STRING "Godot GDExtension API baseline")

# Ensure godot-cpp submodule has been updated
if(NOT EXISTS "${CMAKE_CURRENT_LIST_DIR}/godot-cpp/src")
    message(NOTICE "godot-cpp bindings source not found")
    message(NOTICE "initializing/updating the godot-cpp submodule...")

    # update the c++ bindings submodule to populate it with the necessary source for the library
    # RESULT_VARIABLE is used instead of COMMAND_ERROR_IS_FATAL (CMake 3.19+)
    # so this file keeps the CMake 3.17 floor shared with godot-cpp.
    execute_process(
        COMMAND git submodule update --init godot-cpp
        WORKING_DIRECTORY ${CMAKE_CURRENT_LIST_DIR}
        RESULT_VARIABLE GIT_SUBMODULE_RESULT
        OUTPUT_VARIABLE GIT_SUBMODULE_OUTPUT
        ERROR_VARIABLE GIT_SUBMODULE_ERROR
    )
    if(NOT "${GIT_SUBMODULE_RESULT}" STREQUAL "0")
        message(FATAL_ERROR
            "Failed to initialize the godot-cpp submodule (git result: ${GIT_SUBMODULE_RESULT}).\n"
            "${GIT_SUBMODULE_OUTPUT}${GIT_SUBMODULE_ERROR}")
    endif()
endif()
add_subdirectory(godot-cpp SYSTEM)

# When compiling for emscripten, this toolchainhack needs to be included.
# set(CMAKE_PROJECT_<project-name>_INCLUDE ${godot-cpp_SOURCE_DIR}/cmake/emsdkHack.cmake)

# Create the gen directory at configure time so IDEs can see generated headers immediately after generate_bindings
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/godot-cpp/gen/include")

# Add godot-cpp's module path and include the exported functions.
# This is made available for documentation generation
set(CMAKE_MODULE_PATH "${CMAKE_MODULE_PATH};${godot-cpp_SOURCE_DIR}/cmake")
include(GodotCPPModule)

# The godot-cpp target has some of useful properties attached that can be retrieved like so.
get_target_property(GODOTCPP_SUFFIX godot::cpp GODOTCPP_SUFFIX)
get_target_property(GODOTCPP_PLATFORM godot::cpp GODOTCPP_PLATFORM)

# Now we can specify our own project which will inherit any global cmake properties or variables that have been defined.
project(bubble_lod
    VERSION 1.0
    DESCRIPTION "Simulation-LOD / proximity bubble GDExtension for Godot 4.7."
    LANGUAGES CXX
)

add_library(${LIBNAME} SHARED)

target_sources(${LIBNAME}
    PRIVATE
    src/register_types.cpp
    src/register_types.h
    src/bubble_lod_config.h
    src/sim_state.cpp
    src/sim_state.h
    src/bubble_lod_manager.cpp
    src/bubble_lod_manager.h
)

# Fetch a list of the xml files to use for documentation and add to our target
file(GLOB_RECURSE DOC_XML LIST_DIRECTORIES NO CONFIGURE_DEPENDS "${PROJECT_SOURCE_DIR}/doc_classes/*.xml")

# conditionally add doc data to compile output
if(DOC_XML)
    if(GODOTCPP_TARGET MATCHES "editor|template_debug")
        target_doc_sources(${LIBNAME} "${DOC_XML}")
    endif()
endif()

target_link_libraries(${LIBNAME} PRIVATE godot-cpp)

# Require at least C++17 for this target
set_property(TARGET ${LIBNAME} PROPERTY CXX_STANDARD 17)

set_target_properties(${LIBNAME}
    PROPERTIES
    # The generator expression here prevents msvc from adding a Debug or Release subdir.
    RUNTIME_OUTPUT_DIRECTORY "$<1:${PROJECT_SOURCE_DIR}/bin/${GODOTCPP_PLATFORM}>"

    # Use the platform default prefix (empty on Windows, "lib" on Unix) so the
    # output name matches both SCons and the paths in demo/bin/bubble_lod.gdextension.
    # NOTE: macOS universal CMake builds still include ".universal" in
    # GODOTCPP_SUFFIX; use the SCons build (which strips it) for those.
    OUTPUT_NAME "${LIBNAME}${GODOTCPP_SUFFIX}"
)

set(GODOT_PROJECT_BINARY_DIR "${PROJECT_SOURCE_DIR}/${GODOT_PROJECT_DIR}/bin/${GODOTCPP_PLATFORM}")

add_custom_command(TARGET ${LIBNAME} POST_BUILD
    COMMAND ${CMAKE_COMMAND} -E make_directory "${GODOT_PROJECT_BINARY_DIR}"
    COMMAND ${CMAKE_COMMAND} -E copy "$<TARGET_FILE:${LIBNAME}>" "${GODOT_PROJECT_BINARY_DIR}/$<TARGET_FILE_NAME:${LIBNAME}>"
)
