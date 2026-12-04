[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$PluginDir = (Join-Path $env:USERPROFILE ".gemini\config\plugins\agy-dsh-collab"),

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

$sourceRoot = $PSScriptRoot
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
$pluginName = if ($manifest.PSObject.Properties["name"] -and $manifest.name) { [string]$manifest.name } else { "agy-dsh-collab" }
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

# Copy skills in-place rather than deleting the watched skills directory handle
$destSkills = Join-Path $PluginDir "skills"
if (-not (Test-Path -LiteralPath $destSkills)) {
    New-Item -ItemType Directory -Path $destSkills -Force | Out-Null
}

Copy-Item -LiteralPath $manifestPath -Destination $destManifest -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "README.md") -Destination (Join-Path $PluginDir "README.md") -Force
$changelogSrc = Join-Path $sourceRoot "CHANGELOG.md"
if (Test-Path -LiteralPath $changelogSrc) {
    Copy-Item -LiteralPath $changelogSrc -Destination (Join-Path $PluginDir "CHANGELOG.md") -Force
}
$guiLauncherSrc = Join-Path $sourceRoot "launch_gui.cmd"
if (Test-Path -LiteralPath $guiLauncherSrc) {
    Copy-Item -LiteralPath $guiLauncherSrc -Destination (Join-Path $PluginDir "launch_gui.cmd") -Force
}
Get-ChildItem -LiteralPath (Join-Path $sourceRoot "skills") | ForEach-Object {
    Copy-Item -LiteralPath $_.FullName -Destination $destSkills -Recurse -Force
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
Write-Output ""
Write-Output "GUI Config  : $(Join-Path $PluginDir 'launch_gui.cmd')"
Write-Output "Antigravity discovers ~/.gemini/config/plugins/ automatically."
Write-Output "Manage it via link: [agy-dsh-collab](customization://agy-dsh-collab)"
