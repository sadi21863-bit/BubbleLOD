#requires -Version 5.1
<#
.SYNOPSIS
    Package the built bubble_lod extension as an Asset Library-style addon zip.

.DESCRIPTION
    Produces dist/bubble_lod-addon-<platform>.zip containing:

        addons/bubble_lod/bubble_lod.gdextension
        addons/bubble_lod/<platform>/...
        addons/bubble_lod/LICENSE.md
        addons/bubble_lod/README.md
        addons/bubble_lod/docs/api.md
        addons/bubble_lod/docs/architecture.md

    Build the library first (see README) so demo/bin/<platform>/ exists. The
    script copies only platform directories that are present; missing platforms
    are reported as warnings. `-Platform all` packages every built platform in
    one zip.

.PARAMETER Platform
    windows, linux, macos, ios, android, web, or all (default).

.PARAMETER OutputDir
    Output directory relative to the repository root (default: dist).

.EXAMPLE
    .\scripts\package_addon.ps1 -Platform windows
#>
param(
    [ValidateSet("all", "windows", "linux", "macos", "ios", "android", "web")]
    [string]$Platform = "all",

    [string]$OutputDir = "dist"
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repoRoot "demo/bin/bubble_lod.gdextension"
if (-not (Test-Path -LiteralPath $manifest)) {
    throw "Missing $manifest. Build the extension first."
}

$outputRoot = Join-Path $repoRoot $OutputDir
$stageRoot = Join-Path $outputRoot "package"
$addonDir = Join-Path $stageRoot "addons/bubble_lod"

if (Test-Path -LiteralPath $stageRoot) {
    Remove-Item -LiteralPath $stageRoot -Recurse -Force
}
New-Item -ItemType Directory -Force -Path $addonDir | Out-Null

Copy-Item -LiteralPath (Join-Path $repoRoot "LICENSE.md") -Destination $addonDir
Copy-Item -LiteralPath (Join-Path $repoRoot "THIRD_PARTY_NOTICES.md") -Destination $addonDir
Copy-Item -LiteralPath (Join-Path $repoRoot "README.md") -Destination $addonDir
# Publisher-facing docs (publishing.md, asset-store-listing.md) stay out of the
# user-facing addon zip.
$addonDocs = Join-Path $addonDir "docs"
New-Item -ItemType Directory -Force -Path $addonDocs | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot "docs/api.md") -Destination $addonDocs
Copy-Item -LiteralPath (Join-Path $repoRoot "docs/architecture.md") -Destination $addonDocs

$requested = if ($Platform -eq "all") {
    @("windows", "linux", "macos", "ios", "android", "web")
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

# Runtime shared libraries are all that belong in the addon; drop import
# libraries and linker debris left by the build.
Get-ChildItem -LiteralPath $addonDir -Recurse -File |
    Where-Object { $_.Extension -in @(".a", ".lib", ".exp", ".pdb") } |
    Remove-Item -Force

# The repository manifest advertises every platform/variant a user might
# build. The Asset Store requires every library listed in the manifest to be
# present in the download, so write a filtered manifest containing only the
# entries that were actually copied into this package.
$libraryDir = Join-Path $repoRoot "demo/bin"
$manifestLines = Get-Content -LiteralPath $manifest
$filtered = New-Object System.Collections.Generic.List[string]
$inLibraries = $false
$kept = 0
$dropped = 0
foreach ($line in $manifestLines) {
    if ($line -match '^\s*\[([^\]]+)\]\s*$') {
        $inLibraries = ($matches[1].Trim() -eq "libraries")
        $filtered.Add($line)
        continue
    }

    if ($inLibraries -and $line -match '^\s*([A-Za-z0-9_.]+)\s*=\s*"([^"]+)"\s*$') {
        $key = $matches[1]
        $relative = $matches[2] -replace '^\./', ''
        $platformName = $key.Split('.')[0]
        $candidate = Join-Path $libraryDir $relative
        if (($copied -contains $platformName) -and (Test-Path -LiteralPath $candidate)) {
            $filtered.Add($line)
            $kept++
        } else {
            $dropped++
        }
        continue
    }

    $filtered.Add($line)
}

if ($kept -eq 0) {
    throw "The filtered manifest contains no libraries; check -Platform and the built files."
}

$manifestDest = Join-Path $addonDir "bubble_lod.gdextension"
[System.IO.File]::WriteAllLines($manifestDest, $filtered, (New-Object System.Text.UTF8Encoding($false)))
Write-Host ("Manifest: kept {0} library entries, dropped {1} unbuilt entries." -f $kept, $dropped)

$suffix = if ($Platform -eq "all") { "" } else { "-$Platform" }
$zipPath = Join-Path $outputRoot "bubble_lod-addon$suffix.zip"
if (Test-Path -LiteralPath $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}
Compress-Archive -Path (Join-Path $stageRoot "*") -DestinationPath $zipPath

Write-Host ("Packaged {0} ({1}) -> {2}" -f $Platform, ($copied -join ", "), $zipPath) -ForegroundColor Green
