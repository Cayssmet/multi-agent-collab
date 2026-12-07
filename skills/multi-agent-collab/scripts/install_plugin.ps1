[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string[]]$Targets = @("antigravity"),

    [Parameter(Mandatory = $false)]
    [switch]$AllDetected,

    [Parameter(Mandatory = $false)]
    [switch]$DetectOnly,

    [Parameter(Mandatory = $false)]
    [switch]$AsJson,

    [Parameter(Mandatory = $false)]
    [string]$CustomRootDir,

    [Parameter(Mandatory = $false)]
    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$sourceRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
$skillSrcDir = Join-Path $sourceRoot "skills\multi-agent-collab"
$manifestPath = Join-Path $sourceRoot "plugin.json"

$pluginName = "multi-agent-collab"
$pluginVersion = "3.0.0"
if (Test-Path -LiteralPath $manifestPath) {
    $manifest = [System.IO.File]::ReadAllText($manifestPath, $utf8NoBom) | ConvertFrom-Json
    if ($manifest.PSObject.Properties["name"] -and $manifest.name) { $pluginName = [string]$manifest.name }
    if ($manifest.PSObject.Properties["version"] -and $manifest.version) { $pluginVersion = [string]$manifest.version }
}

$homeBase = if (-not [string]::IsNullOrWhiteSpace($CustomRootDir)) { $CustomRootDir } else { $env:USERPROFILE }

$hostDefs = [ordered]@{
    antigravity = @{
        Label     = "Antigravity (Global Plugin)"
        RootProbe = (Join-Path $homeBase ".gemini")
        DestDir   = (Join-Path $homeBase ".gemini\config\plugins\multi-agent-collab")
        Kind      = "plugin"
    }
    claude = @{
        Label     = "Claude Code (Global Skill)"
        RootProbe = (Join-Path $homeBase ".claude")
        DestDir   = (Join-Path $homeBase ".claude\skills\multi-agent-collab")
        Kind      = "skill"
    }
    codex = @{
        Label     = "Codex CLI (Global Skill)"
        RootProbe = (Join-Path $homeBase ".codex")
        DestDir   = (Join-Path $homeBase ".codex\skills\multi-agent-collab")
        Kind      = "skill"
    }
    cursor = @{
        Label     = "Cursor (Global Skill)"
        RootProbe = (Join-Path $homeBase ".cursor")
        DestDir   = (Join-Path $homeBase ".cursor\skills\multi-agent-collab")
        Kind      = "skill"
    }
}

function Get-InstalledVersion {
    param([string]$DestDir, [string]$Kind)
    try {
        if (-not (Test-Path -LiteralPath $DestDir)) { return $null }
        if ($Kind -eq "plugin") {
            $pj = Join-Path $DestDir "plugin.json"
            if (Test-Path -LiteralPath $pj) {
                $m = [System.IO.File]::ReadAllText($pj, $utf8NoBom) | ConvertFrom-Json
                if ($m.PSObject.Properties["version"] -and $m.version) { return [string]$m.version }
            }
        }
        $sm = Join-Path $DestDir "SKILL.md"
        if (-not (Test-Path -LiteralPath $sm)) {
            $sm = Join-Path $DestDir "skills\multi-agent-collab\SKILL.md"
        }
        if (Test-Path -LiteralPath $sm) {
            $txt = [System.IO.File]::ReadAllText($sm, $utf8NoBom)
            if ($txt -match 'version:\s*"?([0-9]+\.[0-9]+\.[0-9]+)"?') { return $Matches[1] }
            return "installed"
        }
    } catch {}
    return $null
}

function Get-HostInventory {
    $list = New-Object System.Collections.Generic.List[object]
    foreach ($key in $hostDefs.Keys) {
        $def = $hostDefs[$key]
        $detected = $false
        try { $detected = Test-Path -LiteralPath $def.RootProbe } catch {}
        $instVer = Get-InstalledVersion -DestDir $def.DestDir -Kind $def.Kind
        [void]$list.Add([PSCustomObject]@{
            id               = $key
            label            = $def.Label
            kind             = $def.Kind
            detected         = $detected
            installed        = ($null -ne $instVer)
            installedVersion = if ($instVer) { $instVer } else { "" }
            destDir          = $def.DestDir
        })
    }
    return , $list
}

function Sync-DirectoryInPlace {
    param(
        [string]$SrcDir,
        [string]$DestDir,
        [string[]]$ExcludeNames = @()
    )
    if (-not (Test-Path -LiteralPath $DestDir)) {
        New-Item -ItemType Directory -Path $DestDir -Force | Out-Null
    }
    $srcPrefix = $SrcDir.TrimEnd('\') + '\'
    $srcRelSet = New-Object System.Collections.Generic.HashSet[string]([System.StringComparer]::OrdinalIgnoreCase)

    Get-ChildItem -LiteralPath $SrcDir -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($srcPrefix.Length)
        $leaf = $_.Name
        if ($ExcludeNames -contains $leaf) { return }
        [void]$srcRelSet.Add($rel)
        $targetFile = Join-Path $DestDir $rel
        $targetParent = Split-Path -Parent $targetFile
        if (-not (Test-Path -LiteralPath $targetParent)) {
            New-Item -ItemType Directory -Path $targetParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $_.FullName -Destination $targetFile -Force
    }

    # Remove orphan files (never delete watched root directory handles)
    $destPrefix = $DestDir.TrimEnd('\') + '\'
    $orphansRemoved = 0
    Get-ChildItem -LiteralPath $DestDir -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($destPrefix.Length)
        if (-not $srcRelSet.Contains($rel)) {
            try {
                Remove-Item -LiteralPath $_.FullName -Force
                $orphansRemoved++
            } catch {}
        }
    }
    return $orphansRemoved
}

if ($DetectOnly) {
    $inv = Get-HostInventory
    if ($AsJson) {
        $out = [PSCustomObject]@{
            packageVersion = $pluginVersion
            hosts          = $inv.ToArray()
        }
        Write-Output ($out | ConvertTo-Json -Depth 5)
    } else {
        Write-Output "=== Detected Host Environments (Package v$pluginVersion) ==="
        foreach ($h in $inv) {
            $st = if ($h.installed) { "INSTALLED ($($h.installedVersion))" } elseif ($h.detected) { "DETECTED (not installed)" } else { "NOT DETECTED" }
            Write-Output ("- {0,-12} : {1} -> {2}" -f $h.id, $st, $h.destDir)
        }
    }
    exit 0
}

$effectiveTargets = New-Object System.Collections.Generic.List[string]
if ($AllDetected) {
    $inv = Get-HostInventory
    foreach ($h in $inv) {
        if ($h.detected -or $h.installed) { [void]$effectiveTargets.Add($h.id) }
    }
    if ($effectiveTargets.Count -eq 0) {
        [void]$effectiveTargets.Add("antigravity")
    }
} else {
    foreach ($rawT in $Targets) {
        if ([string]::IsNullOrWhiteSpace($rawT)) { continue }
        foreach ($piece in ($rawT -split ',')) {
            $t = $piece.Trim().ToLowerInvariant()
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            if (-not $hostDefs.Contains($t)) {
                [Console]::Error.WriteLine("[ERROR] Unknown target '$t'. Valid targets: $($hostDefs.Keys -join ', ')")
                exit 2
            }
            if (-not $effectiveTargets.Contains($t)) { [void]$effectiveTargets.Add($t) }
        }
    }
    if ($effectiveTargets.Count -eq 0) {
        [void]$effectiveTargets.Add("antigravity")
    }
}

foreach ($t in $effectiveTargets) {
    $def = $hostDefs[$t]
    $destDir = $def.DestDir

    if ($Uninstall) {
        if (Test-Path -LiteralPath $destDir) {
            try {
                Remove-Item -LiteralPath $destDir -Recurse -Force
                Write-Output "[UNINSTALLED] $t -> removed $destDir"
            } catch {
                Write-Output "[WARN] Could not fully remove $destDir (in use by host): $($_.Exception.Message)"
            }
        } else {
            Write-Output "[SKIP] $t not installed at $destDir"
        }
        continue
    }

    $prevVer = Get-InstalledVersion -DestDir $destDir -Kind $def.Kind

    if ($def.Kind -eq "plugin") {
        if (-not (Test-Path -LiteralPath $destDir)) {
            New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        }
        foreach ($rf in @("plugin.json", "README.md", "README.zh-CN.md", "CHANGELOG.md", "LICENSE", "Setup.exe", "setup.cmd")) {
            $sf = Join-Path $sourceRoot $rf
            if (Test-Path -LiteralPath $sf) {
                Copy-Item -LiteralPath $sf -Destination (Join-Path $destDir $rf) -Force
            }
        }
        # Clean legacy root launchers if upgrading from v2.x
        foreach ($oldF in @("install.cmd", "gui.cmd", "launch_gui.cmd", "install_plugin.ps1")) {
            $oldPath = Join-Path $destDir $oldF
            if (Test-Path -LiteralPath $oldPath) {
                Remove-Item -LiteralPath $oldPath -Force -ErrorAction SilentlyContinue
            }
        }
        $destSkills = Join-Path $destDir "skills"
        $orphans = Sync-DirectoryInPlace -SrcDir (Join-Path $sourceRoot "skills") -DestDir $destSkills
        $rulesSrc = Join-Path $sourceRoot "rules"
        if (Test-Path -LiteralPath $rulesSrc) {
            $orphans += Sync-DirectoryInPlace -SrcDir $rulesSrc -DestDir (Join-Path $destDir "rules")
        }
        $rootAssetsSrc = Join-Path $sourceRoot "assets"
        if (Test-Path -LiteralPath $rootAssetsSrc) {
            $orphans += Sync-DirectoryInPlace -SrcDir $rootAssetsSrc -DestDir (Join-Path $destDir "assets")
        }

        # Best-effort legacy agy-dsh-collab cleanup
        $legacyDir = Join-Path $homeBase ".gemini\config\plugins\agy-dsh-collab"
        if (($legacyDir -ne $destDir) -and (Test-Path -LiteralPath $legacyDir)) {
            try { Remove-Item -LiteralPath $legacyDir -Recurse -Force } catch {}
        }

        $verInfo = if ($prevVer) { "$pluginVersion (upgraded from $prevVer)" } else { "$pluginVersion (fresh install)" }
        Write-Output "[INSTALLED] $t ($verInfo) -> $destDir (orphans cleaned: $orphans)"
    } else {
        # Standard Open Agent Skills directory layout (SKILL.md + LICENSE + scripts/ + templates/)
        $orphans = Sync-DirectoryInPlace -SrcDir $skillSrcDir -DestDir $destDir -ExcludeNames @("build_release.ps1", "build_launcher.ps1", "SetupLauncher.cs")
        $licSrc = Join-Path $sourceRoot "LICENSE"
        if (Test-Path -LiteralPath $licSrc) {
            Copy-Item -LiteralPath $licSrc -Destination (Join-Path $destDir "LICENSE") -Force
        }
        $verInfo = if ($prevVer) { "$pluginVersion (upgraded from $prevVer)" } else { "$pluginVersion (fresh install)" }
        Write-Output "[INSTALLED] $t ($verInfo) -> $destDir (orphans cleaned: $orphans)"
    }
}

Write-Output ""
Write-Output "=== Multi-Agent Collab Install Complete (v$pluginVersion) ==="
if ($effectiveTargets -contains "antigravity" -and (-not $Uninstall)) {
    Write-Output "Manage Antigravity plugin: [multi-agent-collab](customization://multi-agent-collab)"
}
