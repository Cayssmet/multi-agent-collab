[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$PluginDir = (Join-Path $env:USERPROFILE ".gemini\config\plugins\multi-agent-collab"),

    [Parameter(Mandatory = $false)]
    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

if ($Uninstall) {
    if (Test-Path -LiteralPath $PluginDir) {
        Remove-Item -LiteralPath $PluginDir -Recurse -Force
        Write-Output "Uninstalled plugin from: $PluginDir"
    } else {
        Write-Output "Plugin directory not found (nothing to remove): $PluginDir"
    }
    exit 0
}

# Repo root is 3 levels above skills/multi-agent-collab/scripts/
$sourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$requiredItems = @("plugin.json", "README.md", "skills")
foreach ($item in $requiredItems) {
    $src = Join-Path $sourceRoot $item
    if (-not (Test-Path -LiteralPath $src)) {
        Write-Error "Missing required plugin item: $src"
        exit 2
    }
}

$manifestPath = Join-Path $sourceRoot "plugin.json"
$manifest = [System.IO.File]::ReadAllText($manifestPath, $utf8NoBom) | ConvertFrom-Json
$pluginName = if ($manifest.PSObject.Properties["name"] -and $manifest.name) { [string]$manifest.name } else { "multi-agent-collab" }
$pluginVersion = if ($manifest.PSObject.Properties["version"] -and $manifest.version) { [string]$manifest.version } else { "<unknown>" }

$prevVersion = $null
$destManifest = Join-Path $PluginDir "plugin.json"
if (Test-Path -LiteralPath $destManifest) {
    try {
        $prevManifest = [System.IO.File]::ReadAllText($destManifest, $utf8NoBom) | ConvertFrom-Json
        if ($prevManifest.PSObject.Properties["version"] -and $prevManifest.version) {
            $prevVersion = [string]$prevManifest.version
        }
    } catch {
        $prevVersion = "<unreadable>"
    }
}

if (-not (Test-Path -LiteralPath $PluginDir)) {
    New-Item -ItemType Directory -Path $PluginDir -Force | Out-Null
}

$destSkills = Join-Path $PluginDir "skills"
if (-not (Test-Path -LiteralPath $destSkills)) {
    New-Item -ItemType Directory -Path $destSkills -Force | Out-Null
}

# Copy root package files
foreach ($rootFile in @("plugin.json", "README.md", "CHANGELOG.md", "LICENSE", "install.cmd", "gui.cmd")) {
    $srcFile = Join-Path $sourceRoot $rootFile
    if (Test-Path -LiteralPath $srcFile) {
        Copy-Item -LiteralPath $srcFile -Destination (Join-Path $PluginDir $rootFile) -Force
    }
}

# Copy skills in-place to avoid watcher handle lock errors while Antigravity is running
$srcSkillsDir = Join-Path $sourceRoot "skills"
Get-ChildItem -LiteralPath $srcSkillsDir | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $destSkills -Recurse -Force
}

# Remove orphan files in installed skills that no longer exist in source (without deleting watched dir handles)
$srcRelFiles = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)
$srcSkillsPrefix = $srcSkillsDir.TrimEnd('\') + '\'
Get-ChildItem -LiteralPath $srcSkillsDir -Recurse -File | ForEach-Object {
    [void]$srcRelFiles.Add($_.FullName.Substring($srcSkillsPrefix.Length))
}
$destSkillsPrefix = $destSkills.TrimEnd('\') + '\'
$orphansRemoved = 0
Get-ChildItem -LiteralPath $destSkills -Recurse -File | ForEach-Object {
    $rel = $_.FullName.Substring($destSkillsPrefix.Length)
    if (-not $srcRelFiles.Contains($rel)) {
        try {
            Remove-Item -LiteralPath $_.FullName -Force
            $orphansRemoved++
        } catch {}
    }
}

# Best-effort cleanup of legacy agy-dsh-collab plugin directory
$legacyDir = Join-Path $env:USERPROFILE ".gemini\config\plugins\agy-dsh-collab"
$legacyStatus = $null
if (($legacyDir -ne $PluginDir) -and (Test-Path -LiteralPath $legacyDir)) {
    try {
        Remove-Item -LiteralPath $legacyDir -Recurse -Force
        $legacyStatus = "Removed legacy plugin folder: $legacyDir"
    } catch {
        $legacyStatus = "Legacy plugin folder still in use ($legacyDir); disable or uninstall [agy-dsh-collab](customization://agy-dsh-collab) in Customizations."
    }
}

Write-Output "=== Installed Antigravity Plugin ==="
Write-Output "Plugin Name : $pluginName"
Write-Output "Version     : $pluginVersion"
if ($prevVersion) {
    Write-Output "Previous    : $prevVersion"
} else {
    Write-Output "Status      : fresh install"
}
Write-Output "Source      : $sourceRoot"
Write-Output "Destination : $PluginDir"
Write-Output "GUI Config  : $(Join-Path $PluginDir 'gui.cmd')"
if ($legacyStatus) {
    Write-Output "Migration   : $legacyStatus"
}
Write-Output ""
Write-Output "Antigravity discovers ~/.gemini/config/plugins/ automatically."
Write-Output "Manage it via link: [multi-agent-collab](customization://multi-agent-collab)"
