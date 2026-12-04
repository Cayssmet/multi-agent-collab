# 更新日志（Changelog）

本项目遵循[语义化版本（SemVer）](https://semver.org/lang/zh-CN/)，唯一版本号来源为 [`plugin.json`](plugin.json)。

## [1.2.0] - 2026-12-05

### 新增
- **中转站 API 支持与原生 Windows GUI**：新增 `skills/agy-dsh-collab/scripts/config_gui.ps1` 与根目录双击启动器 `launch_gui.cmd`，默认保持 `official` 官方通道，可随时添加/切换/离线校验自定义中转站。
- **全协议兼容**：基于 DSH `llm-pi-ai` 配置 Schema，支持 `openai-completions`、`anthropic-messages`、`openai-responses`、`google-generative-ai` 四种接口协议。
- **`run_dsh.ps1` 通道切换与安全注入**：新增 `-Endpoint`、`-EndpointConfig`、`-PatchFile` 参数；API Key 仅保存在本机 `~/.dsh/agy-dsh-collab-endpoints.json`，运行时仅注入子进程环境变量 `AGY_DSH_RELAY_API_KEY`，不写入 YAML 或日志。
- **`install_plugin.ps1`**：同步拷贝 `launch_gui.cmd` 到全局插件目录并输出 GUI 启动路径。

## [1.1.0] - 2026-12-04

### 新增
- **`run_dsh.ps1` Windows 注册表自动探测**：在 `PATH` 之后自动查询卸载注册表（`HKCU` / `HKLM`），支持非默认盘符/自定义安装目录且未加入 `PATH` 的场景零参数自动定位 `dsh.cmd`。
- **`run_dsh.ps1` 权限与目录扩展**：`-PermissionMode` 扩展支持 `danger-full-access`；新增 `-AddDir` 参数透传 `--add-dir`，便于在 `workspace-write` 下按需放行外部工具链目录或共享 `.git`。
- **`run_dsh.ps1` ACL 报错自诊断**：自动识别 `windows-acl workspace grant failed (Win32 5)` 并输出修复指引。
- **`init_collab.ps1` ACL 修复开关**：新增可选参数 `-FixWindowsAcl`，显式传入时为当前 Windows 用户对目标工作区补上显式 `FullControl` 权限（默认不改动目录权限）。
- **`CHANGELOG.md` 与版本回显**：新增本变更日志，并在 `install_plugin.ps1` 安装时打印当前版本与先前已装版本。

### 文档
- 更新 `SKILL.md` 与 `README.md`，补全最小权限选择策略与 Windows ACL (`Win32 5`) 排查指南。

## [1.0.0] - 2026-12-04

### 新增
- 首次发布无业务耦合的 Antigravity 全局插件与独立部署工具包：
  - `plugin.json`、`install_plugin.ps1`、`skills/agy-dsh-collab/SKILL.md`
  - `init_collab.ps1`（跨工作区初始化 `_collab/` 与 `AGENTS.md`，默认防覆盖）
  - `run_dsh.ps1`（UTF-8 无 BOM 管道、NDJSON 日志解析、`-ReuseSession` 会话复用、`-DryRun`）
  - 7 份通用占位符模板（`AGENTS.md`、`GEMINI.md`、`STATUS.md`、`HANDOFF_LOG.md`、`TEMPLATE.md`、`T-000_context_export.md`、`reports_README.md`）
