# 任务看板 (TaskBoard)

> Minimalist native macOS menu bar utility (Swift / SwiftUI) for monitoring remote NVIDIA GPUs via SSH and tracking long-running local, Slurm, or AI-agent background jobs in a pinned non-intrusive floating window.

极简 macOS 原生菜单栏应用（Swift / SwiftUI），用于实时监控远程 Linux 服务器的 NVIDIA GPU 空闲状态，并统一跟踪本地、Slurm 集群或自定义命令的长任务进度。

## 核心功能

- **多台 GPU 服务器监控**：通过 `~/.ssh/config` 别名免密查询 `nvidia-smi`，菜单栏直接显示 `空闲数 / 总卡数`（若有失败任务自动附 `· N!` 提醒），面板逐卡展示型号、利用率、显存与占用者；支持瞬断保留缓存并自动重试、休眠唤醒刷新，以及在 `config.json` 中自定义刷新间隔、空闲阈值与账号别名。
- **长任务分类看板**：通过内置命令行工具登记文件状态源、Slurm 作业（支持 `12345_0` 作业数组）或自定义只读探测命令，支持 `--tag` 显式分类与规则自动归类；页内支持原地展开/收起卡片、拖拽排序、单卡刷新、快捷切分类、一键归档已完成任务与 6 秒内撤销。
- **桌面固定浮窗与系统通知**：点击底部图钉按钮转为桌面置顶浮窗，支持自由拖拽缩放并记忆窗口位置与固定态，后台刷新与浮窗点击不抢占其他应用打字焦点；底部铃铛开关支持任务完成/失败与 GPU 空闲系统通知。
- **任务历史与导出**：自动记录每次登记任务的起止时间、分类、最终状态、阶段进度与结果路径，支持搜索、按状态筛选、一键重新监控、打开日志目录与导出 Markdown。

## 下载与安装

前往本仓库的 [Releases](https://github.com/leap-frog21/TaskBoard/releases) 页面下载最新版的 `TaskBoard-*-macOS.zip`：

1. 解压后将 `任务看板.app` 拖入 `/Applications`（应用程序）目录。
2. 由于未购买 Apple 付费公证，首次打开若系统提示“无法验证开发者”或“已损坏”，在终端运行以下放行命令后重新打开即可：

```zsh
xattr -cr '/Applications/任务看板.app'
open '/Applications/任务看板.app'
```

> 也可在「系统设置 → 隐私与安全性」底部点击「仍要打开」。如需开机自启，可在「系统设置 → 通用 → 登录项」中添加 `任务看板.app`。
> 系统要求：macOS 13.0+（当前预编译包为 Apple Silicon `arm64`，Intel Mac 可按下方步骤从源码构建）。

## 配置 GPU 服务器与任务分类页

应用不写死任何主机名，直接读取 `~/Library/Application Support/TaskBoard/config.json`：

1. 打开任务看板，点击 GPU 页或分类页右上角设置图标（或空状态里的「打开配置文件」）。
2. 在 `gpuHosts` 中填入 `~/.ssh/config` 里已配置免密登录的主机别名与显示名称；可在 `categories` 中自定义任务分类页（默认内置 `lab` 课题组与 `hpc` 超算，未命中任务归入「其他」）：

```json
{
  "categories": [
    {
      "id": "lab",
      "title": "课题组",
      "tags": ["lab", "课题组"],
      "matchHostKeywords": ["my-gpu-server", "gpu-4090"],
      "matchTextKeywords": []
    },
    {
      "id": "hpc",
      "title": "超算",
      "tags": ["hpc", "超算", "slurm"],
      "matchSourceTypes": ["slurm"],
      "matchHostKeywords": ["hpc"],
      "matchTextKeywords": []
    }
  ],
  "gpuHosts": [
    { "alias": "my-gpu-server", "label": "实验室 A" },
    { "alias": "gpu-4090", "label": "4090 节点" }
  ],
  "pageOrder": ["gpu", "lab", "hpc", "other"],
  "taskOrder": {}
}
```

- **保留 ID**：`gpu` 与 `other` 为内置保留 ID，自定义分类请使用其他唯一 ID（大小写不敏感去重）。
- **分类优先级**：先按显式 `--tag` 匹配（先全部分类精确匹配 `id`，再匹配 `title`，再匹配 `tags`；未命中的未知标签回退到「其他」）；未指定 `--tag` 时依次按 `matchSourceTypes` → `matchHostKeywords`（仅匹配 Slurm 主机与命令参数，不匹配本地文件路径）→ `matchTextKeywords`（匹配任务名与来源标签）自动归类，均未命中则归入「其他」。
- **扩展配置项（可选，省略即用默认值）**：`refreshIntervalSeconds`（轮询秒数，默认 `60`，范围 `15–3600`）、`gpuIdleMaxUtil`（空闲利用率阈值，默认 `10`）、`gpuIdleMaxMemPercent`（空闲显存占比阈值，默认 `15`）、`ownerAliases`（按主机别名将 Unix 账号映射为姓名）、`notifications`（`enabled` / `taskCompleted` / `taskFailed` / `gpuAvailable`）、`verboseDebugLog`（默认 `false`，仅记录错误与状态切换并自动按 512 KB 轮转）。
- **配置保护**：若 `config.json` 处于半编辑或格式损坏状态，应用会保留原文件并在面板内提示错误，不会自动覆写。

3. 保存后点击面板左下角「立即刷新」（或 `⌘R`）立即生效。如果不监控 GPU，留空 `gpuHosts` 也可单独使用长任务看板。

> SSH 与探测错误日志位于 `~/Library/Application Support/TaskBoard/ssh_debug.log`（自动轮转，默认上限 512 KB）。

## 命令行登记任务

应用包内同一个可执行文件支持命令行登记与管理任务：

```zsh
board='/Applications/任务看板.app/Contents/MacOS/TaskBoard'

# 1. 监控本地 JSON 状态文件（最小内容：{"state":"running"}）
"$board" watch file /path/to/status.json --name '本地训练'

# 2. 监控 Slurm 作业（复用 ~/.ssh/config 别名，自动归入「超算」或显式加 --tag hpc）
"$board" watch slurm 12345 --host my-cluster --name '超算作业' --tag hpc

# 3. 监控自定义只读命令（如课题组服务器脚本，显式加 --tag lab）
"$board" watch command --name '课题组训练' --tag lab -- /path/to/check-status

# 查看、改分类与移出
"$board" list
"$board" list --json
"$board" tag '<任务 ID>' lab
"$board" unwatch '<任务 ID>'
"$board" unwatch --completed
"$board" --help
```

## 与 AI Agent 联动（自动登记长任务）

本仓库提供一份通用 Agent Skill 模板 [agent-skill/SKILL.md](agent-skill/SKILL.md)（兼容 Codex、Antigravity、Claude Code 等支持 `SKILL.md` 的客户端）：

1. 将 `agent-skill/` 复制或软链到你的全局技能目录（例如 `~/.agents/skills/taskboard/`）。
2. 此后当 AI Agent 帮你启动 GPU 训练、提交 Slurm 作业、执行大文件同步或批处理导出时，会自动调用命令行将本次运行登记到 macOS 菜单栏任务看板，无需人工盯终端。

## 从源码构建

在安装了 Xcode Command Line Tools（Swift 5.9+）的 macOS 上运行：

```zsh
swift test
chmod +x build_app.sh
./build_app.sh
open '/Applications/任务看板.app'
```

- 脚本默认保留 `.build` 以支持增量编译（传入 `CLEAN_BUILD=1` 可清理重编），先在临时目录完成签名校验再原子替换 `/Applications/任务看板.app`；默认使用无个人信息的本地签名（`SIGN_MODE=adhoc`），可通过 `APP_DIR=/path/to/任务看板.app ./build_app.sh` 指定输出路径。

## 卸载

1. 点击菜单栏图标退出 **任务看板**。
2. 删除应用程序与本地配置/任务历史目录（如无需保留历史）：

```zsh
rm -rf '/Applications/任务看板.app'
rm -rf ~/Library/Application\ Support/TaskBoard
```
