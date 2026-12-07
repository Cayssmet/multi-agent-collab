# 更新日志（Changelog）

本项目遵循[语义化版本（SemVer）](https://semver.org/lang/zh-CN/)，唯一版本号来源为 [`plugin.json`](plugin.json)。

## [3.1.1] - 2026-12-08

### GUI 字号与矢量自适应缩放优化
- **更舒适的默认字号与尺寸**：基础字号提升至 `14pt`（标题 `17pt`、卡片小标题 `15.5pt`、提示/日志 `12.5pt`），默认窗口调优为 `840×620`。
- **真矢量随窗口放大缩放（`LayoutTransform` + `ScaleTransform`）**：拖拽拉大或最大化窗口时，全部字体、图标、按钮与表格按窗口比例（`0.90x–1.65x`）纯矢量锐利缩放且不留黑边，支持 `Ctrl + 滚轮` 额外微调缩放，并同步调整无边框标题栏拖拽区高度。
- **无边框窗口最大化/还原体验**：右上角新增「最大化 / 还原」按钮（`□` / `❐`），并内置最大化时 7px 外框防屏幕边缘裁切补偿。

## [3.1.0] - 2026-12-08

### 真高清无边框 GUI、全自动多对话感知与双派单策略
- **根治高分屏模糊 + 无边框紧凑窗口（`control_center.ps1`）**：
  - 在加载 WPF 前调用 Win32 `SetProcessDpiAwarenessContext(PER_MONITOR_AWARE_V2)` + `UseLayoutRounding` / `SnapsToDevicePixels` / `TextFormattingMode="Display"` / `ClearType`，彻底消除 PowerShell 宿主在 125%–200% 缩放屏幕上的模糊发虚问题。
  - 升级为无边框现代圆角窗口（`WindowStyle="None"` + `WindowChrome` 原生拖拽/缩放 + Windows 11 原生圆角 `DwmSetWindowAttribute`，右上角集成极简 `─` / `✕` 按钮），整体尺寸收紧为精致紧凑的 `780×560`。
- **全自动感知与双重同步可见性**：
  - 新增 Antigravity 插件级常驻规则 **`rules/AGENTS.md`**（附带自定义页插件图标 `assets/logo.svg`）：仅在工作区存在 `_collab/` 时零干扰自动激活，强制要求每个新对话开工自动同步 `STATUS.md` 与锁表，并在回复末尾输出 **1 行同步回执**（`[Collab] 已同步 STATUS.md | 锁: ... | 已更新: ...`），无需用户反复提醒。
  - `init_collab.ps1` 新增 `-WriteIdeRules`，可选一键生成 `CLAUDE.md` 与 `.cursor/rules/multi-agent-collab.mdc`（`alwaysApply: true`）。
  - 控制中心第 3 页升级为 **实时协作监控（Collab Monitor）**：支持 **3 秒自动刷新**，实时呈现 `STATUS.md` 更新时间与摘要、活动锁表、`_collab/*.md` 最近修改时间线与 `HANDOFF_LOG.md` 最新动态。
- **双派单策略模式（`balanced` / `quota-saver`）**：
  - `init_collab.ps1` 与控制中心新增 **派单策略** 选项：默认 **`balanced`（均衡模式 · 多对话同步优先）**，仅在大任务（>5 文件）或用户口令时派单；切换到 **`quota-saver`（强省额度模式）** 后，规则要求 ≥3 文件编码/重构优先派单给 DSH 或中转站执行器。

## [3.0.1] - 2026-12-08

### 图标与可视化启动器优化
- **自定义多分辨率 Fluent 图标（`assets/app.ico`）**：生成 16/32/48/64/128/256 px 多分辨率蓝紫渐变多节点协同图标，同时接入 WPF 控制中心窗口标题栏、Windows 任务栏与顶部 Header Logo。
- **带图标的极简开源启动器（`Setup.exe` + `assets/SetupLauncher.cs`）**：使用 Windows 原生 .NET 编译器构建 30 KB 极简 `Setup.exe`（双击无黑框闪现直接打开控制中心），同时保留根目录 `setup.cmd` 供命令行调用；`build_release.ps1` 与 `install_plugin.ps1` 严格确保 Agensi.io 标准技能包零 `.exe`、零构建脚本，保持 8-point 安全扫描纯净。

## [3.0.0] - 2026-12-07

### 统一部署入口、现代化 WPF 控制中心与国际化（EN / 中文）
- **唯一根入口（`setup.cmd` + `cli.ps1`）**：
  - 将根目录旧的 `install.cmd`、`gui.cmd` 统一收拢为单一 `setup.cmd`：双击直接启动原生 WPF 控制中心，带参数则通过 `cli.ps1` 路由至 `gui`、`endpoints`、`install`、`init`、`doctor`、`locks`、`dispatch`、`test`、`release`、`help`。
  - 保留 `config_gui.ps1` 与 `run_dsh.ps1` 作为向后兼容包装脚本。
- **现代化 Fluent WPF 控制中心（`control_center.ps1`）**：
  - 使用 Windows 原生 WPF + XAML（零外部依赖）重构旧版简陋 WinForms 界面，支持右上角实时热切换 **`EN / 中文`** 与 **`Light / Dark`** 浅色/深色主题，偏好持久化到 `%USERPROFILE%\.dsh\multi-agent-ui.json`（首次运行自动跟随系统 UI 语言）。
  - 集成 4 大工作台标签页：**部署与初始化（Deploy & Setup）**、**中转通道与模型（Endpoints & Models）**、**工作区锁状态（Workspace Locks）**、**环境诊断（Doctor）**。
- **多宿主全局安装器（`install_plugin.ps1`）**：
  - 扩展支持自动探测、安装、更新与卸载 **Antigravity**、**Claude Code**、**Codex CLI**、**Cursor** 四大宿主（支持 `-AllDetected`、`-Targets`、`-DetectOnly -AsJson`、`-Uninstall`、`-CustomRootDir`），升级时自动清理旧版 `install.cmd`/`gui.cmd` 与孤儿文件。
- **环境健康诊断（`doctor.ps1`）**：
  - 新增 `doctor.ps1`（支持 `-AsJson`），一键检查 PowerShell、WPF/DPAPI、Git、DSH CLI（含 Windows 注册表探测与 headless 鉴权/中转状态）及 Claude/Codex/Gemini CLI。
- **双语模板与文档体系**：
  - `templates/` 拆分为 `templates/en/` 与 `templates/zh-CN/` 双语模板及共享 `templates/REGISTRY.json`；`init_collab.ps1` 新增 `-Language auto|en|zh`。
  - 主文档升级为英文 `README.md` + 中文 `README.zh-CN.md` 双语互链；`SKILL.md` 升级为符合 Open Agent Skills 标准且包含透明脚本能力声明的 `v3.0.0` 版本。
- **双格式 POSIX ZIP 打包器（`build_release.ps1`）**：
  - 新增 `-Format all|plugin|agensi`，一次生成 100% POSIX `/` 路径规范的 GitHub Release 完整包 `dist/multi-agent-collab-v3.0.0.zip` 与 Agensi.io 标准技能包 `dist/agensi-multi-agent-collab-v3.0.0.zip`。

## [2.2.0] - 2026-12-05

### 并发安全与工程加固（响应实战评审全面修复）
- **真·原子互斥目录锁（`lock_manager.ps1`）**：
  - 引入按工作区路径 SHA-256 命名的 Windows `System.Threading.Mutex` 互斥锁 + 临时文件 `File.Replace` 原子写盘，根治多进程并发 `claim` 竞态；
  - `REGISTRY.json` 损坏时改为 **fail-closed（退出码 `4`）**，不再按空列表静默清空旧锁；
  - `status` 与 `check` 改为**严格只读不写盘**，兼容只读沙箱且不与 `claim` 互踩；
  - 路径归一化改用 `[System.IO.Path]::GetFullPath()`，封堵 `src/../lib` 路径穿越绕过并拒绝越出工作区的路径；
  - 引入 `ownerToken` + `ownerPid` 校验与 `renew` 心跳续租，禁止非持有者误释放他人锁（管理恢复需显式 `-Force`）。
- **消除框架自身并发串台**：
  - `adapters/dsh.ps1` 每次运行生成独立临时 `multi-agent-patch-<runId>.yml` 并在 `finally` 清理；
  - 所有适配器日志名升级为毫秒级 + 随机 `runId`，不再同秒覆盖；
  - 新增 `-SessionSlot` 槽位隔离并发会话文件并原子写盘。
- **可执行范围约束与真·输出预算**：
  - `dispatch.ps1` 自动将 `-LockPaths` 约束注入执行 Prompt，并在执行前后比对 `git status --porcelain`（发现锁外越界修改即报 `[SCOPE VIOLATION]` 并返回退出码 `5`）；
  - 所有适配器新增 `-MaxOutputChars`（默认 `3000`），stdout 强制截断、全文落盘至 `*.answer.txt`；
  - `gemini.ps1` 对 `read-only` 改为 **fail-closed 拒绝（退出码 `2`）** 并修复 stdin 传参；`dispatch.ps1` 对 `codex`/`gemini` 传入 `-ReuseSession`/`-SessionId` 显式报错而非静默忽略。
- **安全与维护加固**：
  - `config_gui.ps1` 与 `adapters/dsh.ps1` 改用 **Windows DPAPI (`CurrentUser`)** 加密存储 API Key（`apiKeyProtected`），兼容迁移旧明文配置；
  - 修复 `SKILL.md` frontmatter 中未加引号的 `: ` 非法 YAML；
  - `init_collab.ps1` 自动向目标工作区 `.gitignore` 追加 `_collab/logs/`、`_collab/sessions/`、`_collab/tmp/`、`_collab/REGISTRY.json`（可用 `-SkipGitIgnore` 关闭）；
  - `install_plugin.ps1` 升级时自动清理目标插件 `skills/` 中已删除的孤儿文件；
  - 新增自动化验证与 10 轮真实多进程并发抢锁压测套件 `tests/run_tests.ps1`。

## [2.1.0] - 2026-12-05

### 新增
- **纯多对话极简部署模式（`-Mode multi-session`）**：为仅使用 DSH（或任意单一 Agent）在同工作区开多对话的场景新增 `init_collab.ps1 -Mode multi-session` 与专属模板 `AGENTS_multi_session.md`，仅部署 `AGENTS.md`（内置 `lock_manager.ps1` 现成命令）、`_collab/lock_manager.ps1`、`_collab/REGISTRY.json`、`_collab/state/`、`_collab/STATUS.md` 与 `HANDOFF_LOG.md`，不生成多余的 `GEMINI.md` 或外部适配器。

### 文档
- 按「用处 → 安装 → 使用 → 问题排查」结构重构 `README.md`，补充纯 DSH 多对话极简部署命令。

## [2.0.0] - 2026-12-05

### 架构升级：重塑为 `multi-agent-collab`
- **品牌与插件升级**：插件名升级为 `multi-agent-collab`，从单一 DSH 调度升级为**同工作区多对话协同 + 多 Agent 可插拔协同框架**（安装时自动兼容迁移旧版 `~/.dsh/agy-dsh-collab-endpoints.json` 并尝试清理旧版 `agy-dsh-collab` 插件目录）。
- **单文件夹清爽封包**：根目录精简为 `plugin.json`、`install.cmd`、`gui.cmd`、`README.md`、`CHANGELOG.md`、`LICENSE` 与 `skills/`；新增 `build_release.ps1` 一键打包单个自包含压缩包 `dist/multi-agent-collab-v2.0.0.zip`。
- **GUI 自动拉取模型清单**：`config_gui.ps1` 将「模型 ID」升级为可编辑下拉框，新增 **「拉取模型」** 按钮（自动启用 TLS 1.2，兼容 OpenAI `/v1/models`、Anthropic `/v1/models` 含 `x-api-key` + `Bearer` 双回退、Gemini `/v1beta/models`）。
- **同工作区多对话防撞车**：新增 `lock_manager.ps1` 与 `_collab/REGISTRY.json`（会话租约 + 路径重叠冲突检测，退出码 `3`），以及 `_collab/state/<session>.md` 分片状态规范，彻底防止多对话并发覆盖 `STATUS.md`。
- **可插拔多 Agent 适配器**：新增统一调度入口 `dispatch.ps1`（支持 `-LockPaths` 自动加锁/解锁）与 `adapters/` 目录（内置 `dsh.ps1`、`claude.ps1`、`codex.ps1`、`gemini.ps1`），并保留向后兼容的 `run_dsh.ps1`。

## [1.2.0] - 2026-12-05

### 新增
- **中转站 API 支持与原生 Windows GUI**：新增 `config_gui.ps1` 与双击启动器，默认保持 `official` 官方通道，支持 4 种协议与离线 `dsh --dump-config` Schema 校验。
- **`run_dsh.ps1` 通道切换与安全注入**：新增 `-Endpoint`、`-EndpointConfig`、`-PatchFile`；API Key 仅保存在 `~/.dsh/` 并以子进程环境变量注入。

## [1.1.0] - 2026-12-04

### 新增
- **`run_dsh.ps1` Windows 注册表自动探测**：免 PATH 识别自定义盘符的 DeepSeek Harness 安装路径。
- **权限与目录扩展**：支持 `danger-full-access`、`-AddDir` 透传 `--add-dir`、自动诊断 `windows-acl (Win32 5)`。
- **`init_collab.ps1` `-FixWindowsAcl`**：按需授予工作区显式 `FullControl` 修复 `Win32 5`。
- **`CHANGELOG.md` 与安装器版本回显**。

## [1.0.0] - 2026-12-04

### 新增
- 首次发布无业务耦合的 Antigravity + DSH 协同插件与独立部署工具包。
