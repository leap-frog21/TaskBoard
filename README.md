# 任务看板 (TaskBoard)

> Minimalist native macOS menu bar utility (Swift / SwiftUI) for monitoring remote NVIDIA GPUs via SSH and tracking long-running local, Slurm, or AI-agent background jobs in a pinned non-intrusive floating window.

极简 macOS 原生菜单栏应用（Swift / SwiftUI），用于实时监控远程 Linux 服务器的 NVIDIA GPU 空闲状态，并统一跟踪本地、Slurm 集群或自定义命令的长任务进度。

## 核心功能

- **多台 GPU 服务器监控**：通过 `~/.ssh/config` 别名免密查询 `nvidia-smi`，菜单栏直接显示 `空闲数 / 总卡数`，面板逐卡展示型号、利用率、显存与占用者，每 60 秒自动刷新（`⌘R` 手动强制刷新）。
- **长任务进度看板**：通过内置命令行工具登记文件状态源、Slurm 作业或自定义只读探测命令，与 GPU 页统一以顶部页签展示；前 3 个页签支持右键调整顺序（置顶 / 左移 / 右移），溢出页签可在「更多」中快速置顶。
- **桌面固定浮窗**：支持点击底部图钉按钮转为桌面置顶浮窗，切换应用不消失，后台刷新与浮窗点击均不抢占其他应用的打字焦点且进度条保持常亮彩色；再次点击恢复菜单栏弹窗。
- **任务历史与导出**：自动记录每次登记任务的起止时间、最终状态、阶段进度与结果路径，支持面板内查看、打开日志目录与导出 Markdown。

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

## 配置 GPU 服务器

应用不写死任何主机名，直接读取 `~/Library/Application Support/GPULight/config.json`：

1. 打开任务看板，点击 GPU 页右上角设置图标（或空状态里的「打开配置文件」）。
2. 在 `gpuHosts` 中填入 `~/.ssh/config` 里已配置免密登录的主机别名与显示名称：

```json
{
  "gpuHosts": [
    { "alias": "my-gpu-server", "label": "实验室 A" },
    { "alias": "gpu-4090", "label": "4090 节点" }
  ],
  "pageOrder": ["gpu"]
}
```

3. 保存后点击面板左下角「立即刷新」（或 `⌘R`）立即生效。如果不监控 GPU，留空 `gpuHosts` 也可单独使用长任务看板。

> SSH 调试日志位于 `~/Library/Application Support/GPULight/ssh_debug.log`。

## 命令行登记任务

应用包内同一个可执行文件支持命令行登记与管理任务：

```zsh
board='/Applications/任务看板.app/Contents/MacOS/GPULight'

# 1. 监控本地 JSON 状态文件（最小内容：{"state":"running"}）
"$board" watch file /path/to/status.json --name '本地训练'

# 2. 监控 Slurm 作业（复用 ~/.ssh/config 别名）
"$board" watch slurm 12345 --host my-cluster --name '超算作业'

# 3. 监控自定义只读命令（标准输出返回 JSON）
"$board" watch command --name '自定义任务' -- /path/to/check-status

# 查看与移出
"$board" list
"$board" unwatch '<任务 ID>'
"$board" --help
```

## 与 AI Agent 联动（自动登记长任务）

本仓库提供一份通用 Agent Skill 模板 [agent-skill/SKILL.md](agent-skill/SKILL.md)（兼容 Codex、Antigravity、Claude Code 等支持 `SKILL.md` 的客户端）：

1. 将 `agent-skill/` 复制或软链到你的全局技能目录（例如 `~/.agents/skills/taskboard/`）。
2. 此后当 AI Agent 帮你启动 GPU 训练、提交 Slurm 作业、执行大文件同步或批处理导出时，会自动调用命令行将本次运行登记到 macOS 菜单栏任务看板，无需人工盯终端。

## 从源码构建

在安装了 Xcode Command Line Tools（Swift 5.9+）的 macOS 上运行：

```zsh
chmod +x build_app.sh
./build_app.sh
open '/Applications/任务看板.app'
```

- 脚本默认使用无个人信息的本地签名（`SIGN_MODE=adhoc`）构建到 `/Applications/任务看板.app`；可通过 `APP_DIR=/path/to/任务看板.app ./build_app.sh` 指定输出路径。
- **命名说明**：为保持既有配置与 CLI 路径兼容，内部 Swift 模块、可执行文件名（`GPULight`）及配置目录（`~/Library/Application Support/GPULight/`）沿用早期开发代号 `GPULight`。

## 卸载

1. 点击菜单栏图标退出 **任务看板**。
2. 删除应用程序与本地配置/任务历史目录（如无需保留历史）：

```zsh
rm -rf '/Applications/任务看板.app'
rm -rf ~/Library/Application\ Support/GPULight
```
