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

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$repoRoot = Split-Path -Parent $PSScriptRoot
$scriptsDir = Join-Path $repoRoot "skills\multi-agent-collab\scripts"
$lockScript = Join-Path $scriptsDir "lock_manager.ps1"
$initScript = Join-Path $scriptsDir "init_collab.ps1"
$installScript = Join-Path $scriptsDir "install_plugin.ps1"
$dispatchScript = Join-Path $scriptsDir "dispatch.ps1"
$controlCenterScript = Join-Path $scriptsDir "control_center.ps1"
$guiScript = Join-Path $scriptsDir "config_gui.ps1"
$doctorScript = Join-Path $scriptsDir "doctor.ps1"
$cliScript = Join-Path $scriptsDir "cli.ps1"
$buildScript = Join-Path $scriptsDir "build_release.ps1"
$setupCmd = Join-Path $repoRoot "setup.cmd"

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
    Assert-True ($errs.Count -eq 0) "AST errors in $($f.FullName): $(($errs | ForEach-Object { $_.Message }) -join '; ')"
}
Pass-Test "1. AST syntax check ($($psFiles.Count) PowerShell files)"

# 2. plugin.json + strict SKILL.md YAML frontmatter check
$pJson = [System.IO.File]::ReadAllText((Join-Path $repoRoot "plugin.json"), $utf8NoBom) | ConvertFrom-Json
Assert-True ($pJson.name -eq "multi-agent-collab") "plugin.json name mismatch"
Assert-True ($pJson.version -eq "3.1.0") "plugin.json version expected 3.1.0, got $($pJson.version)"
Assert-True ($pJson.suggestedPrompts.Count -eq 3) "plugin.json suggestedPrompts count != 3"

$skillPath = Join-Path $repoRoot "skills\multi-agent-collab\SKILL.md"
$skillLines = [System.IO.File]::ReadAllLines($skillPath, $utf8NoBom)
Assert-True ($skillLines[0].Trim() -eq "---") "SKILL.md missing opening ---"
$endIdx = -1
$foundSkillVer = $false
for ($i = 1; $i -lt $skillLines.Count; $i++) {
    if ($skillLines[$i].Trim() -eq "---") { $endIdx = $i; break }
    $line = $skillLines[$i]
    if ($line -match '^\s*version:\s*"?([0-9]+\.[0-9]+\.[0-9]+)"?\s*$') {
        Assert-True ($Matches[1] -eq $pJson.version) "SKILL.md metadata.version ($($Matches[1])) != plugin.json ($($pJson.version))"
        $foundSkillVer = $true
    }
    if ($line -match '^\s*([a-zA-Z0-9_-]+):\s*(.+)$') {
        $val = $Matches[2].Trim()
        $isQuoted = ($val.StartsWith('"') -and $val.EndsWith('"')) -or ($val.StartsWith("'") -and $val.EndsWith("'"))
        if (-not $isQuoted) {
            Assert-True (-not ($val -match ':\s')) "SKILL.md frontmatter line $($i+1) has unquoted ': ' -> $line"
        }
    }
}
Assert-True ($endIdx -gt 1) "SKILL.md missing closing ---"
Assert-True $foundSkillVer "SKILL.md missing metadata.version matching plugin.json"
Pass-Test "2. plugin.json & strict SKILL.md YAML frontmatter check (v$($pJson.version))"

# 3. Hygiene check (no personal/machine/secret strings)
$hits = Get-ChildItem -LiteralPath $repoRoot -Recurse -File | Where-Object {
    $_.FullName -notmatch '\\(\.git|dist|tests)\\'
} | Select-String -Pattern '09_PX4|PX4_Project|lenovo|07_AIagent|sk-'
Assert-True ($null -eq $hits -or $hits.Count -eq 0) "Hygiene scan found forbidden string matches: $(($hits | ForEach-Object { $_.Path + ':' + $_.LineNumber }) -join ', ')"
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

    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action check -Paths "src/../lib" | Out-Null
    Assert-True ($LASTEXITCODE -eq 3) "src/../lib bypass check expected exit 3, got $LASTEXITCODE"

    $escRes = Invoke-PsCapture -ArgList @("-File", $lockScript, "-Workspace", $pathWs, "-Action", "check", "-Paths", "../../outside")
    Assert-True ($escRes.ExitCode -eq 2) "../../outside escape check expected exit 2, got $($escRes.ExitCode)"

    $regFile = Join-Path $pathWs "_collab\REGISTRY.json"
    $mtimeBefore = (Get-Item -LiteralPath $regFile).LastWriteTimeUtc.Ticks
    Start-Sleep -Milliseconds 50
    & powershell -NoProfile -ExecutionPolicy Bypass -File $lockScript -Workspace $pathWs -Action status | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "status failed"
    $mtimeAfter = (Get-Item -LiteralPath $regFile).LastWriteTimeUtc.Ticks
    Assert-True ($mtimeBefore -eq $mtimeAfter) "status modified REGISTRY.json!"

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

    & powershell -NoProfile -ExecutionPolicy Bypass -File $initScript -TargetDir $gitWs -Mode multi-session -Language en | Out-Null
    Assert-True ($LASTEXITCODE -eq 0) "init_collab multi-session failed"
    $giContent = [System.IO.File]::ReadAllText((Join-Path $gitWs ".gitignore"), $utf8NoBom)
    Assert-True (($giContent -match '_collab/logs/') -and ($giContent -match '_collab/REGISTRY\.json')) ".gitignore missing _collab runtime rules"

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

    # 9. Bilingual init_collab test (EN & ZH templates)
    $enWs = Join-Path $tmpRoot "bilingual_en"
    $zhWs = Join-Path $tmpRoot "bilingual_zh"
    New-Item -ItemType Directory -Path $enWs -Force | Out-Null
    New-Item -ItemType Directory -Path $zhWs -Force | Out-Null

    $enRes = Invoke-PsCapture -ArgList @("-File", $initScript, "-TargetDir", $enWs, "-Mode", "full", "-Language", "en", "-DispatchPolicy", "quota-saver", "-WriteIdeRules", "-IncludeGeminiRule")
    Assert-True ($enRes.ExitCode -eq 0) "init_collab -Language en failed: $($enRes.Output -join "`n")"
    $enAgents = [System.IO.File]::ReadAllText((Join-Path $enWs "AGENTS.md"), $utf8NoBom)
    $enReg = [System.IO.File]::ReadAllText((Join-Path $enWs "_collab\REGISTRY.json"), $utf8NoBom) | ConvertFrom-Json
    Assert-True ($enAgents -match "Multi-Agent & Multi-Session Collaboration Protocol") "EN AGENTS.md missing expected English title"
    Assert-True ($enAgents -match "quota-saver") "EN AGENTS.md missing quota-saver policy"
    Assert-True ($enAgents -notmatch "[\u4e00-\u9fff]") "EN AGENTS.md unexpectedly contains Chinese characters"
    Assert-True ($enReg.schemaVersion -eq 2) "EN REGISTRY.json schemaVersion != 2"
    Assert-True (Test-Path -LiteralPath (Join-Path $enWs "CLAUDE.md")) "WriteIdeRules did not create CLAUDE.md"
    Assert-True (Test-Path -LiteralPath (Join-Path $enWs ".cursor\rules\multi-agent-collab.mdc")) "WriteIdeRules did not create Cursor rule"

    $zhRes = Invoke-PsCapture -ArgList @("-File", $initScript, "-TargetDir", $zhWs, "-Mode", "full", "-Language", "zh", "-DispatchPolicy", "balanced", "-IncludeGeminiRule")
    Assert-True ($zhRes.ExitCode -eq 0) "init_collab -Language zh failed: $($zhRes.Output -join "`n")"
    $zhAgents = [System.IO.File]::ReadAllText((Join-Path $zhWs "AGENTS.md"), $utf8NoBom)
    Assert-True ($zhAgents -match "[\u4e00-\u9fff]" -and $zhAgents -match "balanced") "ZH AGENTS.md missing Chinese or balanced policy content"
    Pass-Test "9. Bilingual init_collab test (EN quota-saver + IDE rules, ZH balanced)"

    # 10. Multi-host install_plugin.ps1 test (all 4 hosts + orphan/legacy cleanup + JSON detect + uninstall)
    $fakeHome = Join-Path $tmpRoot "fake_home"
    foreach ($d in @(".gemini", ".claude", ".codex", ".cursor")) {
        New-Item -ItemType Directory -Path (Join-Path $fakeHome $d) -Force | Out-Null
    }
    $agyDest = Join-Path $fakeHome ".gemini\config\plugins\multi-agent-collab"
    $agyOrphanDir = Join-Path $agyDest "skills\multi-agent-collab\scripts"
    New-Item -ItemType Directory -Path $agyOrphanDir -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $agyDest "install.cmd"), "legacy", $utf8NoBom)
    [System.IO.File]::WriteAllText((Join-Path $agyOrphanDir "stale_orphan.ps1"), "# orphan", $utf8NoBom)

    $instRes = Invoke-PsCapture -ArgList @("-File", $installScript, "-Targets", "antigravity,claude,codex,cursor", "-CustomRootDir", $fakeHome)
    Assert-True ($instRes.ExitCode -eq 0) "Multi-host install failed: $($instRes.Output -join "`n")"
    Assert-True (Test-Path -LiteralPath (Join-Path $agyDest "setup.cmd")) "Antigravity missing setup.cmd"
    Assert-True (Test-Path -LiteralPath (Join-Path $agyDest "Setup.exe")) "Antigravity missing Setup.exe"
    Assert-True (Test-Path -LiteralPath (Join-Path $agyDest "rules\AGENTS.md")) "Antigravity missing always-on rules/AGENTS.md"
    Assert-True (Test-Path -LiteralPath (Join-Path $agyDest "assets\logo.svg")) "Antigravity missing assets/logo.svg"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $agyDest "install.cmd"))) "Legacy install.cmd was not cleaned"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $agyOrphanDir "stale_orphan.ps1"))) "Orphan script was not cleaned"
    foreach ($hostDir in @(".claude\skills\multi-agent-collab", ".codex\skills\multi-agent-collab", ".cursor\skills\multi-agent-collab")) {
        $hd = Join-Path $fakeHome $hostDir
        Assert-True (Test-Path -LiteralPath (Join-Path $hd "SKILL.md")) "$hostDir missing SKILL.md"
        Assert-True (Test-Path -LiteralPath (Join-Path $hd "LICENSE")) "$hostDir missing LICENSE"
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $hd "scripts\build_release.ps1"))) "$hostDir should exclude build_release.ps1"
    }

    $detRes = Invoke-PsCapture -ArgList @("-File", $installScript, "-DetectOnly", "-AsJson", "-CustomRootDir", $fakeHome)
    Assert-True ($detRes.ExitCode -eq 0) "DetectOnly -AsJson failed"
    $detJson = ($detRes.Output -join "`n") | ConvertFrom-Json
    Assert-True ($detJson.hosts.Count -eq 4) "Expected 4 hosts in DetectOnly JSON"
    foreach ($h in $detJson.hosts) {
        Assert-True ($h.detected -and $h.installed -and ($h.installedVersion -eq $pJson.version)) "Host $($h.id) inventory mismatch"
    }

    $unRes = Invoke-PsCapture -ArgList @("-File", $installScript, "-Targets", "claude,cursor", "-Uninstall", "-CustomRootDir", $fakeHome)
    Assert-True ($unRes.ExitCode -eq 0) "Uninstall failed"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fakeHome ".claude\skills\multi-agent-collab"))) "Claude uninstall did not remove folder"
    Assert-True (-not (Test-Path -LiteralPath (Join-Path $fakeHome ".cursor\skills\multi-agent-collab"))) "Cursor uninstall did not remove folder"
    Pass-Test "10. Multi-host install_plugin.ps1 (4 hosts, legacy/orphan cleanup, DetectOnly JSON, uninstall)"

    # 11. doctor.ps1 -AsJson + cli.ps1 + setup.cmd routing test
    $docRes = Invoke-PsCapture -ArgList @("-File", $doctorScript, "-AsJson")
    Assert-True ($docRes.ExitCode -eq 0) "doctor.ps1 -AsJson failed: $($docRes.Output -join "`n")"
    $docJson = ($docRes.Output -join "`n") | ConvertFrom-Json
    Assert-True ($docJson.checks.Count -ge 5) "doctor.ps1 returned too few checks"

    $cliHelp = Invoke-PsCapture -ArgList @("-File", $cliScript, "help")
    Assert-True (($cliHelp.ExitCode -eq 0) -and (($cliHelp.Output -join "`n") -match "setup\.cmd install")) "cli.ps1 help failed"
    $cliVer = Invoke-PsCapture -ArgList @("-File", $cliScript, "version")
    Assert-True (($cliVer.ExitCode -eq 0) -and (($cliVer.Output -join "`n") -match "v3\.1\.0")) "cli.ps1 version failed"
    $cliBad = Invoke-PsCapture -ArgList @("-File", $cliScript, "nonexistent-subcmd")
    Assert-True ($cliBad.ExitCode -eq 2) "cli.ps1 unknown subcommand expected exit 2, got $($cliBad.ExitCode)"

    $oldPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $cmdOut = & cmd.exe /c "`"$setupCmd`" version" 2>&1
        $cmdCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $oldPref
    }
    Assert-True (($cmdCode -eq 0) -and (($cmdOut -join "`n") -match "v3\.1\.0")) "setup.cmd version failed (exit $cmdCode): $($cmdOut -join "`n")"
    Pass-Test "11. doctor.ps1 -AsJson, cli.ps1 router, and setup.cmd dispatch check"

    # 12. Fluent WPF Control Center + DPAPI + config_gui.ps1 backward-compat smoke test
    $guiCfg = Join-Path $tmpRoot "gui_endpoints.json"
    $uiCfg = Join-Path $tmpRoot "gui_ui.json"
    $wpfRes = Invoke-PsCapture -ArgList @("-STA", "-File", $controlCenterScript, "-ConfigPath", $guiCfg, "-UiConfigPath", $uiCfg, "-SmokeTest")
    Assert-True ($wpfRes.ExitCode -eq 0) "WPF Control Center smoke test failed (exit $($wpfRes.ExitCode)):`n$($wpfRes.Output -join "`n")"
    $shimRes = Invoke-PsCapture -ArgList @("-STA", "-File", $guiScript, "-ConfigPath", $guiCfg, "-SmokeTest")
    Assert-True ($shimRes.ExitCode -eq 0) "config_gui.ps1 compat shim smoke test failed (exit $($shimRes.ExitCode)):`n$($shimRes.Output -join "`n")"
    Pass-Test "12. Fluent WPF Control Center (i18n + Light/Dark + DPAPI) & config_gui.ps1 shim smoke test"

    # 13. Dual POSIX ZIP build & strict archive verification
    $relRes = Invoke-PsCapture -ArgList @("-File", $buildScript, "-Format", "all")
    Assert-True ($relRes.ExitCode -eq 0) "build_release.ps1 -Format all failed:`n$($relRes.Output -join "`n")"

    $pluginZip = Join-Path $repoRoot "dist\multi-agent-collab-v$($pJson.version).zip"
    $agensiZip = Join-Path $repoRoot "dist\agensi-multi-agent-collab-v$($pJson.version).zip"
    Assert-True (Test-Path -LiteralPath $pluginZip) "Plugin ZIP not found: $pluginZip"
    Assert-True (Test-Path -LiteralPath $agensiZip) "Agensi ZIP not found: $agensiZip"

    foreach ($zp in @($pluginZip, $agensiZip)) {
        $z = [System.IO.Compression.ZipFile]::OpenRead($zp)
        try {
            $names = @($z.Entries | ForEach-Object { $_.FullName })
            Assert-True ($names.Count -gt 5) "Archive too small: $zp"
            foreach ($en in $names) {
                Assert-True (-not $en.Contains('\')) "Backslash found in POSIX ZIP ($zp): $en"
                Assert-True ($en -notmatch '(^|/)(\.git|dist)/') "Forbidden folder leaked in ZIP ($zp): $en"
                Assert-True ($en -notmatch '(^|/)(install|gui)\.cmd$') "Legacy launcher leaked in ZIP ($zp): $en"
            }
            if ($zp -eq $pluginZip) {
                Assert-True ($names -contains "multi-agent-collab/Setup.exe") "Plugin ZIP missing Setup.exe"
                Assert-True ($names -contains "multi-agent-collab/setup.cmd") "Plugin ZIP missing setup.cmd"
                Assert-True ($names -contains "multi-agent-collab/plugin.json") "Plugin ZIP missing plugin.json"
                Assert-True ($names -contains "multi-agent-collab/rules/AGENTS.md") "Plugin ZIP missing rules/AGENTS.md"
                Assert-True ($names -contains "multi-agent-collab/assets/logo.svg") "Plugin ZIP missing assets/logo.svg"
                Assert-True ($names -contains "multi-agent-collab/README.md") "Plugin ZIP missing README.md"
                Assert-True ($names -contains "multi-agent-collab/README.zh-CN.md") "Plugin ZIP missing README.zh-CN.md"
                Assert-True ($names -contains "multi-agent-collab/skills/multi-agent-collab/assets/app.ico") "Plugin ZIP missing assets/app.ico"
                Assert-True ($names -contains "multi-agent-collab/skills/multi-agent-collab/scripts/control_center.ps1") "Plugin ZIP missing control_center.ps1"
            } else {
                Assert-True ($names -contains "multi-agent-collab/SKILL.md") "Agensi ZIP missing SKILL.md"
                Assert-True ($names -contains "multi-agent-collab/LICENSE") "Agensi ZIP missing LICENSE"
                Assert-True ($names -contains "multi-agent-collab/assets/app.ico") "Agensi ZIP missing assets/app.ico"
                Assert-True ($names -contains "multi-agent-collab/scripts/control_center.ps1") "Agensi ZIP missing scripts/control_center.ps1"
                Assert-True ($names -contains "multi-agent-collab/templates/en/AGENTS.md") "Agensi ZIP missing templates/en/AGENTS.md"
                Assert-True ($names -contains "multi-agent-collab/templates/zh-CN/AGENTS.md") "Agensi ZIP missing templates/zh-CN/AGENTS.md"
                Assert-True (-not ($names -contains "multi-agent-collab/plugin.json")) "Agensi ZIP must not include plugin.json"
                Assert-True (-not ($names -contains "multi-agent-collab/scripts/build_release.ps1")) "Agensi ZIP must not include build_release.ps1"
                Assert-True (-not ($names -contains "multi-agent-collab/scripts/build_launcher.ps1")) "Agensi ZIP must not include build_launcher.ps1"
                Assert-True (-not ($names | Where-Object { $_ -match '\.exe$' })) "Agensi ZIP must not include any .exe binary"
            }
        } finally {
            $z.Dispose()
        }
    }
    Pass-Test "13. Dual POSIX ZIP build & strict archive audit (plugin + agensi)"
} finally {
    if (Test-Path -LiteralPath $tmpRoot) {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Output ""
Write-Output "=== ALL $passed TESTS PASSED ==="
exit 0
