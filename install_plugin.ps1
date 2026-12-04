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

if (-not (Test-Path -LiteralPath $PluginDir)) {
    New-Item -ItemType Directory -Path $PluginDir -Force | Out-Null
}

# Clean previous installed skills folder before copying so removed files do not linger
$destSkills = Join-Path $PluginDir "skills"
if (Test-Path -LiteralPath $destSkills) {
    Remove-Item -LiteralPath $destSkills -Recurse -Force
}

Copy-Item -LiteralPath (Join-Path $sourceRoot "plugin.json") -Destination (Join-Path $PluginDir "plugin.json") -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "README.md") -Destination (Join-Path $PluginDir "README.md") -Force
Copy-Item -LiteralPath (Join-Path $sourceRoot "skills") -Destination $destSkills -Recurse -Force

Write-Output "=== Installed Antigravity Plugin ==="
Write-Output "Plugin Name : agy-dsh-collab"
Write-Output "Source      : $sourceRoot"
Write-Output "Destination : $PluginDir"
Write-Output ""
Write-Output "Antigravity discovers ~/.gemini/config/plugins/ automatically."
Write-Output "Manage it via link: [agy-dsh-collab](customization://agy-dsh-collab)"
