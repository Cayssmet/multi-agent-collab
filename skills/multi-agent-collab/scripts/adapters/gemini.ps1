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
    [string]$Executable,

    [Parameter(Mandatory = $false)]
    [int]$MaxOutputChars = 3000,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding = $utf8NoBom
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

# Fail-closed: Gemini CLI adapter does not guarantee a strict read-only filesystem sandbox
if ($PermissionMode -eq "read-only") {
    [Console]::Error.WriteLine("Gemini CLI adapter cannot enforce a read-only sandbox (fail-closed). Use -Agent dsh, claude, or codex for read-only tasks.")
    exit 2
}

if (-not (Test-Path -LiteralPath $Workspace)) { Write-Error "Workspace directory not found: $Workspace"; exit 2 }
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path

$cliPath = $null
if (-not [string]::IsNullOrWhiteSpace($Executable)) {
    if (Test-Path -LiteralPath $Executable) { $cliPath = (Resolve-Path -LiteralPath $Executable).Path }
    else {
        $cmd = Get-Command $Executable -ErrorAction SilentlyContinue
        if ($cmd) { $cliPath = $cmd.Source }
    }
} else {
    $cmd = Get-Command gemini -ErrorAction SilentlyContinue
    if ($cmd) { $cliPath = $cmd.Source }
}
if (-not $cliPath) {
    Write-Error "Gemini CLI ('gemini') not found in PATH. Install Gemini CLI or pass -Executable <path>."
    exit 2
}

$runId = "$(Get-Date -Format 'yyyyMMdd_HHmmss_fff')_$([guid]::NewGuid().ToString('N').Substring(0,6))"
$logsDir = Join-Path (Join-Path $workspaceRoot "_collab") "logs"
if (-not (Test-Path -LiteralPath $logsDir)) { New-Item -ItemType Directory -Path $logsDir -Force | Out-Null }

$taskLabel = "inline"
if (-not [string]::IsNullOrWhiteSpace($TaskFile)) {
    $resolvedTask = if ([System.IO.Path]::IsPathRooted($TaskFile)) { $TaskFile } else { Join-Path $workspaceRoot $TaskFile }
    if (-not (Test-Path -LiteralPath $resolvedTask)) { Write-Error "Task file not found: $resolvedTask"; exit 2 }
    $Prompt = [System.IO.File]::ReadAllText($resolvedTask, $utf8NoBom)
    $taskLabel = [System.IO.Path]::GetFileNameWithoutExtension($resolvedTask)
}
if ([string]::IsNullOrWhiteSpace($Prompt)) { Write-Error "Provide either -TaskFile or -Prompt."; exit 2 }

# Pipe prompt via stdin (do NOT pass empty -p "")
$cliArgs = @()
if ($PermissionMode -eq "danger-full-access") {
    $cliArgs += @("--yolo")
}

$stdoutLog = Join-Path $logsDir "gemini_${taskLabel}_${runId}.log"
$stderrLog = Join-Path $logsDir "gemini_${taskLabel}_${runId}.stderr.log"
$answerLog = Join-Path $logsDir "gemini_${taskLabel}_${runId}.answer.txt"

if ($DryRun) {
    Write-Output "=== Multi-Agent Dispatcher DryRun (gemini) ==="
    Write-Output "Agent     : gemini"
    Write-Output "RunId     : $runId"
    Write-Output "Workspace : $workspaceRoot"
    Write-Output "CLI       : $cliPath"
    Write-Output "Permission: $PermissionMode"
    Write-Output "Args      : $(if ($cliArgs.Count -gt 0) { $cliArgs -join ' ' } else { '<stdin>' })"
    Write-Output "PromptLen : $($Prompt.Length) chars"
    Write-Output "Log       : $stdoutLog"
    exit 0
}

Push-Location -LiteralPath $workspaceRoot
try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $escapedArgs = ($cliArgs | ForEach-Object { if ($_ -match '[\s&()]') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $psi.Arguments = if ([string]::IsNullOrWhiteSpace($escapedArgs)) { "/d /c `"`"$cliPath`"`"" } else { "/d /c `"`"$cliPath`" $escapedArgs`"" }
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

    Write-Output "=== Multi-Agent Execution Summary (gemini) ==="
    Write-Output "RunId     : $runId"
    Write-Output "Task      : $taskLabel"
    Write-Output "ExitCode  : $exitCode"
    Write-Output "Logs      : $stdoutLog"
    $trimmedOut = $stdoutContent.Trim()
    if ($trimmedOut) {
        [System.IO.File]::WriteAllText($answerLog, $trimmedOut, $utf8NoBom)
        Write-Output "--- Final Answer ---"
        if ($MaxOutputChars -gt 0 -and $trimmedOut.Length -gt $MaxOutputChars) {
            Write-Output $trimmedOut.Substring(0, $MaxOutputChars)
            Write-Output "[Truncated: showing first $MaxOutputChars of $($trimmedOut.Length) chars. Full output saved to $answerLog]"
        } else {
            Write-Output $trimmedOut
        }
    }
    exit $exitCode
} finally {
    Pop-Location
}
