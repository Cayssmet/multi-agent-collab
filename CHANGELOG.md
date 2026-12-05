# 更新日志（Changelog）

本项目遵循[语义化版本（SemVer）](https://semver.org/lang/zh-CN/)，唯一版本号来源为 [`plugin.json`](plugin.json)。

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
