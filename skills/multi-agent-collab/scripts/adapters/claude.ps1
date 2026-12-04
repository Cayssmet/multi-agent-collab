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
    [switch]$ReuseSession,

    [Parameter(Mandatory = $false)]
    [string]$SessionId,

    [Parameter(Mandatory = $false)]
    [string]$Executable,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Error "Workspace directory not found: $Workspace"
    exit 2
}
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path

$cliPath = $null
if (-not [string]::IsNullOrWhiteSpace($Executable)) {
    if (Test-Path -LiteralPath $Executable) { $cliPath = (Resolve-Path -LiteralPath $Executable).Path }
    else {
        $cmd = Get-Command $Executable -ErrorAction SilentlyContinue
        if ($cmd) { $cliPath = $cmd.Source }
    }
} else {
    $cmd = Get-Command claude -ErrorAction SilentlyContinue
    if ($cmd) { $cliPath = $cmd.Source }
}
if (-not $cliPath) {
    Write-Error "Claude Code CLI ('claude') not found in PATH. Install Claude Code or pass -Executable <path>."
    exit 2
}

$collabDir = Join-Path $workspaceRoot "_collab"
$logsDir = Join-Path $collabDir "logs"
$sessionsDir = Join-Path $collabDir "sessions"
$sessionFile = Join-Path $sessionsDir "claude_session.json"
foreach ($d in @($logsDir, $sessionsDir)) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}

$taskLabel = "inline"
if (-not [string]::IsNullOrWhiteSpace($TaskFile)) {
    $resolvedTask = if ([System.IO.Path]::IsPathRooted($TaskFile)) { $TaskFile } else { Join-Path $workspaceRoot $TaskFile }
    if (-not (Test-Path -LiteralPath $resolvedTask)) { Write-Error "Task file not found: $resolvedTask"; exit 2 }
    $Prompt = [System.IO.File]::ReadAllText($resolvedTask, $utf8NoBom)
    $taskLabel = [System.IO.Path]::GetFileNameWithoutExtension($resolvedTask)
}
if ([string]::IsNullOrWhiteSpace($Prompt)) { Write-Error "Provide either -TaskFile or -Prompt."; exit 2 }

$effectiveSessionId = $SessionId
if ([string]::IsNullOrWhiteSpace($effectiveSessionId) -and $ReuseSession -and (Test-Path -LiteralPath $sessionFile)) {
    try {
        $saved = [System.IO.File]::ReadAllText($sessionFile, $utf8NoBom) | ConvertFrom-Json
        if ($saved.PSObject.Properties["sessionId"] -and $saved.sessionId) { $effectiveSessionId = [string]$saved.sessionId }
    } catch {}
}

$cliArgs = @("-p", "--output-format", "json")
if ($PermissionMode -eq "read-only") {
    $cliArgs += @("--permission-mode", "plan")
} elseif ($PermissionMode -eq "danger-full-access") {
    $cliArgs += @("--dangerously-skip-permissions")
} else {
    $cliArgs += @("--permission-mode", "acceptEdits")
}
if (-not [string]::IsNullOrWhiteSpace($effectiveSessionId)) {
    $cliArgs += @("--resume", $effectiveSessionId)
}

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$stdoutLog = Join-Path $logsDir "claude_${taskLabel}_${timestamp}.json"
$stderrLog = Join-Path $logsDir "claude_${taskLabel}_${timestamp}.stderr.log"

if ($DryRun) {
    Write-Output "=== Multi-Agent Dispatcher DryRun (claude) ==="
    Write-Output "Agent     : claude"
    Write-Output "Workspace : $workspaceRoot"
    Write-Output "CLI       : $cliPath"
    Write-Output "Permission: $PermissionMode"
    Write-Output "Args      : $($cliArgs -join ' ')"
    Write-Output "PromptLen : $($Prompt.Length) chars"
    Write-Output "Log       : $stdoutLog"
    exit 0
}

Push-Location -LiteralPath $workspaceRoot
try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $escapedArgs = ($cliArgs | ForEach-Object { if ($_ -match '[\s&()]') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $psi.Arguments = "/d /c `"`"$cliPath`" $escapedArgs`""
    $psi.WorkingDirectory = $workspaceRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()

    $sw = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, $utf8NoBom)
    $sw.Write($Prompt)
    $sw.Flush()
    $sw.Close()

    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()

    $stdoutContent = $outTask.GetAwaiter().GetResult()
    $stderrContent = $errTask.GetAwaiter().GetResult()
    $exitCode = $proc.ExitCode

    [System.IO.File]::WriteAllText($stdoutLog, $stdoutContent, $utf8NoBom)
    [System.IO.File]::WriteAllText($stderrLog, $stderrContent, $utf8NoBom)

    $capturedSession = $effectiveSessionId
    $answer = ""
    try {
        $parsed = $stdoutContent | ConvertFrom-Json
        if ($parsed.PSObject.Properties["session_id"] -and $parsed.session_id) { $capturedSession = [string]$parsed.session_id }
        if ($parsed.PSObject.Properties["result"] -and $parsed.result) { $answer = [string]$parsed.result }
    } catch {
        $answer = $stdoutContent
    }

    if (-not [string]::IsNullOrWhiteSpace($capturedSession)) {
        $sObj = [ordered]@{ agent = "claude"; sessionId = $capturedSession; updatedAt = (Get-Date).ToString("o"); lastTask = $taskLabel; exitCode = $exitCode }
        [System.IO.File]::WriteAllText($sessionFile, ($sObj | ConvertTo-Json -Depth 3), $utf8NoBom)
    }

    Write-Output "=== Multi-Agent Execution Summary (claude) ==="
    Write-Output "Task      : $taskLabel"
    Write-Output "ExitCode  : $exitCode"
    Write-Output "SessionId : $(if ($capturedSession) { $capturedSession } else { '<unknown>' })"
    Write-Output "Logs      : $stdoutLog"
    if ($answer) {
        Write-Output "--- Final Answer ---"
        Write-Output $answer.Trim()
    }
    exit $exitCode
} finally {
    Pop-Location
}
