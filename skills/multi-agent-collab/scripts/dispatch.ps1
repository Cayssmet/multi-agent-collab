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
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$adapterPath = Join-Path (Join-Path $PSScriptRoot "adapters") "$Agent.ps1"
if (-not (Test-Path -LiteralPath $adapterPath)) {
    Write-Error "Adapter not found for agent '$Agent': $adapterPath"
    exit 2
}

$lockManager = Join-Path $PSScriptRoot "lock_manager.ps1"
$claimedLock = $false
$effectiveLockSession = $LockSessionId
if ([string]::IsNullOrWhiteSpace($effectiveLockSession)) {
    $effectiveLockSession = "${Agent}-$(Get-Date -Format 'yyyyMMddHHmmss')-$PID"
}

if ($LockPaths -and $LockPaths.Count -gt 0 -and (-not $DryRun)) {
    $taskName = if (-not [string]::IsNullOrWhiteSpace($TaskFile)) { [System.IO.Path]::GetFileNameWithoutExtension($TaskFile) } else { "inline" }
    & $lockManager -Workspace $Workspace -Action claim -SessionId $effectiveLockSession -Agent $Agent -Role executor -Paths $LockPaths -Task $taskName
    if ($LASTEXITCODE -ne 0) {
        exit $LASTEXITCODE
    }
    $claimedLock = $true
}

try {
    $splat = @{
        Workspace      = $Workspace
        PermissionMode = $PermissionMode
    }
    if (-not [string]::IsNullOrWhiteSpace($TaskFile)) { $splat["TaskFile"] = $TaskFile }
    if (-not [string]::IsNullOrWhiteSpace($Prompt)) { $splat["Prompt"] = $Prompt }
    if (-not [string]::IsNullOrWhiteSpace($Executable)) { $splat["Executable"] = $Executable }
    if ($DryRun) { $splat["DryRun"] = $true }

    if ($Agent -eq "dsh") {
        if ($AddDir) { $splat["AddDir"] = $AddDir }
        if ($ReuseSession) { $splat["ReuseSession"] = $true }
        if (-not [string]::IsNullOrWhiteSpace($SessionId)) { $splat["SessionId"] = $SessionId }
        if (-not [string]::IsNullOrWhiteSpace($Endpoint)) { $splat["Endpoint"] = $Endpoint }
        if (-not [string]::IsNullOrWhiteSpace($EndpointConfig)) { $splat["EndpointConfig"] = $EndpointConfig }
        if (-not [string]::IsNullOrWhiteSpace($PatchFile)) { $splat["PatchFile"] = $PatchFile }
    } elseif ($Agent -eq "claude") {
        if ($ReuseSession) { $splat["ReuseSession"] = $true }
        if (-not [string]::IsNullOrWhiteSpace($SessionId)) { $splat["SessionId"] = $SessionId }
    }

    & $adapterPath @splat
    $exitCode = $LASTEXITCODE
    exit $exitCode
} finally {
    if ($claimedLock) {
        try {
            & $lockManager -Workspace $Workspace -Action release -SessionId $effectiveLockSession | Out-Null
        } catch {}
    }
}
