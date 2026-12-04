[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$TargetDir = (Get-Location).Path,

    [Parameter(Mandatory = $false)]
    [string]$ProjectName,

    [Parameter(Mandatory = $false)]
    [switch]$IncludeGeminiRule,

    [Parameter(Mandatory = $false)]
    [switch]$FixWindowsAcl,

    [Parameter(Mandatory = $false)]
    [switch]$Force
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

if (-not (Test-Path -LiteralPath $TargetDir)) {
    New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
}
$resolvedTarget = (Resolve-Path -LiteralPath $TargetDir).Path

if ([string]::IsNullOrWhiteSpace($ProjectName)) {
    $ProjectName = Split-Path -Leaf $resolvedTarget
    if ([string]::IsNullOrWhiteSpace($ProjectName)) {
        $ProjectName = $resolvedTarget
    }
}

$skillDir = Split-Path -Parent $PSScriptRoot
$templatesDir = Join-Path $skillDir "templates"
if (-not (Test-Path -LiteralPath $templatesDir)) {
    Write-Error "Templates directory not found: $templatesDir"
    exit 2
}

$today = Get-Date -Format "yyyy-MM-dd"

$collabDir = Join-Path $resolvedTarget "_collab"
$tasksDir = Join-Path $collabDir "tasks"
$reportsDir = Join-Path $collabDir "reports"
$logsDir = Join-Path $collabDir "logs"

foreach ($dir in @($collabDir, $tasksDir, $reportsDir, $logsDir)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

$fileMap = @(
    @{ Template = "AGENTS.md";               Dest = (Join-Path $resolvedTarget "AGENTS.md") },
    @{ Template = "STATUS.md";               Dest = (Join-Path $collabDir "STATUS.md") },
    @{ Template = "HANDOFF_LOG.md";          Dest = (Join-Path $collabDir "HANDOFF_LOG.md") },
    @{ Template = "TEMPLATE.md";             Dest = (Join-Path $tasksDir "TEMPLATE.md") },
    @{ Template = "T-000_context_export.md"; Dest = (Join-Path $tasksDir "T-000_context_export.md") },
    @{ Template = "reports_README.md";       Dest = (Join-Path $reportsDir "README.md") }
)

if ($IncludeGeminiRule) {
    $fileMap += @{ Template = "GEMINI.md"; Dest = (Join-Path $resolvedTarget "GEMINI.md") }
}

$created = New-Object System.Collections.Generic.List[string]
$skipped = New-Object System.Collections.Generic.List[string]

foreach ($entry in $fileMap) {
    $srcPath = Join-Path $templatesDir $entry.Template
    $destPath = $entry.Dest

    if (-not (Test-Path -LiteralPath $srcPath)) {
        Write-Error "Missing template: $srcPath"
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

if ($IncludeGeminiRule) {
    $runDshSrc = Join-Path $PSScriptRoot "run_dsh.ps1"
    $runDshDest = Join-Path $collabDir "run_dsh.ps1"
    if ((Test-Path -LiteralPath $runDshDest) -and (-not $Force)) {
        Write-Output "[SKIP] $runDshDest (already exists; use -Force to overwrite)"
        [void]$skipped.Add($runDshDest)
    } else {
        Copy-Item -LiteralPath $runDshSrc -Destination $runDshDest -Force
        Write-Output "[OK]   $runDshDest"
        [void]$created.Add($runDshDest)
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
Write-Output "=== Collab Bootstrap Summary ==="
Write-Output "Workspace : $resolvedTarget"
Write-Output "Project   : $ProjectName"
Write-Output "Created   : $($created.Count)"
Write-Output "Skipped   : $($skipped.Count)"
Write-Output ""
Write-Output "Next (optional, if you already have DSH GUI history for this project):"
Write-Output 'Paste into DSH GUI: "Please execute _collab/tasks/T-000_context_export.md strictly, update _collab/STATUS.md, write _collab/reports/T-000_report.md, and append _collab/HANDOFF_LOG.md."'
