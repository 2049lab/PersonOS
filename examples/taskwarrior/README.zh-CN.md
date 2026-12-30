# Taskwarrior 已完成任务

[English](README.md) · [权限](connectors/taskwarrior-done/connector.json) · [采集代码](connectors/taskwarrior-done/collect.py) · [输出模块](shared/publish.py)

用一次导出把已完成任务放进 PersonOS 时间线。只读选中的 Taskwarrior JSON 文件，不调用 Taskwarrior，不联网，无需账号。下面用[虚构数据](fixtures/taskwarrior-done/)在 Mac 空白资料库试用。

## 安装和连接

1. 在 **连接器 → PersonOS Hub → 管理市场 → 选择本地目录** 选本目录（含 `index.json`），再点 **添加市场**。切到该市场，在 **文件导入** 下搜 `taskwarrior-done`。
2. 点 **＋ → 查看详情**，核对读取范围、保存内容、版本、校验值、**本机客户端** 和 **选中的文件或文件夹**。Python 以你的用户权限运行，请先检查上方两个代码文件。点 **信任并安装**，此时还没有文件授权。
3. 将 [input.json](fixtures/taskwarrior-done/input.json) 复制到“文稿”，命名为 `tasks.json`。在 **已安装 → Taskwarrior Done 导入 → 连接 → 选择导出文件** 选副本，账号代号留空，点 **允许采集**。
4. 搜索 **Repair the bike light**。导入时间取自任务的 UTC 完成时间，示例在 2026 年 4 月。待办和批注不会写入。

只有 ZIP 时，拖到连接器窗口或点 **本地安装**。独立 ZIP 显示通用读取说明，作者写的[三项预览](connectors/taskwarrior-done/disclosure.json)随市场索引提供。两种来源不能覆盖安装。

## 验收变化

应用运行时每分钟检查一次。每次用下表的文件内容替换同一份 `tasks.json`，等最近同步状态变化后再进行下一步。

| 导出 | 预期结果 |
| --- | --- |
| [初始](fixtures/taskwarrior-done/input.json) | 新增 3 条。重放写入 0 条 |
| [损坏](fixtures/taskwarrior-done/invalid.json) | 日期无效，整批拒收，保留 3 条 |
| [仅待办](fixtures/taskwarrior-done/empty.json) | 无完成记录，保留 3 条 |
| [更新](fixtures/taskwarrior-done/updated.json) | 新增检查刹车，更新车灯，电池任务不变。路线任务重新打开，保留历史，共 4 条 |

**停止采集** 撤销本机授权。卸载也移除代码，两者均保留历史。**移除市场** 只停止该市场的更新检查。更新时使用原市场或手选更高版本的 ZIP，再次授权同一文件并保持账号代号不变。

## 换成自己的导出

使用 UTF-8 JSON 数组，普通文件上限 8 MiB，最多 10,000 条已完成任务。每条需 `uuid`、`status`、`description` 和 UTC `end`（`YYYYMMDDTHHMMSSZ`），`project` 可选。来源、账号代号和 UUID 决定记录身份。重复的已完成 UUID 或任一无效完成记录会导致整批失败。每个输出文件最多 2,000 条。

[开发、检查与打包](../../Tests/community/README.md#中文) · [MIT 许可](LICENSE)
