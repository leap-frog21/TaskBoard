---
name: taskboard
description: Automatically register trackable long-running work in the local macOS TaskBoard (任务看板) when launching, submitting, or resuming background jobs such as Slurm experiments, GPU training runs, rsync transfers, exports, or batch processing. Also use when asked to add, list, or remove a task from the board. Skip short foreground work and ordinary status questions about unregistered tasks.
---

# TaskBoard（任务看板）

当你成功启动、提交或恢复需要后续等待的长任务，而且存在可持续读取的状态入口时，直接将其登记到本机 macOS 任务看板。用户明确要求不上看板时跳过登记；已启动的任务以实际作业号或本次运行的状态入口为准。

## 选择状态入口

- **Slurm 作业**：使用提交返回的真实作业号（支持 `12345_0` 作业数组）与提交所用的 `~/.ssh/config` 主机别名（或 SSH 目标）。若连接依赖特定本机私钥路径，通过 `--identity` 传入同一路径。作业提交失败或尚未返回作业号时，等到拿到真实作业号再登记。
- **状态文件（JSON）**：传入本机可读的绝对路径。若正在编写后台批处理或导出脚本，可在运行目录原子写入一份独立状态 JSON；对已有程序优先复用现成状态文件。
- **自定义只读查询命令**：复用能快速退出并在 stdout 输出状态 JSON 的只读脚本或命令，将命令与参数单独传入。GUI 应用调用 SSH 查询时注意加 `-n`、`-o BatchMode=yes`、`-o ControlMaster=no` 且不依赖 stdin。单凭进程存在、日志停止更新或估算耗时百分比，不能判定任务完成。

选择用户可一眼辨认的简短任务名；同一次运行仅登记一次，续接前先用 `list` 核对已有条目。需要移出任务时，先 `list` 确认唯一 ID 再执行 `unwatch`。

## 分类标签规范

登记时按任务归属使用 `--tag` 指定分类（可在 `~/Library/Application Support/TaskBoard/config.json` 的 `categories` 中扩展自定义页面）：

- **课题组服务器任务**：固定加 `--tag lab`（进入「课题组」页）。
- **超算 / Slurm 作业**：建议显式加 `--tag hpc`（进入「超算」页；未传时 `.slurm` 来源也会自动兜底归入「超算」）。
- **其他长任务**（本机批处理、同步、导出等）：可不传（自动归入「其他」页），或传入在 `config.json` 中新增的自定义分类标签。

重命名或迁移已被监控的本地脚本或目录前，先检查 `~/Library/Application Support/TaskBoard/Tasks/*.json` 是否引用旧路径；变动后用 `unwatch` + `watch` 同步更新并验证查询返回正常 JSON。

## 常用命令

```zsh
board='/Applications/任务看板.app/Contents/MacOS/TaskBoard'
"$board" watch slurm JOB_ID --host SSH_ALIAS --name '任务名' --tag hpc
"$board" watch file /absolute/path/status.json --name '任务名'
"$board" watch command --name '任务名' --tag lab -- /absolute/path/check-status
"$board" tag TASK_ID lab
"$board" list
"$board" list --json
"$board" unwatch TASK_ID
"$board" unwatch --completed
```

登记成功后告知用户页签名称，后续采样交由菜单栏应用自动完成。若本机未安装该命令行，说明登记受阻并保留已启动任务及其真实查询入口。

## 状态 JSON 约定

至少包含 `state` 字段，取值为 `waiting`、`running`、`completed`、`failed` 或 `unknown`；可选包含 `phase`、`detail` 与 `progress`，例如：

```json
{"state": "running", "phase": "上传", "progress": {"done": 2, "total": 6, "unit": "卷"}}
```

更多字段（多阶段步骤、结果路径等）见 `"$board" --help`。
