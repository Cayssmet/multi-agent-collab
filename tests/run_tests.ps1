[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [int]$ConcurrencyRounds = 10
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptsDir = Join-Path $repoRoot "skills\multi-agent-collab\scripts"
$lockScript = Join-Path $scriptsDir "lock_manager.ps1"
$initScript = Join-Path $scriptsDir "init_collab.ps1"
$dispatchScript = Join-Path $scriptsDir "dispatch.ps1"
$guiScript = Join-Path $scriptsDir "config_gui.ps1"
$buildScript = Join-Path $scriptsDir "build_release.ps1"

$passed = 0
function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "ASSERTION FAILED: $Message" }
}
function Pass-Test {
    param([string]$Name)
    $script:passed++
    Write-Output "[PASS] $Name"
}

function Invoke-PsCapture {
    param([string[]]$ArgList)
    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass @ArgList 2>&1
        $code = $LASTEXITCODE
        return @{ ExitCode = $code; Output = @($out | ForEach-Object { [string]$_ }) }
    } finally {
        $ErrorActionPreference = $oldPref
    }
}

Write-Output "=== Multi-Agent Collab Automated Test Suite ==="

# 1. AST parse check on ALL .ps1 files (scripts + tests)
$psFiles = @(Get-ChildItem -LiteralPath $scriptsDir -Recurse -Filter "*.ps1") + @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter "*.ps1")
foreach ($f in $psFiles) {
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
    Assert-True ($errs.Count -eq 0) "AST errors in $($f.FullName)"
}
Pass-Test "1. AST syntax check ($($psFiles.Count) PowerShell files)"

# 2. plugin.json + strict SKILL.md YAML frontmatter check
$pJson = [System.IO.File]::ReadAllText((Join-Path $repoRoot "plugin.json"), $utf8NoBom) | ConvertFrom-Json
Assert-True ($pJson.name -eq "multi-agent-collab") "plugin.json name mismatch"
Assert-True ($pJson.suggestedPrompts.Count -eq 3) "plugin.json suggestedPrompts count != 3"

$skillPath = Join-Path $repoRoot "skills\multi-agent-collab\SKILL.md"
$skillLines = [System.IO.File]::ReadAllLines($skillPath, $utf8NoBom)
Assert-True ($skillLines[0].Trim() -eq "---") "SKILL.md missing opening ---"
$endIdx = -1
for ($i = 1; $i -lt $skillLines.Count; $i++) {
    if ($skillLines[$i].Trim() -eq "---") { $endIdx = $i; break }
    $line = $skillLines[$i]
    if ($line -match '^([a-zA-Z0-9_-]+):\s*(.+)$') {
        $val = $Matches[2].Trim()
        # Strict check: unquoted YAML scalar must NOT contain ': '
        $isQuoted = ($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))
        if (-not $isQuoted) {
            Assert-True (-not ($val -match ':\s')) "SKILL.md frontmatter line $($i+1) has unquoted ': ' -> $line"
        }
    }
}
Assert-True ($endIdx -gt 1) "SKILL.md missing closing ---"
Pass-Test "2. plugin.json & strict SKILL.md YAML frontmatter check"

# 3. Hygiene check (no personal/machine/secret strings)
$hits = Get-ChildItem -LiteralPath $repoRoot -Recurse -File | Where-Object {
    $_.FullName -notmatch '\\(\.git|dist|tests)\\'
} | Select-String -Pattern '09_PX4|PX4_Project|lenovo|07_AIagent|sk-'
Assert-True ($null -eq $hits -or $hits.Count -eq 0) "Hygiene scan found forbidden string matches"
Pass-Test "3. Hygiene check (0 personal/secret hits)"

$tmpRoot = Join-Path $env:TEMP ("mac_suite_" + [guid]::NewGuid().ToString("N").Substring(0, 8))
New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null

try {
    # 4. REAL multi-process concurrent claim stress test (N rounds)
    $concWs = Join-Path $tmpRoot "concurrent_ws"
    New-Item -ItemType Directory -Path $concWs -Force | Out-Null

    for ($r = 1; $r -le $ConcurrencyRounds; $r++) {
        $regPath = Join-Path $concWs "_collab\REGISTRY.json"
        if (Test-Path -LiteralPath $regPath) { Remove-Item -LiteralPath $regPath -Force }

        $p1 = Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $lockScript, "-Workspace", $concWs, "-Action", "claim", "-SessionId", "worker-A-$r", "-Agent", "dsh", "-Paths", "src") -PassThru -WindowStyle Hidden
        $p2 = Start-Process -FilePath "powershell.exe" -ArgumentList @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", $lockScript, "-Workspace", $concWs, "-Action", "claim", "-SessionId", "worker-B-$r", "-Agent", "dsh", "-Paths", "src") -PassThru -WindowStyle Hidden

        $p1.WaitForExit(15000) | Out-Null
        $p2.WaitForExit(15000) | Out-Null

        $codes = @($p1.ExitCode, $p2.ExitCode) | Sort-Object
        Assert-True (($codes[0] -eq 0) -and ($codes[1] -eq 3)) "Round $r concurrent claim expected [0, 3], got [$($codes -join ', ')]"

        $reg = [System.IO.File]::ReadAllText($regPath, $utf8NoBom) | ConvertFrom-Json
        Assert-True ($reg.sessions.Count -eq 1) "Round $r expected exactly 1 holder in REGISTRY.json, got $($reg.sessions.Count)"
    }
    Pass-Test "4. Concurrent multi-process claim stress test ($ConcurrencyRounds/$ConcurrencyRounds rounds: exact [0, 3], 0 double-success, 0 crashes)"

    # 5. Path canonicalization (src/../lib bypass + outside workspace rejection)
    $pathWs = Join-Path $tmpRoot "path_ws"
    New-Item -ItemType Directory -Path $pathWs -Force | Out-Null
    $claimOut = & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action claim -SessionId "holder-1" -Agent dsh -Paths "lib"
    Assert-True ($LASTEXITCODE -eq 0) "Claim lib failed"
    $tokLine = ($claimOut | Where-Object { $_ -match '^OWNER_TOKEN=(.+)$' }) | Select-Object -First 1
    Assert-True ($null -ne $tokLine -and ($tokLine -match '^OWNER_TOKEN=(.+)$')) "Missing OWNER_TOKEN output"
    $holderToken = $Matches[1].Trim()

    # Bypass attempt via src/../lib MUST return exit 3
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action check -Paths "src/../lib" | Out-Null
    Assert-True ($LASTEXITCODE -eq 3) "src/../lib bypass check expected exit 3, got $LASTEXITCODE"

    # Escape outside workspace MUST return exit 2
    $escRes = Invoke-PsCapture -ArgList @("-File", $lockScript, "-Workspace", $pathWs, "-Action", "check", "-Paths", "../../outside")
    Assert-True ($escRes.ExitCode -eq 2) "../../outside escape check expected exit 2, got $($escRes.ExitCode)"

    # Read-only status MUST NOT modify REGISTRY.json mtime
    $regFile = Join-Path $pathWs "_collab\REGISTRY.json"
    $mtimeBefore = (Get-Item -LiteralPath $regFile).LastWriteTimeUtc.Ticks
    Start-Sleep -Milliseconds 50
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action status | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "status failed"
    $mtimeAfter = (Get-Item -LiteralPath $regFile).LastWriteTimeUtc.Ticks
    Assert-True ($mtimeBefore -eq $mtimeAfter) "status modified REGISTRY.json!"

    # Owner token enforcement: wrong token denied (3), renew with right token (0), release with right token (0)
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action release -SessionId "holder-1" -OwnerToken "wrong-token" | Out-Null
    Assert-True ($LASTEXITCODE -eq 3) "Release with wrong token should return 3, got $LASTEXITCODE"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action renew -SessionId "holder-1" -OwnerToken $holderToken -TtlMinutes 90 | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "Renew with valid token failed ($LASTEXITCODE)"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action release -SessionId "holder-1" -OwnerToken $holderToken | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "Release with valid token failed ($LASTEXITCODE)"
    Pass-Test "5. Path traversal (src/../lib), read-only status, owner token, and renew checks"

    # 6. Corrupt REGISTRY.json fail-closed test (exit 4, file untouched)
    [System.IO.File]::WriteAllText($regFile, "{ broken json", $utf8NoBom)
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action claim -SessionId "x" -Agent dsh -Paths "src" | Out-Null
    Assert-True ($LASTEXITCODE -eq 4) "Corrupt registry claim expected exit 4, got $LASTEXITCODE"
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action status | Out-Null
    Assert-True ($LASTEXITCODE -eq 4) "Corrupt registry status expected exit 4, got $LASTEXITCODE"
    Assert-True (([System.IO.File]::ReadAllText($regFile, $utf8NoBom)) -eq "{ broken json") "Corrupt registry file was overwritten!"
    Pass-Test "6. Corrupt REGISTRY.json fail-closed check (exit 4, preserved)"

    # 7. Adapter fail-closed checks (gemini read-only, codex/gemini ReuseSession)
    $g1 = Invoke-PsCapture -ArgList @("-File", $dispatchScript, "-Agent", "gemini", "-Workspace", $concWs, "-Prompt", "ping", "-PermissionMode", "read-only", "-Executable", "cmd.exe", "-DryRun")
    Assert-True ($g1.ExitCode -eq 2) "Gemini read-only expected fail-closed exit 2, got $($g1.ExitCode)"
    $g2 = Invoke-PsCapture -ArgList @("-File", $dispatchScript, "-Agent", "codex", "-Workspace", $concWs, "-Prompt", "ping", "-ReuseSession", "-Executable", "cmd.exe", "-DryRun")
    Assert-True ($g2.ExitCode -eq 2) "Codex ReuseSession expected fail-closed exit 2, got $($g2.ExitCode)"
    $g3 = Invoke-PsCapture -ArgList @("-File", $dispatchScript, "-Agent", "gemini", "-Workspace", $concWs, "-Prompt", "ping", "-ReuseSession", "-Executable", "cmd.exe", "-DryRun")
    Assert-True ($g3.ExitCode -eq 2) "Gemini ReuseSession expected fail-closed exit 2, got $($g3.ExitCode)"
    Pass-Test "7. Adapter fail-closed checks (gemini read-only, codex/gemini ReuseSession)"

    # 8. Git scope violation audit + output truncation test via dummy CLI script
    $gitWs = Join-Path $tmpRoot "git_scope_ws"
    New-Item -ItemType Directory -Path (Join-Path $gitWs "allowed") -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $gitWs "forbidden") -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $gitWs "allowed\ok.txt"), "init", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $gitWs "forbidden\secret.txt"), "init", $utf8NoBom)
    & git -C $gitWs init -b main | Out-Null
    & git -C $gitWs config user.name "Test" | Out-Null
    & git -C $gitWs config user.email "test@example.com" | Out-Null
    & git -C $gitWs add -A | Out-Null
    & git -C $gitWs commit -m "init" | Out-Null

    # Test init_collab .gitignore injection
    & powershell -NoProfile -ExecutionPolicy Bypass -File $initScript -TargetDir $gitWs -Mode multi-session | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "init_collab multi-session failed"
    $giContent = [System.IO.File]::ReadAllText((Join-Path $gitWs ".gitignore"), $utf8NoBom)
    Assert-True (($giContent -match '_collab/logs/') -and ($giContent -match '_collab/REGISTRY\.json')) ".gitignore missing _collab runtime rules"

    # Create a dummy executable .cmd that modifies a file OUTSIDE locked path 'allowed' AND emits > 500 chars
    $dummyCli = Join-Path $tmpRoot "dummy_violator.cmd"
    $dummyBody = @(
        "@echo off",
        "echo modified >> forbidden\secret.txt",
        "powershell -NoProfile -Command `"Write-Output ('X' * 600)`""
    ) -join "`r`n"
    [System.IO.File]::WriteAllText($dummyCli, $dummyBody, [System.Text.Encoding]::ASCII)

    $dispRes = Invoke-PsCapture -ArgList @("-File", $dispatchScript, "-Agent", "codex", "-Workspace", $gitWs, "-Prompt", "do work", "-LockPaths", "allowed", "-Executable", $dummyCli, "-MaxOutputChars", "200")
    $dispExit = $dispRes.ExitCode
    $dispOut = $dispRes.Output
    Assert-True ($dispExit -eq 5) "Out-of-scope modification expected exit 5, got $dispExit`n$($dispOut -join "`n")"
    Assert-True (($dispOut -join "`n") -match '\[SCOPE VIOLATION\]' -and ($dispOut -join "`n") -match 'forbidden/secret\.txt') "Missing SCOPE VIOLATION report"
    Assert-True (($dispOut -join "`n") -match '\[Truncated: showing first 200 of') "Output truncation did not trigger"
    Pass-Test "8. Git post-run scope audit (exit 5), output truncation, and .gitignore auto-rules"

    # 9. GUI + DPAPI smoke test
    $guiCfg = Join-Path $tmpRoot "gui_endpoints.json"
    & powershell -NoProfile -ExecutionPolicy Bypass -STA -File $guiScript -ConfigPath $guiCfg -SmokeTest | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "GUI + DPAPI smoke test failed"
    Pass-Test "9. GUI + DPAPI encryption round-trip smoke test"

    # 10. Release ZIP build test
    & powershell -NoProfile -ExecutionPolicy Bypass -File $buildScript | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "build_release.ps1 failed"
    $zipPath = Join-Path $repoRoot "dist\multi-agent-collab-v$($pJson.version).zip"
    Assert-True (Test-Path -LiteralPath $zipPath) "Release ZIP not found: $zipPath"
    Pass-Test "10. Release ZIP package build ($zipPath)"
} finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ""
Write-Output "=== ALL $passed TESTS PASSED ==="
exit 0
