[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [ValidateSet("dsh", "claude", "codex", "gemini")]
    [string]$Agent = "dsh",

    [Parameter(Mandatory = $false)]
    [string]$Workspace = (Get-Location).Path,

    [Parameter(Mandatory = $false)]
    [string]$TaskFile,

    [Parameter(Mandatory = $false)]
    [string]$Prompt,

    [Parameter(Mandatory = $false)]
    [ValidateSet("workspace-write", "read-only", "danger-full-access")]
    [string]$PermissionMode = "workspace-write",

    [Parameter(Mandatory = $false)]
    [string[]]$AddDir,

    [Parameter(Mandatory = $false)]
    [switch]$ReuseSession,

    [Parameter(Mandatory = $false)]
    [string]$SessionId,

    [Parameter(Mandatory = $false)]
    [string]$SessionSlot = "default",

    [Parameter(Mandatory = $false)]
    [Alias("DshCmd")]
    [string]$Executable,

    [Parameter(Mandatory = $false)]
    [string]$Endpoint,

    [Parameter(Mandatory = $false)]
    [string]$EndpointConfig,

    [Parameter(Mandatory = $false)]
    [string]$PatchFile,

    [Parameter(Mandatory = $false)]
    [string[]]$LockPaths,

    [Parameter(Mandatory = $false)]
    [string]$LockSessionId,

    [Parameter(Mandatory = $false)]
    [int]$MaxOutputChars = 3000,

    [Parameter(Mandatory = $false)]
    [switch]$NoScopeCheck,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

# Fail-closed on unsupported session reuse flags instead of silently ignoring
if (($ReuseSession -or (-not [string]::IsNullOrWhiteSpace($SessionId))) -and ($Agent -in @("codex", "gemini"))) {
    [Console]::Error.WriteLine("Agent '$Agent' does not support -ReuseSession/-SessionId; refusing to silently ignore.")
    exit 2
}

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Error "Workspace directory not found: $Workspace"
    exit 2
}
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path

$adapterPath = Join-Path (Join-Path $PSScriptRoot "adapters") "$Agent.ps1"
if (-not (Test-Path -LiteralPath $adapterPath)) {
    Write-Error "Adapter not found for agent '$Agent': $adapterPath"
    exit 2
}

function Normalize-RelScopePath {
    param([string]$RawPath, [string]$WsRoot)
    if ([string]::IsNullOrWhiteSpace($RawPath)) { return "" }
    $p = $RawPath.Trim()
    if ($p -eq "*" -or $p -eq ".") { return "*" }
    $wsFull = [System.IO.Path]::GetFullPath($WsRoot).TrimEnd('\', '/')
    $cand = if ([System.IO.Path]::IsPathRooted($p)) { [System.IO.Path]::GetFullPath($p) } else { [System.IO.Path]::GetFullPath((Join-Path $wsFull $p)) }
    $candClean = $cand.TrimEnd('\', '/')
    if ($candClean.Equals($wsFull, [System.StringComparison]::OrdinalIgnoreCase)) { return "*" }
    $prefix = $wsFull + [System.IO.Path]::DirectorySeparatorChar
    if (-not $candClean.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) { return "" }
    return $candClean.Substring($prefix.Length).Replace('\', '/').Trim('/').ToLowerInvariant()
}

function Test-InAllowedScope {
    param([string]$FileRel, [string[]]$AllowedNormPaths)
    $f = $FileRel.Replace('\', '/').Trim('/').ToLowerInvariant()
    # _collab/ reports/state/handoff are always allowed for collaboration bookkeeping
    if ($f -eq "_collab" -or $f.StartsWith("_collab/")) { return $true }
    foreach ($a in $AllowedNormPaths) {
        if ($a -eq "*" -or $f -eq $a -or $f.StartsWith($a + "/")) { return $true }
    }
    return $false
}

function Get-GitDirtySnapshot {
    param([string]$WsRoot)
    $map = @{}
    $gitCmd = Get-Command git -ErrorAction SilentlyContinue
    if (-not $gitCmd) { return $null }
    try {
        $isRepo = & git -C $WsRoot rev-parse --is-inside-work-tree 2>$null
        if ($LASTEXITCODE -ne 0 -or ($isRepo -ne "true")) { return $null }
        $lines = & git -C $WsRoot status --porcelain -uall 2>$null
        if ($LASTEXITCODE -ne 0) { return $null }
        foreach ($line in $lines) {
            if ([string]::IsNullOrEmpty($line) -or $line.Length -lt 4) { continue }
            $pathPart = $line.Substring(3).Trim().Trim('"')
            if ($pathPart -match ' -> ') {
                $pathPart = ($pathPart -split ' -> ')[-1].Trim().Trim('"')
            }
            $norm = $pathPart.Replace('\', '/').Trim('/').ToLowerInvariant()
            $full = Join-Path $WsRoot $pathPart
            $stamp = if (Test-Path -LiteralPath $full) { (Get-Item -LiteralPath $full).LastWriteTimeUtc.Ticks } else { -1 }
            $map[$norm] = "$($line.Substring(0,2))|$stamp"
        }
        return $map
    } catch {
        return $null
    }
}

$lockManager = Join-Path $PSScriptRoot "lock_manager.ps1"
$claimedLock = $false
$ownerToken = [guid]::NewGuid().ToString("N").Substring(0, 16)
$effectiveLockSession = $LockSessionId
if ([string]::IsNullOrWhiteSpace($effectiveLockSession)) {
    $effectiveLockSession = "${Agent}-$(Get-Date -Format 'yyyyMMddHHmmss')-$PID"
}

$normalizedLockPaths = @()
if ($LockPaths -and $LockPaths.Count -gt 0) {
    $normalizedLockPaths = @($LockPaths | ForEach-Object { Normalize-RelScopePath -RawPath $_ -WsRoot $workspaceRoot } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
}

if ($LockPaths -and $LockPaths.Count -gt 0 -and (-not $DryRun)) {
    $taskName = if (-not [string]::IsNullOrWhiteSpace($TaskFile)) { [System.IO.Path]::GetFileNameWithoutExtension($TaskFile) } else { "inline" }
    & $lockManager -Workspace $workspaceRoot -Action claim -SessionId $effectiveLockSession -OwnerToken $ownerToken -OwnerPid $PID -Agent $Agent -Role executor -Paths $LockPaths -Task $taskName
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    $claimedLock = $true
}

$beforeGit = $null
if ($LockPaths -and $LockPaths.Count -gt 0 -and (-not $DryRun) -and (-not $NoScopeCheck)) {
    $beforeGit = Get-GitDirtySnapshot -WsRoot $workspaceRoot
}

$tempScopedPromptFile = $null
try {
    # Inject LockPaths scope directive into prompt sent to executor (without mutating original TaskFile)
    $effectiveTaskFile = $TaskFile
    $effectivePrompt = $Prompt
    if ($LockPaths -and $LockPaths.Count -gt 0) {
        $basePromptText = ""
        if (-not [string]::IsNullOrWhiteSpace($TaskFile)) {
            $resolvedTask = if ([System.IO.Path]::IsPathRooted($TaskFile)) { $TaskFile } else { Join-Path $workspaceRoot $TaskFile }
            if (-not (Test-Path -LiteralPath $resolvedTask)) {
                Write-Error "Task file not found: $resolvedTask"
                exit 2
            }
            $basePromptText = [System.IO.File]::ReadAllText($resolvedTask, $utf8NoBom)
        } else {
            $basePromptText = $Prompt
        }

        $scopeHeader = @(
            "[Multi-Agent Scope Enforcement]",
            "- Locked allowed paths: $($normalizedLockPaths -join ', ') (plus _collab/ reports/state/handoff).",
            "- Do NOT create or modify any file outside these paths; post-run Git scope audit will flag violations.",
            "- Keep your final summary concise (<= 40 lines).",
            "---",
            ""
        ) -join "`n"

        if ($DryRun) {
            $effectivePrompt = $scopeHeader + $basePromptText
            $effectiveTaskFile = $null
        } else {
            $tmpDir = Join-Path (Join-Path $workspaceRoot "_collab") "tmp"
            if (-not (Test-Path -LiteralPath $tmpDir)) { New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null }
            $tempScopedPromptFile = Join-Path $tmpDir ("prompt_" + $effectiveLockSession + "_" + [guid]::NewGuid().ToString("N").Substring(0,6) + ".md")
            [System.IO.File]::WriteAllText($tempScopedPromptFile, ($scopeHeader + $basePromptText), $utf8NoBom)
            $effectiveTaskFile = $tempScopedPromptFile
            $effectivePrompt = $null
        }
    }

    $splat = @{
        Workspace      = $workspaceRoot
        PermissionMode = $PermissionMode
        MaxOutputChars = $MaxOutputChars
    }
    if (-not [string]::IsNullOrWhiteSpace($effectiveTaskFile)) { $splat["TaskFile"] = $effectiveTaskFile }
    if (-not [string]::IsNullOrWhiteSpace($effectivePrompt)) { $splat["Prompt"] = $effectivePrompt }
    if (-not [string]::IsNullOrWhiteSpace($Executable)) { $splat["Executable"] = $Executable }
    if ($DryRun) { $splat["DryRun"] = $true }

    if ($Agent -eq "dsh") {
        if ($AddDir) { $splat["AddDir"] = $AddDir }
        if ($ReuseSession) { $splat["ReuseSession"] = $true }
        if (-not [string]::IsNullOrWhiteSpace($SessionId)) { $splat["SessionId"] = $SessionId }
        $splat["SessionSlot"] = $SessionSlot
        if (-not [string]::IsNullOrWhiteSpace($Endpoint)) { $splat["Endpoint"] = $Endpoint }
        if (-not [string]::IsNullOrWhiteSpace($EndpointConfig)) { $splat["EndpointConfig"] = $EndpointConfig }
        if (-not [string]::IsNullOrWhiteSpace($PatchFile)) { $splat["PatchFile"] = $PatchFile }
    } elseif ($Agent -eq "claude") {
        if ($ReuseSession) { $splat["ReuseSession"] = $true }
        if (-not [string]::IsNullOrWhiteSpace($SessionId)) { $splat["SessionId"] = $SessionId }
        $splat["SessionSlot"] = $SessionSlot
    }

    & $adapterPath @splat
    $exitCode = $LASTEXITCODE

    # Post-execution Git scope audit
    if ($null -ne $beforeGit -and $normalizedLockPaths.Count -gt 0) {
        $afterGit = Get-GitDirtySnapshot -WsRoot $workspaceRoot
        if ($null -ne $afterGit) {
            $violations = New-Object System.Collections.Generic.List[string]
            foreach ($k in $afterGit.Keys) {
                $changed = (-not $beforeGit.ContainsKey($k)) -or ($beforeGit[$k] -ne $afterGit[$k])
                if ($changed -and (-not (Test-InAllowedScope -FileRel $k -AllowedNormPaths $normalizedLockPaths))) {
                    [void]$violations.Add($k)
                }
            }
            if ($violations.Count -gt 0) {
                Write-Output "[SCOPE VIOLATION] Executor modified file(s) outside locked paths [$($normalizedLockPaths -join ', ')]:"
                foreach ($v in ($violations | Sort-Object)) { Write-Output "  - $v" }
                if ($exitCode -eq 0) { $exitCode = 5 }
            } else {
                Write-Output "[SCOPE AUDIT OK] All touched files stayed within locked paths."
            }
        }
    }

    exit $exitCode
} finally {
    if ($tempScopedPromptFile -and (Test-Path -LiteralPath $tempScopedPromptFile)) {
        Remove-Item -LiteralPath $tempScopedPromptFile -Force -ErrorAction SilentlyContinue
    }
    if ($claimedLock) {
        try {
            & $lockManager -Workspace $workspaceRoot -Action release -SessionId $effectiveLockSession -OwnerToken $ownerToken | Out-Null
        } catch {}
    }
}
