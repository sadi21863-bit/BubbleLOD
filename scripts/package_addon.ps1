#requires -Version 5.1
<#
.SYNOPSIS
    Package the built hybrid_sim extension as an Asset Library-style addon zip.

.DESCRIPTION
    Produces dist/hybrid_sim-addon-<platform>.zip containing:

        addons/hybrid_sim/hybrid_sim.gdextension
        addons/hybrid_sim/<platform>/...
        addons/hybrid_sim/LICENSE.md
        addons/hybrid_sim/README.md
        addons/hybrid_sim/docs/...

    Build the library first (see README) so demo/bin/<platform>/ exists. The
    script copies only platform directories that are present; missing platforms
    are reported as warnings. `-Platform all` packages every built platform in
    one zip.

.PARAMETER Platform
    windows, linux, macos, android, web, or all (default).

.PARAMETER OutputDir
    Output directory relative to the repository root (default: dist).

.EXAMPLE
    .\scripts\package_addon.ps1 -Platform windows
#>
param(
    [ValidateSet("all", "windows", "linux", "macos", "android", "web")]
    [string]$Platform = "all",

    [string]$OutputDir = "dist"
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repoRoot "demo/bin/hybrid_sim.gdextension"
if (-not (Test-Path -LiteralPath $manifest)) {
    throw "Missing $manifest. Build the extension first."
}

$outputRoot = Join-Path $repoRoot $OutputDir
$stageRoot = Join-Path $outputRoot "package"
$addonDir = Join-Path $stageRoot "addons/hybrid_sim"

if (Test-Path -LiteralPath $stageRoot) {
    Remove-Item -LiteralPath $stageRoot -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $addonDir | Out-Null

Copy-Item -LiteralPath $manifest -Destination (Join-Path $addonDir "hybrid_sim.gdextension")
Copy-Item -LiteralPath (Join-Path $repoRoot "LICENSE.md") -Destination $addonDir
Copy-Item -LiteralPath (Join-Path $repoRoot "README.md") -Destination $addonDir
Copy-Item -LiteralPath (Join-Path $repoRoot "docs") -Destination $addonDir -Recurse

$requested = if ($Platform -eq "all") {
    @("windows", "linux", "macos", "android", "web")
} else {
    @($Platform)
}

$copied = @()
foreach ($name in $requested) {
    $source = Join-Path $repoRoot "demo/bin/$name"
    if (-not (Test-Path -LiteralPath $source)) {
        Write-Warning "No build directory for '$name'; skipping."
        continue
    }
    Copy-Item -LiteralPath $source -Destination (Join-Path $addonDir $name) -Recurse
    $copied += $name
}

if ($copied.Count -eq 0) {
    throw "No platform build directories were found under demo/bin/."
}

$suffix = if ($Platform -eq "all") { "" } else { "-$Platform" }
$zipPath = Join-Path $outputRoot "hybrid_sim-addon$suffix.zip"
if (Test-Path -LiteralPath $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}
Compress-Archive -Path (Join-Path $stageRoot "*") -DestinationPath $zipPath

Write-Host ("Packaged {0} ({1}) -> {2}" -f $Platform, ($copied -join ", "), $zipPath) -ForegroundColor Green
