[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$TargetDir = (Get-Location).Path,

    [Parameter(Mandatory = $false)]
    [string]$ProjectName,

    [Parameter(Mandatory = $false)]
    [ValidateSet("full", "multi-session")]
    [string]$Mode = "full",

    [Parameter(Mandatory = $false)]
    [ValidateSet("auto", "en", "zh")]
    [string]$Language = "auto",

    [Parameter(Mandatory = $false)]
    [switch]$IncludeGeminiRule,

    [Parameter(Mandatory = $false)]
    [switch]$FixWindowsAcl,

    [Parameter(Mandatory = $false)]
    [switch]$SkipGitIgnore,

    [Parameter(Mandatory = $false)]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

function Resolve-EffectiveLanguage {
    param([string]$Requested)
    if ($Requested -eq "en" -or $Requested -eq "zh") { return $Requested }

    # Check saved UI preference first
    try {
        $uiCfg = Join-Path $env:USERPROFILE ".dsh\multi-agent-ui.json"
        if (Test-Path -LiteralPath $uiCfg) {
            $parsed = [System.IO.File]::ReadAllText($uiCfg, $utf8NoBom) | ConvertFrom-Json
            if ($parsed.PSObject.Properties["language"] -and ($parsed.language -in @("en", "zh"))) {
                return [string]$parsed.language
            }
        }
    } catch {}

    # Fallback to Windows UI culture (zh* -> zh, all others -> en)
    if ([System.Globalization.CultureInfo]::CurrentUICulture.Name -like "zh*") {
        return "zh"
    }
    return "en"
}

if (-not (Test-Path -LiteralPath $TargetDir)) {
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
}
$resolvedTarget = (Resolve-Path -LiteralPath $TargetDir).Path

if ([string]::IsNullOrWhiteSpace($ProjectName)) {
    $ProjectName = Split-Path -Leaf $resolvedTarget
    if ([string]::IsNullOrWhiteSpace($ProjectName)) { $ProjectName = $resolvedTarget }
}

$effectiveLang = Resolve-EffectiveLanguage -Requested $Language
$langFolder = if ($effectiveLang -eq "zh") { "zh-CN" } else { "en" }

$skillDir = Split-Path -Parent $PSScriptRoot
$templatesRoot = Join-Path $skillDir "templates"
$langTemplatesDir = Join-Path $templatesRoot $langFolder
if (-not (Test-Path -LiteralPath $langTemplatesDir)) {
    [Console]::Error.WriteLine("Templates directory not found: $langTemplatesDir")
    exit 2
}

$today = Get-Date -Format "yyyy-MM-dd"

$collabDir = Join-Path $resolvedTarget "_collab"
$tasksDir = Join-Path $collabDir "tasks"
$reportsDir = Join-Path $collabDir "reports"
$logsDir = Join-Path $collabDir "logs"
$stateDir = Join-Path $collabDir "state"
$sessionsDir = Join-Path $collabDir "sessions"

$dirsToCreate = if ($Mode -eq "multi-session") {
    @($collabDir, $stateDir, $logsDir)
} else {
    @($collabDir, $tasksDir, $reportsDir, $logsDir, $stateDir, $sessionsDir)
}

foreach ($dir in $dirsToCreate) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

$registryTemplate = Join-Path $templatesRoot "REGISTRY.json"
if ($Mode -eq "multi-session") {
    $fileMap = @(
        @{ Src = (Join-Path $langTemplatesDir "AGENTS_multi_session.md"); Dest = (Join-Path $resolvedTarget "AGENTS.md") },
        @{ Src = (Join-Path $langTemplatesDir "STATUS.md");               Dest = (Join-Path $collabDir "STATUS.md") },
        @{ Src = (Join-Path $langTemplatesDir "HANDOFF_LOG.md");          Dest = (Join-Path $collabDir "HANDOFF_LOG.md") },
        @{ Src = $registryTemplate;                                       Dest = (Join-Path $collabDir "REGISTRY.json") }
    )
} else {
    $fileMap = @(
        @{ Src = (Join-Path $langTemplatesDir "AGENTS.md");               Dest = (Join-Path $resolvedTarget "AGENTS.md") },
        @{ Src = (Join-Path $langTemplatesDir "STATUS.md");               Dest = (Join-Path $collabDir "STATUS.md") },
        @{ Src = (Join-Path $langTemplatesDir "HANDOFF_LOG.md");          Dest = (Join-Path $collabDir "HANDOFF_LOG.md") },
        @{ Src = $registryTemplate;                                       Dest = (Join-Path $collabDir "REGISTRY.json") },
        @{ Src = (Join-Path $langTemplatesDir "TEMPLATE.md");             Dest = (Join-Path $tasksDir "TEMPLATE.md") },
        @{ Src = (Join-Path $langTemplatesDir "T-000_context_export.md"); Dest = (Join-Path $tasksDir "T-000_context_export.md") },
        @{ Src = (Join-Path $langTemplatesDir "reports_README.md");       Dest = (Join-Path $reportsDir "README.md") }
    )
    if ($IncludeGeminiRule) {
        $fileMap += @{ Src = (Join-Path $langTemplatesDir "GEMINI.md"); Dest = (Join-Path $resolvedTarget "GEMINI.md") }
    }
}

$created = New-Object System.Collections.Generic.List[string]
$skipped = New-Object System.Collections.Generic.List[string]

foreach ($entry in $fileMap) {
    $srcPath = $entry.Src
    $destPath = $entry.Dest

    if (-not (Test-Path -LiteralPath $srcPath)) {
        [Console]::Error.WriteLine("Missing template: $srcPath")
        exit 2
    }

    if ((Test-Path -LiteralPath $destPath) -and (-not $Force)) {
        Write-Output "[SKIP] $destPath (already exists; use -Force to overwrite)"
        [void]$skipped.Add($destPath)
        continue
    }

    $content = [System.IO.File]::ReadAllText($srcPath, $utf8NoBom)
    $rendered = $content.Replace("{{WORKSPACE_NAME}}", $ProjectName).Replace("{{DATE}}", $today)
    [System.IO.File]::WriteAllText($destPath, $rendered, $utf8NoBom)
    Write-Output "[OK]   $destPath"
    [void]$created.Add($destPath)
}

if ($Mode -eq "multi-session") {
    $lockSrc = Join-Path $PSScriptRoot "lock_manager.ps1"
    $lockDest = Join-Path $collabDir "lock_manager.ps1"
    if ((Test-Path -LiteralPath $lockDest) -and (-not $Force)) {
        Write-Output "[SKIP] $lockDest (already exists; use -Force to overwrite)"
        [void]$skipped.Add($lockDest)
    } else {
        Copy-Item -LiteralPath $lockSrc -Destination $lockDest -Force
        Write-Output "[OK]   $lockDest"
        [void]$created.Add($lockDest)
    }
} elseif ($IncludeGeminiRule) {
    $standaloneScripts = @("dispatch.ps1", "lock_manager.ps1", "run_dsh.ps1")
    foreach ($scriptName in $standaloneScripts) {
        $src = Join-Path $PSScriptRoot $scriptName
        $dest = Join-Path $collabDir $scriptName
        if ((Test-Path -LiteralPath $dest) -and (-not $Force)) {
            Write-Output "[SKIP] $dest (already exists; use -Force to overwrite)"
            [void]$skipped.Add($dest)
        } else {
            Copy-Item -LiteralPath $src -Destination $dest -Force
            Write-Output "[OK]   $dest"
            [void]$created.Add($dest)
        }
    }
    $destAdapters = Join-Path $collabDir "adapters"
    if (-not (Test-Path -LiteralPath $destAdapters)) {
        New-Item -ItemType Directory -Path $destAdapters -Force | Out-Null
    }
    Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot "adapters") -File | ForEach-Object {
        $adDest = Join-Path $destAdapters $_.Name
        if ((Test-Path -LiteralPath $adDest) -and (-not $Force)) {
            Write-Output "[SKIP] $adDest (already exists; use -Force to overwrite)"
            [void]$skipped.Add($adDest)
        } else {
            Copy-Item -LiteralPath $_.FullName -Destination $adDest -Force
            Write-Output "[OK]   $adDest"
            [void]$created.Add($adDest)
        }
    }
}

if (-not $SkipGitIgnore) {
    $gitDir = Join-Path $resolvedTarget ".git"
    $gitIgnorePath = Join-Path $resolvedTarget ".gitignore"
    if ((Test-Path -LiteralPath $gitDir) -or (Test-Path -LiteralPath $gitIgnorePath)) {
        $existingLines = @()
        if (Test-Path -LiteralPath $gitIgnorePath) {
            $existingLines = [System.IO.File]::ReadAllLines($gitIgnorePath, $utf8NoBom)
        }
        $runtimeIgnores = @(
            "_collab/logs/",
            "_collab/sessions/",
            "_collab/tmp/",
            "_collab/REGISTRY.json"
        )
        $missing = @($runtimeIgnores | Where-Object { $existingLines -notcontains $_ })
        if ($missing.Count -gt 0) {
            $appendBlock = New-Object System.Collections.Generic.List[string]
            if ($existingLines.Count -gt 0 -and (-not [string]::IsNullOrWhiteSpace($existingLines[-1]))) {
                [void]$appendBlock.Add("")
            }
            [void]$appendBlock.Add("# multi-agent-collab runtime (auto-added by init_collab.ps1)")
            foreach ($m in $missing) { [void]$appendBlock.Add($m) }
            $newContent = if ($existingLines.Count -gt 0) {
                ($existingLines -join "`n") + "`n" + ($appendBlock -join "`n") + "`n"
            } else {
                ($appendBlock -join "`n") + "`n"
            }
            [System.IO.File]::WriteAllText($gitIgnorePath, $newContent, $utf8NoBom)
            Write-Output "[OK]   Updated $gitIgnorePath (+$($missing.Count) runtime ignore rules)"
        }
    }
}

if ($FixWindowsAcl) {
    $currentUser = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    $acl = Get-Acl -LiteralPath $resolvedTarget
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $currentUser,
        "FullControl",
        "ContainerInherit,ObjectInherit",
        "None",
        "Allow"
    )
    $acl.SetAccessRule($rule)
    Set-Acl -LiteralPath $resolvedTarget -AclObject $acl
    Write-Output "[OK]   Granted explicit FullControl ACL on $resolvedTarget for $currentUser (fixes DSH windows-acl Win32 5)."
}

Write-Output ""
Write-Output "=== Multi-Agent Collab Bootstrap Summary ==="
Write-Output "Workspace : $resolvedTarget"
Write-Output "Project   : $ProjectName"
Write-Output "Mode      : $Mode"
Write-Output "Language  : $langFolder"
Write-Output "Created   : $($created.Count)"
Write-Output "Skipped   : $($skipped.Count)"
