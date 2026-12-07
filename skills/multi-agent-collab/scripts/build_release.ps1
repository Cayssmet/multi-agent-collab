[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutDir,

    [Parameter(Mandatory = $false)]
    [ValidateSet("all", "plugin", "agensi")]
    [string]$Format = "all"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$sourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$skillSrc = Join-Path $sourceRoot "skills\multi-agent-collab"
$manifestPath = Join-Path $sourceRoot "plugin.json"
$manifest = [System.IO.File]::ReadAllText($manifestPath, $utf8NoBom) | ConvertFrom-Json
$pkgName = [string]$manifest.name
$pkgVer = [string]$manifest.version

if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $sourceRoot "dist"
}
if (-not (Test-Path -LiteralPath $OutDir)) {
    New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
}

function New-PosixZipFromFolder {
    param(
        [string]$StageParent,
        [string]$ZipPath
    )
    if (Test-Path -LiteralPath $ZipPath) { Remove-Item -LiteralPath $ZipPath -Force }
    $zip = [System.IO.Compression.ZipFile]::Open($ZipPath, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        $prefix = $StageParent.TrimEnd('\') + '\'
        $count = 0
        Get-ChildItem -LiteralPath $StageParent -Recurse -File | Sort-Object FullName | ForEach-Object {
            $relPosix = $_.FullName.Substring($prefix.Length).Replace('\', '/')
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                $zip,
                $_.FullName,
                $relPosix,
                [System.IO.Compression.CompressionLevel]::Optimal
            )
            $count++
        }
        return $count
    } finally {
        $zip.Dispose()
    }
}

$built = New-Object System.Collections.Generic.List[string]

# 1. Full Portable Plugin Bundle (GitHub Release / Antigravity / Setup Control Center)
if ($Format -in @("all", "plugin")) {
    $zipPath = Join-Path $OutDir "${pkgName}-v${pkgVer}.zip"
    $stageParent = Join-Path $env:TEMP ("stage_plugin_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    $stageRoot = Join-Path $stageParent $pkgName
    New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null
    try {
        foreach ($f in @("plugin.json", "README.md", "README.zh-CN.md", "CHANGELOG.md", "LICENSE", "Setup.exe", "setup.cmd")) {
            $src = Join-Path $sourceRoot $f
            if (Test-Path -LiteralPath $src) {
                Copy-Item -LiteralPath $src -Destination (Join-Path $stageRoot $f) -Force
            }
        }
        Copy-Item -LiteralPath (Join-Path $sourceRoot "skills") -Destination (Join-Path $stageRoot "skills") -Recurse -Force
        foreach ($extraDir in @("rules", "assets", "tests")) {
            $dSrc = Join-Path $sourceRoot $extraDir
            if (Test-Path -LiteralPath $dSrc) {
                Copy-Item -LiteralPath $dSrc -Destination (Join-Path $stageRoot $extraDir) -Recurse -Force
            }
        }
        $n = New-PosixZipFromFolder -StageParent $stageParent -ZipPath $zipPath
        Write-Output "[RELEASE OK] Plugin bundle : $zipPath ($n POSIX entries)"
        [void]$built.Add($zipPath)
    } finally {
        if (Test-Path -LiteralPath $stageParent) { Remove-Item -LiteralPath $stageParent -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

# 2. Open Agent Skills Standard Bundle (Agensi.io / Claude Code / Codex / Cursor)
if ($Format -in @("all", "agensi")) {
    $agensiZip = Join-Path $OutDir "agensi-${pkgName}-v${pkgVer}.zip"
    $stageParent = Join-Path $env:TEMP ("stage_agensi_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
    $stageRoot = Join-Path $stageParent $pkgName
    New-Item -ItemType Directory -Path (Join-Path $stageRoot "scripts") -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $stageRoot "templates") -Force | Out-Null
    try {
        Copy-Item -LiteralPath (Join-Path $skillSrc "SKILL.md") -Destination (Join-Path $stageRoot "SKILL.md") -Force
        Copy-Item -LiteralPath (Join-Path $sourceRoot "LICENSE") -Destination (Join-Path $stageRoot "LICENSE") -Force

        Get-ChildItem -LiteralPath (Join-Path $skillSrc "scripts") -Recurse -File | ForEach-Object {
            if ($_.Name -in @("build_release.ps1", "build_launcher.ps1")) { return }
            $rel = $_.FullName.Substring((Join-Path $skillSrc "scripts").TrimEnd('\').Length + 1)
            $dest = Join-Path (Join-Path $stageRoot "scripts") $rel
            $dp = Split-Path -Parent $dest
            if (-not (Test-Path -LiteralPath $dp)) { New-Item -ItemType Directory -Path $dp -Force | Out-Null }
            Copy-Item -LiteralPath $_.FullName -Destination $dest -Force
        }
        $icoSrc = Join-Path $skillSrc "assets\app.ico"
        if (Test-Path -LiteralPath $icoSrc) {
            $assetsDest = Join-Path $stageRoot "assets"
            New-Item -ItemType Directory -Path $assetsDest -Force | Out-Null
            Copy-Item -LiteralPath $icoSrc -Destination (Join-Path $assetsDest "app.ico") -Force
        }
        Get-ChildItem -LiteralPath (Join-Path $skillSrc "templates") | ForEach-Object {
            Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $stageRoot "templates") -Recurse -Force
        }

        $n = New-PosixZipFromFolder -StageParent $stageParent -ZipPath $agensiZip
        Write-Output "[RELEASE OK] Agensi bundle : $agensiZip ($n POSIX entries)"
        [void]$built.Add($agensiZip)
    } finally {
        if (Test-Path -LiteralPath $stageParent) { Remove-Item -LiteralPath $stageParent -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Write-Output "=== Dual Release Build Complete ($($built.Count) archive(s)) ==="
