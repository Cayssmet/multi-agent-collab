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
    [string]$DshCmd,

    [Parameter(Mandatory = $false)]
    [string]$Endpoint,

    [Parameter(Mandatory = $false)]
    [string]$EndpointConfig = (Join-Path $env:USERPROFILE ".dsh\agy-dsh-collab-endpoints.json"),

    [Parameter(Mandatory = $false)]
    [string]$PatchFile,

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

function Resolve-DshExecutable {
    param([string]$ExplicitCmd)

    if (-not [string]::IsNullOrWhiteSpace($ExplicitCmd)) {
        if (Test-Path -LiteralPath $ExplicitCmd) {
            return (Resolve-Path -LiteralPath $ExplicitCmd).Path
        }
        $explicitLookup = Get-Command $ExplicitCmd -ErrorAction SilentlyContinue
        if ($explicitLookup) {
            return $explicitLookup.Source
        }
        throw "Specified -DshCmd not found: $ExplicitCmd"
    }

    if (-not [string]::IsNullOrWhiteSpace($env:DSH_CMD)) {
        if (Test-Path -LiteralPath $env:DSH_CMD) {
            return (Resolve-Path -LiteralPath $env:DSH_CMD).Path
        }
        $envLookup = Get-Command $env:DSH_CMD -ErrorAction SilentlyContinue
        if ($envLookup) {
            return $envLookup.Source
        }
    }

    $pathCmd = Get-Command dsh -ErrorAction SilentlyContinue
    if ($pathCmd) {
        return $pathCmd.Source
    }

    # Auto-discover via Windows Uninstall Registry (handles custom install locations without PATH)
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
                if (Test-Path -LiteralPath $regCandidate) {
                    return $regCandidate
                }
            }
            if ($entry.PSObject.Properties["DisplayIcon"] -and -not [string]::IsNullOrWhiteSpace($entry.DisplayIcon)) {
                $iconExe = ($entry.DisplayIcon -replace ',\d+$', '').Trim().Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($iconExe)) {
                    $iconDir = Split-Path -Parent $iconExe
                    $regCandidate = Join-Path $iconDir "resources\runtime\cli\bin\dsh.cmd"
                    if (Test-Path -LiteralPath $regCandidate) {
                        return $regCandidate
                    }
                }
            }
        }
    } catch {
        # Registry lookup is best-effort; fall back to default paths
    }

    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
        $candidates += (Join-Path $env:LOCALAPPDATA "Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd")
    }
    if (-not [string]::IsNullOrWhiteSpace($env:ProgramFiles)) {
        $candidates += (Join-Path $env:ProgramFiles "DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd")
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate) {
            return $candidate
        }
    }

    throw "DSH CLI not found. Install 'dsh' into PATH via DeepSeek Harness ('Manage dsh command...'), set `$env:DSH_CMD, or pass -DshCmd <path-to-dsh.cmd>."
}

if (-not (Test-Path -LiteralPath $Workspace)) {
    Write-Error "Workspace directory not found: $Workspace"
    exit 2
}
$workspaceRoot = (Resolve-Path -LiteralPath $Workspace).Path

try {
    $resolvedDshCmd = Resolve-DshExecutable -ExplicitCmd $DshCmd
} catch {
    Write-Error $_.Exception.Message
    exit 2
}

$collabDir = Join-Path $workspaceRoot "_collab"
$logsDir = Join-Path $collabDir "logs"
$sessionFile = Join-Path $collabDir "dsh_session.json"

if (-not (Test-Path -LiteralPath $logsDir)) {
    New-Item -ItemType Directory -Path $logsDir -Force | Out-Null
}

# Resolve prompt content
$taskLabel = "inline"
if (-not [string]::IsNullOrWhiteSpace($TaskFile)) {
    $resolvedTask = if ([System.IO.Path]::IsPathRooted($TaskFile)) {
        $TaskFile
    } else {
        Join-Path $workspaceRoot $TaskFile
    }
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

# Resolve session reuse
$effectiveSessionId = $SessionId
if ([string]::IsNullOrWhiteSpace($effectiveSessionId) -and $ReuseSession -and (Test-Path -LiteralPath $sessionFile)) {
    try {
        $saved = [System.IO.File]::ReadAllText($sessionFile, $utf8NoBom) | ConvertFrom-Json
        if ($saved.PSObject.Properties["sessionId"] -and $saved.sessionId) {
            $effectiveSessionId = [string]$saved.sessionId
        }
    } catch {
        Write-Warning "Failed to read $sessionFile; starting a fresh session."
    }
}

# Resolve endpoint profile (default: official)
$effectiveEndpoint = "official"
$loadedEndpointState = $null
if (Test-Path -LiteralPath $EndpointConfig) {
    try {
        $rawCfg = [System.IO.File]::ReadAllText($EndpointConfig, $utf8NoBom)
        if (-not [string]::IsNullOrWhiteSpace($rawCfg)) {
            $loadedEndpointState = $rawCfg | ConvertFrom-Json
            if ($loadedEndpointState.PSObject.Properties["activeProfile"] -and -not [string]::IsNullOrWhiteSpace($loadedEndpointState.activeProfile)) {
                $effectiveEndpoint = [string]$loadedEndpointState.activeProfile
            }
        }
    } catch {
        Write-Warning "Failed to read endpoint config $EndpointConfig; falling back to official."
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
        Write-Error "Endpoint profile '$effectiveEndpoint' not found in $EndpointConfig. Run launch_gui.cmd or config_gui.ps1 to configure it, or pass -Endpoint official."
        exit 2
    }

    $relayProto = [string]$matchedProfile.protocol
    $relayUrl = [string]$matchedProfile.baseUrl
    $relayModel = [string]$matchedProfile.model
    if ($matchedProfile.PSObject.Properties["apiKey"] -and -not [string]::IsNullOrWhiteSpace($matchedProfile.apiKey)) {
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

    $patchTargetDir = Join-Path $env:USERPROFILE ".dsh"
    try {
        if (-not (Test-Path -LiteralPath $patchTargetDir)) {
            New-Item -ItemType Directory -Path $patchTargetDir -Force | Out-Null
        }
        $generatedPatchPath = Join-Path $patchTargetDir "agy-dsh-collab-active.patch.yml"
        [System.IO.File]::WriteAllText($generatedPatchPath, $patchYaml, $utf8NoBom)
    } catch {
        $fallbackTmp = Join-Path $collabDir "tmp"
        if (-not (Test-Path -LiteralPath $fallbackTmp)) {
            New-Item -ItemType Directory -Path $fallbackTmp -Force | Out-Null
        }
        $generatedPatchPath = Join-Path $fallbackTmp "agy-dsh-collab-active.patch.yml"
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
if ($generatedPatchPath) {
    $dshArgs += @("--patch", $generatedPatchPath)
}
if ($resolvedExplicitPatch) {
    $dshArgs += @("--patch", $resolvedExplicitPatch)
}
$dshArgs += @(
    "--permission-mode", $PermissionMode,
    "--approval-policy", "never",
    "--json"
)
$resolvedAddDirs = New-Object System.Collections.Generic.List[string]
if ($AddDir) {
    foreach ($dirItem in $AddDir) {
        if ([string]::IsNullOrWhiteSpace($dirItem)) { continue }
        $resolvedItem = if (Test-Path -LiteralPath $dirItem) {
            (Resolve-Path -LiteralPath $dirItem).Path
        } else {
            $dirItem
        }
        [void]$resolvedAddDirs.Add($resolvedItem)
        $dshArgs += @("--add-dir", $resolvedItem)
    }
}
if (-not [string]::IsNullOrWhiteSpace($effectiveSessionId)) {
    $dshArgs += @("--session-id", $effectiveSessionId)
}
$dshArgs += "-"

$timestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$stdoutLog = Join-Path $logsDir "${taskLabel}_${timestamp}.ndjson"
$stderrLog = Join-Path $logsDir "${taskLabel}_${timestamp}.stderr.log"

$sessionDisplay = if (-not [string]::IsNullOrWhiteSpace($effectiveSessionId)) { $effectiveSessionId } else { "<new session>" }

if ($DryRun) {
    Write-Output "=== DSH Dispatcher DryRun ==="
    Write-Output "Workspace : $workspaceRoot"
    Write-Output "DSH CLI   : $resolvedDshCmd"
    Write-Output "Endpoint  : $endpointDisplay"
    if ($generatedPatchPath) {
        Write-Output "PatchFile : $generatedPatchPath"
    }
    Write-Output "Permission: $PermissionMode"
    if ($resolvedAddDirs.Count -gt 0) {
        Write-Output "AddDirs   : $($resolvedAddDirs -join '; ')"
    }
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

    # Write prompt as UTF-8 without BOM and close stdin
    $stdinWriter = New-Object System.IO.StreamWriter($proc.StandardInput.BaseStream, $utf8NoBom)
    $stdinWriter.Write($Prompt)
    $stdinWriter.Flush()
    $stdinWriter.Close()

    # Read stdout and stderr asynchronously to avoid pipe deadlock
    $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
    $stderrTask = $proc.StandardError.ReadToEndAsync()
    $proc.WaitForExit()

    $stdoutContent = $stdoutTask.GetAwaiter().GetResult()
    $stderrContent = $stderrTask.GetAwaiter().GetResult()
    $exitCode = $proc.ExitCode

    [System.IO.File]::WriteAllText($stdoutLog, $stdoutContent, $utf8NoBom)
    [System.IO.File]::WriteAllText($stderrLog, $stderrContent, $utf8NoBom)

    # Parse NDJSON stream for sessionId and final output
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
        } catch {
            # Ignore non-JSON lines if any
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($capturedSessionId)) {
        $sessionObj = [ordered]@{
            sessionId = $capturedSessionId
            updatedAt = (Get-Date).ToString("o")
            lastTask  = $taskLabel
            exitCode  = $exitCode
        }
        [System.IO.File]::WriteAllText($sessionFile, ($sessionObj | ConvertTo-Json -Depth 3), $utf8NoBom)
    }

    $sessionOut = if (-not [string]::IsNullOrWhiteSpace($capturedSessionId)) { $capturedSessionId } else { "<unknown>" }

    Write-Output "=== DSH Execution Summary ==="
    Write-Output "Task      : $taskLabel"
    Write-Output "Endpoint  : $endpointDisplay"
    Write-Output "ExitCode  : $exitCode"
    Write-Output "SessionId : $sessionOut"
    Write-Output "ToolCalls : $toolCallCount"
    Write-Output "Logs      : $stdoutLog"

    $answer = if ($finalText) { $finalText } else { ($textChunks -join "") }
    if ($answer) {
        Write-Output "--- Final Answer ---"
        Write-Output $answer.Trim()
    }

    if ($exitCode -ne 0) {
        Write-Output "--- Stderr (tail) ---"
        $errLines = ($stderrContent -split "`r?`n") | Where-Object { $_.Trim() -ne "" }
        $errTail = $errLines | Select-Object -Last 20
        Write-Output ($errTail -join "`n")
        if ($stderrContent -match "API_KEY|auth|credential|401|Unauthorized") {
            Write-Output "[Hint] DSH headless auth missing. Set DEEPSEEK_API_KEY (env or ~/.dsh/.env) or enable GUI credential reuse in ~/.dsh/profiles/headless/cordis.patch.yml."
        }
    }

    if (($stderrContent -match "windows-acl|workspace grant failed|Win32 5") -or ($stdoutContent -match "windows-acl|workspace grant failed|Win32 5")) {
        Write-Output "[Hint] Detected Windows ACL sandbox failure (Win32 5). Run init_collab.ps1 -TargetDir `"$workspaceRoot`" -FixWindowsAcl to grant explicit FullControl, or (with user approval) rerun with -PermissionMode danger-full-access."
    }

    exit $exitCode
} finally {
    Pop-Location
}
