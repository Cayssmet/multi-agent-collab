# Multi-Agent Collab（`v3.1.1`）

[English](README.md) | **简体中文**

> **Linux / macOS / Remote-SSH 版本**：当前 `main` 分支为 **Windows PowerShell + Fluent WPF 控制中心**版本（`multi-agent-collab`）。如果你在 **Linux、macOS 或 Antigravity Remote-SSH** 环境下，需要纯 POSIX + 零依赖 Python 的 DeepSeek MCP 执行器（不含 `.ps1`/`.cmd`/`.exe`），请切换至 [`linux-ssh-mcp` 分支](https://github.com/Cayssmet/multi-agent-collab/tree/linux-ssh-mcp)。

专为 Windows 工作区打造的**同目录多对话防撞车 + 多 Agent 协同框架**，支持 **Antigravity**、**DeepSeek Harness (DSH)**、**Claude Code**、**Codex CLI**、**Cursor** 与 **Gemini CLI**。提供统一入口 `setup.cmd` 与现代化原生 **Fluent WPF 控制中心**（中英双语 + 浅色/深色主题）。

---

## 1. 用处（解决什么问题）

在同一个代码仓库中同时开多个 AI 对话，或采用「高推理统括 Agent + 低成本/高速执行 Agent」分工时，最常遇到 4 个痛点：

1. **多对话并发覆盖文件**：两个会话同时改动同一文件或抢写 `STATUS.md`。
   - **解法**：基于 Windows 命名 `Mutex` + `File.Replace` 原子写盘的目录租约锁（`_collab/REGISTRY.json`）、路径穿越拦截、`ownerToken` 鉴权，以及 `_collab/state/<session>.md` 分片状态规范。
2. **执行 Agent 越界乱改**：明明只让改 `src/a`，结果顺手改了 `src/b`。
   - **解法**：`dispatch.ps1` 自动将锁定的目录范围注入执行 Prompt，并在执行结束后比对 `git status --porcelain`，发现锁外越界修改立即报 `[SCOPE VIOLATION]` 并返回退出码 `5`。
3. **统括上下文被长日志撑爆**：下级 Agent 动辄输出几万字，直接拖垮主对话 Token。
   - **解法**：默认 `-MaxOutputChars 3000` 强制截断 stdout 回显，完整日志与答复自动归档至 `_collab/logs/`，并要求执行报告不超过 40 行。
4. **部署与配置分散混乱**：安装、初始化、中转站 GUI、锁查看、环境诊断散落各处。
   - **解法**：全仓收拢为**唯一根入口 `setup.cmd`**——双击直开 **WPF 控制中心**，带参数即走完整 CLI 路由。

---

## 2. 安装与部署

### 方式一：双击 `setup.cmd` 打开控制中心（推荐）

1. 下载并解压 `multi-agent-collab-v3.1.1.zip`（或克隆本仓库）。
2. **双击根目录 `Setup.exe`**（带蓝紫自定义图标、无黑框闪现、Per-Monitor V2 真高清无边框圆角窗）或 **`setup.cmd`** 启动 Fluent WPF 控制中心。
3. 在 **部署与安装** 标签页中：
   - 点击 **刷新** 自动识别 **Antigravity / Claude Code / Codex CLI / Cursor**，点击 **安装 / 升级所选**（Antigravity 会同时安装常驻自动感知规则 `rules/AGENTS.md`，新对话进入带 `_collab/` 的工作区将自动同步并输出 1 行回执，无需手动提醒）；
   - 在 **初始化业务项目工作区** 卡片中选择项目目录，按需切换 **派单策略**（`均衡模式` 多对话同步优先 vs `强省额度模式` ≥3 文件优先派单 DSH/中转），可选勾选 **同步生成 CLAUDE.md 与 Cursor 规则**，一键初始化。

> 窗口右上角支持实时热切换 **`EN / 中文`** 与 **`浅色 / 深色`** 主题，偏好持久化保存至 `%USERPROFILE%\.dsh\multi-agent-ui.json`（首次运行自动跟随 Windows 系统语言）。

### 方式二：统一命令行（`setup.cmd <子命令>`）

```powershell
# 一键安装/更新到本机所有已探测宿主（Antigravity / Claude / Codex / Cursor）
.\setup.cmd install -AllDetected

# 或指定宿主安装
.\setup.cmd install -Targets antigravity,claude,codex,cursor

# 运行环境健康诊断
.\setup.cmd doctor

# 初始化完整多 Agent 协同工作区（自动或指定中文模板）
.\setup.cmd init -TargetDir "C:\work\my-project" -Mode full -Language zh

# 初始化纯单 Agent 多对话极简工作区（如仅使用 DSH 开多个窗口防撞车）
.\setup.cmd init -TargetDir "C:\work\my-project" -Mode multi-session -Language zh
```

### 方式三：Open Agent Skills 标准技能包（`agensi-multi-agent-collab-v3.1.1.zip`）

如需上架 Agensi.io 等 Open Agent Skills 平台，或直接解压到 `.claude/skills/`、`.codex/skills/`、`.cursor/skills/`，可使用构建产物中的纯脚本无 `.exe` 版 `agensi-multi-agent-collab-v3.1.1.zip`（100% POSIX `/` 路径格式，仅含 `multi-agent-collab/SKILL.md`、`LICENSE`、`assets/app.ico`、`scripts/`、`templates/`）。

---

## 3. 使用说明

### 控制中心 4 大功能页（`setup.cmd`）

| 标签页 | 功能说明 |
| :--- | :--- |
| **部署与初始化** | 多宿主（Antigravity / Claude Code / Codex / Cursor）探测、安装、更新、卸载；任意工作区目录选择器，一键初始化 `_collab/`（可选 `full`/`multi-session`、模板语言 `auto`/`en`/`zh`、是否写入 `.gitignore`、独立脚本、Windows ACL 修复）。 |
| **中转通道与模型** | 默认保留官方 `official` 通道，支持新增/管理 4 种协议中转配置（`openai-completions` / `anthropic-messages` / `openai-responses` / `google-generative-ai`）；API Key 通过 **Windows DPAPI (`CurrentUser`)** 本地加密存储；支持 TLS 1.2 **一键拉取模型** 与离线 `dsh --dump-config` Schema 校验。 |
| **实时协作监控** | 支持 **3 秒自动刷新** 的严格只读协作看板：顶部实时展示 `STATUS.md` 最后更新时间与摘要，中间展示活动目录锁（会话、Agent、PID 存活状态、锁定路径、过期时间），底部展示 `_collab/*.md` 最新变动与 `HANDOFF_LOG.md` 交接流，并支持一键 **强制释放** 与 **运行自动化压测**。 |
| **环境诊断（Doctor）** | 一键检查 PowerShell、WPF/DPAPI、Git、DSH CLI（支持 Windows 注册表免 PATH 自动探测）、DSH headless 鉴权/通道状态，以及 Claude / Codex / Gemini CLI 可用性。 |

### 常用命令行工作流

```powershell
# 1. 只读查看工作区当前锁状态（不写盘）
.\setup.cmd locks -Workspace "C:\work\my-project" -Action status

# 2. 手动申请 / 续租 / 释放目录锁
.\setup.cmd locks -Workspace "C:\work\my-project" -Action claim -SessionId "coord-1" -Agent antigravity -Paths "src/core" -Task "T-001"
.\setup.cmd locks -Workspace "C:\work\my-project" -Action renew -SessionId "coord-1" -OwnerToken "<token>" -TtlMinutes 90
.\setup.cmd locks -Workspace "C:\work\my-project" -Action release -SessionId "coord-1" -OwnerToken "<token>"

# 3. 派发带范围锁、Git 越界审计与输出截断的任务单
.\setup.cmd dispatch -Agent dsh -Workspace "C:\work\my-project" -TaskFile "_collab\tasks\T-001_fix.md" -LockPaths "src/core" -MaxOutputChars 3000

# 4. 运行全量自动化验证（含 10 轮真实多进程抢锁压测 + WPF 冒烟测试）
.\setup.cmd test -ConcurrencyRounds 10

# 5. 一键打包 GitHub Release + Agensi 双格式 POSIX ZIP 到 dist/
.\setup.cmd release -Format all
```

### 纯单 Agent 多对话极简模式（`-Mode multi-session`）

如果你只使用单一 Agent（例如只开 2–3 个 DSH 或 Claude Code 窗口同时改同一个项目），在初始化时选择 `multi-session` 即可。该模式只生成 `AGENTS.md`（内置开箱即用的抢锁/放锁命令）、`_collab/lock_manager.ps1`、`_collab/REGISTRY.json`、`_collab/state/`、`_collab/STATUS.md` 与 `_collab/HANDOFF_LOG.md`，不引入多余的外部适配器或规则文件。

---

## 4. 问题排查与安全边界

- **DSH 未加入 `PATH`**：`doctor.ps1` 与 `adapters/dsh.ps1` 会自动依次探测 `DSH_CMD`、`PATH`、Windows 卸载注册表（`DeepSeek Harness`）与常见安装目录。
- **DSH 报 `windows-acl workspace grant failed (Win32 5)`**：运行 `setup.cmd init -TargetDir "<工作区>" -FixWindowsAcl`（或在控制中心勾选「修复 Windows ACL」）为工作区授予显式 `FullControl`，或在用户确认下使用 `-PermissionMode danger-full-access`。
- **DSH 官方 headless 鉴权失败**：在环境变量或 `%USERPROFILE%\.dsh\.env` 中配置 `DEEPSEEK_API_KEY`，或在 `%USERPROFILE%\.dsh\profiles\headless\cordis.patch.yml` 启用 GUI 凭据复用，或直接在控制中心「中转通道与模型」切换中转配置。
- **退出码速查**：
  - `0`：成功
  - `2`：参数非法或 fail-closed 拒绝的不安全选项（如 `gemini` + `read-only`、`codex`/`gemini` + `-ReuseSession`、越出工作区的路径）
  - `3`：目录锁冲突或 `ownerToken` 不匹配
  - `4`：`_collab/REGISTRY.json` 损坏（fail-closed，原文件不被覆盖）
  - `5`：执行后 Git 范围审计发现越界修改（`[SCOPE VIOLATION]`）
- **安全与隐私边界**：
  - 所有中转 API Key 仅通过 Windows DPAPI (`CurrentUser`) 加密保存在本机 `%USERPROFILE%\.dsh\multi-agent-endpoints.json`，仅在调用执行子进程时按环境变量注入，不写入项目仓库。
  - `init_collab.ps1` 会自动将 `_collab/logs/`、`_collab/sessions/`、`_collab/tmp/`、`_collab/REGISTRY.json` 写入目标工作区 `.gitignore`。
  - 发布的双格式 ZIP 均采用 POSIX 正斜杠（`/`）归档路径，兼容跨平台与 Agensi.io 审核解压。
