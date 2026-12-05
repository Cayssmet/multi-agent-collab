# Multi-Agent Collab

> 让 **Antigravity（统括）** 调度 **DeepSeek Harness (DSH) / Claude Code / Codex / Gemini CLI（执行器）** 协同开发的跨工作区插件包：省额度、防撞车、开箱即用。

---

## 一、用处（解决什么问题）

在同一个项目里使用多个 AI 对话或多个 Agent 时，最常见 4 个痛点：高配模型额度消耗快、多对话同时改文件互相覆盖、每次开新项目都要重复配置、想切中转站 API 却要手改复杂 YAML。本工具用一套轻量文件协议（`_collab/`）一次性解决：

| 核心能力 | 实际价值 |
| :--- | :--- |
| **统括 + 执行分流（省额度）** | Antigravity 只负责规划、拆任务单、审代码 diff 与验收；把大范围代码检索、长日志分析、反复编译调试外包给 DSH 等下级 Agent，并强制截断终端回显（默认 `3000` 字符，全文落盘）。 |
| **真·并发目录锁 + 越界审计** | `lock_manager.ps1` 采用 Windows 命名 `Mutex` + 原子替换写盘 + `ownerToken` + 路径规范化（防 `src/../lib` 绕过）+ 损坏 JSON fail-closed；`dispatch.ps1` 事后自动跑 `git status` 审计越界修改（越界返回退出码 `5`）。 |
| **多 Agent 可插拔协同** | 统一入口 `dispatch.ps1`，内置 `dsh`、`claude`、`codex`、`gemini` 四套适配器，支持 `-SessionSlot` 并发隔离，不支持的能力严格 fail-closed 报错而非静默忽略。 |
| **可视化中转站配置（默认官方）** | 双击 `gui.cmd` 打开 Windows 原生界面，默认走官方通道；API Key 采用 Windows **DPAPI** 加密保存，支持 OpenAI / Anthropic / Gemini 中转站**一键拉取模型清单下拉选择**与离线校验。 |

```text
Antigravity (统括 / Coordinator)
   │ 1. 读 _collab/STATUS.md、查 REGISTRY.json 锁表
   │ 2. 写限定范围的任务单 _collab/tasks/T-xxx.md
   ▼
dispatch.ps1 (自动加目录锁 → 调用适配器 → 自动解锁)
   ├── dsh.ps1     (DeepSeek Harness headless，支持官方 / 多协议中转站)
   ├── claude.ps1  (Claude Code CLI)
   ├── codex.ps1   (OpenAI Codex CLI)
   └── gemini.ps1  (Gemini CLI)
   ▼
仅输出精简回执 _collab/reports/T-xxx_report.md (≤40 行) → Antigravity 验收并更新 STATUS.md
```

<details>
<summary>点击展开：单文件夹包结构一览</summary>

```text
multi-agent-collab/
├── plugin.json                     # Antigravity 插件清单
├── install.cmd                     # 双击一键安装/升级全局插件
├── gui.cmd                         # 双击打开通道与模型配置 GUI
├── README.md
├── CHANGELOG.md
├── LICENSE
└── skills/multi-agent-collab/
    ├── SKILL.md                    # Antigravity 按需加载技能（不启用不耗额度）
    ├── scripts/
    │   ├── install_plugin.ps1      # 安装/升级/卸载（自动清理旧版插件目录）
    │   ├── build_release.ps1       # 打包单个便携 ZIP 到 dist/
    │   ├── config_gui.ps1          # Windows 原生 GUI（拉取模型 + 离线校验）
    │   ├── init_collab.ps1         # 目标工作区一键初始化
    │   ├── lock_manager.ps1        # 多对话会话注册与目录锁管理
    │   ├── dispatch.ps1            # 多 Agent 统一调度入口
    │   ├── run_dsh.ps1             # DSH 快捷兼容封装
    │   └── adapters/               # dsh.ps1 / claude.ps1 / codex.ps1 / gemini.ps1
    └── templates/                  # 通用协作模板
```

</details>

---

## 二、安装

### 前置条件
- **系统**：Windows 10 / 11（自带 PowerShell 5.1+ 与 .NET，无需安装额外运行环境）
- **统括端**：Antigravity
- **执行端（至少安装一个）**：DeepSeek Harness (DSH) / Claude Code / Codex CLI / Gemini CLI

### 方式 A：安装为 Antigravity 全局插件（推荐）
一次安装，**本机所有工作区自动可用**，无需往每个项目复制脚本，且技能按需加载不浪费普通项目的上下文额度：

1. 直接双击根目录的 **`install.cmd`**（或在 PowerShell 运行 `.\install.cmd`）。
2. 插件会自动安装到 `~/.gemini/config/plugins/multi-agent-collab` 并打印当前版本号。

> **卸载**：运行 `.\install.cmd -Uninstall`

### 方式 B：打包分发给队友 / 独立部署到单个项目
- **打单文件夹 ZIP 包**（方便发给队友或上传 GitHub Release）：
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\build_release.ps1
  ```
  产物位于 `dist/multi-agent-collab-v<版本>.zip`，解压即为一个干净的 `multi-agent-collab/` 文件夹。
- **不装全局插件，直接部署进单个项目**：
  ```powershell
  # 完整多 Agent 协同模式
  powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\init_collab.ps1 `
    -TargetDir "D:\your-project" `
    -IncludeGeminiRule

  # 纯 DSH / 单 Agent 同工作区多对话极简模式（不生成 GEMINI.md 与外部适配器）
  powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\init_collab.ps1 `
    -TargetDir "D:\your-dsh-project" `
    -Mode multi-session `
    -FixWindowsAcl
  ```

---

## 三、使用

### 1. 给项目初始化协作骨架
安装全局插件后，在任意项目打开 Antigravity 对话直接说：
> “给当前工作区初始化多 Agent 协作”

或手动执行：
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\init_collab.ps1 -TargetDir "D:\your-project"
```
目标工作区只会新增根目录入口 `AGENTS.md` 与单一 `_collab/` 目录（默认**不覆盖**已有文件，重装请加 `-Force`）。

> **如果 DSH 桌面端里已有旧对话上下文**：先在旧对话里发一句：  
> `请严格按 _collab/tasks/T-000_context_export.md 执行，更新 _collab/STATUS.md，写入 _collab/reports/T-000_report.md 并追加 _collab/HANDOFF_LOG.md。`  
> 即可把历史记忆一键交接给 Antigravity。

### 2. 日常派单给执行 Agent
通常直接让 Antigravity 拆单并自动调用即可；如需手动命令行调度：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\dispatch.ps1 `
  -Agent dsh `
  -Workspace "D:\your-project" `
  -TaskFile "_collab\tasks\T-001_example.md" `
  -LockPaths "src/module_a"
```

| 常用参数 | 说明 |
| :--- | :--- |
| `-Agent` | 执行器：`dsh`（默认）/ `claude` / `codex` / `gemini`（`gemini` 拒绝 `read-only`；`codex`/`gemini` 拒绝 `-ReuseSession`） |
| `-LockPaths` | 自动以独立 `ownerToken` 申请目录锁、注入 Prompt 范围提示、事后校验 `git status` 越界（越界返回 `5`），完工自动释放 |
| `-PermissionMode` | `workspace-write`（默认）/ `read-only`（纯盘点）/ `danger-full-access`（仅在确认后使用） |
| `-ReuseSession` / `-SessionSlot` | 按槽位续跑会话（`_collab/sessions/<agent>_<slot>_session.json`），避免并发互相覆盖 session ID |
| `-MaxOutputChars` | stdout 截断上限（默认 `3000` 字符，完整回答落盘到 `_collab/logs/*.answer.txt`） |
| `-AddDir` | （DSH）在 `workspace-write` 下按需放行额外目录（如外部工具链或共享 `.git`） |
| `-Endpoint` | （DSH）单次指定通道：`official` 或 GUI 里保存的中转站配置名（每次运行使用独立临时 patch 文件，并发不串台） |
| `-DryRun` | 仅打印解析结果与参数，不真正发起调用 |

### 3. 多对话并行防撞车
当同一工作区开了多个对话同时干活时，随时查看或手动管理目录锁：

```powershell
# 查看当前活跃会话与锁定目录
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\lock_manager.ps1 -Workspace "D:\your-project" -Action status

# 手动占锁 / 解锁
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\lock_manager.ps1 -Workspace "D:\your-project" -Action claim -SessionId "agy-1" -Agent antigravity -Role coordinator -Paths "src/ui" -Task "T-002"
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\lock_manager.ps1 -Workspace "D:\your-project" -Action release -SessionId "agy-1"
```

### 4. 用 GUI 配置中转站与拉取模型（默认官方）
直接双击 **`gui.cmd`**（仓库目录与已安装插件目录中均有）：

1. **保持默认官方**：顶部「默认执行通道」默认为 `official (官方默认)`，不改任何东西即可走官方链路。
2. **添加中转站**：填写「配置名称」→ 选「接口协议」（`openai-completions` / `anthropic-messages` / `openai-responses` / `google-generative-ai`）→ 填「Base URL」与「API Key」→ 点击 **「拉取模型」** 自动获取可用模型列表并下拉选择。
3. **验证并启用**：点 **「校验配置」** 可离线验证 DSH 配置 Schema（**不消耗 API 额度**）→ 点 **「保存配置」** → 如需设为全局默认，在顶部下拉框选该配置并点 **「设为当前默认」**。

> **密钥安全**：所有中转站配置仅保存在本机 `~/.dsh/multi-agent-endpoints.json`，API Key 经 **Windows DPAPI (`CurrentUser`)** 加密存储（`apiKeyProtected`），运行时只通过子进程环境变量 `AGY_DSH_RELAY_API_KEY` 注入，绝不写入项目仓库、patch YAML 或日志。

### 5. 运行自动化测试（含 10 轮多进程并发抢锁压测）
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\run_tests.ps1
```

---

## 适用范围与安全边界（请如实预期）

- **平台定位**：当前为 **Windows-first（PowerShell 5.1+）** 工具包，插件清单面向 Antigravity；在纯 DSH 环境下可使用 `init_collab.ps1 -Mode multi-session` 独立部署。
- **工程护栏 ≠ 安全沙箱**：命名 Mutex 锁 + Git 越界审计用于防止**正常协作的多 Agent/多对话误改冲突**；它**不能**替代 OS/容器级安全边界来抵御恶意 Prompt Injection。请勿在不受信任仓库中开启 `danger-full-access`。
- **推荐安装方式**：优先使用全局插件（`install.cmd`）而非 `-IncludeGeminiRule` 把 `.ps1` 拷贝进业务仓库，避免执行器改动仓库内脚本。
- **后续路线图**：Git worktree 分支隔离并行、跨平台 Shell/Node 版、DSH 原生 bundle 适配。

---

## 四、问题排查

### 1. DSH 执行命令报 `windows-acl workspace grant failed (Win32 5)`
- **原因**：DSH 的 `workspace-write` 沙箱需要向工作区写入低完整性标签（要求 `WRITE_OWNER` 权限），而 Windows 非系统盘新建文件夹默认只有继承的普通修改权限，导致 shell 工具被拒（纯读文件不受影响）。
- **解决（一次根治）**：给目标工作区补一条当前用户的显式 `FullControl` 权限：
  ```powershell
  powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\init_collab.ps1 `
    -TargetDir "D:\your-project" `
    -FixWindowsAcl
  ```
- **备选**：若需访问工作区外工具链（如 ESP-IDF），配合 `-AddDir` 放行工具链目录；或经确认临时加 `-PermissionMode danger-full-access`。

### 2. DSH 无头模式认证失败（`401` / 提示缺少凭据）
- **原因**：DSH `headless` 默认禁用桌面端托管凭据，只读环境变量或 `.env`。
- **解决（二选一）**：
  - **复用 DSH 桌面端登录态**：先执行一次 `dsh headless "ping"` 生成配置目录，再编辑 `~/.dsh/profiles/headless/cordis.patch.yml`，把 `[]` 替换为：
    ```yaml
    - id: credentials
      disabled: false
    - id: authorization
      disabled: false
    - id: deepseek-account
      disabled: false
    ```
  - **使用 API Key / 中转站**：在 `~/.dsh/.env` 写入 `DEEPSEEK_API_KEY=<你的密钥>`，或直接双击 `gui.cmd` 配置中转站。

### 3. 提示找不到 `dsh` 命令
- `adapters/dsh.ps1` 会按 `-Executable` → `$env:DSH_CMD` → `PATH` → **Windows 卸载注册表** → 默认安装目录自动查找，一般无需手动配置。
- 若你是绿色免安装版（未写注册表且不在 PATH），在 DeepSeek Harness 菜单点击 **「管理 dsh 命令…」** 加入 PATH，或设置环境变量 `$env:DSH_CMD = "你的\dsh.cmd\完整路径"`。

### 4. GUI 点击「拉取模型」失败或超时
- 检查 Base URL 是否以 `http://` 或 `https://` 开头、网络/代理是否可达、API Key 是否有效（留空时会尝试读取环境变量 `AGY_DSH_RELAY_API_KEY`）。
- 少数中转站关闭了 `/models` 查询接口，此时直接在「模型 ID」输入框**手动键入模型名**并保存即可，不影响正常调用。

### 5. 派单时报错 `[LOCK CONFLICT]`（退出码 `3`）
- 说明另一个活跃会话正锁定了重叠目录（防撞车保护生效）。先用 `lock_manager.ps1 -Action status` 确认归属；若该会话已异常退出，等待租约过期或用 `-Action release -SessionId <id>` 手动释放即可。

### 6. 从旧版 `agy-dsh-collab` 升级后插件列表出现重复项
- `install.cmd` 安装 `multi-agent-collab` 时会自动清理旧目录 `~/.gemini/config/plugins/agy-dsh-collab`；若清理时因 Antigravity 正在监听该目录导致未删干净，在 Antigravity 的 Customizations 页面卸载或关闭旧的 `agy-dsh-collab` 即可。

---

## 版本与许可

- 完整版本变更记录见 [CHANGELOG.md](CHANGELOG.md)
- 本项目基于 [MIT License](LICENSE) 开源
