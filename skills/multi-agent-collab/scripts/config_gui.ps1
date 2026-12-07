[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$ConfigPath = (Join-Path $env:USERPROFILE ".dsh\multi-agent-endpoints.json"),

    [Parameter(Mandatory = $false)]
    [switch]$SmokeTest
)

# Backward-compatible wrapper delegating to the unified WPF Control Center (Endpoints tab)
$cc = Join-Path $PSScriptRoot "control_center.ps1"
$forward = @{
    ConfigPath = $ConfigPath
    InitialTab = "endpoints"
}
if ($SmokeTest) { $forward["SmokeTest"] = $true }
& $cc @forward
exit $LASTEXITCODE
