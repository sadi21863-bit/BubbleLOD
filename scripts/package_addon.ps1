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
        addons/bubble_lod/docs/install.md
        addons/bubble_lod/docs/performance.md

    Build the library first (see README) so demo/bin/<platform>/ exists. The
    script copies only platform directories that are present; missing platforms
    are reported as warnings. `-Platform all` packages every built platform in
    one zip.

    The packaged README is the user-facing part of the repository README: it is
    cut at the `addon-readme-end` marker and the Screenshots section is removed,
    because the images live in demo/ and are not part of the addon. Before the
    zip is written, validate_addon_markdown_links.py checks every shipped
    Markdown file for supported inline relative links/images and fails packaging
    if any target is missing.

    Any previous final ZIP for the requested platform is removed before work
    starts. Compression writes to a temporary ZIP beside the final path, which
    is moved into place only after success; failures remove both temporary and
    final output so a stale/partial ZIP cannot be mistaken for a new package.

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

$outputRoot = Join-Path $repoRoot $OutputDir
$stageRoot = Join-Path $outputRoot "package"
$addonDir = Join-Path $stageRoot "addons/bubble_lod"
$suffix = if ($Platform -eq "all") { "" } else { "-$Platform" }
$zipPath = Join-Path $outputRoot "bubble_lod-addon$suffix.zip"
$tempZipPath = Join-Path $outputRoot ("bubble_lod-addon$suffix.tmp-" + [Guid]::NewGuid().ToString("N") + ".zip")

try {
    # Never leave a stale package that could be mistaken for this run's output.
    # This runs before the manifest precondition so that even a missing build
    # cannot leave an older ZIP behind looking like this run's result.
    if (Test-Path -LiteralPath $zipPath) {
        Remove-Item -LiteralPath $zipPath -Force
    }

    if (-not (Test-Path -LiteralPath $manifest)) {
        throw "Missing $manifest. Build the extension first."
    }

    if (Test-Path -LiteralPath $stageRoot) {
        Remove-Item -LiteralPath $stageRoot -Recurse -Force
    }
    New-Item -ItemType Directory -Force -Path $addonDir | Out-Null

    Copy-Item -LiteralPath (Join-Path $repoRoot "LICENSE.md") -Destination $addonDir
    Copy-Item -LiteralPath (Join-Path $repoRoot "THIRD_PARTY_NOTICES.md") -Destination $addonDir

    # Ship a user-facing README. The repository README continues with build,
    # packaging and CI instructions that reference files the addon does not contain,
    # so everything after the marker is dropped. The screenshots live in demo/ and
    # are dropped with their section.
    $readmeLines = @(Get-Content -LiteralPath (Join-Path $repoRoot "README.md") -Encoding UTF8)
    $marker = [Array]::IndexOf($readmeLines, "<!-- addon-readme-end -->")
    if ($marker -lt 0) {
        throw "README.md is missing the '<!-- addon-readme-end -->' marker."
    }
    $userFacing = New-Object System.Collections.Generic.List[string]
    $skipSection = $false
    for ($i = 0; $i -lt $marker; $i++) {
        $line = $readmeLines[$i]
        if ($line -eq "## Screenshots") {
            $skipSection = $true
            continue
        }
        if ($skipSection) {
            if ($line -match '^## ') {
                $skipSection = $false
            } else {
                continue
            }
        }
        # Images live in demo/ and are not part of the addon.
        if ($line -match '^!?\[') {
            continue
        }
        $userFacing.Add($line)
    }
    $userFacing.Add("")
    $userFacing.Add("---")
    $userFacing.Add("")
    $userFacing.Add("Source, issue tracker and release builds: https://github.com/sadi21863-bit/BubbleLOD")
    $userFacing.Add("Build instructions, tests and contributor documentation are in the repository.")
    $readmeDest = Join-Path $addonDir "README.md"
    [System.IO.File]::WriteAllLines($readmeDest, $userFacing, (New-Object System.Text.UTF8Encoding($false)))

    # Publisher-facing docs (publishing.md, asset-store-listing.md) stay out of the
    # user-facing addon zip.
    $addonDocs = Join-Path $addonDir "docs"
    New-Item -ItemType Directory -Force -Path $addonDocs | Out-Null
    Copy-Item -LiteralPath (Join-Path $repoRoot "docs/api.md") -Destination $addonDocs
    Copy-Item -LiteralPath (Join-Path $repoRoot "docs/architecture.md") -Destination $addonDocs
    Copy-Item -LiteralPath (Join-Path $repoRoot "docs/install.md") -Destination $addonDocs
    Copy-Item -LiteralPath (Join-Path $repoRoot "docs/performance.md") -Destination $addonDocs
    Copy-Item -LiteralPath (Join-Path $repoRoot "docs/quickstart.md") -Destination $addonDocs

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

    $validator = Join-Path $repoRoot "scripts/validate_addon_markdown_links.py"
    if (-not (Test-Path -LiteralPath $validator)) {
        throw "Missing packaged Markdown link validator: $validator"
    }
    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) {
        throw "Python 3 is required to validate packaged Markdown links (python was not found on PATH)."
    }
    Write-Host "Validating packaged Markdown links..."
    & $python.Source $validator $addonDir
    if ($LASTEXITCODE -ne 0) {
        throw "Packaged Markdown link validation failed (exit $LASTEXITCODE)."
    }

    if (Test-Path -LiteralPath $tempZipPath) {
        Remove-Item -LiteralPath $tempZipPath -Force
    }
    Compress-Archive -Path (Join-Path $stageRoot "*") -DestinationPath $tempZipPath -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $tempZipPath)) {
        throw "Compress-Archive did not create temporary package: $tempZipPath"
    }
    Move-Item -LiteralPath $tempZipPath -Destination $zipPath -Force
    Write-Host ("Packaged {0} ({1}) -> {2}" -f $Platform, ($copied -join ", "), $zipPath) -ForegroundColor Green
} catch {
    if (Test-Path -LiteralPath $tempZipPath) {
        Remove-Item -LiteralPath $tempZipPath -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $zipPath) {
        Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
    }
    throw
} finally {
    if (Test-Path -LiteralPath $tempZipPath) {
        Remove-Item -LiteralPath $tempZipPath -Force -ErrorAction SilentlyContinue
    }
}
