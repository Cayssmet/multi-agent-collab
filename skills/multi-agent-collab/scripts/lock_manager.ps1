[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$Workspace = (Get-Location).Path,

    [Parameter(Mandatory = $true)]
    [ValidateSet("status", "claim", "renew", "release", "check")]
    [string]$Action,

    [Parameter(Mandatory = $false)]
    [string]$SessionId,

    [Parameter(Mandatory = $false)]
    [string]$OwnerToken,

    [Parameter(Mandatory = $false)]
    [int]$OwnerPid = $PID,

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
    [int]$TtlMinutes = 60,

    [Parameter(Mandatory = $false)]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

function Get-WorkspaceMutexName {
    param([string]$WorkspaceRoot)
    $norm = $WorkspaceRoot.TrimEnd('\', '/').ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($norm))
        $hex = ([System.BitConverter]::ToString($bytes) -replace '-', '').Substring(0, 24)
        return "Local\MultiAgentCollabLock_$hex"
    } finally {
        $sha.Dispose()
    }
}

function Invoke-WithWorkspaceMutex {
    param(
        [string]$WorkspaceRoot,
        [scriptblock]$Body
    )
    $mutexName = Get-WorkspaceMutexName -WorkspaceRoot $WorkspaceRoot
    $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(15000)
        } catch [System.Threading.AbandonedMutexException] {
            # Previous holder crashed while holding mutex; we now own it safely.
            $acquired = $true
        }
        if (-not $acquired) {
            throw "Timed out waiting for workspace lock mutex ($mutexName)."
        }
        & $Body
    } finally {
        if ($acquired) {
            try { $mutex.ReleaseMutex() } catch {}
        }
        $mutex.Dispose()
    }
}

function Normalize-LockPath {
    param(
        [string]$RawPath,
        [string]$WorkspaceRoot
    )
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return "" }
    $p = $RawPath.Trim()
    if ($p -eq "*" -or $p -eq ".") { return "*" }

    $wsFull = [System.IO.Path]::GetFullPath($WorkspaceRoot).TrimEnd('\', '/')
    $candidate = if ([System.IO.Path]::IsPathRooted($p)) {
        [System.IO.Path]::GetFullPath($p)
    } else {
        [System.IO.Path]::GetFullPath((Join-Path $wsFull $p))
    }
    $candClean = $candidate.TrimEnd('\', '/')

    if ($candClean.Equals($wsFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        return "*"
    }
    $wsPrefix = $wsFull + [System.IO.Path]::DirectorySeparatorChar
    if (-not $candClean.StartsWith($wsPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "Path escapes workspace boundary: '$RawPath' -> '$candClean' (workspace: '$wsFull')"
    }

    $rel = $candClean.Substring($wsPrefix.Length).Replace('\', '/').Trim('/')
    if ([string]::IsNullOrWhiteSpace($rel)) { return "*" }
    return $rel.ToLowerInvariant()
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

function Read-RegistryStrict {
    param([string]$RegistryPath)
    $active = New-Object System.Collections.Generic.List[object]
    $expiredCount = 0
    $now = [DateTimeOffset]::Now

    if (-not (Test-Path -LiteralPath $RegistryPath)) {
        return @{ Active = $active; ExpiredCount = 0 }
    }

    $raw = [System.IO.File]::ReadAllText($RegistryPath, $utf8NoBom)
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "REGISTRY_CORRUPT: $RegistryPath is empty."
    }

    try {
        $parsed = $raw | ConvertFrom-Json
    } catch {
        throw "REGISTRY_CORRUPT: Failed to parse JSON in ${RegistryPath}: $($_.Exception.Message)"
    }

    if ($null -eq $parsed -or (-not $parsed.PSObject.Properties["sessions"])) {
        throw "REGISTRY_CORRUPT: Missing 'sessions' field in $RegistryPath."
    }

    if ($parsed.sessions) {
        foreach ($s in $parsed.sessions) {
            $isExpired = $false
            if ($s.PSObject.Properties["expiresAt"] -and -not [string]::IsNullOrWhiteSpace($s.expiresAt)) {
                try {
                    $exp = [DateTimeOffset]::Parse([string]$s.expiresAt)
                    if ($exp -lt $now) { $isExpired = $true }
                } catch {
                    throw "REGISTRY_CORRUPT: Invalid expiresAt timestamp for session '$($s.sessionId)'."
                }
            }
            if ($isExpired) {
                $expiredCount++
                continue
            }

            $locked = @()
            if ($s.PSObject.Properties["lockedPaths"] -and $s.lockedPaths) {
                $locked = @($s.lockedPaths | ForEach-Object { [string]$_ })
            }
            [void]$active.Add([PSCustomObject]@{
                sessionId   = [string]$s.sessionId
                ownerToken  = if ($s.PSObject.Properties["ownerToken"] -and $s.ownerToken) { [string]$s.ownerToken } else { "" }
                ownerPid    = if ($s.PSObject.Properties["ownerPid"] -and $null -ne $s.ownerPid) { [int]$s.ownerPid } else { 0 }
                agent       = if ($s.PSObject.Properties["agent"] -and $s.agent) { [string]$s.agent } else { "unknown" }
                role        = if ($s.PSObject.Properties["role"] -and $s.role) { [string]$s.role } else { "executor" }
                lockedPaths = $locked
                task        = if ($s.PSObject.Properties["task"] -and $s.task) { [string]$s.task } else { "" }
                updatedAt   = if ($s.PSObject.Properties["updatedAt"] -and $s.updatedAt) { [string]$s.updatedAt } else { "" }
                expiresAt   = if ($s.PSObject.Properties["expiresAt"] -and $s.expiresAt) { [string]$s.expiresAt } else { "" }
            })
        }
    }

    return @{ Active = $active; ExpiredCount = $expiredCount }
}

function Write-RegistryAtomic {
    param(
        [string]$RegistryPath,
        $Sessions
    )
    $parent = Split-Path -Parent $RegistryPath
    if (-not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $obj = [ordered]@{
        schemaVersion = 2
        sessions      = @($Sessions | ForEach-Object {
            [ordered]@{
                sessionId   = $_.sessionId
                ownerToken  = $_.ownerToken
                ownerPid    = $_.ownerPid
                agent       = $_.agent
                role        = $_.role
                lockedPaths = @($_.lockedPaths)
                task        = $_.task
                updatedAt   = $_.updatedAt
                expiresAt   = $_.expiresAt
            }
        })
    }
    $json = $obj | ConvertTo-Json -Depth 6
    $tmpPath = "$RegistryPath.tmp.$PID.$([guid]::NewGuid().ToString('N').Substring(0,8))"
    [System.IO.File]::WriteAllText($tmpPath, $json, $utf8NoBom)
    try {
        if (Test-Path -LiteralPath $RegistryPath) {
            [System.IO.File]::Replace($tmpPath, $RegistryPath, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmpPath, $RegistryPath)
        }
    } catch {
        if (Test-Path -LiteralPath $tmpPath) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
        throw
    }
}

function Test-PidAlive {
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return $null }
    try {
        $null = Get-Process -Id $ProcessId -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Error "Workspace directory not found: $Workspace"
    exit 2
}
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path
$registryPath = Join-Path (Join-Path $workspaceRoot "_collab") "REGISTRY.json"

# Pre-validate paths before entering mutex
$normPaths = New-Object System.Collections.Generic.List[string]
if ($Paths) {
    foreach ($p in $Paths) {
        try {
            $np = Normalize-LockPath -RawPath $p -WorkspaceRoot $workspaceRoot
        } catch {
            [Console]::Error.WriteLine($_.Exception.Message)
            exit 2
        }
        if (-not [string]::IsNullOrWhiteSpace($np) -and (-not $normPaths.Contains($np))) {
            [void]$normPaths.Add($np)
        }
    }
}

$script:resultCode = 0
try {
    Invoke-WithWorkspaceMutex -WorkspaceRoot $workspaceRoot -Body {
        try {
            $loaded = Read-RegistryStrict -RegistryPath $registryPath
        } catch {
            if ($_.Exception.Message -like "REGISTRY_CORRUPT*") {
                Write-Output "[LOCK ERROR] $($_.Exception.Message)"
                Write-Output "[LOCK ERROR] Refusing fail-open. Inspect or repair $registryPath manually."
                $script:resultCode = 4
                return
            }
            throw
        }

        $sessions = $loaded.Active
        $expiredCount = $loaded.ExpiredCount

        # Pure read-only status: NEVER writes to REGISTRY.json
        if ($Action -eq "status") {
            Write-Output "=== Multi-Agent Session Lock Status ==="
            Write-Output "Workspace : $workspaceRoot"
            Write-Output "Active    : $($sessions.Count) (expired ignored: $expiredCount)"
            if ($sessions.Count -eq 0) {
                $script:resultCode = 0
                return
            }
            foreach ($s in $sessions) {
                $pathsDisplay = if ($s.lockedPaths.Count -gt 0) { $s.lockedPaths -join ", " } else { "<none>" }
                $pidState = ""
                if ($s.ownerPid -gt 0) {
                    $alive = Test-PidAlive -ProcessId $s.ownerPid
                    $pidState = if ($alive) { " pid=$($s.ownerPid)(alive)" } else { " pid=$($s.ownerPid)(dead?)" }
                }
                Write-Output ("- [{0}] agent={1} role={2}{3} task={4} paths=[{5}] expires={6}" -f $s.sessionId, $s.agent, $s.role, $pidState, $s.task, $pathsDisplay, $s.expiresAt)
            }
            $script:resultCode = 0
            return
        }

        # Pure read-only check: NEVER writes to REGISTRY.json
        if ($Action -eq "check") {
            if ($normPaths.Count -eq 0) {
                Write-Error "-Paths is required for -Action check."
                $script:resultCode = 2
                return
            }
            $conflicts = New-Object System.Collections.Generic.List[string]
            foreach ($s in $sessions) {
                if (-not [string]::IsNullOrWhiteSpace($SessionId) -and ($s.sessionId -eq $SessionId)) { continue }
                foreach ($reqPath in $normPaths) {
                    foreach ($heldPath in $s.lockedPaths) {
                        $heldNorm = Normalize-LockPath -RawPath $heldPath -WorkspaceRoot $workspaceRoot
                        if (Test-PathOverlap -PathA $reqPath -PathB $heldNorm) {
                            [void]$conflicts.Add("requested '$reqPath' overlaps lock '$heldNorm' held by session '$($s.sessionId)' (agent=$($s.agent), pid=$($s.ownerPid), expires=$($s.expiresAt))")
                        }
                    }
                }
            }
            if ($conflicts.Count -gt 0) {
                Write-Output "[LOCK CONFLICT]"
                foreach ($c in $conflicts) { Write-Output "  - $c" }
                $script:resultCode = 3
                return
            }
            Write-Output "[LOCK CLEAR] Requested paths are available: $($normPaths -join ', ')"
            $script:resultCode = 0
            return
        }

        if ($Action -eq "release") {
            if ([string]::IsNullOrWhiteSpace($SessionId)) {
                Write-Error "-SessionId is required for -Action release."
                $script:resultCode = 2
                return
            }
            $existing = $sessions | Where-Object { $_.sessionId -eq $SessionId } | Select-Object -First 1
            if (-not $existing) {
                Write-Output "[LOCK RELEASED] session=$SessionId (not held or already expired)"
                $script:resultCode = 0
                return
            }
            if ((-not $Force) -and (-not [string]::IsNullOrWhiteSpace($existing.ownerToken))) {
                if ([string]::IsNullOrWhiteSpace($OwnerToken) -or ($existing.ownerToken -ne $OwnerToken)) {
                    Write-Output "[LOCK DENIED] Cannot release session '$SessionId': owner token mismatch (pass matching -OwnerToken or -Force for admin recovery)."
                    $script:resultCode = 3
                    return
                }
            }
            for ($i = $sessions.Count - 1; $i -ge 0; $i--) {
                if ($sessions[$i].sessionId -eq $SessionId) {
                    $sessions.RemoveAt($i)
                }
            }
            Write-RegistryAtomic -RegistryPath $registryPath -Sessions $sessions
            Write-Output "[LOCK RELEASED] session=$SessionId"
            $script:resultCode = 0
            return
        }

        if ($Action -eq "renew") {
            if ([string]::IsNullOrWhiteSpace($SessionId)) {
                Write-Error "-SessionId is required for -Action renew."
                $script:resultCode = 2
                return
            }
            $existing = $sessions | Where-Object { $_.sessionId -eq $SessionId } | Select-Object -First 1
            if (-not $existing) {
                Write-Output "[LOCK EXPIRED] Session '$SessionId' not found or already expired; cannot renew."
                $script:resultCode = 3
                return
            }
            if ((-not $Force) -and (-not [string]::IsNullOrWhiteSpace($existing.ownerToken))) {
                if ([string]::IsNullOrWhiteSpace($OwnerToken) -or ($existing.ownerToken -ne $OwnerToken)) {
                    Write-Output "[LOCK DENIED] Cannot renew session '$SessionId': owner token mismatch."
                    $script:resultCode = 3
                    return
                }
            }
            $now = [DateTimeOffset]::Now
            $exp = $now.AddMinutes($TtlMinutes)
            $existing.updatedAt = $now.ToString("o")
            $existing.expiresAt = $exp.ToString("o")
            Write-RegistryAtomic -RegistryPath $registryPath -Sessions $sessions
            Write-Output "[LOCK RENEWED] session=$SessionId expires=$($exp.ToString('o'))"
            $script:resultCode = 0
            return
        }

        if ($Action -eq "claim") {
            if ([string]::IsNullOrWhiteSpace($SessionId)) {
                Write-Error "-SessionId is required for -Action claim."
                $script:resultCode = 2
                return
            }
            if ($normPaths.Count -eq 0) {
                Write-Error "-Paths is required for -Action claim."
                $script:resultCode = 2
                return
            }

            $existingSelf = $sessions | Where-Object { $_.sessionId -eq $SessionId } | Select-Object -First 1
            if ($existingSelf -and (-not $Force) -and (-not [string]::IsNullOrWhiteSpace($existingSelf.ownerToken))) {
                if ([string]::IsNullOrWhiteSpace($OwnerToken) -or ($existingSelf.ownerToken -ne $OwnerToken)) {
                    Write-Output "[LOCK CONFLICT] Session ID '$SessionId' is already held by another owner (token mismatch)."
                    $script:resultCode = 3
                    return
                }
            }

            $conflicts = New-Object System.Collections.Generic.List[string]
            foreach ($s in $sessions) {
                if ($s.sessionId -eq $SessionId) { continue }
                foreach ($reqPath in $normPaths) {
                    foreach ($heldPath in $s.lockedPaths) {
                        $heldNorm = Normalize-LockPath -RawPath $heldPath -WorkspaceRoot $workspaceRoot
                        if (Test-PathOverlap -PathA $reqPath -PathB $heldNorm) {
                            [void]$conflicts.Add("requested '$reqPath' overlaps lock '$heldNorm' held by session '$($s.sessionId)' (agent=$($s.agent), pid=$($s.ownerPid), expires=$($s.expiresAt))")
                        }
                    }
                }
            }

            if ($conflicts.Count -gt 0) {
                Write-Output "[LOCK CONFLICT] Cannot claim paths for session '$SessionId':"
                foreach ($c in $conflicts) { Write-Output "  - $c" }
                $script:resultCode = 3
                return
            }

            $effectiveToken = if (-not [string]::IsNullOrWhiteSpace($OwnerToken)) {
                $OwnerToken
            } elseif ($existingSelf -and -not [string]::IsNullOrWhiteSpace($existingSelf.ownerToken)) {
                $existingSelf.ownerToken
            } else {
                [guid]::NewGuid().ToString("N").Substring(0, 16)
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
                ownerToken  = $effectiveToken
                ownerPid    = $OwnerPid
                agent       = $Agent
                role        = $Role
                lockedPaths = @($normPaths)
                task        = $Task
                updatedAt   = $now.ToString("o")
                expiresAt   = $exp.ToString("o")
            })
            Write-RegistryAtomic -RegistryPath $registryPath -Sessions $sessions
            Write-Output "[LOCK CLAIMED] session=$SessionId agent=$Agent pid=$OwnerPid paths=[$($normPaths -join ', ')] expires=$($exp.ToString('o'))"
            Write-Output "OWNER_TOKEN=$effectiveToken"
            $script:resultCode = 0
            return
        }

        $script:resultCode = 2
    }
} catch {
    Write-Error $_.Exception.Message
    exit 1
}

exit $script:resultCode
