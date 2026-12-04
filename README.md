# Multi-Agent Collab (`multi-agent-collab`)

一套**单文件夹封包、零业务耦合、跨工作区即插即用**的**多对话 & 多 Agent 协同框架**：
- **同工作区多对话防撞车**：通过 `_collab/REGISTRY.json` 会话租约与目录锁 + `_collab/state/<session>.md` 分片状态，避免多个对话/Agent 并发改同一批文件或互相覆盖 `STATUS.md`。
- **多 Agent 统一调度（可插拔适配器）**：以 Antigravity 为统括（Coordinator），通过统一入口 `dispatch.ps1` 调度 **DeepSeek Harness (DSH)**、**Claude Code**、**Codex CLI**、**Gemini CLI** 等执行器，大幅节省统括方额度。
- **原生图形界面配置中转站（默认官方）**：双击 `gui.cmd` 即可管理多协议中转站（OpenAI / Anthropic / Gemini），支持**一键拉取中转站模型清单下拉选择**与离线校验。

---

## 单文件夹清爽封包结构

根目录只保留用户入口与标准元数据，所有脚本、适配器、模板全部收拢在 `skills/multi-agent-collab/` 内：

```text
multi-agent-collab/
├── plugin.json                              # Antigravity 全局插件清单 (v2.0.0)
├── install.cmd                              # 双击一键安装/升级到本机全局插件
├── gui.cmd                                  # 双击打开通道与模型配置 GUI
├── README.md
├── CHANGELOG.md
├── LICENSE
└── skills/multi-agent-collab/
    ├── SKILL.md                             # Antigravity 按需加载的统括技能
    ├── scripts/
    │   ├── install_plugin.ps1               # 安装/升级/卸载插件（自动清理旧版目录）
    │   ├── build_release.ps1                # 一键打包单个便携发布包 dist/*.zip
    │   ├── config_gui.ps1                   # Windows 原生 GUI（拉取模型 + 切换通道）
    │   ├── init_collab.ps1                  # 任意工作区初始化 _collab/ 与 AGENTS.md
    │   ├── lock_manager.ps1                 # 多对话目录锁与会话注册管理
    │   ├── dispatch.ps1                     # 多 Agent 统一调度入口（自动加锁/解锁）
    │   ├── run_dsh.ps1                      # DSH 快捷兼容封装
    │   └── adapters/                        # 可插拔 Agent 适配器
    │       ├── dsh.ps1                      # DeepSeek Harness (注册表自动探测 + 中转站)
    │       ├── claude.ps1                   # Claude Code CLI
    │       ├── codex.ps1                    # OpenAI Codex CLI
    │       └── gemini.ps1                   # Gemini CLI
    └── templates/                           # 通用协作模板
```

---

## 快速开始

### 1. 一键安装为 Antigravity 全局插件（推荐）
直接**双击 `install.cmd`**，或在 PowerShell 运行：
```powershell
.\install.cmd
```
卸载：`.\install.cmd -Uninstall`

安装后，你电脑上的**任意新工作区**都能直接调用本插件，业务项目里只需一个根目录入口 `AGENTS.md` + 单一 `_collab/` 文件夹，无需反复复制脚本。

### 2. 一键打包完整单文件夹 ZIP（发给队友 / 挂 GitHub Release）
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\build_release.ps1
```
将在 `dist/` 下生成自包含的 `multi-agent-collab-v2.0.0.zip`（解压即为一个干净的 `multi-agent-collab/` 文件夹，双击里面的 `install.cmd` 即可部署）。

### 3. 打开 GUI 配置中转站与拉取模型（默认保持官方）
直接**双击 `gui.cmd`**（仓库根目录或已安装插件目录中均有）：
1. 默认激活通道为 **`official (官方默认)`**，与 DSH 桌面端原有行为完全一致。
2. 如需添加中转站：填写 `配置名称` → 选择协议（`openai-completions` / `anthropic-messages` / `openai-responses` / `google-generative-ai`）→ 填 `Base URL` 与 `API Key` → 点击 **「拉取模型」** 自动获取中转站可用模型列表并下拉选择 → 点 **「校验配置」**（离线校验 Schema，不花额度）→ **「保存配置」**，需要时在顶部切换 **「设为当前默认」**。
3. **安全边界**：所有配置和 API Key 只保存在本机 `~/.dsh/multi-agent-endpoints.json`（自动兼容旧版 `agy-dsh-collab-endpoints.json`），运行时仅通过子进程环境变量 `AGY_DSH_RELAY_API_KEY` 注入，绝不写入项目仓库、patch YAML 或日志。

---

## 日常多对话 & 多 Agent 协同用法

1. **初始化目标工作区**：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\init_collab.ps1 -TargetDir "D:\your-project"
   ```
   - 如团队成员不装全局插件，可加 `-IncludeGeminiRule` 将 `dispatch.ps1`、`lock_manager.ps1` 与 `adapters/` 一起部署进目标工作区。
2. **多对话目录锁（防撞车）**：
   ```powershell
   # 查看当前活跃会话与锁定目录
   powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\lock_manager.ps1 -Workspace "D:\your-project" -Action status
   ```
3. **统一调度不同 Agent（支持自动加锁/解锁）**：
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\skills\multi-agent-collab\scripts\dispatch.ps1 `
     -Agent dsh `
     -Workspace "D:\your-project" `
     -TaskFile "_collab\tasks\T-001_example.md" `
     -LockPaths "src/module_a"
   ```
   - `-Agent` 可切换 `dsh` / `claude` / `codex` / `gemini`；
   - `-LockPaths` 会在执行前检查 `_collab/REGISTRY.json`，若与另一活跃对话重叠则立即以退出码 `3` 拒绝冲突，执行完毕自动释放；
   - `-Endpoint <official|配置名>` 可单次覆盖默认通道；`-ReuseSession` 续跑会话；`-PermissionMode read-only` 纯只读巡检；`-AddDir`（DSH）放行额外工具链目录。

---

## 常见问题排查

- **DSH `windows-acl workspace grant failed (Win32 5)`**：Windows 盘符继承权限缺少 `WRITE_OWNER` 导致沙箱拒绝执行 shell。运行一次 `init_collab.ps1 -TargetDir "D:\your-project" -FixWindowsAcl` 补显式 `FullControl` 即可根治；或经确认临时用 `-PermissionMode danger-full-access`。
- **DSH 官方无头认证**：在 `~/.dsh/profiles/headless/cordis.patch.yml` 将 `[]` 替换为 `credentials` / `authorization` / `deepseek-account` 三项 `disabled: false` 复用桌面登录态，或在 `~/.dsh/.env` 设置 `DEEPSEEK_API_KEY`。
- **DSH 路径自动发现**：无需加 PATH，按 `-Executable` → `$env:DSH_CMD` → `PATH` → **Windows 卸载注册表** → 默认目录自动探测。
