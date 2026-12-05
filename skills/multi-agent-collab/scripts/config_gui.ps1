[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$ConfigPath = (Join-Path $env:USERPROFILE ".dsh\multi-agent-endpoints.json"),

    [Parameter(Mandatory = $false)]
    [switch]$SmokeTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
} catch {}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Security
[System.Windows.Forms.Application]::EnableVisualStyles()

function Protect-ApiKeyDpapi {
    param([string]$PlainKey)
    if ([string]::IsNullOrWhiteSpace($PlainKey)) { return "" }
    $rawBytes = [System.Text.Encoding]::UTF8.GetBytes($PlainKey)
    $encBytes = [System.Security.Cryptography.ProtectedData]::Protect(
        $rawBytes,
        $null,
        [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Convert]::ToBase64String($encBytes)
}

function Unprotect-ApiKeyDpapi {
    param([string]$ProtectedBase64)
    if ([string]::IsNullOrWhiteSpace($ProtectedBase64)) { return "" }
    $encBytes = [System.Convert]::FromBase64String($ProtectedBase64)
    $rawBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $encBytes,
        $null,
        [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Text.Encoding]::UTF8.GetString($rawBytes)
}

function ConvertTo-YamlSingleQuoted {
    param([string]$Value)
    if ($null -eq $Value) { return "''" }
    return "'" + ($Value -replace "'", "''") + "'"
}

function Get-ModelListEndpointCandidates {
    param(
        [string]$Protocol,
        [string]$BaseUrl
    )
    $base = $BaseUrl.Trim().TrimEnd('/')
    if ($Protocol -eq "google-generative-ai") {
        if ($base -match '/v1(beta)?$') {
            return , @("$base/models")
        }
        return , @("$base/v1beta/models", "$base/v1/models", "$base/models")
    }
    if ($base -match '/v\d+$') {
        return , @("$base/models")
    }
    return , @("$base/v1/models", "$base/models")
}

function Extract-ModelIdsFromResponse {
    param($Resp)
    $ids = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Resp) { return @() }

    if ($Resp.PSObject.Properties["data"] -and $Resp.data) {
        foreach ($item in $Resp.data) {
            if ($item -is [string]) {
                [void]$ids.Add($item)
            } elseif ($item.PSObject.Properties["id"] -and -not [string]::IsNullOrWhiteSpace($item.id)) {
                [void]$ids.Add([string]$item.id)
            }
        }
    }
    if ($ids.Count -eq 0 -and $Resp.PSObject.Properties["models"] -and $Resp.models) {
        foreach ($item in $Resp.models) {
            if ($item -is [string]) {
                [void]$ids.Add(($item -replace '^models/', ''))
            } elseif ($item.PSObject.Properties["id"] -and -not [string]::IsNullOrWhiteSpace($item.id)) {
                [void]$ids.Add([string]$item.id)
            } elseif ($item.PSObject.Properties["name"] -and -not [string]::IsNullOrWhiteSpace($item.name)) {
                [void]$ids.Add(([string]$item.name -replace '^models/', ''))
            }
        }
    }
    return , @($ids | Sort-Object -Unique)
}

function Fetch-RelayModels {
    param(
        [string]$Protocol,
        [string]$BaseUrl,
        [string]$ApiKey
    )
    $effectiveKey = if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { $ApiKey.Trim() } else { $env:AGY_DSH_RELAY_API_KEY }
    $urls = Get-ModelListEndpointCandidates -Protocol $Protocol -BaseUrl $BaseUrl
    $lastErr = "未能从接口解析到模型列表。"

    foreach ($url in $urls) {
        $attempts = New-Object System.Collections.Generic.List[object]
        if ($Protocol -eq "anthropic-messages") {
            if (-not [string]::IsNullOrWhiteSpace($effectiveKey)) {
                [void]$attempts.Add(@{ Url = $url; Headers = @{ "x-api-key" = $effectiveKey; "anthropic-version" = "2023-06-01" } })
                [void]$attempts.Add(@{ Url = $url; Headers = @{ "Authorization" = "Bearer $effectiveKey" } })
            } else {
                [void]$attempts.Add(@{ Url = $url; Headers = @{ "anthropic-version" = "2023-06-01" } })
            }
        } elseif ($Protocol -eq "google-generative-ai") {
            if (-not [string]::IsNullOrWhiteSpace($effectiveKey)) {
                [void]$attempts.Add(@{ Url = $url; Headers = @{ "x-goog-api-key" = $effectiveKey } })
                $sep = if ($url -match '\?') { '&' } else { '?' }
                [void]$attempts.Add(@{ Url = "${url}${sep}key=$([uri]::EscapeDataString($effectiveKey))"; Headers = @{} })
            } else {
                [void]$attempts.Add(@{ Url = $url; Headers = @{} })
            }
        } else {
            $hdrs = @{}
            if (-not [string]::IsNullOrWhiteSpace($effectiveKey)) {
                $hdrs["Authorization"] = "Bearer $effectiveKey"
            }
            [void]$attempts.Add(@{ Url = $url; Headers = $hdrs })
        }

        foreach ($att in $attempts) {
            try {
                $resp = Invoke-RestMethod -Uri $att.Url -Method Get -Headers $att.Headers -TimeoutSec 12
                $models = Extract-ModelIdsFromResponse -Resp $resp
                if ($models.Count -gt 0) {
                    return @{
                        Success = $true
                        Models  = $models
                        Source  = $url
                        Error   = ""
                    }
                }
            } catch {
                $lastErr = $_.Exception.Message
            }
        }
    }

    return @{
        Success = $false
        Models  = @()
        Source  = ""
        Error   = $lastErr
    }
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
    $readPath = $Path
    $legacyPath = Join-Path $env:USERPROFILE ".dsh\agy-dsh-collab-endpoints.json"
    try {
        if ((-not (Test-Path -LiteralPath $readPath)) -and (Test-Path -LiteralPath $legacyPath)) {
            $readPath = $legacyPath
        }
    } catch {}
    $canRead = $false
    try { $canRead = Test-Path -LiteralPath $readPath } catch {}
    if ($canRead) {
        try {
            $raw = [System.IO.File]::ReadAllText($readPath, $utf8NoBom)
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $parsed = $raw | ConvertFrom-Json
                if ($parsed.PSObject.Properties["activeProfile"] -and -not [string]::IsNullOrWhiteSpace($parsed.activeProfile)) {
                    $state.activeProfile = [string]$parsed.activeProfile
                }
                if ($parsed.PSObject.Properties["profiles"] -and $parsed.profiles) {
                    foreach ($p in $parsed.profiles) {
                        $decodedKey = ""
                        if ($p.PSObject.Properties["apiKeyProtected"] -and -not [string]::IsNullOrWhiteSpace($p.apiKeyProtected)) {
                            try { $decodedKey = Unprotect-ApiKeyDpapi -ProtectedBase64 ([string]$p.apiKeyProtected) } catch { $decodedKey = "" }
                        } elseif ($p.PSObject.Properties["apiKey"] -and $p.apiKey) {
                            $decodedKey = [string]$p.apiKey
                        }
                        [void]$state.profiles.Add([PSCustomObject]@{
                            name     = [string]$p.name
                            protocol = [string]$p.protocol
                            baseUrl  = [string]$p.baseUrl
                            model    = [string]$p.model
                            apiKey   = $decodedKey
                        })
                    }
                }
            }
        } catch {}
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
        schemaVersion = 2
        activeProfile = $State.activeProfile
        profiles      = @($State.profiles | ForEach-Object {
            [ordered]@{
                name            = $_.name
                protocol        = $_.protocol
                baseUrl         = $_.baseUrl
                model           = $_.model
                apiKeyProtected = (Protect-ApiKeyDpapi -PlainKey $_.apiKey)
            }
        })
    }
    $json = $outObj | ConvertTo-Json -Depth 5
    $tmp = "$Path.tmp.$PID.$([guid]::NewGuid().ToString('N').Substring(0,8))"
    [System.IO.File]::WriteAllText($tmp, $json, $utf8NoBom)
    try {
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        else { [System.IO.File]::Move($tmp, $Path) }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
}

$script:state = Load-EndpointState -Path $ConfigPath
$officialLabel = "official (官方默认)"

$form = New-Object System.Windows.Forms.Form
$form.Text = "Multi-Agent Collab 通道与模型配置 (v2.2.0)"
$form.Size = New-Object System.Drawing.Size(620, 520)
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
$form.MaximizeBox = $false
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)

# Group 1: Active Default Channel
$grpActive = New-Object System.Windows.Forms.GroupBox
$grpActive.Text = "当前默认通道（默认官方，可一键切换中转站）"
$grpActive.Location = New-Object System.Drawing.Point(14, 12)
$grpActive.Size = New-Object System.Drawing.Size(576, 70)
$form.Controls.Add($grpActive)

$lblActive = New-Object System.Windows.Forms.Label
$lblActive.Text = "默认执行通道:"
$lblActive.Location = New-Object System.Drawing.Point(14, 30)
$lblActive.Size = New-Object System.Drawing.Size(96, 22)
$grpActive.Controls.Add($lblActive)

$cmbActive = New-Object System.Windows.Forms.ComboBox
$cmbActive.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cmbActive.Location = New-Object System.Drawing.Point(114, 26)
$cmbActive.Size = New-Object System.Drawing.Size(310, 26)
$grpActive.Controls.Add($cmbActive)

$btnSetActive = New-Object System.Windows.Forms.Button
$btnSetActive.Text = "设为当前默认"
$btnSetActive.Location = New-Object System.Drawing.Point(438, 25)
$btnSetActive.Size = New-Object System.Drawing.Size(120, 28)
$grpActive.Controls.Add($btnSetActive)

# Group 2: Relay Profile Manager
$grpRelay = New-Object System.Windows.Forms.GroupBox
$grpRelay.Text = "中转站配置管理（仅保存在本机 ~/.dsh，不入仓库）"
$grpRelay.Location = New-Object System.Drawing.Point(14, 92)
$grpRelay.Size = New-Object System.Drawing.Size(576, 340)
$form.Controls.Add($grpRelay)

$lstProfiles = New-Object System.Windows.Forms.ListBox
$lstProfiles.Location = New-Object System.Drawing.Point(14, 28)
$lstProfiles.Size = New-Object System.Drawing.Size(150, 240)
$grpRelay.Controls.Add($lstProfiles)

$btnNew = New-Object System.Windows.Forms.Button
$btnNew.Text = "新建空白"
$btnNew.Location = New-Object System.Drawing.Point(14, 280)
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
$txtName.Size = New-Object System.Drawing.Size(294, 24)
$grpRelay.Controls.Add($txtName)

$lblProto = New-Object System.Windows.Forms.Label
$lblProto.Text = "接口协议:"
$lblProto.Location = New-Object System.Drawing.Point(180, 68)
$lblProto.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblProto)

$cmbProto = New-Object System.Windows.Forms.ComboBox
$cmbProto.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
$cmbProto.Location = New-Object System.Drawing.Point(264, 65)
$cmbProto.Size = New-Object System.Drawing.Size(294, 24)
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
$txtUrl.Size = New-Object System.Drawing.Size(294, 24)
$grpRelay.Controls.Add($txtUrl)

$lblKey = New-Object System.Windows.Forms.Label
$lblKey.Text = "API Key:"
$lblKey.Location = New-Object System.Drawing.Point(180, 144)
$lblKey.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblKey)

$txtKey = New-Object System.Windows.Forms.TextBox
$txtKey.Location = New-Object System.Drawing.Point(264, 141)
$txtKey.Size = New-Object System.Drawing.Size(294, 24)
$txtKey.UseSystemPasswordChar = $true
$grpRelay.Controls.Add($txtKey)

$chkShowKey = New-Object System.Windows.Forms.CheckBox
$chkShowKey.Text = "显示密钥"
$chkShowKey.Location = New-Object System.Drawing.Point(264, 170)
$chkShowKey.Size = New-Object System.Drawing.Size(88, 22)
$grpRelay.Controls.Add($chkShowKey)

$lblKeyHint = New-Object System.Windows.Forms.Label
$lblKeyHint.Text = "留空则读 AGY_DSH_RELAY_API_KEY"
$lblKeyHint.ForeColor = [System.Drawing.Color]::DimGray
$lblKeyHint.Location = New-Object System.Drawing.Point(354, 173)
$lblKeyHint.Size = New-Object System.Drawing.Size(210, 20)
$grpRelay.Controls.Add($lblKeyHint)

$lblModel = New-Object System.Windows.Forms.Label
$lblModel.Text = "模型 ID:"
$lblModel.Location = New-Object System.Drawing.Point(180, 206)
$lblModel.Size = New-Object System.Drawing.Size(80, 22)
$grpRelay.Controls.Add($lblModel)

$cmbModel = New-Object System.Windows.Forms.ComboBox
$cmbModel.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDown
$cmbModel.AutoCompleteMode = [System.Windows.Forms.AutoCompleteMode]::SuggestAppend
$cmbModel.AutoCompleteSource = [System.Windows.Forms.AutoCompleteSource]::ListItems
$cmbModel.Location = New-Object System.Drawing.Point(264, 203)
$cmbModel.Size = New-Object System.Drawing.Size(202, 24)
$grpRelay.Controls.Add($cmbModel)

$btnFetchModels = New-Object System.Windows.Forms.Button
$btnFetchModels.Text = "拉取模型"
$btnFetchModels.Location = New-Object System.Drawing.Point(472, 201)
$btnFetchModels.Size = New-Object System.Drawing.Size(86, 26)
$grpRelay.Controls.Add($btnFetchModels)

$lblModelHint = New-Object System.Windows.Forms.Label
$lblModelHint.Text = "填好 URL 与密钥后点「拉取模型」即可下拉选择，也可直接手动输入"
$lblModelHint.ForeColor = [System.Drawing.Color]::DimGray
$lblModelHint.Location = New-Object System.Drawing.Point(180, 238)
$lblModelHint.Size = New-Object System.Drawing.Size(382, 22)
$grpRelay.Controls.Add($lblModelHint)

$btnSave = New-Object System.Windows.Forms.Button
$btnSave.Text = "保存配置"
$btnSave.Location = New-Object System.Drawing.Point(180, 280)
$btnSave.Size = New-Object System.Drawing.Size(118, 30)
$grpRelay.Controls.Add($btnSave)

$btnDelete = New-Object System.Windows.Forms.Button
$btnDelete.Text = "删除配置"
$btnDelete.Location = New-Object System.Drawing.Point(310, 280)
$btnDelete.Size = New-Object System.Drawing.Size(118, 30)
$grpRelay.Controls.Add($btnDelete)

$btnValidate = New-Object System.Windows.Forms.Button
$btnValidate.Text = "校验配置"
$btnValidate.Location = New-Object System.Drawing.Point(440, 280)
$btnValidate.Size = New-Object System.Drawing.Size(118, 30)
$grpRelay.Controls.Add($btnValidate)

# Bottom Status Bar
$lblStatus = New-Object System.Windows.Forms.Label
$lblStatus.Location = New-Object System.Drawing.Point(16, 442)
$lblStatus.Size = New-Object System.Drawing.Size(574, 34)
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
        $txtKey.Text = $match.apiKey
        $cmbModel.Text = $match.model
    }
})

$btnNew.Add_Click({
    $lstProfiles.ClearSelected()
    $txtName.Text = ""
    $cmbProto.SelectedIndex = 0
    $txtUrl.Text = ""
    $txtKey.Text = ""
    $cmbModel.Items.Clear()
    $cmbModel.Text = ""
    $txtName.Focus()
})

$btnFetchModels.Add_Click({
    $urlVal = $txtUrl.Text.Trim()
    $protoVal = [string]$cmbProto.SelectedItem
    $keyVal = $txtKey.Text.Trim()

    if ($urlVal -notmatch '^https?://') {
        [System.Windows.Forms.MessageBox]::Show("请先填写有效的 Base URL（以 http:// 或 https:// 开头）。", "提示", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        return
    }

    $btnFetchModels.Enabled = $false
    $btnFetchModels.Text = "拉取中..."
    $lblStatus.Text = "正在拉取模型清单 ($protoVal)..."
    $form.Refresh()
    try {
        $res = Fetch-RelayModels -Protocol $protoVal -BaseUrl $urlVal -ApiKey $keyVal
        if ($res.Success) {
            $prevText = $cmbModel.Text.Trim()
            $cmbModel.Items.Clear()
            foreach ($m in $res.Models) {
                [void]$cmbModel.Items.Add($m)
            }
            if (-not [string]::IsNullOrWhiteSpace($prevText) -and ($res.Models -contains $prevText)) {
                $cmbModel.SelectedItem = $prevText
            } elseif ($res.Models.Count -gt 0) {
                $cmbModel.SelectedIndex = 0
            }
            $lblStatus.Text = "已拉取 $($res.Models.Count) 个模型（来源: $($res.Source)），请下拉选择"
            $cmbModel.Focus()
            $cmbModel.DroppedDown = $true
        } else {
            $lblStatus.Text = "拉取模型失败，请检查 URL / 密钥 / 网络或手动输入模型 ID"
            [System.Windows.Forms.MessageBox]::Show("拉取模型清单失败：`n$($res.Error)`n`n你也可以直接手动输入模型 ID。", "拉取失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
        }
    } finally {
        $btnFetchModels.Text = "拉取模型"
        $btnFetchModels.Enabled = $true
    }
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
    $modelVal = $cmbModel.Text.Trim()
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
        [System.Windows.Forms.MessageBox]::Show("模型 ID 不能为空（可点击「拉取模型」后选择或手动输入）。", "校验失败", [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning) | Out-Null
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
    $modelVal = $cmbModel.Text.Trim()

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
    $testPatchPath = Join-Path $testPatchDir "multi-agent-test.patch.yml"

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
    if ($cmbModel.DropDownStyle -ne [System.Windows.Forms.ComboBoxStyle]::DropDown) { throw "Expected editable model ComboBox" }
    $c1 = Get-ModelListEndpointCandidates -Protocol "openai-completions" -BaseUrl "https://relay.example.com/v1/"
    if ($c1[0] -ne "https://relay.example.com/v1/models") { throw "Unexpected OpenAI /v1 URL: $($c1[0])" }
    $c2 = Get-ModelListEndpointCandidates -Protocol "anthropic-messages" -BaseUrl "https://relay.example.com"
    if ($c2[0] -ne "https://relay.example.com/v1/models") { throw "Unexpected Anthropic URL: $($c2[0])" }
    $c3 = Get-ModelListEndpointCandidates -Protocol "google-generative-ai" -BaseUrl "https://relay.example.com"
    if ($c3[0] -ne "https://relay.example.com/v1beta/models") { throw "Unexpected Gemini URL: $($c3[0])" }
    $sampleOpenAi = [PSCustomObject]@{ data = @([PSCustomObject]@{ id = "deepseek-reasoner" }, [PSCustomObject]@{ id = "deepseek-chat" }) }
    $extracted = Extract-ModelIdsFromResponse -Resp $sampleOpenAi
    if (($extracted -join ',') -ne 'deepseek-chat,deepseek-reasoner') { throw "Unexpected OpenAI model extraction: $($extracted -join ',')" }
    $sampleGemini = [PSCustomObject]@{ models = @([PSCustomObject]@{ name = "models/gemini-2.5-pro" }) }
    $extractedG = Extract-ModelIdsFromResponse -Resp $sampleGemini
    if ($extractedG[0] -ne 'gemini-2.5-pro') { throw "Unexpected Gemini model extraction: $($extractedG[0])" }
    $dpapiEnc = Protect-ApiKeyDpapi -PlainKey "test-secret-roundtrip"
    if ([string]::IsNullOrWhiteSpace($dpapiEnc) -or ($dpapiEnc -eq "test-secret-roundtrip")) { throw "DPAPI protect did not encrypt" }
    $dpapiDec = Unprotect-ApiKeyDpapi -ProtectedBase64 $dpapiEnc
    if ($dpapiDec -ne "test-secret-roundtrip") { throw "DPAPI unprotect mismatch" }
    $form.Dispose()
    Write-Output "[GUI SMOKE OK] Form, model ComboBox, fetch URL builders, parsers, and DPAPI verified (activeProfile=$($script:state.activeProfile), protocols=$($cmbProto.Items.Count))."
    exit 0
}

[void]$form.ShowDialog()
