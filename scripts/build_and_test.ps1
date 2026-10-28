#requires -Version 5.1
<#
.SYNOPSIS
    Build the hybrid_sim GDExtension and run the headless acceptance suite.

.DESCRIPTION
    Windows-only convenience wrapper around the two commands documented in the
    README:

        python -m SCons target=<template_debug|template_release> platform=windows precision=single
        <godot> --path demo --headless --script res://test/run_tests.gd

    The official Godot editor is a single-precision build with debug features,
    so `precision=single` + `target=template_debug` is the combination that the
    editor actually loads (`windows.x86_64.single.debug` in
    demo/bin/hybrid_sim.gdextension). Use -Configuration release only when you
    intend to test an exported template build.

.PARAMETER Configuration
    debug (default) maps to target=template_debug, release to template_release.

.PARAMETER SimulationProfile
    cpp (default) builds the C++ tick; hybrid additionally builds and links the
    Rust core from rust/Cargo.toml (requires cargo on PATH).

.PARAMETER Godot
    Path to a Godot 4.7 executable. Defaults to $env:GODOT_BIN, then `godot` on
    PATH.

.PARAMETER SkipTests
    Build only.

.EXAMPLE
    .\scripts\build_and_test.ps1

.EXAMPLE
    .\scripts\build_and_test.ps1 -Godot 'C:\Tools\Godot_v4.7.2-stable_win64.exe'

.EXAMPLE
    .\scripts\build_and_test.ps1 -SimulationProfile hybrid -SkipTests
#>
[CmdletBinding()]
param(
    [ValidateSet('debug', 'release')]
    [string]$Configuration = 'debug',

    [ValidateSet('cpp', 'hybrid')]
    [string]$SimulationProfile = 'cpp',

    [string]$Godot = $env:GODOT_BIN,

    [switch]$SkipTests
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    if (-not (Get-Command python -ErrorAction SilentlyContinue)) {
        throw 'python was not found on PATH. Install Python 3 and SCons (python -m pip install --user scons).'
    }

    & python -c 'import SCons' 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw 'SCons is not importable. Install it with: python -m pip install --user scons'
    }

    if (-not (Test-Path 'godot-cpp/SConstruct')) {
        throw 'godot-cpp submodule is missing. Run: git submodule update --init --recursive'
    }

    $target = if ($Configuration -eq 'debug') { 'template_debug' } else { 'template_release' }
    $sconsArgs = @(
        '-m', 'SCons',
        "target=$target",
        'platform=windows',
        'precision=single',
        "simulation_profile=$SimulationProfile"
    )

    Write-Host ('> python ' + ($sconsArgs -join ' ')) -ForegroundColor Cyan
    & python @sconsArgs
    if ($LASTEXITCODE -ne 0) {
        throw "scons failed with exit code $LASTEXITCODE."
    }

    if ($SkipTests) {
        Write-Host 'Build OK (tests skipped).' -ForegroundColor Green
        return
    }

    if (-not $Godot) {
        $candidate = Get-Command godot -ErrorAction SilentlyContinue
        if ($candidate) {
            $Godot = $candidate.Source
        }
    }
    if (-not $Godot -or -not (Test-Path -LiteralPath $Godot)) {
        throw 'Godot 4.7 executable not found. Pass -Godot <path> or set the GODOT_BIN environment variable.'
    }

    Write-Host ("> $Godot --path demo --headless --script res://test/run_tests.gd") -ForegroundColor Cyan
    & $Godot --path demo --headless --script res://test/run_tests.gd
    if ($LASTEXITCODE -ne 0) {
        throw "headless test suite failed with exit code $LASTEXITCODE."
    }

    Write-Host 'Build + headless tests OK.' -ForegroundColor Green
}
finally {
    Pop-Location
}
