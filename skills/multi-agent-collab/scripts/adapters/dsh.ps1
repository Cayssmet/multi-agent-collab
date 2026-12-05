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
    [Alias("DshCmd")]
    [string]$Executable,

    [Parameter(Mandatory = $false)]
    [string]$Endpoint,

    [Parameter(Mandatory = $false)]
    [string]$EndpointConfig = (Join-Path $env:USERPROFILE ".dsh\multi-agent-endpoints.json"),

    [Parameter(Mandatory = $false)]
    [string]$PatchFile,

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

function ConvertTo-YamlSingleQuoted {
    param([string]$Value)
    if ($null -eq $Value) { return "''" }
    return "'" + ($Value -replace "'", "''") + "'"
}

function Unprotect-ApiKeyDpapi {
    param([string]$ProtectedBase64)
    if ([string]::IsNullOrWhiteSpace($ProtectedBase64)) { return "" }
    Add-Type -AssemblyName System.Security
    $encBytes = [System.Convert]::FromBase64String($ProtectedBase64)
    $rawBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $encBytes,
        $null,
        [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Text.Encoding]::UTF8.GetString($rawBytes)
}

function Write-FileAtomic {
    param(
        [string]$TargetPath,
        [string]$Content
    )
    $tmp = "$TargetPath.tmp.$PID.$([guid]::NewGuid().ToString('N').Substring(0,8))"
    [System.IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
    try {
        if (Test-Path -LiteralPath $TargetPath) {
            [System.IO.File]::Replace($tmp, $TargetPath, [NullString]::Value)
        } else {
            [System.IO.File]::Move($tmp, $TargetPath)
        }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Resolve-DshExecutable {
    param([string]$ExplicitCmd)

    if (-not [string]::IsNullOrWhiteSpace($ExplicitCmd)) {
        if (Test-Path -LiteralPath $ExplicitCmd) { return (Resolve-Path -LiteralPath $ExplicitCmd).Path }
        $explicitLookup = Get-Command $ExplicitCmd -ErrorAction SilentlyContinue
        if ($explicitLookup) { return $explicitLookup.Source }
        throw "Specified DSH executable not found: $ExplicitCmd"
    }

    if (-not [string]::IsNullOrWhiteSpace($env:DSH_CMD)) {
        if (Test-Path -LiteralPath $env:DSH_CMD) { return (Resolve-Path -LiteralPath $env:DSH_CMD).Path }
        $envLookup = Get-Command $env:DSH_CMD -ErrorAction SilentlyContinue
        if ($envLookup) { return $envLookup.Source }
    }

    $pathCmd = Get-Command dsh -ErrorAction SilentlyContinue
    if ($pathCmd) { return $pathCmd.Source }

    try {
        $regPaths = @(
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*",
            "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*"
        )
        $entries = Get-ItemProperty $regPaths -ErrorAction SilentlyContinue | Where-Object {
            $_.PSObject.Properties["DisplayName"] -and ($_.DisplayName -match "DeepSeek Harness")
        }
        foreach ($entry in $entries) {
            if ($entry.PSObject.Properties["InstallLocation"] -and -not [string]::IsNullOrWhiteSpace($entry.InstallLocation)) {
                $regCandidate = Join-Path $entry.InstallLocation.Trim('"') "resources\runtime\cli\bin\dsh.cmd"
                if (Test-Path -LiteralPath $regCandidate) { return $regCandidate }
            }
            if ($entry.PSObject.Properties["DisplayIcon"] -and -not [string]::IsNullOrWhiteSpace($entry.DisplayIcon)) {
                $iconExe = ($entry.DisplayIcon -replace ',\d+$', '').Trim().Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($iconExe)) {
                    $iconDir = Split-Path -Parent $iconExe
                    $regCandidate = Join-Path $iconDir "resources\runtime\cli\bin\dsh.cmd"
                    if (Test-Path -LiteralPath $regCandidate) { return $regCandidate }
                }
            }
        }
    } catch {}

    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates += (Join-Path $env:LOCALAPPDATA "Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd")
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
        $candidates += (Join-Path $env:ProgramFiles "DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd")
    }
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) { return $candidate }
    }

    throw "DSH CLI not found. Install 'dsh' into PATH via DeepSeek Harness ('Manage dsh command...'), set `$env:DSH_CMD, or pass -Executable <path-to-dsh.cmd>."
}

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Error "Workspace directory not found: $Workspace"
    exit 2
}
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path

try {
    $resolvedDshCmd = Resolve-DshExecutable -ExplicitCmd $Executable
} catch {
    Write-Error $_.Exception.Message
    exit 2
}

$runId = "$(Get-Date -Format 'yyyyMMdd_HHmmss_fff')_$([guid]::NewGuid().ToString('N').Substring(0,6))"
$safeSlot = ($SessionSlot -replace '[^a-zA-Z0-9_-]', '_')
if ([string]::IsNullOrWhiteSpace($safeSlot)) { $safeSlot = "default" }

$collabDir = Join-Path $workspaceRoot "_collab"
$logsDir = Join-Path $collabDir "logs"
$sessionsDir = Join-Path $collabDir "sessions"
$sessionFile = Join-Path $sessionsDir "dsh_${safeSlot}_session.json"
$legacySessionFile = Join-Path $sessionsDir "dsh_session.json"
$legacyRootSessionFile = Join-Path $collabDir "dsh_session.json"

foreach ($d in @($logsDir, $sessionsDir)) {
    if (-not (Test-Path -LiteralPath $d)) {
        New-Item -ItemType Directory -Path $d -Force | Out-Null
    }
}

$taskLabel = "inline"
if (-not [string]::IsNullOrWhiteSpace($TaskFile)) {
    $resolvedTask = if ([System.IO.Path]::IsPathRooted($TaskFile)) { $TaskFile } else { Join-Path $workspaceRoot $TaskFile }
    if (-not (Test-Path -LiteralPath $resolvedTask)) {
        Write-Error "Task file not found: $resolvedTask"
        exit 2
    }
    $Prompt = [System.IO.File]::ReadAllText($resolvedTask, $utf8NoBom)
    $taskLabel = [System.IO.Path]::GetFileNameWithoutExtension($resolvedTask)
}

if ([string]::IsNullOrWhiteSpace($Prompt)) {
    Write-Error "Provide either -TaskFile or -Prompt."
    exit 2
}

$effectiveSessionId = $SessionId
if ([string]::IsNullOrWhiteSpace($effectiveSessionId) -and $ReuseSession) {
    $sessionSource = if (Test-Path -LiteralPath $sessionFile) {
        $sessionFile
    } elseif ($safeSlot -eq "default" -and (Test-Path -LiteralPath $legacySessionFile)) {
        $legacySessionFile
    } elseif ($safeSlot -eq "default" -and (Test-Path -LiteralPath $legacyRootSessionFile)) {
        $legacyRootSessionFile
    } else {
        $null
    }
    if ($sessionSource) {
        try {
            $saved = [System.IO.File]::ReadAllText($sessionSource, $utf8NoBom) | ConvertFrom-Json
            if ($saved.PSObject.Properties["sessionId"] -and $saved.sessionId) {
                $effectiveSessionId = [string]$saved.sessionId
            }
        } catch {
            Write-Warning "Failed to read $sessionSource; starting a fresh session."
        }
    }
}

# Resolve endpoint config (with fallback to legacy agy-dsh-collab-endpoints.json)
$effectiveEndpointConfig = $EndpointConfig
$legacyEndpointConfig = Join-Path $env:USERPROFILE ".dsh\agy-dsh-collab-endpoints.json"
try {
    if ((-not (Test-Path -LiteralPath $effectiveEndpointConfig)) -and (Test-Path -LiteralPath $legacyEndpointConfig)) {
        $effectiveEndpointConfig = $legacyEndpointConfig
    }
} catch {}

$effectiveEndpoint = "official"
$loadedEndpointState = $null
$canReadEndpointCfg = $false
try { $canReadEndpointCfg = Test-Path -LiteralPath $effectiveEndpointConfig } catch {}
if ($canReadEndpointCfg) {
    try {
        $rawCfg = [System.IO.File]::ReadAllText($effectiveEndpointConfig, $utf8NoBom)
        if (-not [string]::IsNullOrWhiteSpace($rawCfg)) {
            $loadedEndpointState = $rawCfg | ConvertFrom-Json
            if ($loadedEndpointState.PSObject.Properties["activeProfile"] -and -not [string]::IsNullOrWhiteSpace($loadedEndpointState.activeProfile)) {
                $effectiveEndpoint = [string]$loadedEndpointState.activeProfile
            }
        }
    } catch {
        Write-Warning "Failed to read endpoint config $effectiveEndpointConfig; falling back to official."
    }
}
if (-not [string]::IsNullOrWhiteSpace($Endpoint)) {
    $effectiveEndpoint = $Endpoint.Trim()
}

$endpointDisplay = "official"
$generatedPatchPath = $null
$relayApiKey = $null

if ($effectiveEndpoint -ne "official") {
    $matchedProfile = $null
    if ($loadedEndpointState -and $loadedEndpointState.PSObject.Properties["profiles"] -and $loadedEndpointState.profiles) {
        $matchedProfile = $loadedEndpointState.profiles | Where-Object {
            $_.PSObject.Properties["name"] -and ([string]$_.name -eq $effectiveEndpoint)
        } | Select-Object -First 1
    }
    if (-not $matchedProfile) {
        Write-Error "Endpoint profile '$effectiveEndpoint' not found in $effectiveEndpointConfig. Run gui.cmd or config_gui.ps1 to configure it, or pass -Endpoint official."
        exit 2
    }

    $relayProto = [string]$matchedProfile.protocol
    $relayUrl = [string]$matchedProfile.baseUrl
    $relayModel = [string]$matchedProfile.model

    if ($matchedProfile.PSObject.Properties["apiKeyProtected"] -and -not [string]::IsNullOrWhiteSpace($matchedProfile.apiKeyProtected)) {
        try {
            $relayApiKey = Unprotect-ApiKeyDpapi -ProtectedBase64 ([string]$matchedProfile.apiKeyProtected)
        } catch {
            Write-Error "Failed to decrypt DPAPI API key for profile '$effectiveEndpoint'. Re-save it via gui.cmd."
            exit 2
        }
    } elseif ($matchedProfile.PSObject.Properties["apiKey"] -and -not [string]::IsNullOrWhiteSpace($matchedProfile.apiKey)) {
        $relayApiKey = [string]$matchedProfile.apiKey
    } elseif (-not [string]::IsNullOrWhiteSpace($env:AGY_DSH_RELAY_API_KEY)) {
        $relayApiKey = $env:AGY_DSH_RELAY_API_KEY
    }

    $patchYaml = @(
        "- id: llm-pi-ai",
        "  config:",
        "    providers:",
        "      custom-relay:",
        "        displayName: $(ConvertTo-YamlSingleQuoted $effectiveEndpoint)",
        "        api: $(ConvertTo-YamlSingleQuoted $relayProto)",
        "        baseURL: $(ConvertTo-YamlSingleQuoted $relayUrl)",
        "        apiKeyEnv: 'AGY_DSH_RELAY_API_KEY'",
        "        models:",
        "          - id: $(ConvertTo-YamlSingleQuoted $relayModel)",
        "- id: agent-default-model",
        "  config:",
        "    provider: 'custom-relay'",
        "    model: $(ConvertTo-YamlSingleQuoted $relayModel)"
    ) -join "`n"

    # Unique per-run patch file prevents concurrent endpoint collision
    $patchFileName = "multi-agent-patch-${runId}.yml"
    $patchTargetDir = Join-Path $env:USERPROFILE ".dsh"
    try {
        if (-not (Test-Path -LiteralPath $patchTargetDir)) {
            New-Item -ItemType Directory -Path $patchTargetDir -Force | Out-Null
        }
        $generatedPatchPath = Join-Path $patchTargetDir $patchFileName
        [System.IO.File]::WriteAllText($generatedPatchPath, $patchYaml, $utf8NoBom)
    } catch {
        $fallbackTmp = Join-Path $collabDir "tmp"
        if (-not (Test-Path -LiteralPath $fallbackTmp)) {
            New-Item -ItemType Directory -Path $fallbackTmp -Force | Out-Null
        }
        $generatedPatchPath = Join-Path $fallbackTmp $patchFileName
        [System.IO.File]::WriteAllText($generatedPatchPath, $patchYaml, $utf8NoBom)
    }

    $endpointDisplay = "$effectiveEndpoint ($relayProto | $relayUrl | model=$relayModel)"
}

$resolvedExplicitPatch = $null
if (-not [string]::IsNullOrWhiteSpace($PatchFile)) {
    $candidatePatch = if ([System.IO.Path]::IsPathRooted($PatchFile)) { $PatchFile } else { Join-Path $workspaceRoot $PatchFile }
    if (-not (Test-Path -LiteralPath $candidatePatch)) {
        Write-Error "Patch file not found: $candidatePatch"
        exit 2
    }
    $resolvedExplicitPatch = (Resolve-Path -LiteralPath $candidatePatch).Path
}

$dshArgs = @("--profile", "headless")
if ($generatedPatchPath) { $dshArgs += @("--patch", $generatedPatchPath) }
if ($resolvedExplicitPatch) { $dshArgs += @("--patch", $resolvedExplicitPatch) }
$dshArgs += @(
    "--permission-mode", $PermissionMode,
    "--approval-policy", "never",
    "--json"
)
$resolvedAddDirs = New-Object System.Collections.Generic.List[string]
if ($AddDir) {
    foreach ($dirItem in $AddDir) {
        if ([string]::IsNullOrWhiteSpace($dirItem)) { continue }
        $resolvedItem = if (Test-Path -LiteralPath $dirItem) { (Resolve-Path -LiteralPath $dirItem).Path } else { $dirItem }
        [void]$resolvedAddDirs.Add($resolvedItem)
        $dshArgs += @("--add-dir", $resolvedItem)
    }
}
if (-not [string]::IsNullOrWhiteSpace($effectiveSessionId)) {
    $dshArgs += @("--session-id", $effectiveSessionId)
}
$dshArgs += "-"

$stdoutLog = Join-Path $logsDir "dsh_${taskLabel}_${runId}.ndjson"
$stderrLog = Join-Path $logsDir "dsh_${taskLabel}_${runId}.stderr.log"
$answerLog = Join-Path $logsDir "dsh_${taskLabel}_${runId}.answer.txt"

$sessionDisplay = if (-not [string]::IsNullOrWhiteSpace($effectiveSessionId)) { $effectiveSessionId } else { "<new session>" }

if ($DryRun) {
    Write-Output "=== Multi-Agent Dispatcher DryRun (dsh) ==="
    Write-Output "Agent     : dsh"
    Write-Output "RunId     : $runId"
    Write-Output "Workspace : $workspaceRoot"
    Write-Output "CLI       : $resolvedDshCmd"
    Write-Output "Endpoint  : $endpointDisplay"
    if ($generatedPatchPath) { Write-Output "PatchFile : $generatedPatchPath" }
    Write-Output "Permission: $PermissionMode"
    Write-Output "Slot      : $safeSlot"
    if ($resolvedAddDirs.Count -gt 0) { Write-Output "AddDirs   : $($resolvedAddDirs -join '; ')" }
    Write-Output "Args      : $($dshArgs -join ' ')"
    Write-Output "SessionId : $sessionDisplay"
    Write-Output "PromptLen : $($Prompt.Length) chars"
    Write-Output "NDJSONLog : $stdoutLog"
    exit 0
}

Push-Location -LiteralPath $workspaceRoot
try {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = "cmd.exe"
    $escapedArgs = ($dshArgs | ForEach-Object {
        if ($_ -match '[\s&()]') { '"' + $_ + '"' } else { $_ }
    }) -join ' '
    $psi.Arguments = "/d /c `"`"$resolvedDshCmd`" $escapedArgs`""
    $psi.WorkingDirectory = $workspaceRoot
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8NoBom
    $psi.StandardErrorEncoding = $utf8NoBom
    if (-not [string]::IsNullOrWhiteSpace($relayApiKey)) {
        $psi.EnvironmentVariables["AGY_DSH_RELAY_API_KEY"] = $relayApiKey
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    [void]$proc.Start()

    $stdinWriter = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, $utf8NoBom)
    $stdinWriter.Write($Prompt)
    $stdinWriter.Flush()
    $stdinWriter.Close()

    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()

    $stdoutContent = $stdoutTask.GetAwaiter().GetResult()
    $stderrContent = $stderrTask.GetAwaiter().GetResult()
    $exitCode = $proc.ExitCode

    [System.IO.File]::WriteAllText($stdoutLog, $stdoutContent, $utf8NoBom)
    [System.IO.File]::WriteAllText($stderrLog, $stderrContent, $utf8NoBom)

    $capturedSessionId = $effectiveSessionId
    $finalText = ""
    $textChunks = New-Object System.Collections.Generic.List[string]
    $toolCallCount = 0

    foreach ($line in ($stdoutContent -split "`r?`n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed) { continue }
        try {
            $evt = $trimmed | ConvertFrom-Json
            if ($evt.PSObject.Properties["sessionId"] -and $evt.sessionId) {
                $capturedSessionId = [string]$evt.sessionId
            } elseif ($evt.PSObject.Properties["session_id"] -and $evt.session_id) {
                $capturedSessionId = [string]$evt.session_id
            }
            $evtType = if ($evt.PSObject.Properties["type"]) { [string]$evt.type } else { "" }
            if ($evtType -eq "tool_call") {
                $toolCallCount++
            } elseif ($evtType -eq "text") {
                if ($evt.PSObject.Properties["text"]) { [void]$textChunks.Add([string]$evt.text) }
                elseif ($evt.PSObject.Properties["content"]) { [void]$textChunks.Add([string]$evt.content) }
            } elseif ($evtType -eq "final") {
                if ($evt.PSObject.Properties["text"] -and $evt.text) { $finalText = [string]$evt.text }
                elseif ($evt.PSObject.Properties["output"] -and $evt.output) { $finalText = [string]$evt.output }
                elseif ($evt.PSObject.Properties["content"] -and $evt.content) { $finalText = [string]$evt.content }
            }
        } catch {}
    }

    if (-not [string]::IsNullOrWhiteSpace($capturedSessionId)) {
        $sessionObj = [ordered]@{
            agent     = "dsh"
            slot      = $safeSlot
            sessionId = $capturedSessionId
            updatedAt = (Get-Date).ToString("o")
            lastTask  = $taskLabel
            runId     = $runId
            exitCode  = $exitCode
        }
        Write-FileAtomic -TargetPath $sessionFile -Content ($sessionObj | ConvertTo-Json -Depth 3)
    }

    $sessionOut = if (-not [string]::IsNullOrWhiteSpace($capturedSessionId)) { $capturedSessionId } else { "<unknown>" }

    Write-Output "=== Multi-Agent Execution Summary (dsh) ==="
    Write-Output "RunId     : $runId"
    Write-Output "Task      : $taskLabel"
    Write-Output "Endpoint  : $endpointDisplay"
    Write-Output "Slot      : $safeSlot"
    Write-Output "ExitCode  : $exitCode"
    Write-Output "SessionId : $sessionOut"
    Write-Output "ToolCalls : $toolCallCount"
    Write-Output "Logs      : $stdoutLog"

    $answer = if ($finalText) { $finalText.Trim() } else { ($textChunks -join "").Trim() }
    if ($answer) {
        [System.IO.File]::WriteAllText($answerLog, $answer, $utf8NoBom)
        Write-Output "--- Final Answer ---"
        if ($MaxOutputChars -gt 0 -and $answer.Length -gt $MaxOutputChars) {
            Write-Output $answer.Substring(0, $MaxOutputChars)
            Write-Output "[Truncated: showing first $MaxOutputChars of $($answer.Length) chars. Full answer saved to $answerLog]"
        } else {
            Write-Output $answer
        }
    }

    if ($exitCode -ne 0) {
        Write-Output "--- Stderr (tail) ---"
        $errLines = ($stderrContent -split "`r?`n") | Where-Object { $_.Trim() -ne "" }
        $errTail = $errLines | Select-Object -Last 20
        Write-Output ($errTail -join "`n")
        if ($stderrContent -match "API_KEY|auth|credential|401|Unauthorized") {
            Write-Output "[Hint] DSH headless auth missing. Configure relay via gui.cmd, set DEEPSEEK_API_KEY, or enable GUI credential reuse in ~/.dsh/profiles/headless/cordis.patch.yml."
        }
    }

    if (($stderrContent -match "windows-acl|workspace grant failed|Win32 5") -or ($stdoutContent -match "windows-acl|workspace grant failed|Win32 5")) {
        Write-Output "[Hint] Detected Windows ACL sandbox failure (Win32 5). Run init_collab.ps1 -TargetDir `"$workspaceRoot`" -FixWindowsAcl to grant explicit FullControl, or (with user approval) rerun with -PermissionMode danger-full-access."
    }

    exit $exitCode
} finally {
    if ($generatedPatchPath -and (Test-Path -LiteralPath $generatedPatchPath)) {
        Remove-Item -LiteralPath $generatedPatchPath -Force -ErrorAction SilentlyContinue
    }
    Pop-Location
}
