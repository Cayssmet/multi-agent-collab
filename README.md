# Antigravity + DeepSeek Harness (DSH) Multi-Agent Collab

一套**零业务耦合、跨工作区即插即用**的双 Agent 协同工具包：
- **Antigravity（统括 / Coordinator）**：负责架构决策、任务拆解、限定修改边界、代码审查与最终验收。
- **DeepSeek Harness / DSH（执行 / Executor）**：负责通过 `dsh headless` 承担大范围代码检索、日志分析、反复编译调试等高 token 消耗任务，并输出精简回执。

通过共享工作区下的 `_collab/` 文件作为单一事实来源，大幅节省 Antigravity 额度，同时避免两个 Agent 互相覆盖改动。

---

## 目录结构

```text
agy&dsh-collab/
├── plugin.json                              # Antigravity 全局插件清单
├── install_plugin.ps1                       # 一键安装/卸载到 ~/.gemini/config/plugins/
├── LICENSE
├── README.md
└── skills/agy-dsh-collab/
    ├── SKILL.md                             # Antigravity 按需加载的统括技能
    ├── scripts/
    │   ├── init_collab.ps1                  # 任意工作区一键初始化脚本
    │   └── run_dsh.ps1                      # 通用 DSH headless 调度器（UTF-8 / NDJSON / 会话复用）
    └── templates/                           # 无耦合模板（AGENTS.md / STATUS.md / TASK / REPORT 等）
```

---

## 快速开始

### 前置条件：准备 DSH CLI 与认证

1. **确保能找到 `dsh` 命令**（满足任一即可）：
   - 在 DeepSeek Harness 桌面端菜单点击 **「管理 dsh 命令…」** 将 `dsh` 加入 `PATH`；
   - 或设置环境变量 `$env:DSH_CMD = "你的\dsh.cmd\完整路径"`；
   - 或调用 `run_dsh.ps1` 时显式传 `-DshCmd`（常见默认安装目录也会自动探测）。

2. **配置 `dsh headless` 认证**（二选一）：
   - **方式 A（推荐，复用桌面端登录态）**：先运行一次 `dsh headless "ping"` 生成配置目录，再编辑 `~/.dsh/profiles/headless/cordis.patch.yml`，将 `[]` 替换为：
     ```yaml
     - id: credentials
       disabled: false
     - id: authorization
       disabled: false
     - id: deepseek-account
       disabled: false
     ```
   - **方式 B（API Key）**：在系统环境变量或 `~/.dsh/.env` 中写入 `DEEPSEEK_API_KEY=<your-deepseek-api-key>`。

---

### 方式一：安装为 Antigravity 全局插件（推荐，全工作区通用）

安装后，**你电脑上的所有工作区**都能直接按需调用，无需往每个项目里反复拷贝脚本，也不会在不需要 DSH 的项目里白耗上下文额度：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install_plugin.ps1
```

卸载：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\install_plugin.ps1 -Uninstall
```

安装完成后，在任意项目里打开 Antigravity 对话直接说：
> “给当前工作区初始化 DSH 协同，并派发任务单让 DSH 梳理项目现状。”

---

### 方式二：独立部署到单个工作区（不依赖全局插件）

适合分享给不使用插件、或需要把调度脚本直接随项目提交的团队：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\agy-dsh-collab\scripts\init_collab.ps1 `
  -TargetDir "D:\your-project" `
  -IncludeGeminiRule
```

这会在目标工作区生成：
- `AGENTS.md`（双方共享协作协议）
- `GEMINI.md`（Antigravity 统括规则）
- `_collab/STATUS.md`、`HANDOFF_LOG.md`、`tasks/`、`reports/`、`run_dsh.ps1`

> 脚本默认**不覆盖**已存在的文件（防止冲掉已有进度）；如确需重置，可加 `-Force`。

---

## 日常协作流程

1. **首次交接历史记忆（`T-000`，可选）**：若你的 DSH 桌面端里已有该项目的历史对话，先在 DSH GUI 中粘贴：
   > 请严格按 `_collab/tasks/T-000_context_export.md` 执行，更新 `_collab/STATUS.md`，写入 `_collab/reports/T-000_report.md` 并在 `_collab/HANDOFF_LOG.md` 末尾追加记录。
2. **派发工单（`T-001` 起）**：Antigravity 根据 `_collab/tasks/TEMPLATE.md` 写好限定修改范围的任务单，调用：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\agy-dsh-collab\scripts\run_dsh.ps1 `
     -Workspace "D:\your-project" `
     -TaskFile "_collab\tasks\T-001_example.md"
   ```
   - `-ReuseSession`：复用上次 `headless` 会话（记录于 `_collab/dsh_session.json`）。
   - `-PermissionMode read-only`：纯只读分析/巡检模式。
   - `-DryRun`：仅检查参数与路径解析，不真正发起调用。
3. **极简验收**：Antigravity 只读 `_collab/reports/T-xxx_report.md`（≤ 40 行）与代码 diff 进行验收，不读冗长的 `_collab/logs/*.ndjson`（仅报错时查看），最后更新 `_collab/STATUS.md`。

---

## 上传到 GitHub 的建议

GitHub 仓库 URL 不支持 `&` 字符，建库时建议仓库名使用 **`agy-dsh-collab`**（本地文件夹仍可保留 `D:\agy&dsh-collab`）：

```powershell
cd 'D:\agy&dsh-collab'
git remote add origin https://github.com/<你的用户名>/agy-dsh-collab.git
git push -u origin main
```
