[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$Workspace = (Get-Location).Path,

    [Parameter(Mandatory = $true)]
    [ValidateSet("status", "claim", "release", "check")]
    [string]$Action,

    [Parameter(Mandatory = $false)]
    [string]$SessionId,

    [Parameter(Mandatory = $false)]
    [string]$Agent = "unknown",

    [Parameter(Mandatory = $false)]
    [ValidateSet("coordinator", "executor")]
    [string]$Role = "executor",

    [Parameter(Mandatory = $false)]
    [string[]]$Paths,

    [Parameter(Mandatory = $false)]
    [string]$Task = "",

    [Parameter(Mandatory = $false)]
    [int]$TtlMinutes = 60
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

function Normalize-LockPath {
    param(
        [string]$RawPath,
        [string]$WorkspaceRoot
    )
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return "" }
    $p = $RawPath.Trim()
    if ($p -eq "*" -or $p -eq ".") { return "*" }

    $wsNorm = $WorkspaceRoot.Replace('\', '/').TrimEnd('/')
    $pNorm = $p.Replace('\', '/')
    if ($pNorm.StartsWith($wsNorm + "/", [System.StringComparison]::OrdinalIgnoreCase)) {
        $pNorm = $pNorm.Substring($wsNorm.Length + 1)
    } elseif ($pNorm.Equals($wsNorm, [System.StringComparison]::OrdinalIgnoreCase)) {
        return "*"
    }

    while ($pNorm.StartsWith("./")) {
        $pNorm = $pNorm.Substring(2)
    }
    $pNorm = $pNorm.Trim('/')
    if ([string]::IsNullOrWhiteSpace($pNorm)) { return "*" }
    return $pNorm.ToLowerInvariant()
}

function Test-PathOverlap {
    param(
        [string]$PathA,
        [string]$PathB
    )
    if ([string]::IsNullOrWhiteSpace($PathA) -or [string]::IsNullOrWhiteSpace($PathB)) { return $false }
    if ($PathA -eq "*" -or $PathB -eq "*") { return $true }
    if ($PathA -eq $PathB) { return $true }
    if ($PathA.StartsWith($PathB + "/")) { return $true }
    if ($PathB.StartsWith($PathA + "/")) { return $true }
    return $false
}

function Load-Registry {
    param([string]$RegistryPath)
    $sessions = New-Object System.Collections.Generic.List[object]
    $now = [DateTimeOffset]::Now
    if (Test-Path -LiteralPath $RegistryPath) {
        try {
            $raw = [System.IO.File]::ReadAllText($RegistryPath, $utf8NoBom)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json
                if ($parsed.PSObject.Properties["sessions"] -and $parsed.sessions) {
                    foreach ($s in $parsed.sessions) {
                        $keep = $true
                        if ($s.PSObject.Properties["expiresAt"] -and -not [string]::IsNullOrWhiteSpace($s.expiresAt)) {
                            try {
                                $exp = [DateTimeOffset]::Parse([string]$s.expiresAt)
                                if ($exp -lt $now) { $keep = $false }
                            } catch {}
                        }
                        if ($keep) {
                            $locked = @()
                            if ($s.PSObject.Properties["lockedPaths"] -and $s.lockedPaths) {
                                $locked = @($s.lockedPaths | ForEach-Object { [string]$_ })
                            }
                            [void]$sessions.Add([PSCustomObject]@{
                                sessionId   = [string]$s.sessionId
                                agent       = if ($s.PSObject.Properties["agent"]) { [string]$s.agent } else { "unknown" }
                                role        = if ($s.PSObject.Properties["role"]) { [string]$s.role } else { "executor" }
                                lockedPaths = $locked
                                task        = if ($s.PSObject.Properties["task"]) { [string]$s.task } else { "" }
                                updatedAt   = if ($s.PSObject.Properties["updatedAt"]) { [string]$s.updatedAt } else { "" }
                                expiresAt   = if ($s.PSObject.Properties["expiresAt"]) { [string]$s.expiresAt } else { "" }
                            })
                        }
                    }
                }
            }
        } catch {
            Write-Warning "Failed to parse $RegistryPath; initializing empty session list."
        }
    }
    return , $sessions
}

function Save-Registry {
    param(
        [string]$RegistryPath,
        $Sessions
    )
    $parent = Split-Path -Parent $RegistryPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $obj = [ordered]@{
        schemaVersion = 1
        sessions      = @($Sessions | ForEach-Object {
            [ordered]@{
                sessionId   = $_.sessionId
                agent       = $_.agent
                role        = $_.role
                lockedPaths = @($_.lockedPaths)
                task        = $_.task
                updatedAt   = $_.updatedAt
                expiresAt   = $_.expiresAt
            }
        })
    }
    $json = $obj | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($RegistryPath, $json, $utf8NoBom)
}

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Error "Workspace directory not found: $Workspace"
    exit 2
}
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path
$registryPath = Join-Path (Join-Path $workspaceRoot "_collab") "REGISTRY.json"

$sessions = Load-Registry -RegistryPath $registryPath

if ($Action -eq "status") {
    if (Test-Path -LiteralPath $registryPath) {
        Save-Registry -RegistryPath $registryPath -Sessions $sessions
    }
    Write-Output "=== Multi-Agent Session Lock Status ==="
    Write-Output "Workspace : $workspaceRoot"
    if ($sessions.Count -eq 0) {
        Write-Output "Active    : 0 (no active session locks)"
        exit 0
    }
    Write-Output "Active    : $($sessions.Count)"
    foreach ($s in $sessions) {
        $pathsDisplay = if ($s.lockedPaths.Count -gt 0) { $s.lockedPaths -join ", " } else { "<none>" }
        Write-Output ("- [{0}] agent={1} role={2} task={3} paths=[{4}] expires={5}" -f $s.sessionId, $s.agent, $s.role, $s.task, $pathsDisplay, $s.expiresAt)
    }
    exit 0
}

if ($Action -eq "release") {
    if ([string]::IsNullOrWhiteSpace($SessionId)) {
        Write-Error "-SessionId is required for -Action release."
        exit 2
    }
    $removed = 0
    for ($i = $sessions.Count - 1; $i -ge 0; $i--) {
        if ($sessions[$i].sessionId -eq $SessionId) {
            $sessions.RemoveAt($i)
            $removed++
        }
    }
    Save-Registry -RegistryPath $registryPath -Sessions $sessions
    Write-Output "[LOCK RELEASED] session=$SessionId (removed=$removed)"
    exit 0
}

$normPaths = New-Object System.Collections.Generic.List[string]
if ($Paths) {
    foreach ($p in $Paths) {
        $np = Normalize-LockPath -RawPath $p -WorkspaceRoot $workspaceRoot
        if (-not [string]::IsNullOrWhiteSpace($np) -and (-not $normPaths.Contains($np))) {
            [void]$normPaths.Add($np)
        }
    }
}

if ($Action -eq "check") {
    if ($normPaths.Count -eq 0) {
        Write-Error "-Paths is required for -Action check."
        exit 2
    }
    $conflicts = New-Object System.Collections.Generic.List[string]
    foreach ($s in $sessions) {
        if (-not [string]::IsNullOrWhiteSpace($SessionId) -and ($s.sessionId -eq $SessionId)) { continue }
        foreach ($reqPath in $normPaths) {
            foreach ($heldPath in $s.lockedPaths) {
                $heldNorm = Normalize-LockPath -RawPath $heldPath -WorkspaceRoot $workspaceRoot
                if (Test-PathOverlap -PathA $reqPath -PathB $heldNorm) {
                    [void]$conflicts.Add("requested '$reqPath' overlaps lock '$heldNorm' held by session '$($s.sessionId)' (agent=$($s.agent), expires=$($s.expiresAt))")
                }
            }
        }
    }
    if ($conflicts.Count -gt 0) {
        Write-Output "[LOCK CONFLICT]"
        foreach ($c in $conflicts) { Write-Output "  - $c" }
        exit 3
    }
    Write-Output "[LOCK CLEAR] Requested paths are available: $($normPaths -join ', ')"
    exit 0
}

if ($Action -eq "claim") {
    if ([string]::IsNullOrWhiteSpace($SessionId)) {
        Write-Error "-SessionId is required for -Action claim."
        exit 2
    }
    if ($normPaths.Count -eq 0) {
        Write-Error "-Paths is required for -Action claim."
        exit 2
    }

    $conflicts = New-Object System.Collections.Generic.List[string]
    foreach ($s in $sessions) {
        if ($s.sessionId -eq $SessionId) { continue }
        foreach ($reqPath in $normPaths) {
            foreach ($heldPath in $s.lockedPaths) {
                $heldNorm = Normalize-LockPath -RawPath $heldPath -WorkspaceRoot $workspaceRoot
                if (Test-PathOverlap -PathA $reqPath -PathB $heldNorm) {
                    [void]$conflicts.Add("requested '$reqPath' overlaps lock '$heldNorm' held by session '$($s.sessionId)' (agent=$($s.agent), expires=$($s.expiresAt))")
                }
            }
        }
    }

    if ($conflicts.Count -gt 0) {
        Write-Output "[LOCK CONFLICT] Cannot claim paths for session '$SessionId':"
        foreach ($c in $conflicts) { Write-Output "  - $c" }
        exit 3
    }

    for ($i = $sessions.Count - 1; $i -ge 0; $i--) {
        if ($sessions[$i].sessionId -eq $SessionId) {
            $sessions.RemoveAt($i)
        }
    }

    $now = [DateTimeOffset]::Now
    $exp = $now.AddMinutes($TtlMinutes)
    [void]$sessions.Add([PSCustomObject]@{
        sessionId   = $SessionId
        agent       = $Agent
        role        = $Role
        lockedPaths = @($normPaths)
        task        = $Task
        updatedAt   = $now.ToString("o")
        expiresAt   = $exp.ToString("o")
    })
    Save-Registry -RegistryPath $registryPath -Sessions $sessions
    Write-Output "[LOCK CLAIMED] session=$SessionId agent=$Agent paths=[$($normPaths -join ', ')] expires=$($exp.ToString('o'))"
    exit 0
}
