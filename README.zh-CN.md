# DeepSeek Flash Executor（`v1.1.0`）— Linux/SSH + MCP 版

[English](README.md) | **简体中文**

> **分支说明**：本 `linux-ssh-mcp` 分支是 `multi-agent-collab` 的纯净 **Linux/SSH + MCP 专用版**，仅包含 POSIX Shell 与 Python，**不含任何 `.ps1`、`.cmd` 或 `.exe` 文件**。Windows PowerShell / WPF 控制中心版本请查看 [`main` 分支](https://github.com/Cayssmet/multi-agent-collab/tree/main)。

零外部依赖、仅需 Python 3.9+ 标准库的本地 **MCP（Model Context Protocol）** 执行器，面向 **Linux（含 Remote-SSH）**、macOS 及任意 POSIX Shell 上的 Antigravity。实现 **「Gemini 担任主架构师与编排者 + DeepSeek V4.1 Flash（`deepseek-flash`）负责动手执行」**：Gemini 负责规划、限定范围与验收，DeepSeek Flash 通过 stdio JSON-RPC 2.0 的 MCP 接口完成代码编写、文件修改、测试运行与结果汇报。

---

## 1. v1.1.0 升级特性

1. **真并行执行**：工具调用通过 `ThreadPoolExecutor` 派发，配合线程安全的 `stdout` 锁；Gemini 同一回合并行发起多个 `deepseek_execute_task` / `deepseek_quick_ask` 时真正并发执行，不再串行排队阻塞。
2. **全局常驻规则**：`rules/AGENTS.md` 内置 YAML frontmatter（`trigger: always_on`），启用插件后编排/执行分工协议在每次对话中自动生效。
3. **写路径沙箱 + Git 变动追踪与越界审计**：
   - `write_file` / `edit_file` 严格限制在 `workdir` 内，并受可选的 `allowed_paths` 约束；
   - 读、写、列目录与搜索均屏蔽敏感路径（`~/.gemini/config/deepseek_secret.json`、`~/.ssh`、`~/.gnupg`、`~/.aws`、`~/.kube`、OAuth/token 文件、`/etc/shadow`）；
   - `run_shell` 会从子进程环境剥离 `DEEPSEEK_API_KEY`，POSIX 下使用 `bash -lc`（Windows 下使用 PowerShell）；
   - 任务前后自动快照 Git 状态，报告中完整列出 **Git 实际变动文件（含 shell 改动）**；设置了 `allowed_paths` 且出现范围外改动时会标记 `[SCOPE VIOLATION]`。
4. **推理模型兼容**：多轮 tool-call 历史完整保留 `reasoning_content`，切换推理模型不报错。
5. **原会话返工续传（`resume_task_id`）**：内存 LRU 缓存最近 24 个任务会话；每次报告返回 `Task ID`，返工时传入 `resume_task_id` 即可带完整上下文继续（还支持临时升级 `model`，例如 `deepseek-v4-pro`）。

---

## 2. 安装（Linux / macOS / Remote-SSH）

```bash
git clone -b linux-ssh-mcp https://github.com/Cayssmet/multi-agent-collab.git
cd multi-agent-collab
chmod +x install.sh
./install.sh --test
```

也可以从发布压缩包安装（`tar -xzf deepseek-executor-v1.1.0.tar.gz && cd deepseek-executor && chmod +x install.sh && ./install.sh --test`）。

`install.sh` 会：

- 校验 `python3` 版本不低于 3.9；
- 将插件安装到 `~/.gemini/config/plugins/deepseek-executor/`（包含 `plugin.json`、`README.md`、`rules/AGENTS.md`、`scripts/deepseek_mcp_server.py` 与 `tests/test_mcp_server.py`）；
- 使用解析到的 `python3` 生成便携式 `mcp_config.json`，指向已安装的 `scripts/deepseek_mcp_server.py`；
- 若 `~/.gemini/config/deepseek_secret.json` 不存在则按模板创建（权限 `0600`），已有密钥文件绝不覆盖；
- 带 `--test` 时运行完整的离线自测套件（`7/7` 通过）。

`./install.sh --help` 可查看用法；未知参数以退出码 `2` 结束。

### 手动 MCP 配置

仓库根目录提供便携模板，使用 `python3` 与相对脚本路径：

```json
{
  "mcpServers": {
    "worker": {
      "command": "python3",
      "args": [
        "scripts/deepseek_mcp_server.py"
      ]
    }
  }
}
```

---

## 3. 配置

### 密钥文件（`chmod 600`）

首次安装会自动创建权限为 `0600` 的 `~/.gemini/config/deepseek_secret.json`：

```json
{
  "api_key": "sk-...",
  "base_url": "https://api.deepseek.com",
  "model": "deepseek-flash"
}
```

如手动创建，请自行收紧权限：

```bash
mkdir -p ~/.gemini/config
chmod 600 ~/.gemini/config/deepseek_secret.json
```

### 环境变量

环境变量优先于密钥文件（为空或未设置时回退读取文件）：

| 变量 | 默认值 | 用途 |
| :--- | :--- | :--- |
| `DEEPSEEK_API_KEY` | —（必填） | DeepSeek API Key |
| `DEEPSEEK_BASE_URL` | `https://api.deepseek.com` | 兼容 OpenAI 的 API 基础地址 |
| `DEEPSEEK_MODEL` | `deepseek-flash` | 默认模型 ID |
| `DEEPSEEK_MAX_CONCURRENCY` | `8`（限制在 `1`–`32`） | 并行 MCP 工具调用工作线程数 |

示例：

```bash
export DEEPSEEK_API_KEY="sk-..."
export DEEPSEEK_MODEL="deepseek-flash"
```

---

## 4. 暴露的 MCP 工具与参数

### `deepseek_execute_task`

具备文件系统与 Shell 工具能力的自主多步编程执行器。

| 参数 | 类型 | 必填 | 说明 |
| :--- | :--- | :--- | :--- |
| `task` | string | 是 | 具体实现/返工指令、目标文件与验收要求 |
| `workdir` | string | 是 | 工作区绝对路径，必须存在且为目录 |
| `allowed_paths` | string[] | 否 | 限制写入的 `workdir` 内相对/绝对路径；同时用于 Git 范围审计 |
| `context_files` | string[] | 否 | 最多 10 个预加载上下文文件 |
| `resume_task_id` | string | 否 | 上一次的 `Task ID`，用于续传同一会话（`workdir` 必须一致） |
| `allow_shell` | boolean | 否 | 是否启用 `run_shell`（默认 `true`，续传时继承） |
| `max_steps` | integer | 否 | 内部 tool-call 循环上限，`1`–`50`（默认 `25`） |
| `model` | string | 否 | 模型 ID；默认使用配置模型（`deepseek-flash`），可传 `deepseek-v4-pro` |

内部执行工具：`list_dir`、`search_files`、`read_file`、`write_file`、`edit_file`、`run_shell`。

任务报告包含 `Task ID`、模型、状态、步数、耗时、Token 用量、允许路径、直接写入文件、Git 变动、范围审计结果以及 Worker 最终总结。

### `deepseek_quick_ask`

无文件系统与 Shell 权限的一次性文本/代码/数据生成。

| 参数 | 类型 | 必填 | 说明 |
| :--- | :--- | :--- | :--- |
| `prompt` | string | 是 | 发送给 DeepSeek 的提示词 |
| `system` | string | 否 | 可选系统指令 |
| `model` | string | 否 | 模型 ID（默认使用配置模型） |

---

## 5. 使用流程

1. 在 **Antigravity → Plugins → Installed** 中启用 **DeepSeek Flash Executor**（安装后需重载 MCP 服务）。
2. Gemini 保留规划、任务拆解、审查与验收；通过 `deepseek_execute_task` 将具体实现交给 DeepSeek Flash。
3. 对受限子任务传入 `allowed_paths`；互不重叠的独立子任务可在同一回合**并行**发起。
4. 审查报告中的 **Git Changed Files (Delta)** 与 **Scope Audit**，检查 `git diff` 并独立运行验收命令。
5. 若测试或审查失败，携带完整失败输出与原 `Task ID`（`resume_task_id`）续传返工；困难修复可临时升级 `model`。

### Antigravity Remote-SSH 重载提示

在远程 Linux 主机上安装或更新插件后，请在 Antigravity 中执行 **命令面板 → Developer: Reload Window**（或重载 MCP 服务），以便加载新的 `~/.gemini/config/plugins/deepseek-executor/mcp_config.json` 与常驻规则。请确保远端主机 `PATH` 中存在 `python3`（>= 3.9），且 API Key/密钥文件位于远端主机——MCP 服务器在远端运行，而非本机。

---

## 6. 测试与卸载

可在仓库目录直接运行离线测试：

```bash
python3 tests/test_mcp_server.py -v
```

测试覆盖写路径沙箱与 `allowed_paths`、敏感路径屏蔽与 Shell 环境净化、Git 变动与越界审计、`reasoning_content` 保留与 `resume_task_id` 返工、stdio JSON-RPC 真并行执行、规则 frontmatter，以及纯 Linux 文件树 / LF 换行守卫（`7/7` 通过，无需网络）。

卸载：

```bash
./install.sh --uninstall
```

将删除 `~/.gemini/config/plugins/deepseek-executor/`，并**保留** `~/.gemini/config/deepseek_secret.json`。也可以在 **Antigravity → Plugins → Installed** 中直接停用插件。

---

## 7. 安全边界

- **写路径沙箱**：`write_file` / `edit_file` 无法写出 `workdir`，提供 `allowed_paths` 时还必须落在允许范围内；越界会返回明确的 `write denied` 错误。
- **敏感路径屏蔽**：读取、写入、列目录与搜索均拒绝 `~/.gemini/config/deepseek_secret.json`、`~/.ssh`、`~/.gnupg`、`~/.aws`、`~/.kube`、Gemini OAuth/token/secret 文件，以及 POSIX 下的 `/etc/shadow`、`/etc/gshadow`。
- **凭据卫生**：Shell 命令的环境变量中会移除 `DEEPSEEK_API_KEY`；密钥文件以 `chmod 600` 创建，且不会复制到仓库或写入日志。
- **危险命令拦截**：明显破坏性命令（`rm -rf /`、`mkfs`、`shutdown`、`reboot`、fork 炸弹）会被拒绝；`run_shell` 默认超时 `60s`（最大 `180s`），`allow_shell: false` 可完全禁用 Shell 执行。
- **范围审计**：Git 范围外的改动会在任务报告中标记 `[SCOPE VIOLATION]`，供编排者审查。
- **不是容器级隔离**：`allowed_paths` 与路径检查约束的是 Worker 的文件工具，并通过 Git 审计；`run_shell` 仍以当前系统用户身份运行。需要更强隔离时请使用独立系统账号、容器，或设置 `allow_shell: false`。

---

## 8. 仓库结构

```text
.
├── plugin.json                    # Antigravity 插件清单（v1.1.0）
├── mcp_config.json                # 便携 MCP 服务模板
├── install.sh                     # Linux/macOS 安装脚本（--test、--uninstall）
├── rules/AGENTS.md                # 常驻编排/执行分工规则
├── scripts/deepseek_mcp_server.py # 零依赖 MCP stdio 服务
├── tests/test_mcp_server.py       # 离线单元 + stdio 集成测试
├── README.md                      # 英文文档
├── README.zh-CN.md                # 简体中文文档
├── CHANGELOG.md                   # 版本变更记录
└── LICENSE                        # MIT 许可证
```

## 许可证

MIT — 见 [LICENSE](LICENSE)。
