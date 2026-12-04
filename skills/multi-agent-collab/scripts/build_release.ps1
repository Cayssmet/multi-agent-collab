[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

Add-Type -AssemblyName System.IO.Compression.FileSystem

$sourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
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

$zipName = "${pkgName}-v${pkgVer}.zip"
$zipPath = Join-Path $OutDir $zipName
if (Test-Path -LiteralPath $zipPath) {
    Remove-Item -LiteralPath $zipPath -Force
}

$stageParent = Join-Path $env:TEMP ("stage_" + $pkgName + "_" + (Get-Date -Format "yyyyMMddHHmmss"))
$stageRoot = Join-Path $stageParent $pkgName
New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null

try {
    foreach ($f in @("plugin.json", "README.md", "CHANGELOG.md", "LICENSE", "install.cmd", "gui.cmd")) {
        $src = Join-Path $sourceRoot $f
        if (Test-Path -LiteralPath $src) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $stageRoot $f) -Force
        }
    }
    Copy-Item -LiteralPath (Join-Path $sourceRoot "skills") -Destination (Join-Path $stageRoot "skills") -Recurse -Force

    [System.IO.Compression.ZipFile]::CreateFromDirectory($stageParent, $zipPath, [System.IO.Compression.CompressionLevel]::Optimal, $false)

    $fileCount = (Get-ChildItem -LiteralPath $stageRoot -Recurse -File).Count
    Write-Output "=== Release Package Built ==="
    Write-Output "Package   : $zipPath"
    Write-Output "Folder    : $pkgName/"
    Write-Output "Files     : $fileCount"
} finally {
    if (Test-Path -LiteralPath $stageParent) {
        Remove-Item -LiteralPath $stageParent -Recurse -Force -ErrorAction SilentlyContinue
    }
}
