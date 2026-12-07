Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$scriptsDir = $PSScriptRoot
$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $scriptsDir))
$manifestPath = Join-Path $repoRoot "plugin.json"

$ver = "3.0.0"
if (Test-Path -LiteralPath $manifestPath) {
    try {
        $m = [System.IO.File]::ReadAllText($manifestPath, $utf8NoBom) | ConvertFrom-Json
        if ($m.PSObject.Properties["version"] -and $m.version) { $ver = [string]$m.version }
    } catch {}
}

function Show-Usage {
    @"
Multi-Agent Collab v$ver - Unified CLI & Control Center

Usage:
  setup.cmd                                        Launch WPF Control Center GUI
  setup.cmd gui [-InitialTab deploy|endpoints|locks|doctor]
  setup.cmd endpoints                              Open Control Center on Endpoints & Models tab
  setup.cmd install [install_plugin.ps1 args]      Install/update/uninstall global plugin & skills
  setup.cmd init [init_collab.ps1 args]            Bootstrap _collab/ in a target workspace
  setup.cmd doctor [-AsJson]                       Run environment & agent CLI health checks
  setup.cmd locks [lock_manager.ps1 args]          Inspect, claim, renew, or release workspace locks
  setup.cmd dispatch [dispatch.ps1 args]           Dispatch a scoped task order to an executor agent
  setup.cmd test [-ConcurrencyRounds N]            Run automated verification & stress test suite
  setup.cmd release [-Format all|plugin|agensi]    Build POSIX release ZIP bundles
  setup.cmd help                                   Show this help message

Examples:
  setup.cmd install -AllDetected
  setup.cmd install -Targets antigravity,claude,codex,cursor
  setup.cmd init -TargetDir "C:\work\my-app" -Mode full -Language auto
  setup.cmd init -TargetDir "C:\work\my-app" -Mode multi-session -Language en
  setup.cmd doctor
  setup.cmd locks -Workspace "C:\work\my-app" -Action status
  setup.cmd dispatch -Agent dsh -Workspace "C:\work\my-app" -TaskFile "_collab\tasks\T-001.md" -LockPaths "src/core"
  setup.cmd release -Format all
"@ | Write-Output
}

$rawArgs = @($args)
if ($rawArgs.Count -eq 0) {
    $cmd = "gui"
    $rest = @()
} else {
    $cmd = ([string]$rawArgs[0]).Trim().ToLowerInvariant()
    if ($rawArgs.Count -gt 1) {
        $rest = @($rawArgs[1..($rawArgs.Count - 1)])
    } else {
        $rest = @()
    }
}

$targetScript = $null
$useSta = $false
$prefixArgs = @()

switch ($cmd) {
    { $_ -in @("help", "-h", "--help", "/?") } {
        Show-Usage
        exit 0
    }
    { $_ -in @("version", "-v", "--version") } {
        Write-Output "multi-agent-collab v$ver"
        exit 0
    }
    "gui" {
        $targetScript = Join-Path $scriptsDir "control_center.ps1"
        $useSta = $true
    }
    "endpoints" {
        $targetScript = Join-Path $scriptsDir "control_center.ps1"
        $useSta = $true
        $prefixArgs = @("-InitialTab", "endpoints")
    }
    "install" {
        $targetScript = Join-Path $scriptsDir "install_plugin.ps1"
    }
    "init" {
        $targetScript = Join-Path $scriptsDir "init_collab.ps1"
    }
    "doctor" {
        $targetScript = Join-Path $scriptsDir "doctor.ps1"
    }
    "locks" {
        $targetScript = Join-Path $scriptsDir "lock_manager.ps1"
    }
    "dispatch" {
        $targetScript = Join-Path $scriptsDir "dispatch.ps1"
    }
    "test" {
        $targetScript = Join-Path $repoRoot "tests\run_tests.ps1"
    }
    "release" {
        $targetScript = Join-Path $scriptsDir "build_release.ps1"
    }
    default {
        [Console]::Error.WriteLine("[ERROR] Unknown subcommand: '$cmd'")
        Show-Usage
        exit 2
    }
}

if (-not (Test-Path -LiteralPath $targetScript)) {
    [Console]::Error.WriteLine("[ERROR] Target script not found: $targetScript")
    exit 2
}

$psArgs = New-Object System.Collections.Generic.List[string]
[void]$psArgs.Add("-NoProfile")
[void]$psArgs.Add("-ExecutionPolicy")
[void]$psArgs.Add("Bypass")
if ($useSta) {
    [void]$psArgs.Add("-STA")
}
[void]$psArgs.Add("-File")
[void]$psArgs.Add($targetScript)
foreach ($p in $prefixArgs) { [void]$psArgs.Add($p) }
foreach ($r in $rest) { [void]$psArgs.Add($r) }

$oldPref = $ErrorActionPreference
$ErrorActionPreference = "Continue"
try {
    & powershell.exe @psArgs
    $code = $LASTEXITCODE
} finally {
    $ErrorActionPreference = $oldPref
}
exit $code
