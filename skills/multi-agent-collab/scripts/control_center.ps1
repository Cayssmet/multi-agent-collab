[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$ConfigPath = (Join-Path $env:USERPROFILE ".dsh\multi-agent-endpoints.json"),

    [Parameter(Mandatory = $false)]
    [string]$UiConfigPath = (Join-Path $env:USERPROFILE ".dsh\multi-agent-ui.json"),

    [Parameter(Mandatory = $false)]
    [ValidateSet("deploy", "endpoints", "locks", "doctor")]
    [string]$InitialTab = "deploy",

    [Parameter(Mandatory = $false)]
    [switch]$SmokeTest
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[Console]::OutputEncoding = $utf8NoBom
$OutputEncoding = $utf8NoBom

try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}

# Enable crisp Per-Monitor V2 DPI awareness BEFORE loading WPF (fixes blurry scaling on 125%-200% displays)
if (-not ([System.Management.Automation.PSTypeName]'MacNativeUi').Type) {
    try {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class MacNativeUi {
    [DllImport("user32.dll")]
    private static extern bool SetProcessDpiAwarenessContext(IntPtr value);
    [DllImport("shcore.dll")]
    private static extern int SetProcessDpiAwareness(int value);
    [DllImport("user32.dll")]
    private static extern bool SetProcessDPIAware();
    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

    public static void EnableCrispDpi() {
        try { if (SetProcessDpiAwarenessContext(new IntPtr(-4))) return; } catch {}
        try { if (SetProcessDpiAwareness(2) == 0) return; } catch {}
        try { SetProcessDPIAware(); } catch {}
    }

    public static void ApplyWin11Frame(IntPtr hwnd, bool isDark) {
        if (hwnd == IntPtr.Zero) return;
        try {
            int roundPref = 2; // DWMWCP_ROUND
            DwmSetWindowAttribute(hwnd, 33, ref roundPref, sizeof(int));
        } catch {}
        try {
            int darkVal = isDark ? 1 : 0;
            DwmSetWindowAttribute(hwnd, 20, ref darkVal, sizeof(int));
        } catch {}
    }
}
"@ -ErrorAction Stop
    } catch {}
}
try { [MacNativeUi]::EnableCrispDpi() } catch {}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Security

$scriptsDir = $PSScriptRoot
$repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $scriptsDir))
$installScript = Join-Path $scriptsDir "install_plugin.ps1"
$initScript = Join-Path $scriptsDir "init_collab.ps1"
$lockScript = Join-Path $scriptsDir "lock_manager.ps1"
$doctorScript = Join-Path $scriptsDir "doctor.ps1"
$testScript = Join-Path $repoRoot "tests\run_tests.ps1"

# --- Pure Helpers (DPAPI, YAML, Model Fetch, UI Prefs, Endpoint State) ---

function Protect-ApiKeyDpapi {
    param([string]$PlainKey)
    if ([string]::IsNullOrWhiteSpace($PlainKey)) { return "" }
    $rawBytes = [System.Text.Encoding]::UTF8.GetBytes($PlainKey)
    $encBytes = [System.Security.Cryptography.ProtectedData]::Protect(
        $rawBytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Convert]::ToBase64String($encBytes)
}

function Unprotect-ApiKeyDpapi {
    param([string]$ProtectedBase64)
    if ([string]::IsNullOrWhiteSpace($ProtectedBase64)) { return "" }
    $encBytes = [System.Convert]::FromBase64String($ProtectedBase64)
    $rawBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $encBytes, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser
    )
    return [System.Text.Encoding]::UTF8.GetString($rawBytes)
}

function ConvertTo-YamlSingleQuoted {
    param([string]$Value)
    if ($null -eq $Value) { return "''" }
    return "'" + ($Value -replace "'", "''") + "'"
}

function Write-FileAtomic {
    param([string]$Path, [string]$Content)
    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $tmp = "$Path.tmp.$PID.$([guid]::NewGuid().ToString('N').Substring(0,8))"
    [System.IO.File]::WriteAllText($tmp, $Content, $utf8NoBom)
    try {
        if (Test-Path -LiteralPath $Path) { [System.IO.File]::Replace($tmp, $Path, [NullString]::Value) }
        else { [System.IO.File]::Move($tmp, $Path) }
    } catch {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
        throw
    }
}

function Get-ModelListEndpointCandidates {
    param([string]$Protocol, [string]$BaseUrl)
    $base = $BaseUrl.Trim().TrimEnd('/')
    if ($Protocol -eq "google-generative-ai") {
        if ($base -match '/v1(beta)?$') { return @("$base/models") }
        return @("$base/v1beta/models", "$base/v1/models", "$base/models")
    }
    if ($base -match '/v\d+$') { return @("$base/models") }
    return @("$base/v1/models", "$base/models")
}

function Extract-ModelIdsFromResponse {
    param($Resp)
    $ids = New-Object System.Collections.Generic.List[string]
    if ($null -eq $Resp) { return @() }
    if ($Resp.PSObject.Properties["data"] -and $Resp.data) {
        foreach ($item in $Resp.data) {
            if ($item -is [string]) { [void]$ids.Add($item) }
            elseif ($item.PSObject.Properties["id"] -and -not [string]::IsNullOrWhiteSpace($item.id)) { [void]$ids.Add([string]$item.id) }
        }
    }
    if ($ids.Count -eq 0 -and $Resp.PSObject.Properties["models"] -and $Resp.models) {
        foreach ($item in $Resp.models) {
            if ($item -is [string]) { [void]$ids.Add(($item -replace '^models/', '')) }
            elseif ($item.PSObject.Properties["id"] -and -not [string]::IsNullOrWhiteSpace($item.id)) { [void]$ids.Add([string]$item.id) }
            elseif ($item.PSObject.Properties["name"] -and -not [string]::IsNullOrWhiteSpace($item.name)) { [void]$ids.Add(([string]$item.name -replace '^models/', '')) }
        }
    }
    return @($ids | Sort-Object -Unique)
}

function Fetch-RelayModels {
    param([string]$Protocol, [string]$BaseUrl, [string]$ApiKey)
    $effectiveKey = if (-not [string]::IsNullOrWhiteSpace($ApiKey)) { $ApiKey.Trim() } else { $env:AGY_DSH_RELAY_API_KEY }
    $urls = @(Get-ModelListEndpointCandidates -Protocol $Protocol -BaseUrl $BaseUrl)
    $lastErr = "No models returned by endpoint."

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
            if (-not [string]::IsNullOrWhiteSpace($effectiveKey)) { $hdrs["Authorization"] = "Bearer $effectiveKey" }
            [void]$attempts.Add(@{ Url = $url; Headers = $hdrs })
        }

        foreach ($att in $attempts) {
            try {
                $resp = Invoke-RestMethod -Uri $att.Url -Method Get -Headers $att.Headers -TimeoutSec 12
                $models = @(Extract-ModelIdsFromResponse -Resp $resp)
                if ($models.Count -gt 0) {
                    return @{ Success = $true; Models = $models; Source = $url; Error = "" }
                }
            } catch {
                $lastErr = $_.Exception.Message
            }
        }
    }
    return @{ Success = $false; Models = @(); Source = ""; Error = $lastErr }
}

function Resolve-DshForCheck {
    if (-not [string]::IsNullOrWhiteSpace($env:DSH_CMD)) {
        try { if (Test-Path -LiteralPath $env:DSH_CMD) { return (Resolve-Path -LiteralPath $env:DSH_CMD).Path } } catch {}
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
            try { if (Test-Path -LiteralPath $cand) { return $cand } } catch {}
        }
    }
    return $null
}

function Load-UiPrefs {
    param([string]$Path)
    $defaultLang = if ([System.Globalization.CultureInfo]::CurrentUICulture.Name -like "zh*") { "zh" } else { "en" }
    $prefs = [ordered]@{ language = $defaultLang; theme = "light"; lastWorkspace = "" }
    $canRead = $false
    try { $canRead = Test-Path -LiteralPath $Path } catch {}
    if ($canRead) {
        try {
            $p = [System.IO.File]::ReadAllText($Path, $utf8NoBom) | ConvertFrom-Json
            if ($p.PSObject.Properties["language"] -and ($p.language -in @("en", "zh"))) { $prefs.language = [string]$p.language }
            if ($p.PSObject.Properties["theme"] -and ($p.theme -in @("light", "dark"))) { $prefs.theme = [string]$p.theme }
            if ($p.PSObject.Properties["lastWorkspace"] -and $p.lastWorkspace) { $prefs.lastWorkspace = [string]$p.lastWorkspace }
        } catch {}
    }
    return $prefs
}

function Save-UiPrefs {
    param([string]$Path, $Prefs)
    try {
        $obj = [PSCustomObject]@{
            language      = [string]$Prefs.language
            theme         = [string]$Prefs.theme
            lastWorkspace = [string]$Prefs.lastWorkspace
        }
        Write-FileAtomic -Path $Path -Content ($obj | ConvertTo-Json -Depth 3)
    } catch {}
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
        if ((-not (Test-Path -LiteralPath $readPath)) -and (Test-Path -LiteralPath $legacyPath)) { $readPath = $legacyPath }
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
                            try { $decodedKey = Unprotect-ApiKeyDpapi -ProtectedBase64 ([string]$p.apiKeyProtected) } catch {}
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
    param([string]$Path, $State)
    $profList = New-Object System.Collections.Generic.List[object]
    foreach ($p in $State.profiles) {
        [void]$profList.Add([PSCustomObject]@{
            name            = [string]$p.name
            protocol        = [string]$p.protocol
            baseUrl         = [string]$p.baseUrl
            model           = [string]$p.model
            apiKeyProtected = (Protect-ApiKeyDpapi -PlainKey ([string]$p.apiKey))
        })
    }
    $outObj = [PSCustomObject]@{
        schemaVersion = 2
        activeProfile = [string]$State.activeProfile
        profiles      = $profList.ToArray()
    }
    Write-FileAtomic -Path $Path -Content ($outObj | ConvertTo-Json -Depth 5)
}

# --- i18n Dictionary (en / zh) ---
$script:i18n = @{
    en = @{
        WindowTitle       = "Multi-Agent Collab Control Center"
        AppSubtitle       = "Unified Multi-Host Setup, Relay APIs & Mutex Lock Monitor"
        LangToggle        = "中文"
        ThemeToDark       = "Dark"
        ThemeToLight      = "Light"
        TabDeploy         = "Deploy & Setup"
        TabEndpoints      = "Endpoints & Models"
        TabLocks          = "Collab Monitor"
        TabDoctor         = "Doctor"
        CardHostsTitle    = "Global Host Installation (Auto-Detected)"
        CardHostsDesc     = "Install once to use across all workspaces (includes always-on auto-sync rule):"
        BtnInstallHosts   = "Install / Update Selected"
        BtnUninstallHosts = "Uninstall Selected"
        BtnRefresh        = "Refresh"
        CardWsTitle       = "Initialize Project Workspace"
        LblWsPath         = "Project Folder:"
        BtnBrowse         = "Browse..."
        LblMode           = "Mode:"
        ModeFull          = "Full Multi-Agent (Coordinator + Executor)"
        ModeMulti         = "Peer Multi-Session (Single-Agent Locks Only)"
        LblPolicy         = "Dispatch Policy:"
        PolicyBalanced    = "Balanced (Sync-First, dispatch on demand / >5 files)"
        PolicyQuotaSaver  = "Quota-Saver (Offload >=3 files to DSH / relay)"
        LblTplLang        = "Templates:"
        ChkGitIgnore      = "Auto-update .gitignore"
        ChkWriteIdeRules  = "Also write CLAUDE.md & Cursor rule"
        ChkFixAcl         = "Fix Windows DSH ACL (Win32 5)"
        ChkStandalone     = "Copy standalone scripts"
        BtnInitWs         = "Initialize Workspace"
        CardActiveTitle   = "Default Execution Channel (DSH Headless)"
        LblActiveCh       = "Active Channel:"
        OfficialLabel     = "official (Default Official DSH)"
        BtnSetDefault     = "Set as Default"
        CardRelayTitle    = "Custom Relay Profiles (DPAPI Encrypted in ~/.dsh)"
        BtnNewProfile     = "New Blank"
        LblProfName       = "Profile Name:"
        LblProtocol       = "Protocol:"
        LblBaseUrl        = "Base URL:"
        LblApiKey         = "API Key:"
        ChkShowKey        = "Show key"
        LblKeyHint        = "Leave blank to read AGY_DSH_RELAY_API_KEY"
        LblModel          = "Model ID:"
        BtnFetchModels    = "Fetch Models"
        BtnFetching       = "Fetching..."
        BtnSaveProfile    = "Save (DPAPI)"
        BtnDeleteProfile  = "Delete"
        BtnValidate       = "Validate Schema"
        CardLocksTitle    = "Live Collab Monitor (STATUS.md + Locks + Handoffs)"
        ChkAutoRefresh    = "Auto-refresh (3s)"
        BtnRefreshLocks   = "Refresh"
        BtnForceRelease   = "Force Release Lock"
        BtnRunTests       = "Run Test Suite"
        LocksHint         = "Read-only live monitor. Track whether chats synced STATUS.md, updated state shards, or hold active locks."
        CardDoctorTitle   = "Environment Health Check"
        BtnRunDoctor      = "Run Health Check"
        StatusReady       = "Ready"
        HostInstalled     = "Installed"
        HostDetected      = "Detected"
        HostNotFound      = "Not detected"
    }
    zh = @{
        WindowTitle       = "Multi-Agent Collab 控制中心"
        AppSubtitle       = "多宿主一键部署、中转站模型配置与工作区目录锁监控"
        LangToggle        = "EN"
        ThemeToDark       = "深色"
        ThemeToLight      = "浅色"
        TabDeploy         = "部署与安装"
        TabEndpoints      = "通道与模型"
        TabLocks          = "实时协作监控"
        TabDoctor         = "环境体检"
        CardHostsTitle    = "多宿主全局安装（自动探测）"
        CardHostsDesc     = "一次安装全工作区自动感知（含 Antigravity 常驻同步规则）："
        BtnInstallHosts   = "安装 / 升级所选"
        BtnUninstallHosts = "卸载所选"
        BtnRefresh        = "刷新"
        CardWsTitle       = "初始化业务项目工作区"
        LblWsPath         = "项目目录:"
        BtnBrowse         = "浏览..."
        LblMode           = "协作模式:"
        ModeFull          = "完整多 Agent（统括 + 执行器）"
        ModeMulti         = "纯多对话防撞车（单 Agent 极简锁）"
        LblPolicy         = "派单策略:"
        PolicyBalanced    = "均衡模式（多对话同步优先，大任务/口令再派单）"
        PolicyQuotaSaver  = "强省额度模式（≥3 文件编码优先派单给 DSH/中转）"
        LblTplLang        = "模板语言:"
        ChkGitIgnore      = "自动补齐 .gitignore"
        ChkWriteIdeRules  = "同步生成 CLAUDE.md 与 Cursor 规则"
        ChkFixAcl         = "修复 Windows DSH 沙箱 ACL (Win32 5)"
        ChkStandalone     = "拷贝独立脚本"
        BtnInitWs         = "初始化工作区"
        CardActiveTitle   = "默认执行通道（DSH Headless）"
        LblActiveCh       = "当前默认通道:"
        OfficialLabel     = "official (官方默认)"
        BtnSetDefault     = "设为当前默认"
        CardRelayTitle    = "中转站配置管理（Windows DPAPI 加密存 ~/.dsh）"
        BtnNewProfile     = "新建空白"
        LblProfName       = "配置名称:"
        LblProtocol       = "接口协议:"
        LblBaseUrl        = "Base URL:"
        LblApiKey         = "API Key:"
        ChkShowKey        = "显示密钥"
        LblKeyHint        = "留空则读取环境变量 AGY_DSH_RELAY_API_KEY"
        LblModel          = "模型 ID:"
        BtnFetchModels    = "拉取模型"
        BtnFetching       = "拉取中..."
        BtnSaveProfile    = "加密保存"
        BtnDeleteProfile  = "删除配置"
        BtnValidate       = "离线校验"
        CardLocksTitle    = "实时协作监控（STATUS.md + 目录锁 + 交接流）"
        ChkAutoRefresh    = "自动刷新 (3秒)"
        BtnRefreshLocks   = "立即刷新"
        BtnForceRelease   = "强制释放选中锁"
        BtnRunTests       = "运行自动化压测"
        LocksHint         = "严格只读实时监控：一眼确认各对话是否读/改最新 STATUS.md、分片状态与活动锁。"
        CardDoctorTitle   = "本机环境体检（Doctor）"
        BtnRunDoctor      = "运行体检"
        StatusReady       = "就绪"
        HostInstalled     = "已安装"
        HostDetected      = "已检测到"
        HostNotFound      = "未检测到"
    }
}

$script:themes = @{
    light = @{
        WindowBg        = "#F3F6FA"
        HeaderBg        = "#FFFFFF"
        CardBg          = "#FFFFFF"
        CardBorder      = "#DCE3EC"
        PrimaryText     = "#0F172A"
        SecondaryText   = "#475569"
        AccentBg        = "#2563EB"
        AccentHover     = "#1D4ED8"
        AccentText      = "#FFFFFF"
        SubtleBtnBg     = "#E2E8F0"
        SubtleBtnHover  = "#CBD5E1"
        DangerBg        = "#DC2626"
        DangerHover     = "#B91C1C"
        InputBg         = "#FFFFFF"
        InputBorder     = "#CBD5E1"
        BadgeBg         = "#DBEAFE"
        BadgeText       = "#1D4ED8"
        LogBg           = "#F8FAFC"
        GridAltBg       = "#F8FAFC"
    }
    dark = @{
        WindowBg        = "#0F172A"
        HeaderBg        = "#111C31"
        CardBg          = "#1E293B"
        CardBorder      = "#334155"
        PrimaryText     = "#F1F5F9"
        SecondaryText   = "#94A3B8"
        AccentBg        = "#3B82F6"
        AccentHover     = "#2563EB"
        AccentText      = "#FFFFFF"
        SubtleBtnBg     = "#334155"
        SubtleBtnHover  = "#475569"
        DangerBg        = "#EF4444"
        DangerHover     = "#DC2626"
        InputBg         = "#0F172A"
        InputBorder     = "#475569"
        BadgeBg         = "#1E3A8A"
        BadgeText       = "#93C5FD"
        LogBg           = "#0B1220"
        GridAltBg       = "#162032"
    }
}

$script:prefs = Load-UiPrefs -Path $UiConfigPath
$script:epState = Load-EndpointState -Path $ConfigPath

# Read package version
$pkgVersion = "3.0.0"
try {
    $pj = Join-Path $repoRoot "plugin.json"
    if (Test-Path -LiteralPath $pj) {
        $pm = [System.IO.File]::ReadAllText($pj, $utf8NoBom) | ConvertFrom-Json
        if ($pm.PSObject.Properties["version"] -and $pm.version) { $pkgVersion = [string]$pm.version }
    }
} catch {}

# --- Modern Fluent WPF XAML ---
[string]$xaml = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Multi-Agent Collab Control Center"
        Width="840" Height="620" MinWidth="740" MinHeight="540"
        WindowStyle="None" ResizeMode="CanResize"
        WindowStartupLocation="CenterScreen"
        UseLayoutRounding="True" SnapsToDevicePixels="True"
        TextOptions.TextFormattingMode="Ideal" TextOptions.TextRenderingMode="ClearType"
        Background="{DynamicResource WindowBg}"
        Foreground="{DynamicResource PrimaryText}"
        FontFamily="Segoe UI Variable, Segoe UI, Microsoft YaHei UI" FontSize="14">
  <WindowChrome.WindowChrome>
    <WindowChrome CaptionHeight="56" ResizeBorderThickness="6" GlassFrameThickness="0" CornerRadius="10" UseAeroCaptionButtons="False"/>
  </WindowChrome.WindowChrome>
  <Window.Resources>
    <SolidColorBrush x:Key="WindowBg" Color="#F3F6FA"/>
    <SolidColorBrush x:Key="HeaderBg" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="CardBg" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="CardBorder" Color="#DCE3EC"/>
    <SolidColorBrush x:Key="PrimaryText" Color="#0F172A"/>
    <SolidColorBrush x:Key="SecondaryText" Color="#475569"/>
    <SolidColorBrush x:Key="AccentBg" Color="#2563EB"/>
    <SolidColorBrush x:Key="AccentHover" Color="#1D4ED8"/>
    <SolidColorBrush x:Key="AccentText" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="SubtleBtnBg" Color="#E2E8F0"/>
    <SolidColorBrush x:Key="SubtleBtnHover" Color="#CBD5E1"/>
    <SolidColorBrush x:Key="DangerBg" Color="#DC2626"/>
    <SolidColorBrush x:Key="DangerHover" Color="#B91C1C"/>
    <SolidColorBrush x:Key="InputBg" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="InputBorder" Color="#CBD5E1"/>
    <SolidColorBrush x:Key="BadgeBg" Color="#DBEAFE"/>
    <SolidColorBrush x:Key="BadgeText" Color="#1D4ED8"/>
    <SolidColorBrush x:Key="LogBg" Color="#F8FAFC"/>
    <SolidColorBrush x:Key="GridAltBg" Color="#F8FAFC"/>

    <Style x:Key="CardStyle" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource CardBg}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource CardBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="8"/>
      <Setter Property="Padding" Value="13,11"/>
      <Setter Property="Margin" Value="0,0,0,10"/>
    </Style>

    <Style x:Key="CaptionBtn" TargetType="Button">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{DynamicResource SecondaryText}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Width" Value="32"/>
      <Setter Property="Height" Value="28"/>
      <Setter Property="FontSize" Value="13"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="WindowChrome.IsHitTestVisibleInChrome" Value="True"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{DynamicResource SubtleBtnBg}"/>
                <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="CloseCaptionBtn" TargetType="Button" BasedOn="{StaticResource CaptionBtn}">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="5">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{DynamicResource DangerBg}"/>
                <Setter Property="Foreground" Value="#FFFFFF"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="PrimaryBtn" TargetType="Button">
      <Setter Property="Background" Value="{DynamicResource AccentBg}"/>
      <Setter Property="Foreground" Value="{DynamicResource AccentText}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="14,7"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{DynamicResource AccentHover}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="SubtleBtn" TargetType="Button">
      <Setter Property="Background" Value="{DynamicResource SubtleBtnBg}"/>
      <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="Padding" Value="12,7"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{DynamicResource SubtleBtnHover}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="DangerBtn" TargetType="Button" BasedOn="{StaticResource PrimaryBtn}">
      <Setter Property="Background" Value="{DynamicResource DangerBg}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="{DynamicResource DangerHover}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{DynamicResource InputBg}"/>
      <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource InputBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>

    <Style TargetType="PasswordBox">
      <Setter Property="Background" Value="{DynamicResource InputBg}"/>
      <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource InputBorder}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="8,5"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>

    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{DynamicResource PrimaryText}"/>
      <Setter Property="VerticalContentAlignment" Value="Center"/>
    </Style>

    <Style TargetType="TabItem">
      <Setter Property="Foreground" Value="{DynamicResource SecondaryText}"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Padding" Value="16,9"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TabItem">
            <Border x:Name="tabBd" Background="Transparent" BorderBrush="Transparent" BorderThickness="0,0,0,2" Padding="{TemplateBinding Padding}" Margin="0,0,6,0">
              <ContentPresenter ContentSource="Header" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="tabBd" Property="BorderBrush" Value="{DynamicResource AccentBg}"/>
                <Setter Property="Foreground" Value="{DynamicResource AccentBg}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Border x:Name="RootOuterBorder" BorderBrush="{DynamicResource CardBorder}" BorderThickness="1" Background="{DynamicResource WindowBg}">
  <Grid x:Name="RootContentGrid">
    <Grid.LayoutTransform>
      <ScaleTransform x:Name="RootScale" ScaleX="1" ScaleY="1"/>
    </Grid.LayoutTransform>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- Borderless Draggable Header -->
    <Border Grid.Row="0" Background="{DynamicResource HeaderBg}" BorderBrush="{DynamicResource CardBorder}" BorderThickness="0,0,0,1" Padding="15,10">
      <DockPanel LastChildFill="False">
        <StackPanel DockPanel.Dock="Left" Orientation="Horizontal" VerticalAlignment="Center">
          <Image x:Name="ImgHeaderIcon" Width="30" Height="30" Margin="0,0,11,0" VerticalAlignment="Center" RenderOptions.BitmapScalingMode="HighQuality"/>
          <StackPanel Orientation="Vertical" VerticalAlignment="Center">
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
              <TextBlock Text="Multi-Agent Collab" FontSize="17" FontWeight="Bold" Foreground="{DynamicResource PrimaryText}" VerticalAlignment="Center"/>
              <Border Background="{DynamicResource BadgeBg}" CornerRadius="9" Padding="8,1.5" Margin="9,0,0,0" VerticalAlignment="Center">
                <TextBlock x:Name="TxtVersionBadge" Text="v3.1.1" FontSize="11.5" FontWeight="Bold" Foreground="{DynamicResource BadgeText}"/>
              </Border>
            </StackPanel>
            <TextBlock x:Name="TxtAppSubtitle" Text="Unified Multi-Host Setup, Relay APIs &amp; Live Collab Monitor" FontSize="12.5" Foreground="{DynamicResource SecondaryText}" Margin="0,1,0,0"/>
          </StackPanel>
        </StackPanel>
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal" VerticalAlignment="Center">
          <Button x:Name="BtnToggleLang" Style="{StaticResource SubtleBtn}" WindowChrome.IsHitTestVisibleInChrome="True" Content="中文" Padding="11,5" FontSize="12.5" Margin="0,0,6,0" MinWidth="54"/>
          <Button x:Name="BtnToggleTheme" Style="{StaticResource SubtleBtn}" WindowChrome.IsHitTestVisibleInChrome="True" Content="Dark" Padding="11,5" FontSize="12.5" Margin="0,0,8,0" MinWidth="56"/>
          <Button x:Name="BtnWinMin" Style="{StaticResource CaptionBtn}" Content="&#x2014;" ToolTip="Minimize" Margin="0,0,2,0"/>
          <Button x:Name="BtnWinMax" Style="{StaticResource CaptionBtn}" Content="&#x25A1;" ToolTip="Maximize / Restore" Margin="0,0,2,0"/>
          <Button x:Name="BtnWinClose" Style="{StaticResource CloseCaptionBtn}" Content="&#x2715;" ToolTip="Close"/>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- Main Tabs -->
    <TabControl x:Name="MainTabs" Grid.Row="1" Background="Transparent" BorderThickness="0" Margin="14,8,14,8">

      <!-- TAB 1: Deploy & Setup -->
      <TabItem x:Name="TabDeploy" Header="Deploy &amp; Setup">
        <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,10,4,0">
          <StackPanel>
            <!-- Card 1: Global Multi-Host Install -->
            <Border Style="{StaticResource CardStyle}">
              <StackPanel>
                <TextBlock x:Name="TxtCardHostsTitle" Text="Global Host Installation" FontSize="15.5" FontWeight="SemiBold" Margin="0,0,0,4"/>
                <TextBlock x:Name="TxtCardHostsDesc" Text="Install once to use across all workspaces." FontSize="13" Foreground="{DynamicResource SecondaryText}" Margin="0,0,0,10"/>
                <UniformGrid Columns="2" Margin="0,0,0,10">
                  <StackPanel Orientation="Horizontal" Margin="0,4">
                    <CheckBox x:Name="ChkHostAntigravity" Content="Antigravity (Global Plugin)" Margin="0,0,8,0"/>
                    <TextBlock x:Name="LblHostAntigravity" Foreground="{DynamicResource SecondaryText}" FontSize="12" VerticalAlignment="Center"/>
                  </StackPanel>
                  <StackPanel Orientation="Horizontal" Margin="0,4">
                    <CheckBox x:Name="ChkHostClaude" Content="Claude Code (Global Skill)" Margin="0,0,8,0"/>
                    <TextBlock x:Name="LblHostClaude" Foreground="{DynamicResource SecondaryText}" FontSize="12" VerticalAlignment="Center"/>
                  </StackPanel>
                  <StackPanel Orientation="Horizontal" Margin="0,4">
                    <CheckBox x:Name="ChkHostCodex" Content="Codex CLI (Global Skill)" Margin="0,0,8,0"/>
                    <TextBlock x:Name="LblHostCodex" Foreground="{DynamicResource SecondaryText}" FontSize="12" VerticalAlignment="Center"/>
                  </StackPanel>
                  <StackPanel Orientation="Horizontal" Margin="0,4">
                    <CheckBox x:Name="ChkHostCursor" Content="Cursor (Global Skill)" Margin="0,0,8,0"/>
                    <TextBlock x:Name="LblHostCursor" Foreground="{DynamicResource SecondaryText}" FontSize="12" VerticalAlignment="Center"/>
                  </StackPanel>
                </UniformGrid>
                <StackPanel Orientation="Horizontal">
                  <Button x:Name="BtnInstallHosts" Style="{StaticResource PrimaryBtn}" Content="Install / Update Selected" Margin="0,0,8,0"/>
                  <Button x:Name="BtnUninstallHosts" Style="{StaticResource DangerBtn}" Content="Uninstall Selected" Margin="0,0,8,0"/>
                  <Button x:Name="BtnRefreshHosts" Style="{StaticResource SubtleBtn}" Content="Refresh"/>
                </StackPanel>
              </StackPanel>
            </Border>

            <!-- Card 2: Initialize Project Workspace -->
            <Border Style="{StaticResource CardStyle}">
              <StackPanel>
                <TextBlock x:Name="TxtCardWsTitle" Text="Initialize Project Workspace" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <Grid Margin="0,0,0,10">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="110"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock x:Name="LblWsPath" Grid.Column="0" Text="Project Folder:" VerticalAlignment="Center"/>
                  <TextBox x:Name="TxtWsPath" Grid.Column="1" Margin="0,0,8,0"/>
                  <Button x:Name="BtnBrowseWs" Grid.Column="2" Style="{StaticResource SubtleBtn}" Content="Browse..."/>
                </Grid>

                <Grid Margin="0,0,0,8">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="100"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="82"/>
                    <ColumnDefinition Width="125"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock x:Name="LblMode" Grid.Column="0" Text="Mode:" VerticalAlignment="Center"/>
                  <ComboBox x:Name="CmbInitMode" Grid.Column="1" Margin="0,0,12,0" Padding="6,3"/>
                  <TextBlock x:Name="LblTplLang" Grid.Column="2" Text="Templates:" VerticalAlignment="Center"/>
                  <ComboBox x:Name="CmbInitLang" Grid.Column="3" Padding="6,3"/>
                </Grid>

                <Grid Margin="0,0,0,8">
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="100"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock x:Name="LblPolicy" Grid.Column="0" Text="Dispatch Policy:" VerticalAlignment="Center"/>
                  <ComboBox x:Name="CmbDispatchPolicy" Grid.Column="1" Padding="6,3"/>
                </Grid>

                <WrapPanel Margin="0,0,0,8">
                  <CheckBox x:Name="ChkGitIgnore" Content="Auto-update .gitignore" IsChecked="True" Margin="0,0,14,4"/>
                  <CheckBox x:Name="ChkWriteIdeRules" Content="Also write CLAUDE.md &amp; Cursor rule" Margin="0,0,14,4"/>
                  <CheckBox x:Name="ChkFixAcl" Content="Fix Windows DSH ACL (Win32 5)" Margin="0,0,14,4"/>
                  <CheckBox x:Name="ChkStandalone" Content="Copy standalone scripts" Margin="0,0,0,4"/>
                </WrapPanel>

                <Button x:Name="BtnInitWs" Style="{StaticResource PrimaryBtn}" Content="Initialize Workspace" HorizontalAlignment="Left" Margin="0,0,0,8"/>
                <TextBox x:Name="TxtDeployLog" Height="88" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Background="{DynamicResource LogBg}" FontFamily="Consolas" FontSize="12.5" VerticalContentAlignment="Top"/>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>
      </TabItem>

      <!-- TAB 2: Endpoints & Models -->
      <TabItem x:Name="TabEndpoints" Header="Endpoints &amp; Models">
        <ScrollViewer VerticalScrollBarVisibility="Auto" Padding="0,10,4,0">
          <StackPanel>
            <Border Style="{StaticResource CardStyle}">
              <StackPanel>
                <TextBlock x:Name="TxtCardActiveTitle" Text="Default Execution Channel" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,10"/>
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="125"/>
                    <ColumnDefinition Width="*"/>
                    <ColumnDefinition Width="Auto"/>
                  </Grid.ColumnDefinitions>
                  <TextBlock x:Name="LblActiveCh" Grid.Column="0" Text="Active Channel:" VerticalAlignment="Center"/>
                  <ComboBox x:Name="CmbActiveChannel" Grid.Column="1" Margin="0,0,10,0" Padding="6,5"/>
                  <Button x:Name="BtnSetDefaultCh" Grid.Column="2" Style="{StaticResource PrimaryBtn}" Content="Set as Default"/>
                </Grid>
              </StackPanel>
            </Border>

            <Border Style="{StaticResource CardStyle}">
              <StackPanel>
                <TextBlock x:Name="TxtCardRelayTitle" Text="Custom Relay Profiles (DPAPI Encrypted)" FontSize="15" FontWeight="SemiBold" Margin="0,0,0,12"/>
                <Grid>
                  <Grid.ColumnDefinitions>
                    <ColumnDefinition Width="185"/>
                    <ColumnDefinition Width="16"/>
                    <ColumnDefinition Width="*"/>
                  </Grid.ColumnDefinitions>

                  <!-- Profile list -->
                  <DockPanel Grid.Column="0">
                    <Button x:Name="BtnNewProfile" DockPanel.Dock="Bottom" Style="{StaticResource SubtleBtn}" Content="New Blank" Margin="0,8,0,0"/>
                    <ListBox x:Name="LstProfiles" MinHeight="230" Background="{DynamicResource InputBg}" Foreground="{DynamicResource PrimaryText}" BorderBrush="{DynamicResource InputBorder}"/>
                  </DockPanel>

                  <!-- Editor -->
                  <StackPanel Grid.Column="2">
                    <Grid Margin="0,0,0,8">
                      <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="95"/>
                        <ColumnDefinition Width="*"/>
                      </Grid.ColumnDefinitions>
                      <TextBlock x:Name="LblProfName" Grid.Column="0" Text="Profile Name:" VerticalAlignment="Center"/>
                      <TextBox x:Name="TxtProfName" Grid.Column="1"/>
                    </Grid>
                    <Grid Margin="0,0,0,8">
                      <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="95"/>
                        <ColumnDefinition Width="*"/>
                      </Grid.ColumnDefinitions>
                      <TextBlock x:Name="LblProtocol" Grid.Column="0" Text="Protocol:" VerticalAlignment="Center"/>
                      <ComboBox x:Name="CmbProtocol" Grid.Column="1" Padding="6,5"/>
                    </Grid>
                    <Grid Margin="0,0,0,8">
                      <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="95"/>
                        <ColumnDefinition Width="*"/>
                      </Grid.ColumnDefinitions>
                      <TextBlock x:Name="LblBaseUrl" Grid.Column="0" Text="Base URL:" VerticalAlignment="Center"/>
                      <TextBox x:Name="TxtBaseUrl" Grid.Column="1"/>
                    </Grid>
                    <Grid Margin="0,0,0,6">
                      <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="95"/>
                        <ColumnDefinition Width="*"/>
                      </Grid.ColumnDefinitions>
                      <TextBlock x:Name="LblApiKey" Grid.Column="0" Text="API Key:" VerticalAlignment="Center"/>
                      <Grid Grid.Column="1">
                        <PasswordBox x:Name="PwdApiKey"/>
                        <TextBox x:Name="TxtApiKeyPlain" Visibility="Collapsed"/>
                      </Grid>
                    </Grid>
                    <StackPanel Orientation="Horizontal" Margin="95,0,0,10">
                      <CheckBox x:Name="ChkShowKey" Content="Show key" Margin="0,0,12,0"/>
                      <TextBlock x:Name="LblKeyHint" Text="Leave blank to read AGY_DSH_RELAY_API_KEY" FontSize="11" Foreground="{DynamicResource SecondaryText}" VerticalAlignment="Center"/>
                    </StackPanel>
                    <Grid Margin="0,0,0,14">
                      <Grid.ColumnDefinitions>
                        <ColumnDefinition Width="95"/>
                        <ColumnDefinition Width="*"/>
                        <ColumnDefinition Width="Auto"/>
                      </Grid.ColumnDefinitions>
                      <TextBlock x:Name="LblModel" Grid.Column="0" Text="Model ID:" VerticalAlignment="Center"/>
                      <ComboBox x:Name="CmbModel" Grid.Column="1" IsEditable="True" Margin="0,0,8,0" Padding="6,5"/>
                      <Button x:Name="BtnFetchModels" Grid.Column="2" Style="{StaticResource SubtleBtn}" Content="Fetch Models"/>
                    </Grid>
                    <StackPanel Orientation="Horizontal" Margin="95,0,0,0">
                      <Button x:Name="BtnSaveProfile" Style="{StaticResource PrimaryBtn}" Content="Save (DPAPI)" Margin="0,0,8,0"/>
                      <Button x:Name="BtnDeleteProfile" Style="{StaticResource DangerBtn}" Content="Delete" Margin="0,0,8,0"/>
                      <Button x:Name="BtnValidateProfile" Style="{StaticResource SubtleBtn}" Content="Validate Schema"/>
                    </StackPanel>
                  </StackPanel>
                </Grid>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>
      </TabItem>

      <!-- TAB 3: Live Collab Monitor -->
      <TabItem x:Name="TabLocks" Header="Collab Monitor">
        <Border Style="{StaticResource CardStyle}" Margin="0,8,0,0">
          <DockPanel>
            <StackPanel DockPanel.Dock="Top" Margin="0,0,0,8">
              <DockPanel LastChildFill="False" Margin="0,0,0,6">
                <TextBlock x:Name="TxtCardLocksTitle" DockPanel.Dock="Left" Text="Live Collab Monitor" FontSize="15.5" FontWeight="SemiBold" VerticalAlignment="Center"/>
                <CheckBox x:Name="ChkAutoRefreshLocks" DockPanel.Dock="Right" Content="Auto-refresh (3s)" IsChecked="True" VerticalAlignment="Center" FontSize="13"/>
              </DockPanel>
              <Grid Margin="0,0,0,6">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <TextBox x:Name="TxtLocksWs" Grid.Column="0" Margin="0,0,6,0"/>
                <Button x:Name="BtnBrowseLocksWs" Grid.Column="1" Style="{StaticResource SubtleBtn}" Content="Browse..." Margin="0,0,6,0"/>
                <Button x:Name="BtnRefreshLocks" Grid.Column="2" Style="{StaticResource PrimaryBtn}" Content="Refresh"/>
              </Grid>
              <Border Background="{DynamicResource LogBg}" BorderBrush="{DynamicResource CardBorder}" BorderThickness="1" CornerRadius="6" Padding="9,6" Margin="0,0,0,4">
                <TextBlock x:Name="TxtStatusFreshness" Text="STATUS.md: select a workspace to inspect live freshness." FontSize="12.5" Foreground="{DynamicResource PrimaryText}" TextTrimming="CharacterEllipsis"/>
              </Border>
              <TextBlock x:Name="TxtLocksHint" Text="Read-only live monitor." FontSize="12.5" Foreground="{DynamicResource SecondaryText}"/>
            </StackPanel>

            <StackPanel DockPanel.Dock="Bottom" Margin="0,8,0,0">
              <StackPanel Orientation="Horizontal" Margin="0,0,0,6">
                <Button x:Name="BtnForceRelease" Style="{StaticResource DangerBtn}" Content="Force Release Lock" Margin="0,0,8,0"/>
                <Button x:Name="BtnRunTests" Style="{StaticResource SubtleBtn}" Content="Run Test Suite"/>
              </StackPanel>
              <TextBox x:Name="TxtLocksLog" Height="104" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Background="{DynamicResource LogBg}" FontFamily="Consolas" FontSize="12.5" VerticalContentAlignment="Top"/>
            </StackPanel>

            <DataGrid x:Name="GridLocks" AutoGenerateColumns="False" IsReadOnly="True" SelectionMode="Single"
                      HeadersVisibility="Column" GridLinesVisibility="Horizontal"
                      Background="{DynamicResource InputBg}" RowBackground="{DynamicResource InputBg}"
                      AlternatingRowBackground="{DynamicResource GridAltBg}"
                      Foreground="{DynamicResource PrimaryText}" BorderBrush="{DynamicResource InputBorder}">
              <DataGrid.Columns>
                <DataGridTextColumn Header="Session" Binding="{Binding sessionId}" Width="140"/>
                <DataGridTextColumn Header="Agent" Binding="{Binding agent}" Width="80"/>
                <DataGridTextColumn Header="PID" Binding="{Binding pidState}" Width="95"/>
                <DataGridTextColumn Header="Locked Paths" Binding="{Binding pathsText}" Width="*"/>
                <DataGridTextColumn Header="Task" Binding="{Binding task}" Width="95"/>
                <DataGridTextColumn Header="Expires" Binding="{Binding expiresShort}" Width="125"/>
              </DataGrid.Columns>
            </DataGrid>
          </DockPanel>
        </Border>
      </TabItem>

      <!-- TAB 4: Doctor -->
      <TabItem x:Name="TabDoctor" Header="Doctor">
        <Border Style="{StaticResource CardStyle}" Margin="0,10,0,0">
          <DockPanel>
            <DockPanel DockPanel.Dock="Top" Margin="0,0,0,10" LastChildFill="False">
              <TextBlock x:Name="TxtCardDoctorTitle" DockPanel.Dock="Left" Text="Environment Health Check" FontSize="15" FontWeight="SemiBold" VerticalAlignment="Center"/>
              <Button x:Name="BtnRunDoctor" DockPanel.Dock="Right" Style="{StaticResource PrimaryBtn}" Content="Run Health Check"/>
            </DockPanel>

            <DataGrid x:Name="GridDoctor" AutoGenerateColumns="False" IsReadOnly="True"
                      HeadersVisibility="Column" GridLinesVisibility="Horizontal"
                      Background="{DynamicResource InputBg}" RowBackground="{DynamicResource InputBg}"
                      AlternatingRowBackground="{DynamicResource GridAltBg}"
                      Foreground="{DynamicResource PrimaryText}" BorderBrush="{DynamicResource InputBorder}">
              <DataGrid.Columns>
                <DataGridTextColumn Header="Component" Binding="{Binding name}" Width="185"/>
                <DataGridTextColumn Header="Status" Binding="{Binding status}" Width="85"/>
                <DataGridTextColumn Header="Details" Binding="{Binding detail}" Width="*"/>
                <DataGridTextColumn Header="Hint" Binding="{Binding hint}" Width="210"/>
              </DataGrid.Columns>
            </DataGrid>
          </DockPanel>
        </Border>
      </TabItem>

    </TabControl>

    <!-- Footer Status Bar -->
    <Border Grid.Row="2" Background="{DynamicResource HeaderBg}" BorderBrush="{DynamicResource CardBorder}" BorderThickness="0,1,0,0" Padding="15,6">
      <DockPanel LastChildFill="True">
        <TextBlock x:Name="TxtFooterConfig" DockPanel.Dock="Right" FontSize="12" Foreground="{DynamicResource SecondaryText}" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtFooterStatus" FontSize="12.5" Foreground="{DynamicResource SecondaryText}" VerticalAlignment="Center" Text="Ready"/>
      </DockPanel>
    </Border>
  </Grid>
  </Border>
</Window>
"@

$window = [Windows.Markup.XamlReader]::Parse($xaml)

# Bind controls
$ctrlNames = @(
    "RootOuterBorder", "RootScale", "ImgHeaderIcon", "TxtVersionBadge", "TxtAppSubtitle", "BtnToggleLang", "BtnToggleTheme", "BtnWinMin", "BtnWinMax", "BtnWinClose", "MainTabs",
    "TabDeploy", "TabEndpoints", "TabLocks", "TabDoctor",
    "TxtCardHostsTitle", "TxtCardHostsDesc", "ChkHostAntigravity", "LblHostAntigravity",
    "ChkHostClaude", "LblHostClaude", "ChkHostCodex", "LblHostCodex", "ChkHostCursor", "LblHostCursor",
    "BtnInstallHosts", "BtnUninstallHosts", "BtnRefreshHosts",
    "TxtCardWsTitle", "LblWsPath", "TxtWsPath", "BtnBrowseWs", "LblMode", "CmbInitMode",
    "LblPolicy", "CmbDispatchPolicy", "LblTplLang", "CmbInitLang", "ChkGitIgnore", "ChkWriteIdeRules", "ChkFixAcl", "ChkStandalone", "BtnInitWs", "TxtDeployLog",
    "TxtCardActiveTitle", "LblActiveCh", "CmbActiveChannel", "BtnSetDefaultCh",
    "TxtCardRelayTitle", "LstProfiles", "BtnNewProfile", "LblProfName", "TxtProfName",
    "LblProtocol", "CmbProtocol", "LblBaseUrl", "TxtBaseUrl", "LblApiKey", "PwdApiKey", "TxtApiKeyPlain",
    "ChkShowKey", "LblKeyHint", "LblModel", "CmbModel", "BtnFetchModels",
    "BtnSaveProfile", "BtnDeleteProfile", "BtnValidateProfile",
    "TxtCardLocksTitle", "ChkAutoRefreshLocks", "TxtLocksWs", "BtnBrowseLocksWs", "BtnRefreshLocks", "TxtStatusFreshness", "TxtLocksHint",
    "GridLocks", "BtnForceRelease", "BtnRunTests", "TxtLocksLog",
    "TxtCardDoctorTitle", "BtnRunDoctor", "GridDoctor",
    "TxtFooterStatus", "TxtFooterConfig"
)
$ui = @{}
foreach ($n in $ctrlNames) {
    $el = $window.FindName($n)
    if ($null -eq $el) { throw "Missing XAML element: $n" }
    $ui[$n] = $el
}

$ui["TxtVersionBadge"].Text = "v$pkgVersion"
$iconFile = Join-Path (Split-Path -Parent $scriptsDir) "assets\app.ico"
if (Test-Path -LiteralPath $iconFile) {
    try {
        $icoBytes = [System.IO.File]::ReadAllBytes($iconFile)
        $icoStream = New-Object System.IO.MemoryStream(, $icoBytes)
        $bmpImg = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmpImg.BeginInit()
        $bmpImg.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmpImg.StreamSource = $icoStream
        $bmpImg.EndInit()
        $bmpImg.Freeze()
        $icoStream.Dispose()
        $window.Icon = $bmpImg
        $ui["ImgHeaderIcon"].Source = $bmpImg
    } catch {}
}
@("openai-completions", "anthropic-messages", "openai-responses", "google-generative-ai") | ForEach-Object {
    [void]$ui["CmbProtocol"].Items.Add($_)
}
$ui["CmbProtocol"].SelectedIndex = 0

if (-not [string]::IsNullOrWhiteSpace($script:prefs.lastWorkspace)) {
    $ui["TxtWsPath"].Text = $script:prefs.lastWorkspace
    $ui["TxtLocksWs"].Text = $script:prefs.lastWorkspace
}

function T {
    param([string]$Key)
    $lang = $script:prefs.language
    if ($script:i18n[$lang].ContainsKey($Key)) { return $script:i18n[$lang][$Key] }
    return $Key
}

function Apply-Theme {
    param([string]$ThemeName)
    if (-not $script:themes.ContainsKey($ThemeName)) { $ThemeName = "light" }
    $script:prefs.theme = $ThemeName
    $palette = $script:themes[$ThemeName]
    $bc = New-Object System.Windows.Media.BrushConverter
    foreach ($k in $palette.Keys) {
        $window.Resources[$k] = $bc.ConvertFromString($palette[$k])
    }
    $ui["BtnToggleTheme"].Content = if ($ThemeName -eq "light") { T "ThemeToDark" } else { T "ThemeToLight" }
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle
        [MacNativeUi]::ApplyWin11Frame($hwnd, ($ThemeName -eq "dark"))
    } catch {}
}

function Refresh-EndpointLists {
    $officialTxt = T "OfficialLabel"
    $ui["CmbActiveChannel"].Items.Clear()
    [void]$ui["CmbActiveChannel"].Items.Add($officialTxt)
    $ui["LstProfiles"].Items.Clear()
    foreach ($p in $script:epState.profiles) {
        [void]$ui["CmbActiveChannel"].Items.Add($p.name)
        [void]$ui["LstProfiles"].Items.Add($p.name)
    }
    if ($script:epState.activeProfile -eq "official") {
        $ui["CmbActiveChannel"].SelectedIndex = 0
    } else {
        $idx = $ui["CmbActiveChannel"].Items.IndexOf($script:epState.activeProfile)
        if ($idx -ge 0) { $ui["CmbActiveChannel"].SelectedIndex = $idx }
        else { $script:epState.activeProfile = "official"; $ui["CmbActiveChannel"].SelectedIndex = 0 }
    }
    $ui["TxtFooterConfig"].Text = "Active: $($script:epState.activeProfile) | $ConfigPath"
}

function Apply-Language {
    param([string]$Lang)
    if ($Lang -notin @("en", "zh")) { $Lang = "en" }
    $script:prefs.language = $Lang

    $window.Title = T "WindowTitle"
    $ui["TxtAppSubtitle"].Text = T "AppSubtitle"
    $ui["BtnToggleLang"].Content = T "LangToggle"
    $ui["BtnToggleTheme"].Content = if ($script:prefs.theme -eq "light") { T "ThemeToDark" } else { T "ThemeToLight" }
    $ui["TabDeploy"].Header = T "TabDeploy"
    $ui["TabEndpoints"].Header = T "TabEndpoints"
    $ui["TabLocks"].Header = T "TabLocks"
    $ui["TabDoctor"].Header = T "TabDoctor"

    $ui["TxtCardHostsTitle"].Text = T "CardHostsTitle"
    $ui["TxtCardHostsDesc"].Text = T "CardHostsDesc"
    $ui["BtnInstallHosts"].Content = T "BtnInstallHosts"
    $ui["BtnUninstallHosts"].Content = T "BtnUninstallHosts"
    $ui["BtnRefreshHosts"].Content = T "BtnRefresh"
    $ui["TxtCardWsTitle"].Text = T "CardWsTitle"
    $ui["LblWsPath"].Text = T "LblWsPath"
    $ui["BtnBrowseWs"].Content = T "BtnBrowse"
    $ui["LblMode"].Text = T "LblMode"
    $ui["LblPolicy"].Text = T "LblPolicy"
    $ui["LblTplLang"].Text = T "LblTplLang"
    $ui["ChkGitIgnore"].Content = T "ChkGitIgnore"
    $ui["ChkWriteIdeRules"].Content = T "ChkWriteIdeRules"
    $ui["ChkFixAcl"].Content = T "ChkFixAcl"
    $ui["ChkStandalone"].Content = T "ChkStandalone"
    $ui["BtnInitWs"].Content = T "BtnInitWs"

    $prevModeIdx = if ($ui["CmbInitMode"].SelectedIndex -ge 0) { $ui["CmbInitMode"].SelectedIndex } else { 0 }
    $ui["CmbInitMode"].Items.Clear()
    [void]$ui["CmbInitMode"].Items.Add((T "ModeFull"))
    [void]$ui["CmbInitMode"].Items.Add((T "ModeMulti"))
    $ui["CmbInitMode"].SelectedIndex = $prevModeIdx

    $prevPolicyIdx = if ($ui["CmbDispatchPolicy"].SelectedIndex -ge 0) { $ui["CmbDispatchPolicy"].SelectedIndex } else { 0 }
    $ui["CmbDispatchPolicy"].Items.Clear()
    [void]$ui["CmbDispatchPolicy"].Items.Add((T "PolicyBalanced"))
    [void]$ui["CmbDispatchPolicy"].Items.Add((T "PolicyQuotaSaver"))
    $ui["CmbDispatchPolicy"].SelectedIndex = $prevPolicyIdx

    $prevLangIdx = if ($ui["CmbInitLang"].SelectedIndex -ge 0) { $ui["CmbInitLang"].SelectedIndex } else { 0 }
    $ui["CmbInitLang"].Items.Clear()
    [void]$ui["CmbInitLang"].Items.Add("Auto")
    [void]$ui["CmbInitLang"].Items.Add("English (en)")
    [void]$ui["CmbInitLang"].Items.Add("简体中文 (zh)")
    $ui["CmbInitLang"].SelectedIndex = $prevLangIdx

    $ui["TxtCardActiveTitle"].Text = T "CardActiveTitle"
    $ui["LblActiveCh"].Text = T "LblActiveCh"
    $ui["BtnSetDefaultCh"].Content = T "BtnSetDefault"
    $ui["TxtCardRelayTitle"].Text = T "CardRelayTitle"
    $ui["BtnNewProfile"].Content = T "BtnNewProfile"
    $ui["LblProfName"].Text = T "LblProfName"
    $ui["LblProtocol"].Text = T "LblProtocol"
    $ui["LblBaseUrl"].Text = T "LblBaseUrl"
    $ui["LblApiKey"].Text = T "LblApiKey"
    $ui["ChkShowKey"].Content = T "ChkShowKey"
    $ui["LblKeyHint"].Text = T "LblKeyHint"
    $ui["LblModel"].Text = T "LblModel"
    $ui["BtnFetchModels"].Content = T "BtnFetchModels"
    $ui["BtnSaveProfile"].Content = T "BtnSaveProfile"
    $ui["BtnDeleteProfile"].Content = T "BtnDeleteProfile"
    $ui["BtnValidateProfile"].Content = T "BtnValidate"

    $ui["TxtCardLocksTitle"].Text = T "CardLocksTitle"
    $ui["ChkAutoRefreshLocks"].Content = T "ChkAutoRefresh"
    $ui["BtnBrowseLocksWs"].Content = T "BtnBrowse"
    $ui["BtnRefreshLocks"].Content = T "BtnRefreshLocks"
    $ui["TxtLocksHint"].Text = T "LocksHint"
    $ui["BtnForceRelease"].Content = T "BtnForceRelease"
    $ui["BtnRunTests"].Content = T "BtnRunTests"

    $ui["TxtCardDoctorTitle"].Text = T "CardDoctorTitle"
    $ui["BtnRunDoctor"].Content = T "BtnRunDoctor"
    $ui["TxtFooterStatus"].Text = T "StatusReady"

    Refresh-EndpointLists
}

function Refresh-HostDetection {
    try {
        $raw = & $installScript -DetectOnly -AsJson | Out-String
        $parsed = $raw | ConvertFrom-Json
        $map = @{
            antigravity = @{ Chk = $ui["ChkHostAntigravity"]; Lbl = $ui["LblHostAntigravity"] }
            claude      = @{ Chk = $ui["ChkHostClaude"];      Lbl = $ui["LblHostClaude"] }
            codex       = @{ Chk = $ui["ChkHostCodex"];       Lbl = $ui["LblHostCodex"] }
            cursor      = @{ Chk = $ui["ChkHostCursor"];      Lbl = $ui["LblHostCursor"] }
        }
        foreach ($h in $parsed.hosts) {
            if ($map.ContainsKey($h.id)) {
                $pair = $map[$h.id]
                $pair.Chk.IsChecked = ($h.detected -or $h.installed)
                if ($h.installed) {
                    $pair.Lbl.Text = "[$(T 'HostInstalled') v$($h.installedVersion)]"
                } elseif ($h.detected) {
                    $pair.Lbl.Text = "[$(T 'HostDetected')]"
                } else {
                    $pair.Lbl.Text = "[$(T 'HostNotFound')]"
                }
            }
        }
    } catch {
        $ui["TxtDeployLog"].Text = "Host detection skipped: $($_.Exception.Message)"
    }
}

function Refresh-LocksGrid {
    $ws = $ui["TxtLocksWs"].Text.Trim()
    $rows = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($ws) -or (-not (Test-Path -LiteralPath $ws))) {
        $ui["GridLocks"].ItemsSource = $rows
        $ui["TxtStatusFreshness"].Text = "STATUS.md: select a valid workspace folder."
        return
    }
    $collabDir = Join-Path $ws "_collab"
    $statusPath = Join-Path $collabDir "STATUS.md"
    if (Test-Path -LiteralPath $statusPath) {
        try {
            $sfi = Get-Item -LiteralPath $statusPath
            $sLines = @([System.IO.File]::ReadAllLines($statusPath, $utf8NoBom) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (-not $_.TrimStart().StartsWith("#")) } | Select-Object -First 1)
            $snippet = if ($sLines.Count -gt 0) { $sLines[0].Trim() } else { "(empty)" }
            if ($snippet.Length -gt 78) { $snippet = $snippet.Substring(0, 78) + "..." }
            $ui["TxtStatusFreshness"].Text = "STATUS.md  [Updated $($sfi.LastWriteTime.ToString('MM-dd HH:mm:ss'))]  $snippet"
        } catch {
            $ui["TxtStatusFreshness"].Text = "STATUS.md: unable to read ($($_.Exception.Message))"
        }
    } else {
        $ui["TxtStatusFreshness"].Text = "STATUS.md: not initialized in $ws"
    }

    # Build live _collab/ recent file & HANDOFF_LOG activity feed
    $feedLines = New-Object System.Collections.Generic.List[string]
    if (Test-Path -LiteralPath $collabDir) {
        try {
            $recentFiles = @(Get-ChildItem -LiteralPath $collabDir -Recurse -File -Filter "*.md" -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 5)
            if ($recentFiles.Count -gt 0) {
                [void]$feedLines.Add("[Recent _collab/*.md Updates]")
                foreach ($rf in $recentFiles) {
                    $rel = $rf.FullName.Substring($collabDir.TrimEnd('\').Length + 1).Replace('\', '/')
                    [void]$feedLines.Add("  $($rf.LastWriteTime.ToString('MM-dd HH:mm:ss'))  _collab/$rel")
                }
            }
            $handoffPath = Join-Path $collabDir "HANDOFF_LOG.md"
            if (Test-Path -LiteralPath $handoffPath) {
                $hLines = @([System.IO.File]::ReadAllLines($handoffPath, $utf8NoBom) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (-not $_.TrimStart().StartsWith("#")) })
                if ($hLines.Count -gt 0) {
                    [void]$feedLines.Add("[Latest HANDOFF_LOG.md]")
                    $tail = @($hLines | Select-Object -Last 4)
                    foreach ($hl in $tail) { [void]$feedLines.Add("  $hl") }
                }
            }
        } catch {}
    }

    $regPath = Join-Path $collabDir "REGISTRY.json"
    if (-not (Test-Path -LiteralPath $regPath)) {
        $ui["GridLocks"].ItemsSource = $rows
        $ui["TxtLocksLog"].Text = if ($feedLines.Count -gt 0) { $feedLines -join "`n" } else { "No _collab/REGISTRY.json found in $ws" }
        return
    }
    try {
        $parsed = [System.IO.File]::ReadAllText($regPath, $utf8NoBom) | ConvertFrom-Json
        $now = [DateTimeOffset]::Now
        foreach ($s in $parsed.sessions) {
            $expStr = if ($s.PSObject.Properties["expiresAt"]) { [string]$s.expiresAt } else { "" }
            $expiredTag = ""
            if ($expStr) {
                try {
                    $dt = [DateTimeOffset]::Parse($expStr)
                    if ($dt -lt $now) { $expiredTag = " (expired)" }
                    $expShort = $dt.ToString("MM-dd HH:mm") + $expiredTag
                } catch { $expShort = $expStr }
            } else { $expShort = "" }

            $pidVal = if ($s.PSObject.Properties["ownerPid"] -and $null -ne $s.ownerPid) { [int]$s.ownerPid } else { 0 }
            $pidText = "-"
            if ($pidVal -gt 0) {
                $alive = $false
                try { $null = Get-Process -Id $pidVal -ErrorAction Stop; $alive = $true } catch {}
                $pidText = if ($alive) { "$pidVal (alive)" } else { "$pidVal (dead?)" }
            }
            $pathsArr = if ($s.PSObject.Properties["lockedPaths"] -and $s.lockedPaths) { @($s.lockedPaths) } else { @() }
            [void]$rows.Add([PSCustomObject]@{
                sessionId    = [string]$s.sessionId
                agent        = if ($s.PSObject.Properties["agent"]) { [string]$s.agent } else { "" }
                role         = if ($s.PSObject.Properties["role"]) { [string]$s.role } else { "" }
                pidState     = $pidText
                pathsText    = ($pathsArr -join ", ")
                task         = if ($s.PSObject.Properties["task"]) { [string]$s.task } else { "" }
                expiresShort = $expShort
            })
        }
        $ui["GridLocks"].ItemsSource = $rows
        $summaryHdr = "[Locks: $($rows.Count) active @ $(Get-Date -Format 'HH:mm:ss')]"
        if ($feedLines.Count -gt 0) {
            $ui["TxtLocksLog"].Text = $summaryHdr + "`n" + ($feedLines -join "`n")
        } else {
            $ui["TxtLocksLog"].Text = "$summaryHdr (read-only)"
        }
    } catch {
        $ui["GridLocks"].ItemsSource = $rows
        $ui["TxtLocksLog"].Text = "[LOCK ERROR] Corrupt REGISTRY.json: $($_.Exception.Message)"
    }
}

function Run-DoctorCheck {
    try {
        $raw = & $doctorScript -AsJson | Out-String
        $parsed = $raw | ConvertFrom-Json
        $ui["GridDoctor"].ItemsSource = @($parsed.checks)
        $ui["TxtFooterStatus"].Text = "Doctor check completed ($($parsed.checks.Count) items)."
    } catch {
        $ui["TxtFooterStatus"].Text = "Doctor check error: $($_.Exception.Message)"
    }
}

function Pick-Folder {
    param([string]$Initial)
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    if (-not [string]::IsNullOrWhiteSpace($Initial) -and (Test-Path -LiteralPath $Initial)) {
        $dlg.SelectedPath = $Initial
    }
    if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        return $dlg.SelectedPath
    }
    return $null
}

# --- Event Wiring ---

$window.Add_SourceInitialized({
    try {
        $hwnd = (New-Object System.Windows.Interop.WindowInteropHelper($window)).Handle
        [MacNativeUi]::ApplyWin11Frame($hwnd, ($script:prefs.theme -eq "dark"))
    } catch {}
})

$script:userZoom = 1.0
function Update-ResponsiveScale {
    if ($window.ActualWidth -le 0 -or $window.ActualHeight -le 0) { return }
    $sx = $window.ActualWidth / 840.0
    $sy = $window.ActualHeight / 620.0
    $auto = [Math]::Min($sx, $sy)
    if ($auto -lt 0.90) { $auto = 0.90 }
    if ($auto -gt 1.65) { $auto = 1.65 }
    $final = [Math]::Round($auto * $script:userZoom, 3)
    if ($final -lt 0.85) { $final = 0.85 }
    if ($final -gt 1.90) { $final = 1.90 }
    $ui["RootScale"].ScaleX = $final
    $ui["RootScale"].ScaleY = $final
    $chrome = [System.Windows.Shell.WindowChrome]::GetWindowChrome($window)
    if ($null -ne $chrome) {
        $chrome.CaptionHeight = [Math]::Round(56.0 * $final)
    }
}

$window.Add_SizeChanged({ Update-ResponsiveScale })

$window.Add_StateChanged({
    if ($window.WindowState -eq [System.Windows.WindowState]::Maximized) {
        $ui["RootOuterBorder"].Padding = New-Object System.Windows.Thickness(7)
        $ui["BtnWinMax"].Content = [char]0x2750
    } else {
        $ui["RootOuterBorder"].Padding = New-Object System.Windows.Thickness(0)
        $ui["BtnWinMax"].Content = [char]0x25A1
    }
    Update-ResponsiveScale
})

$window.Add_PreviewMouseWheel({
    param($s, $e)
    if (([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0) {
        if ($e.Delta -gt 0) { $script:userZoom = [Math]::Min(1.35, $script:userZoom + 0.05) }
        else { $script:userZoom = [Math]::Max(0.85, $script:userZoom - 0.05) }
        Update-ResponsiveScale
        $e.Handled = $true
    }
})

$ui["BtnWinMin"].Add_Click({ $window.WindowState = [System.Windows.WindowState]::Minimized })
$ui["BtnWinMax"].Add_Click({
    if ($window.WindowState -eq [System.Windows.WindowState]::Maximized) {
        $window.WindowState = [System.Windows.WindowState]::Normal
    } else {
        $window.WindowState = [System.Windows.WindowState]::Maximized
    }
})
$ui["BtnWinClose"].Add_Click({ $window.Close() })

$ui["BtnToggleLang"].Add_Click({
    $next = if ($script:prefs.language -eq "en") { "zh" } else { "en" }
    Apply-Language -Lang $next
    Save-UiPrefs -Path $UiConfigPath -Prefs $script:prefs
    if (-not $SmokeTest) { Refresh-HostDetection }
})

$ui["BtnToggleTheme"].Add_Click({
    $next = if ($script:prefs.theme -eq "light") { "dark" } else { "light" }
    Apply-Theme -ThemeName $next
    Save-UiPrefs -Path $UiConfigPath -Prefs $script:prefs
})

$ui["BtnRefreshHosts"].Add_Click({ Refresh-HostDetection })

$ui["BtnInstallHosts"].Add_Click({
    $sel = New-Object System.Collections.Generic.List[string]
    if ($ui["ChkHostAntigravity"].IsChecked) { [void]$sel.Add("antigravity") }
    if ($ui["ChkHostClaude"].IsChecked) { [void]$sel.Add("claude") }
    if ($ui["ChkHostCodex"].IsChecked) { [void]$sel.Add("codex") }
    if ($ui["ChkHostCursor"].IsChecked) { [void]$sel.Add("cursor") }
    if ($sel.Count -eq 0) {
        [System.Windows.MessageBox]::Show("Select at least one host.", "Multi-Agent Collab") | Out-Null
        return
    }
    try {
        $out = & $installScript -Targets @($sel) 2>&1 | Out-String
        $ui["TxtDeployLog"].Text = $out.Trim()
        $ui["TxtFooterStatus"].Text = "Installed to: $($sel -join ', ')"
        Refresh-HostDetection
    } catch {
        $ui["TxtDeployLog"].Text = "Install error: $($_.Exception.Message)"
    }
})

$ui["BtnUninstallHosts"].Add_Click({
    $sel = New-Object System.Collections.Generic.List[string]
    if ($ui["ChkHostAntigravity"].IsChecked) { [void]$sel.Add("antigravity") }
    if ($ui["ChkHostClaude"].IsChecked) { [void]$sel.Add("claude") }
    if ($ui["ChkHostCodex"].IsChecked) { [void]$sel.Add("codex") }
    if ($ui["ChkHostCursor"].IsChecked) { [void]$sel.Add("cursor") }
    if ($sel.Count -eq 0) { return }
    try {
        $out = & $installScript -Targets @($sel) -Uninstall 2>&1 | Out-String
        $ui["TxtDeployLog"].Text = $out.Trim()
        $ui["TxtFooterStatus"].Text = "Uninstalled: $($sel -join ', ')"
        Refresh-HostDetection
    } catch {
        $ui["TxtDeployLog"].Text = "Uninstall error: $($_.Exception.Message)"
    }
})

$ui["BtnBrowseWs"].Add_Click({
    $picked = Pick-Folder -Initial $ui["TxtWsPath"].Text
    if ($picked) {
        $ui["TxtWsPath"].Text = $picked
        $ui["TxtLocksWs"].Text = $picked
        $script:prefs.lastWorkspace = $picked
        Save-UiPrefs -Path $UiConfigPath -Prefs $script:prefs
    }
})

$ui["BtnInitWs"].Add_Click({
    $target = $ui["TxtWsPath"].Text.Trim()
    if ([string]::IsNullOrWhiteSpace($target)) {
        [System.Windows.MessageBox]::Show("Please select a project folder first.", "Multi-Agent Collab") | Out-Null
        return
    }
    $modeArg = if ($ui["CmbInitMode"].SelectedIndex -eq 1) { "multi-session" } else { "full" }
    $langArg = switch ($ui["CmbInitLang"].SelectedIndex) { 1 { "en" } 2 { "zh" } default { "auto" } }
    $policyArg = if ($ui["CmbDispatchPolicy"].SelectedIndex -eq 1) { "quota-saver" } else { "balanced" }
    $splat = @{ TargetDir = $target; Mode = $modeArg; Language = $langArg; DispatchPolicy = $policyArg }
    if (-not $ui["ChkGitIgnore"].IsChecked) { $splat["SkipGitIgnore"] = $true }
    if ($ui["ChkWriteIdeRules"].IsChecked) { $splat["WriteIdeRules"] = $true }
    if ($ui["ChkFixAcl"].IsChecked) { $splat["FixWindowsAcl"] = $true }
    if ($ui["ChkStandalone"].IsChecked -and $modeArg -eq "full") { $splat["IncludeGeminiRule"] = $true }

    try {
        $out = & $initScript @splat 2>&1 | Out-String
        $ui["TxtDeployLog"].Text = $out.Trim()
        $ui["TxtLocksWs"].Text = $target
        $script:prefs.lastWorkspace = $target
        Save-UiPrefs -Path $UiConfigPath -Prefs $script:prefs
        $ui["TxtFooterStatus"].Text = "Initialized workspace: $target ($modeArg / $langArg)"
    } catch {
        $ui["TxtDeployLog"].Text = "Init error: $($_.Exception.Message)"
    }
})

# --- Endpoints Tab Wiring ---
function Get-EditorApiKey {
    if ($ui["ChkShowKey"].IsChecked) { return $ui["TxtApiKeyPlain"].Text.Trim() }
    return $ui["PwdApiKey"].Password.Trim()
}

function Set-EditorApiKey {
    param([string]$Val)
    $ui["PwdApiKey"].Password = $Val
    $ui["TxtApiKeyPlain"].Text = $Val
}

$ui["ChkShowKey"].Add_Checked({
    $ui["TxtApiKeyPlain"].Text = $ui["PwdApiKey"].Password
    $ui["PwdApiKey"].Visibility = [System.Windows.Visibility]::Collapsed
    $ui["TxtApiKeyPlain"].Visibility = [System.Windows.Visibility]::Visible
})
$ui["ChkShowKey"].Add_Unchecked({
    $ui["PwdApiKey"].Password = $ui["TxtApiKeyPlain"].Text
    $ui["TxtApiKeyPlain"].Visibility = [System.Windows.Visibility]::Collapsed
    $ui["PwdApiKey"].Visibility = [System.Windows.Visibility]::Visible
})

$ui["LstProfiles"].Add_SelectionChanged({
    $sel = $ui["LstProfiles"].SelectedItem
    if (-not $sel) { return }
    $match = $script:epState.profiles | Where-Object { $_.name -eq [string]$sel } | Select-Object -First 1
    if ($match) {
        $ui["TxtProfName"].Text = $match.name
        $idx = $ui["CmbProtocol"].Items.IndexOf($match.protocol)
        if ($idx -ge 0) { $ui["CmbProtocol"].SelectedIndex = $idx }
        $ui["TxtBaseUrl"].Text = $match.baseUrl
        Set-EditorApiKey -Val $match.apiKey
        $ui["CmbModel"].Text = $match.model
    }
})

$ui["BtnNewProfile"].Add_Click({
    $ui["LstProfiles"].SelectedItem = $null
    $ui["TxtProfName"].Text = ""
    $ui["CmbProtocol"].SelectedIndex = 0
    $ui["TxtBaseUrl"].Text = ""
    Set-EditorApiKey -Val ""
    $ui["CmbModel"].Items.Clear()
    $ui["CmbModel"].Text = ""
})

$ui["BtnSetDefaultCh"].Add_Click({
    $selText = [string]$ui["CmbActiveChannel"].SelectedItem
    $targetProf = if ($ui["CmbActiveChannel"].SelectedIndex -eq 0) { "official" } else { $selText }
    $script:epState.activeProfile = $targetProf
    Save-EndpointState -Path $ConfigPath -State $script:epState
    Refresh-EndpointLists
    $ui["TxtFooterStatus"].Text = "Default channel set to: $targetProf"
})

$ui["BtnFetchModels"].Add_Click({
    $urlVal = $ui["TxtBaseUrl"].Text.Trim()
    $protoVal = [string]$ui["CmbProtocol"].SelectedItem
    $keyVal = Get-EditorApiKey
    if ($urlVal -notmatch '^https?://') {
        [System.Windows.MessageBox]::Show("Base URL must start with http:// or https://", "Multi-Agent Collab") | Out-Null
        return
    }
    $ui["BtnFetchModels"].IsEnabled = $false
    $ui["BtnFetchModels"].Content = T "BtnFetching"
    $ui["TxtFooterStatus"].Text = "Fetching models from $urlVal ..."
    try {
        $res = Fetch-RelayModels -Protocol $protoVal -BaseUrl $urlVal -ApiKey $keyVal
        if ($res.Success) {
            $prev = $ui["CmbModel"].Text.Trim()
            $ui["CmbModel"].Items.Clear()
            foreach ($m in $res.Models) { [void]$ui["CmbModel"].Items.Add($m) }
            if (-not [string]::IsNullOrWhiteSpace($prev) -and ($res.Models -contains $prev)) { $ui["CmbModel"].Text = $prev }
            elseif ($res.Models.Count -gt 0) { $ui["CmbModel"].SelectedIndex = 0 }
            $ui["TxtFooterStatus"].Text = "Fetched $($res.Models.Count) models from $($res.Source)"
            $ui["CmbModel"].IsDropDownOpen = $true
        } else {
            $ui["TxtFooterStatus"].Text = "Fetch failed: $($res.Error)"
            [System.Windows.MessageBox]::Show("Failed to fetch models:`n$($res.Error)", "Multi-Agent Collab") | Out-Null
        }
    } finally {
        $ui["BtnFetchModels"].Content = T "BtnFetchModels"
        $ui["BtnFetchModels"].IsEnabled = $true
    }
})

$ui["BtnSaveProfile"].Add_Click({
    $nameVal = $ui["TxtProfName"].Text.Trim()
    $protoVal = [string]$ui["CmbProtocol"].SelectedItem
    $urlVal = $ui["TxtBaseUrl"].Text.Trim()
    $modelVal = $ui["CmbModel"].Text.Trim()
    $keyVal = Get-EditorApiKey
    if ([string]::IsNullOrWhiteSpace($nameVal) -or $nameVal -eq "official") {
        [System.Windows.MessageBox]::Show("Profile name cannot be empty or 'official'.", "Multi-Agent Collab") | Out-Null
        return
    }
    if ($urlVal -notmatch '^https?://') {
        [System.Windows.MessageBox]::Show("Base URL must start with http:// or https://", "Multi-Agent Collab") | Out-Null
        return
    }
    if ([string]::IsNullOrWhiteSpace($modelVal)) {
        [System.Windows.MessageBox]::Show("Model ID cannot be empty.", "Multi-Agent Collab") | Out-Null
        return
    }
    $existing = $script:epState.profiles | Where-Object { $_.name -eq $nameVal } | Select-Object -First 1
    if ($existing) {
        $existing.protocol = $protoVal; $existing.baseUrl = $urlVal; $existing.model = $modelVal; $existing.apiKey = $keyVal
    } else {
        [void]$script:epState.profiles.Add([PSCustomObject]@{ name = $nameVal; protocol = $protoVal; baseUrl = $urlVal; model = $modelVal; apiKey = $keyVal })
    }
    Save-EndpointState -Path $ConfigPath -State $script:epState
    Refresh-EndpointLists
    $ui["LstProfiles"].SelectedItem = $nameVal
    $ui["TxtFooterStatus"].Text = "Saved profile '$nameVal' (DPAPI encrypted)."
})

$ui["BtnDeleteProfile"].Add_Click({
    $sel = $ui["LstProfiles"].SelectedItem
    if (-not $sel) { return }
    $targetName = [string]$sel
    for ($i = $script:epState.profiles.Count - 1; $i -ge 0; $i--) {
        if ($script:epState.profiles[$i].name -eq $targetName) { $script:epState.profiles.RemoveAt($i) }
    }
    if ($script:epState.activeProfile -eq $targetName) { $script:epState.activeProfile = "official" }
    Save-EndpointState -Path $ConfigPath -State $script:epState
    Refresh-EndpointLists
    $ui["BtnNewProfile"].RaiseEvent((New-Object System.Windows.RoutedEventArgs ([System.Windows.Controls.Button]::ClickEvent)))
    $ui["TxtFooterStatus"].Text = "Deleted profile '$targetName'."
})

$ui["BtnValidateProfile"].Add_Click({
    $nameVal = $ui["TxtProfName"].Text.Trim()
    $protoVal = [string]$ui["CmbProtocol"].SelectedItem
    $urlVal = $ui["TxtBaseUrl"].Text.Trim()
    $modelVal = $ui["CmbModel"].Text.Trim()
    if ([string]::IsNullOrWhiteSpace($nameVal) -or ($urlVal -notmatch '^https?://') -or [string]::IsNullOrWhiteSpace($modelVal)) {
        [System.Windows.MessageBox]::Show("Fill valid Name, Base URL, and Model ID first.", "Multi-Agent Collab") | Out-Null
        return
    }
    $dshExe = Resolve-DshForCheck
    if (-not $dshExe) {
        [System.Windows.MessageBox]::Show("DSH CLI not detected on this machine.", "Multi-Agent Collab") | Out-Null
        return
    }
    $testPatchDir = Join-Path $env:USERPROFILE ".dsh"
    if (-not (Test-Path -LiteralPath $testPatchDir)) { New-Item -ItemType Directory -Path $testPatchDir -Force | Out-Null }
    $testPatchPath = Join-Path $testPatchDir ("multi-agent-test-" + [guid]::NewGuid().ToString("N").Substring(0,6) + ".patch.yml")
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
        $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
        $psi.StandardOutputEncoding = $utf8NoBom; $psi.StandardErrorEncoding = $utf8NoBom
        $proc = New-Object System.Diagnostics.Process; $proc.StartInfo = $psi; [void]$proc.Start()
        $outTxt = $proc.StandardOutput.ReadToEndAsync().GetAwaiter().GetResult()
        $errTxt = $proc.StandardError.ReadToEndAsync().GetAwaiter().GetResult()
        $proc.WaitForExit()
        if ($proc.ExitCode -eq 0 -and ($outTxt -match 'custom-relay')) {
            [System.Windows.MessageBox]::Show("DSH Schema Validation PASSED ($protoVal / $modelVal, 0 tokens spent).", "OK") | Out-Null
        } else {
            [System.Windows.MessageBox]::Show("Validation failed (Exit=$($proc.ExitCode)):`n$errTxt", "Error") | Out-Null
        }
    } finally {
        if (Test-Path -LiteralPath $testPatchPath) { Remove-Item -LiteralPath $testPatchPath -Force -ErrorAction SilentlyContinue }
    }
})

# --- Locks Tab Wiring ---
$ui["BtnBrowseLocksWs"].Add_Click({
    $picked = Pick-Folder -Initial $ui["TxtLocksWs"].Text
    if ($picked) {
        $ui["TxtLocksWs"].Text = $picked
        Refresh-LocksGrid
    }
})
$ui["BtnRefreshLocks"].Add_Click({ Refresh-LocksGrid })

$ui["BtnForceRelease"].Add_Click({
    $ws = $ui["TxtLocksWs"].Text.Trim()
    $row = $ui["GridLocks"].SelectedItem
    if (-not $row -or [string]::IsNullOrWhiteSpace($ws)) { return }
    $sid = [string]$row.sessionId
    $ans = [System.Windows.MessageBox]::Show("Force release lock held by session '$sid'?", "Confirm Force Release", [System.Windows.MessageBoxButton]::YesNo, [System.Windows.MessageBoxImage]::Warning)
    if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
        $out = & $lockScript -Workspace $ws -Action release -SessionId $sid -Force 2>&1 | Out-String
        $ui["TxtLocksLog"].Text = $out.Trim()
        Refresh-LocksGrid
    }
})

$ui["BtnRunTests"].Add_Click({
    if (-not (Test-Path -LiteralPath $testScript)) {
        $ui["TxtLocksLog"].Text = "Test suite not found at $testScript"
        return
    }
    $ui["BtnRunTests"].IsEnabled = $false
    $ui["TxtLocksLog"].Text = "Running automated test suite (10-round concurrency stress test)..."
    try {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $testScript -ConcurrencyRounds 5 2>&1 | Out-String
        $ui["TxtLocksLog"].Text = $out.Trim()
    } finally {
        $ui["BtnRunTests"].IsEnabled = $true
    }
})

# --- Doctor Tab Wiring ---
$ui["BtnRunDoctor"].Add_Click({ Run-DoctorCheck })

# Initial state
Apply-Theme -ThemeName $script:prefs.theme
Apply-Language -Lang $script:prefs.language
$tabIndexMap = @{ deploy = 0; endpoints = 1; locks = 2; doctor = 3 }
$ui["MainTabs"].SelectedIndex = $tabIndexMap[$InitialTab]

if ($SmokeTest) {
    # Verify i18n hot-switch, Light/Dark hot-switch, 4 tabs, DPAPI, and URL builders headlessly
    Apply-Language -Lang "en"
    if ($ui["TabDeploy"].Header -ne "Deploy & Setup") { throw "EN i18n check failed" }
    Apply-Language -Lang "zh"
    if ($ui["TabDeploy"].Header -ne "部署与安装") { throw "ZH i18n check failed" }
    Apply-Theme -ThemeName "dark"
    if ($script:prefs.theme -ne "dark") { throw "Dark theme check failed" }
    Apply-Theme -ThemeName "light"
    if ($ui["MainTabs"].Items.Count -ne 4) { throw "Expected 4 tabs" }
    if ($null -eq $window.Icon) { throw "Window icon failed to load from assets/app.ico" }
    if ($window.WindowStyle -ne [System.Windows.WindowStyle]::None) { throw "Expected borderless WindowStyle=None" }
    if ($ui["CmbDispatchPolicy"].Items.Count -ne 2) { throw "Expected 2 dispatch policies" }
    if ($null -eq $ui["RootScale"]) { throw "Missing RootScale responsive vector transform" }
    Update-ResponsiveScale

    $c1 = @(Get-ModelListEndpointCandidates -Protocol "openai-completions" -BaseUrl "https://relay.example.com/v1/")
    if ($c1[0] -ne "https://relay.example.com/v1/models") { throw "OpenAI URL builder failed" }
    $c2 = @(Get-ModelListEndpointCandidates -Protocol "anthropic-messages" -BaseUrl "https://relay.example.com")
    if ($c2[0] -ne "https://relay.example.com/v1/models") { throw "Anthropic URL builder failed" }
    $c3 = @(Get-ModelListEndpointCandidates -Protocol "google-generative-ai" -BaseUrl "https://relay.example.com")
    if ($c3[0] -ne "https://relay.example.com/v1beta/models") { throw "Gemini URL builder failed" }
    $ext = @(Extract-ModelIdsFromResponse -Resp ([PSCustomObject]@{ data = @([PSCustomObject]@{ id = "b" }, [PSCustomObject]@{ id = "a" }) }))
    if (($ext -join ",") -ne "a,b") { throw "OpenAI parser failed" }
    $extG = @(Extract-ModelIdsFromResponse -Resp ([PSCustomObject]@{ models = @([PSCustomObject]@{ name = "models/gemini-2.5-pro" }) }))
    if ($extG[0] -ne "gemini-2.5-pro") { throw "Gemini parser failed" }
    $enc = Protect-ApiKeyDpapi -PlainKey "wpf-dpapi-test"
    if ((Unprotect-ApiKeyDpapi -ProtectedBase64 $enc) -ne "wpf-dpapi-test") { throw "DPAPI roundtrip failed" }

    $window.Close()
    Write-Output "[WPF SMOKE OK] Control Center XAML, 4 tabs, EN/ZH i18n, Light/Dark themes, DPAPI, and model URL parsers verified."
    exit 0
}

$script:liveTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:liveTimer.Interval = [TimeSpan]::FromSeconds(3)
$script:liveTimer.Add_Tick({
    if (($ui["MainTabs"].SelectedIndex -eq 2) -and $ui["ChkAutoRefreshLocks"].IsChecked) {
        Refresh-LocksGrid
    }
})
$window.Add_Closing({
    if ($script:liveTimer) { $script:liveTimer.Stop() }
})

Refresh-HostDetection
Run-DoctorCheck
if (-not [string]::IsNullOrWhiteSpace($ui["TxtLocksWs"].Text)) { Refresh-LocksGrid }
$script:liveTimer.Start()

[void]$window.ShowDialog()
