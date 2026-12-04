[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$ConfigPath = (Join-Path $env:USERPROFILE ".dsh\agy-dsh-collab-endpoints.json"),

    [Parameter(Mandatory = $false)]
    [switch]$SmokeTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

function ConvertTo-YamlSingleQuoted {
    param([string]$Value)
    if ($null -eq $Value) { return "''" }
    return "'" + ($Value -replace "'", "''") + "'"
}

function Resolve-DshForCheck {
    if (-not [string]::IsNullOrWhiteSpace($env:DSH_CMD) -and (Test-Path -LiteralPath $env:DSH_CMD)) {
        return (Resolve-Path -LiteralPath $env:DSH_CMD).Path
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
                $cand = Join-Path $entry.InstallLocation.Trim('"') "resources\runtime\cli\bin\dsh.cmd"
                if (Test-Path -LiteralPath $cand) { return $cand }
            }
            if ($entry.PSObject.Properties["DisplayIcon"] -and -not [string]::IsNullOrWhiteSpace($entry.DisplayIcon)) {
                $exe = ($entry.DisplayIcon -replace ',\d+$', '').Trim().Trim('"')
                if (-not [string]::IsNullOrWhiteSpace($exe)) {
                    $cand = Join-Path (Split-Path -Parent $exe) "resources\runtime\cli\bin\dsh.cmd"
                    if (Test-Path -LiteralPath $cand) { return $cand }
                }
            }
        }
    } catch {}

    foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
        if (-not [string]::IsNullOrWhiteSpace($base)) {
            $sub = if ($base -eq $env:LOCALAPPDATA) { "Programs\DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd" } else { "DeepSeek Harness\resources\runtime\cli\bin\dsh.cmd" }
            $cand = Join-Path $base $sub
            if (Test-Path -LiteralPath $cand) { return $cand }
        }
    }
    return $null
}

function Load-EndpointState {
    param([string]$Path)
    $state = [ordered]@{
        activeProfile = "official"
        profiles      = New-Object System.Collections.Generic.List[object]
    }
    if (Test-Path -LiteralPath $Path) {
        try {
            $raw = [System.IO.File]::ReadAllText($Path, $utf8NoBom)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json
                if ($parsed.PSObject.Properties["activeProfile"] -and -not [string]::IsNullOrWhiteSpace($parsed.activeProfile)) {
                    $state.activeProfile = [string]$parsed.activeProfile
                }
                if ($parsed.PSObject.Properties["profiles"] -and $parsed.profiles) {
                    foreach ($p in $parsed.profiles) {
                        [void]$state.profiles.Add([PSCustomObject]@{
                            name     = [string]$p.name
                            protocol = [string]$p.protocol
                            baseUrl  = [string]$p.baseUrl
                            model    = [string]$p.model
                            apiKey   = if ($p.PSObject.Properties["apiKey"] -and $p.apiKey) { [string]$p.apiKey } else { "" }
                        })
                    }
                }
            }
        } catch {
            # Ignore corrupt file and fall back to default
        }
    }
    return $state
}

function Save-EndpointState {
    param(
        [string]$Path,
        $State
    )
    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $outObj = [ordered]@{
        activeProfile = $State.activeProfile
        profiles      = @($State.profiles | ForEach-Object {
            [ordered]@{
                name     = $_.name
                protocol = $_.protocol
                baseUrl  = $_.baseUrl
                model    = $_.model
                apiKey   = $_.apiKey
            }
        })
    }
    $json = $outObj | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($Path, $json, $utf8NoBom)
}

$script:state = Load-EndpointState -Path $ConfigPath
$officialLabel = "official (官方默认)"

$form = New-Object System.Windows.Forms.Form
$form.Text = "Antigravity + DSH 通道配置 (v1.2.0)"
$form.Size = New-Object System.Drawing.Size(580, 510)
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
$form.MaximizeBox = $false
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)

# Group 1: Active Default Channel
$grpActive = New-Object System.Windows.Forms.GroupBox
$grpActive.Text = "当前默认通道"
$grpActive.Location = New-Object System.Drawing.Point(14, 12)
$grpActive.Size = New-Object System.Drawing.Size(536, 70)
$form.Controls.Add($grpActive)

$lblActive = New-Object System.Windows.Forms.Label
$lblActive.Text = "默认执行通道:"
$lblActive.Location = New-Object System.Drawing.Point(14, 30)
$lblActive.Size = New-Object System.Drawing.Size(96, 22)
$grpActive.Controls.Add($lblActive)

$cmbActive = New-Object System.Windows.Forms.ComboBox
$cmbActive.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cmbActive.Location = New-Object System.Drawing.Point(114, 26)
$cmbActive.Size = New-Object System.Drawing.Size(270, 26)
$grpActive.Controls.Add($cmbActive)

$btnSetActive = New-Object System.Windows.Forms.Button
$btnSetActive.Text = "设为当前默认"
$btnSetActive.Location = New-Object System.Drawing.Point(398, 25)
$btnSetActive.Size = New-Object System.Drawing.Size(120, 28)
$grpActive.Controls.Add($btnSetActive)

# Group 2: Relay Profile Manager
$grpRelay = New-Object System.Windows.Forms.GroupBox
$grpRelay.Text = "中转站配置管理（仅保存在本机 ~/.dsh，不入仓库）"
$grpRelay.Location = New-Object System.Drawing.Point(14, 92)
$grpRelay.Size = New-Object System.Drawing.Size(536, 330)
$form.Controls.Add($grpRelay)

$lstProfiles = New-Object System.Windows.Forms.ListBox
$lstProfiles.Location = New-Object System.Drawing.Point(14, 28)
$lstProfiles.Size = New-Object System.Drawing.Size(150, 232)
$grpRelay.Controls.Add($lstProfiles)

$btnNew = New-Object System.Windows.Forms.Button
$btnNew.Text = "新建空白"
$btnNew.Location = New-Object System.Drawing.Point(14, 272)
$btnNew.Size = New-Object System.Drawing.Size(150, 30)
$grpRelay.Controls.Add($btnNew)

# Right-hand editor fields
$lblName = New-Object System.Windows.Forms.Label
$lblName.Text = "配置名称:"
$lblName.Location = New-Object System.Drawing.Point(180, 30)
$lblName.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblName)

$txtName = New-Object System.Windows.Forms.TextBox
$txtName.Location = New-Object System.Drawing.Point(264, 27)
$txtName.Size = New-Object System.Drawing.Size(254, 24)
$grpRelay.Controls.Add($txtName)

$lblProto = New-Object System.Windows.Forms.Label
$lblProto.Text = "接口协议:"
$lblProto.Location = New-Object System.Drawing.Point(180, 68)
$lblProto.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblProto)

$cmbProto = New-Object System.Windows.Forms.ComboBox
$cmbProto.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cmbProto.Location = New-Object System.Drawing.Point(264, 65)
$cmbProto.Size = New-Object System.Drawing.Size(254, 24)
[void]$cmbProto.Items.AddRange(@("openai-completions", "anthropic-messages", "openai-responses", "google-generative-ai"))
$cmbProto.SelectedIndex = 0
$grpRelay.Controls.Add($cmbProto)

$lblUrl = New-Object System.Windows.Forms.Label
$lblUrl.Text = "Base URL:"
$lblUrl.Location = New-Object System.Drawing.Point(180, 106)
$lblUrl.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblUrl)

$txtUrl = New-Object System.Windows.Forms.TextBox
$txtUrl.Location = New-Object System.Drawing.Point(264, 103)
$txtUrl.Size = New-Object System.Drawing.Size(254, 24)
$grpRelay.Controls.Add($txtUrl)

$lblModel = New-Object System.Windows.Forms.Label
$lblModel.Text = "模型 ID:"
$lblModel.Location = New-Object System.Drawing.Point(180, 144)
$lblModel.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblModel)

$txtModel = New-Object System.Windows.Forms.TextBox
$txtModel.Location = New-Object System.Drawing.Point(264, 141)
$txtModel.Size = New-Object System.Drawing.Size(254, 24)
$grpRelay.Controls.Add($txtModel)

$lblKey = New-Object System.Windows.Forms.Label
$lblKey.Text = "API Key:"
$lblKey.Location = New-Object System.Drawing.Point(180, 182)
$lblKey.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblKey)

$txtKey = New-Object System.Windows.Forms.TextBox
$txtKey.Location = New-Object System.Drawing.Point(264, 179)
$txtKey.Size = New-Object System.Drawing.Size(254, 24)
$txtKey.UseSystemPasswordChar = $true
$grpRelay.Controls.Add($txtKey)

$chkShowKey = New-Object System.Windows.Forms.CheckBox
$chkShowKey.Text = "显示密钥"
$chkShowKey.Location = New-Object System.Drawing.Point(264, 210)
$chkShowKey.Size = New-Object System.Drawing.Size(90, 22)
$grpRelay.Controls.Add($chkShowKey)

$lblKeyHint = New-Object System.Windows.Forms.Label
$lblKeyHint.Text = "（留空则读取 AGY_DSH_RELAY_API_KEY）"
$lblKeyHint.ForeColor = [System.Drawing.Color]::DimGray
$lblKeyHint.Location = New-Object System.Drawing.Point(262, 236)
$lblKeyHint.Size = New-Object System.Drawing.Size(260, 20)
$grpRelay.Controls.Add($lblKeyHint)

$btnSave = New-Object System.Windows.Forms.Button
$btnSave.Text = "保存配置"
$btnSave.Location = New-Object System.Drawing.Point(180, 272)
$btnSave.Size = New-Object System.Drawing.Size(106, 30)
$grpRelay.Controls.Add($btnSave)

$btnDelete = New-Object System.Windows.Forms.Button
$btnDelete.Text = "删除配置"
$btnDelete.Location = New-Object System.Drawing.Point(296, 272)
$btnDelete.Size = New-Object System.Drawing.Size(106, 30)
$grpRelay.Controls.Add($btnDelete)

$btnValidate = New-Object System.Windows.Forms.Button
$btnValidate.Text = "校验配置"
$btnValidate.Location = New-Object System.Drawing.Point(412, 272)
$btnValidate.Size = New-Object System.Drawing.Size(106, 30)
$grpRelay.Controls.Add($btnValidate)

# Bottom Status Bar
$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Location = New-Object System.Drawing.Point(16, 432)
$lblStatus.Size = New-Object System.Drawing.Size(534, 34)
$lblStatus.ForeColor = [System.Drawing.Color]::DarkSlateGray
$form.Controls.Add($lblStatus)

function Refresh-UiLists {
    $cmbActive.Items.Clear()
    [void]$cmbActive.Items.Add($officialLabel)
    $lstProfiles.Items.Clear()

    foreach ($p in $script:state.profiles) {
        [void]$cmbActive.Items.Add($p.name)
        [void]$lstProfiles.Items.Add($p.name)
    }

    if ($script:state.activeProfile -eq "official") {
        $cmbActive.SelectedIndex = 0
    } else {
        $idx = $cmbActive.Items.IndexOf($script:state.activeProfile)
        if ($idx -ge 0) {
            $cmbActive.SelectedIndex = $idx
        } else {
            $script:state.activeProfile = "official"
            $cmbActive.SelectedIndex = 0
        }
    }

    $lblStatus.Text = "当前默认: $($script:state.activeProfile) | 配置文件: $ConfigPath"
}

$chkShowKey.Add_CheckedChanged({
    $txtKey.UseSystemPasswordChar = (-not $chkShowKey.Checked)
})

$lstProfiles.Add_SelectedIndexChanged({
    $sel = $lstProfiles.SelectedItem
    if (-not $sel) { return }
    $match = $script:state.profiles | Where-Object { $_.name -eq [string]$sel } | Select-Object -First 1
    if ($match) {
        $txtName.Text = $match.name
        $protoIdx = $cmbProto.Items.IndexOf($match.protocol)
        if ($protoIdx -ge 0) { $cmbProto.SelectedIndex = $protoIdx }
        $txtUrl.Text = $match.baseUrl
        $txtModel.Text = $match.model
        $txtKey.Text = $match.apiKey
    }
})

$btnNew.Add_Click({
    $lstProfiles.ClearSelected()
    $txtName.Text = ""
    $cmbProto.SelectedIndex = 0
    $txtUrl.Text = ""
    $txtModel.Text = ""
    $txtKey.Text = ""
    $txtName.Focus()
})

$btnSetActive.Add_Click({
    $selectedText = [string]$cmbActive.SelectedItem
    $targetProfile = if ($selectedText -eq $officialLabel) { "official" } else { $selectedText }
    $script:state.activeProfile = $targetProfile
    Save-EndpointState -Path $ConfigPath -State $script:state
    Refresh-UiLists
    [System.Windows.Forms.MessageBox]::Show("默认通道已切换为: $targetProfile", "保存成功", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
})

$btnSave.Add_Click({
    $nameVal = $txtName.Text.Trim()
    $protoVal = [string]$cmbProto.SelectedItem
    $urlVal = $txtUrl.Text.Trim()
    $modelVal = $txtModel.Text.Trim()
    $keyVal = $txtKey.Text.Trim()

    if ([string]::IsNullOrWhiteSpace($nameVal) -or $nameVal -eq "official") {
        [System.Windows.Forms.MessageBox]::Show("配置名称不能为空，且不能命名为 official。", "校验失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if ($urlVal -notmatch '^https?://') {
        [System.Windows.Forms.MessageBox]::Show("Base URL 必须以 http:// 或 https:// 开头。", "校验失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }
    if ([string]::IsNullOrWhiteSpace($modelVal)) {
        [System.Windows.Forms.MessageBox]::Show("模型 ID 不能为空。", "校验失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $existing = $script:state.profiles | Where-Object { $_.name -eq $nameVal } | Select-Object -First 1
    if ($existing) {
        $existing.protocol = $protoVal
        $existing.baseUrl = $urlVal
        $existing.model = $modelVal
        $existing.apiKey = $keyVal
    } else {
        [void]$script:state.profiles.Add([PSCustomObject]@{
            name     = $nameVal
            protocol = $protoVal
            baseUrl  = $urlVal
            model    = $modelVal
            apiKey   = $keyVal
        })
    }

    Save-EndpointState -Path $ConfigPath -State $script:state
    Refresh-UiLists
    $lstProfiles.SelectedItem = $nameVal
    [System.Windows.Forms.MessageBox]::Show("已保存配置: $nameVal", "保存成功", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
})

$btnDelete.Add_Click({
    $sel = $lstProfiles.SelectedItem
    if (-not $sel) {
        [System.Windows.Forms.MessageBox]::Show("请先在左侧列表选择一个要删除的配置。", "提示", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        return
    }
    $targetName = [string]$sel
    for ($i = $script:state.profiles.Count - 1; $i -ge 0; $i--) {
        if ($script:state.profiles[$i].name -eq $targetName) {
            $script:state.profiles.RemoveAt($i)
        }
    }
    if ($script:state.activeProfile -eq $targetName) {
        $script:state.activeProfile = "official"
    }
    Save-EndpointState -Path $ConfigPath -State $script:state
    Refresh-UiLists
    $btnNew.PerformClick()
})

$btnValidate.Add_Click({
    $nameVal = $txtName.Text.Trim()
    $protoVal = [string]$cmbProto.SelectedItem
    $urlVal = $txtUrl.Text.Trim()
    $modelVal = $txtModel.Text.Trim()

    if ([string]::IsNullOrWhiteSpace($nameVal) -or ($urlVal -notmatch '^https?://') -or [string]::IsNullOrWhiteSpace($modelVal)) {
        [System.Windows.Forms.MessageBox]::Show("请先填写有效的配置名称、Base URL 和模型 ID。", "校验失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $dshExe = Resolve-DshForCheck
    if (-not $dshExe) {
        [System.Windows.Forms.MessageBox]::Show("未找到 DSH CLI，无法执行配置 Schema 校验。", "未找到 DSH", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $testPatchDir = Join-Path $env:USERPROFILE ".dsh"
    if (-not (Test-Path -LiteralPath $testPatchDir)) {
        New-Item -ItemType Directory -Path $testPatchDir -Force | Out-Null
    }
    $testPatchPath = Join-Path $testPatchDir "agy-dsh-collab-test.patch.yml"

    $yaml = @(
        "- id: llm-pi-ai",
        "  config:",
        "    providers:",
        "      custom-relay:",
        "        displayName: $(ConvertTo-YamlSingleQuoted $nameVal)",
        "        api: $(ConvertTo-YamlSingleQuoted $protoVal)",
        "        baseURL: $(ConvertTo-YamlSingleQuoted $urlVal)",
        "        apiKeyEnv: 'AGY_DSH_RELAY_API_KEY'",
        "        models:",
        "          - id: $(ConvertTo-YamlSingleQuoted $modelVal)",
        "- id: agent-default-model",
        "  config:",
        "    provider: 'custom-relay'",
        "    model: $(ConvertTo-YamlSingleQuoted $modelVal)"
    ) -join "`n"

    [System.IO.File]::WriteAllText($testPatchPath, $yaml, $utf8NoBom)
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = "cmd.exe"
        $psi.Arguments = "/d /c `"`"$dshExe`" --profile headless --patch `"$testPatchPath`" --dump-config`""
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $utf8NoBom
        $psi.StandardErrorEncoding = $utf8NoBom

        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        $outTxt = $outTask.GetAwaiter().GetResult()
        $errTxt = $errTask.GetAwaiter().GetResult()

        if ($proc.ExitCode -eq 0 -and ($outTxt -match 'custom-relay')) {
            [System.Windows.Forms.MessageBox]::Show("DSH 配置校验通过！`n协议: $protoVal`n模型: $modelVal`n（未消耗 API 额度）", "校验通过", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Information) | Out-Null
        } else {
            $detail = if ($errTxt) { $errTxt } else { $outTxt }
            [System.Windows.Forms.MessageBox]::Show("DSH 配置校验失败 (ExitCode=$($proc.ExitCode)):`n$detail", "校验失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        }
    } finally {
        if (Test-Path -LiteralPath $testPatchPath) {
            Remove-Item -LiteralPath $testPatchPath -Force -ErrorAction SilentlyContinue
        }
    }
})

Refresh-UiLists

if ($SmokeTest) {
    if ($cmbActive.SelectedItem -ne $officialLabel) { throw "Expected default active selection to be official" }
    if ($cmbProto.Items.Count -ne 4) { throw "Expected 4 supported protocols" }
    $form.Dispose()
    Write-Output "[GUI SMOKE OK] Form initialized, defaults verified (activeProfile=$($script:state.activeProfile), protocols=$($cmbProto.Items.Count))."
    exit 0
}

[void]$form.ShowDialog()
