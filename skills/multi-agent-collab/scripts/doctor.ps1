[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [switch]$AsJson
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

function Find-DshInfo {
    if (-not [string]::IsNullOrWhiteSpace($env:DSH_CMD)) {
        try {
            if (Test-Path -LiteralPath $env:DSH_CMD) { return @{ Path = (Resolve-Path -LiteralPath $env:DSH_CMD).Path; Source = "DSH_CMD env" } }
        } catch {}
    }
    $cmd = Get-Command dsh -ErrorAction SilentlyContinue
    if ($cmd) { return @{ Path = $cmd.Source; Source = "PATH" } }

    try {
        $regPaths = @(
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )
        $entries = Get-ItemProperty $regPaths -ErrorAction SilentlyContinue | Where-Object {
            $_.PSObject.Properties["DisplayName"] -and ($_.DisplayName -match "DeepSeek Harness")
        }
        foreach ($e in $entries) {
            if ($e.PSObject.Properties["InstallLocation"] -and -not [string]::IsNullOrWhiteSpace($e.InstallLocation)) {
                $cand = Join-Path $e.InstallLocation.Trim('"') "resources\runtime\cli\bin\dsh.cmd"
                if (Test-Path -LiteralPath $cand) { return @{ Path = $cand; Source = "Windows Registry" } }
            }
            if ($e.PSObject.Properties["DisplayIcon"] -and -not [string]::IsNullOrWhiteSpace($e.DisplayIcon)) {
                $exe = ($e.DisplayIcon -replace ',\d+$', '').Trim().Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($exe)) {
                    $cand = Join-Path (Split-Path -Parent $exe) "resources\runtime\cli\bin\dsh.cmd"
                    if (Test-Path -LiteralPath $cand) { return @{ Path = $cand; Source = "Windows Registry (DisplayIcon)" } }
                }
            }
        }
    } catch {}

    foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
        if (-not [string]::IsNullOrWhiteSpace($base)) {
            $sub = if ($base -eq $env:LOCALAPPDATA) { "Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd" } else { "DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd" }
            $cand = Join-Path $base $sub
            try { if (Test-Path -LiteralPath $cand) { return @{ Path = $cand; Source = "Default Install Dir" } } } catch {}
        }
    }
    return $null
}

$checks = New-Object System.Collections.Generic.List[object]

# 1. PowerShell
$psVer = $PSVersionTable.PSVersion.ToString()
[void]$checks.Add([PSCustomObject]@{
    name   = "PowerShell"
    status = "OK"
    detail = "v$psVer"
    hint   = ""
})

# 2. WPF / .NET
$wpfOk = $false
try {
    Add-Type -AssemblyName PresentationFramework -ErrorAction Stop
    $wpfOk = $true
} catch {}
[void]$checks.Add([PSCustomObject]@{
    name   = "Windows WPF & DPAPI"
    status = if ($wpfOk) { "OK" } else { "WARN" }
    detail = if ($wpfOk) { "Available" } else { "Unavailable (CLI mode still works)" }
    hint   = if ($wpfOk) { "" } else { "Requires Windows Desktop .NET Framework" }
})

# 3. Git
$gitCmd = Get-Command git -ErrorAction SilentlyContinue
[void]$checks.Add([PSCustomObject]@{
    name   = "Git (Scope Audit)"
    status = if ($gitCmd) { "OK" } else { "WARN" }
    detail = if ($gitCmd) { $gitCmd.Source } else { "Not in PATH" }
    hint   = if ($gitCmd) { "" } else { "Install Git for Windows to enable post-run scope auditing." }
})

# 4. DSH CLI
$dshInfo = Find-DshInfo
[void]$checks.Add([PSCustomObject]@{
    name   = "DeepSeek Harness (dsh)"
    status = if ($dshInfo) { "OK" } else { "MISSING" }
    detail = if ($dshInfo) { "$($dshInfo.Path) ($($dshInfo.Source))" } else { "Not detected" }
    hint   = if ($dshInfo) { "" } else { "Install DeepSeek Harness or set DSH_CMD env var." }
})

# 5. DSH Headless Auth / Relay Status
$authStatus = "WARN"
$authDetail = "No DEEPSEEK_API_KEY, GUI reuse patch, or active relay detected"
$authHint = "Configure a relay in Endpoints tab, set DEEPSEEK_API_KEY, or enable GUI credential reuse in ~/.dsh/profiles/headless/cordis.patch.yml."
try {
    $epPath = Join-Path $env:USERPROFILE ".dsh\multi-agent-endpoints.json"
    if (-not (Test-Path -LiteralPath $epPath)) { $epPath = Join-Path $env:USERPROFILE ".dsh\agy-dsh-collab-endpoints.json" }
    $patchPath = Join-Path $env:USERPROFILE ".dsh\profiles\headless\cordis.patch.yml"
    $envPath = Join-Path $env:USERPROFILE ".dsh\.env"

    if (Test-Path -LiteralPath $epPath) {
        $ep = [System.IO.File]::ReadAllText($epPath, $utf8NoBom) | ConvertFrom-Json
        if ($ep.PSObject.Properties["activeProfile"] -and $ep.activeProfile -and ($ep.activeProfile -ne "official")) {
            $authStatus = "OK"
            $authDetail = "Active relay profile: $($ep.activeProfile)"
            $authHint = ""
        }
    }
    if ($authStatus -ne "OK") {
        if (-not [string]::IsNullOrWhiteSpace($env:DEEPSEEK_API_KEY)) {
            $authStatus = "OK"
            $authDetail = "DEEPSEEK_API_KEY env var is set"
            $authHint = ""
        } elseif ((Test-Path -LiteralPath $envPath) -and ([System.IO.File]::ReadAllText($envPath, $utf8NoBom) -match 'DEEPSEEK_API_KEY=')) {
            $authStatus = "OK"
            $authDetail = "DEEPSEEK_API_KEY found in ~/.dsh/.env"
            $authHint = ""
        } elseif ((Test-Path -LiteralPath $patchPath) -and ([System.IO.File]::ReadAllText($patchPath, $utf8NoBom) -match 'deepseek-account' -and [System.IO.File]::ReadAllText($patchPath, $utf8NoBom) -match 'disabled:\s*false')) {
            $authStatus = "OK"
            $authDetail = "GUI credential reuse enabled in cordis.patch.yml"
            $authHint = ""
        }
    }
} catch {
    $authDetail = "Unable to inspect ~/.dsh (restricted sandbox)"
}
[void]$checks.Add([PSCustomObject]@{
    name   = "DSH Headless Auth / Relay"
    status = $authStatus
    detail = $authDetail
    hint   = $authHint
})

# 6. Other Agent CLIs
foreach ($item in @(
    @{ Name = "Claude Code CLI (claude)"; Cmd = "claude" },
    @{ Name = "Codex CLI (codex)";        Cmd = "codex" },
    @{ Name = "Gemini CLI (gemini)";      Cmd = "gemini" }
)) {
    $c = Get-Command $item.Cmd -ErrorAction SilentlyContinue
    [void]$checks.Add([PSCustomObject]@{
        name   = $item.Name
        status = if ($c) { "OK" } else { "OPTIONAL" }
        detail = if ($c) { $c.Source } else { "Not installed" }
        hint   = if ($c) { "" } else { "Optional executor agent." }
    })
}

if ($AsJson) {
    $out = [PSCustomObject]@{
        checks = $checks.ToArray()
    }
    Write-Output ($out | ConvertTo-Json -Depth 5)
    exit 0
}

Write-Output "=== Multi-Agent Collab Environment Doctor ==="
foreach ($chk in $checks) {
    Write-Output ("[{0,-8}] {1,-26} : {2}" -f $chk.status, $chk.name, $chk.detail)
    if (-not [string]::IsNullOrWhiteSpace($chk.hint)) {
        Write-Output ("           Hint: {0}" -f $chk.hint)
    }
}
exit 0
