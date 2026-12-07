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
    [ValidateSet("balanced", "quota-saver")]
    [string]$DispatchPolicy = "balanced",

    [Parameter(Mandatory = $false)]
    [switch]$WriteIdeRules,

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

function Get-DispatchPolicyText {
    param([string]$Policy, [string]$Lang)
    if ($Lang -eq "zh") {
        if ($Policy -eq "quota-saver") {
            $txt = @'
- **模式：`quota-saver`（强省额度模式）**
- **主动派单阈值**：只要任务涉及 **≥ 3 个文件编码/重构**、样板代码生成、大范围日志/代码扫描或反复编译调试循环，统括 Agent 必须优先编写 `_collab/tasks/T-xxx.md` 并通过 `dispatch.ps1` 派单给 DSH/中转执行器完成，主力对话仅保留架构设计、代码审查与最终验收。
- **直接执行例外**：仅限 1–2 个文件的极小改动、纯问答或用户明确要求主力亲自修改的场景。
'@
            return $txt.Trim()
        }
        $txt = @'
- **模式：`balanced`（均衡模式 · 多对话同步优先）**
- **一号核心**：以多对话自动同步、目录锁防冲突与实时状态回执为主，不强行对小改动派单。
- **派单触发条件**：仅在以下场景派单给 DSH/其他执行器：① 用户明确提出（如“派给 DSH”、“@dsh”、“dispatch”）；② 大规模重任务（> 5 个文件批量重构、大日志/全仓扫描、长循环编译测试）；③ 需要与主对话并行开发独立模块。
'@
        return $txt.Trim()
    } else {
        if ($Policy -eq "quota-saver") {
            $txt = @'
- **Mode: `quota-saver` (Aggressive Offload)**
- **Proactive dispatch threshold**: Whenever a task involves **≥ 3 files of coding/refactoring**, boilerplate generation, large log/codebase sweeps, or iterative build/test loops, the Coordinator should proactively draft `_collab/tasks/T-xxx.md` and dispatch to DSH / relay executors via `dispatch.ps1`, keeping the Coordinator focused on planning, review, and verification.
- **Direct-edit exceptions**: Small 1–2 file fixes, pure Q&A, or when the user explicitly asks the Coordinator to edit directly.
'@
            return $txt.Trim()
        }
        $txt = @'
- **Mode: `balanced` (Sync-First Default)**
- **Primary focus**: Seamless multi-session auto-sync, mutex directory locking, and visible sync receipts — do not force dispatch on small routine edits.
- **Dispatch triggers**: Dispatch to DSH / external executors only when: (1) explicitly requested by the user (`@dsh`, `dispatch`, `offload`), (2) heavy tasks (> 5 files batch refactor, massive log/codebase sweeps, long build/test loops), or (3) true parallel work on an independent module.
'@
        return $txt.Trim()
    }
}

$dispatchPolicyText = Get-DispatchPolicyText -Policy $DispatchPolicy -Lang $effectiveLang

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
    $rendered = $content.Replace("{{WORKSPACE_NAME}}", $ProjectName).Replace("{{DATE}}", $today).Replace("{{DISPATCH_POLICY_BLOCK}}", $dispatchPolicyText)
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

if ($WriteIdeRules) {
    $claudePath = Join-Path $resolvedTarget "CLAUDE.md"
    $claudeTpl = if ($effectiveLang -eq "zh") {
@'
# Claude Code 自动协作入口（{{WORKSPACE_NAME}}）

本工作区启用了 `_collab/` 多对话协作协议，完整规则请立即遵循根目录 `AGENTS.md`。
开工前必须先读取 `_collab/STATUS.md` 并检查 `_collab/REGISTRY.json` 活动锁，并在回复末尾附带 1 行同步回执：
`[Collab] 已同步 STATUS.md | 锁: <N 个活跃 或 无> | 已更新: <文件名 或 无>`
'@
    } else {
@'
# Claude Code Auto-Collab Pointer ({{WORKSPACE_NAME}})

This workspace uses `_collab/` multi-session collaboration. Follow `AGENTS.md` automatically on turn 1.
Before editing files, read `_collab/STATUS.md`, check `_collab/REGISTRY.json` locks, and include a 1-line sync receipt at the end of your reply:
`[Collab] Synced STATUS.md | Locks: <N active or none> | Updated: <file(s) or none>`
'@
    }
    $claudeBody = $claudeTpl.Replace("{{WORKSPACE_NAME}}", $ProjectName)
    if ((Test-Path -LiteralPath $claudePath) -and (-not $Force)) {
        Write-Output "[SKIP] $claudePath (already exists; use -Force to overwrite)"
        [void]$skipped.Add($claudePath)
    } else {
        [System.IO.File]::WriteAllText($claudePath, $claudeBody, $utf8NoBom)
        Write-Output "[OK]   $claudePath"
        [void]$created.Add($claudePath)
    }

    $cursorRulesDir = Join-Path $resolvedTarget ".cursor\rules"
    if (-not (Test-Path -LiteralPath $cursorRulesDir)) {
        New-Item -ItemType Directory -Path $cursorRulesDir -Force | Out-Null
    }
    $cursorRulePath = Join-Path $cursorRulesDir "multi-agent-collab.mdc"
    $cursorBody = @'
---
description: "Auto-sync _collab/STATUS.md and directory locks in REGISTRY.json for multi-session collaboration."
alwaysApply: true
---

This workspace uses `_collab/` multi-session collaboration (see `AGENTS.md`).
1. On turn 1 before editing files, read `_collab/STATUS.md` and check `_collab/REGISTRY.json`. Never modify paths locked by another active session.
2. Include a 1-line sync receipt at the end of your reply: `[Collab] Synced STATUS.md | Locks: <N active or none> | Updated: <file(s) or none>`.
3. Update `_collab/state/<session>.md` (or `_collab/STATUS.md`) and append `_collab/HANDOFF_LOG.md` when finished.
'@
    if ((Test-Path -LiteralPath $cursorRulePath) -and (-not $Force)) {
        Write-Output "[SKIP] $cursorRulePath (already exists; use -Force to overwrite)"
        [void]$skipped.Add($cursorRulePath)
    } else {
        [System.IO.File]::WriteAllText($cursorRulePath, $cursorBody, $utf8NoBom)
        Write-Output "[OK]   $cursorRulePath"
        [void]$created.Add($cursorRulePath)
    }
}

Write-Output ""
Write-Output "=== Multi-Agent Collab Bootstrap Summary ==="
Write-Output "Workspace : $resolvedTarget"
Write-Output "Project   : $ProjectName"
Write-Output "Mode      : $Mode"
Write-Output "Policy    : $DispatchPolicy"
Write-Output "Language  : $langFolder"
Write-Output "Created   : $($created.Count)"
Write-Output "Skipped   : $($skipped.Count)"
