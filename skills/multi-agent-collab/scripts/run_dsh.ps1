[CmdletBinding()]
param(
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
    [string]$DshCmd,

    [Parameter(Mandatory = $false)]
    [string]$Endpoint,

    [Parameter(Mandatory = $false)]
    [string]$EndpointConfig,

    [Parameter(Mandatory = $false)]
    [string]$PatchFile,

    [Parameter(Mandatory = $false)]
    [string[]]$LockPaths,

    [Parameter(Mandatory = $false)]
    [int]$MaxOutputChars = 3000,

    [Parameter(Mandatory = $false)]
    [switch]$NoScopeCheck,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun
)

# Backward-compatible wrapper delegating to dispatch.ps1 -Agent dsh
$dispatchScript = Join-Path $PSScriptRoot "dispatch.ps1"
$forward = @{
    Agent          = "dsh"
    Workspace      = $Workspace
    PermissionMode = $PermissionMode
    SessionSlot    = $SessionSlot
    MaxOutputChars = $MaxOutputChars
}
if (-not [string]::IsNullOrWhiteSpace($TaskFile)) { $forward["TaskFile"] = $TaskFile }
if (-not [string]::IsNullOrWhiteSpace($Prompt)) { $forward["Prompt"] = $Prompt }
if ($AddDir) { $forward["AddDir"] = $AddDir }
if ($ReuseSession) { $forward["ReuseSession"] = $true }
if (-not [string]::IsNullOrWhiteSpace($SessionId)) { $forward["SessionId"] = $SessionId }
if (-not [string]::IsNullOrWhiteSpace($DshCmd)) { $forward["Executable"] = $DshCmd }
if (-not [string]::IsNullOrWhiteSpace($Endpoint)) { $forward["Endpoint"] = $Endpoint }
if (-not [string]::IsNullOrWhiteSpace($EndpointConfig)) { $forward["EndpointConfig"] = $EndpointConfig }
if (-not [string]::IsNullOrWhiteSpace($PatchFile)) { $forward["PatchFile"] = $PatchFile }
if ($LockPaths) { $forward["LockPaths"] = $LockPaths }
if ($NoScopeCheck) { $forward["NoScopeCheck"] = $true }
if ($DryRun) { $forward["DryRun"] = $true }

& $dispatchScript @forward
exit $LASTEXITCODE
