# Mac 资料库升级与恢复

更新前退出使用同一资料目录的旧版客户端和浏览器助手。正在跑的旧节点也应先结束本轮写入。保留原安装身份、登录钥匙串和资料目录。不要同时启动新旧版。升级过程只在本机执行，不上传资料或密钥。

## 首次打开

桌面发现旧库时，等待触控 ID 解锁后再升级并启动本机访问服务。升级期间可以锁定。下次打开会重新检查。浏览器助手和独立节点也会在首次使用相应数据库时检查版本。

| 提示或情况 | 处理方式 |
| --- | --- |
| 资料库正在使用 | 退出旧进程，等写入完成后点「重试」。不要手动删锁文件。 |
| 磁盘空间不足 | 释放空间后重试。升级预留至少两倍数据库逻辑大小和 16 MiB，导入旧附件还需额外空间。 |
| 升级中断、旧附件缺失 | 保留数据库及同目录的日志，补齐原附件后重试。未完成的事务由 SQLite 回滚。 |
| 提示新版资料 | 安装支持该格式的版本。不要改版本号、清空应用支持目录或重新配对。 |
| 原库缺失，提示可恢复 | 确认打开的是原资料目录。解锁后选「恢复升级前备份…」，再选「核验并恢复」。 |
| 仍有原库、残留日志、备份校验失败，或升级成功后才丢失文件 | 应用不会用旧副本覆盖现状。保留整套文件，按同一时间点的完整本机备份恢复，避免混用新旧数据库和附件。 |
| 配对或待发队列打不开 | 核对应用版本、原登录钥匙串和权限后重试。保留原队列和配对身份，不要通过新建配置消除报错。 |

主库仅在本次升级中断、有升级前快照、原文件及 WAL、SHM、回滚日志均不存在时提供恢复。恢复前复核文件权限、SHA-256、SQLite 结构和完整性，以新文件独占落盘。没有覆盖已有库的入口。已完成升级的快照不能用来回退后续的授权、删除或发送回执。

## 保存范围

- 主库为应用支持目录的 `PersonOS.sqlite3`，包括来源开关、导入状态、手记同步序号、授权记录和旧版回退数据。升级时保留旧 `captures` 表与附件，按原标识交给 Kristal 核验。已写入 SDK 的原件不随 SQLite 事务撤销，重试会核对已有项，冲突即停止。
- 会话待发队列沿用桌面 `Studio` 或节点 `Node` 中按配对 ID 命名的数据库。密文、序号、扫描进度、历史范围与回执留在原处。个人主机配对沿用原钥匙串条目，读取旧配置不会改写它。未知格式不启动连接。
- 仅非空旧库在升级前创建本地快照，位于各自数据库同级 `Recovery/<数据库文件名>/before-v1/`。目录仅本人可访问，快照可能含旧正文、标识和已删除内容，主库副本未另行加密。不要将目录上传、放到共享盘或附到问题报告。完成标记和锁保留在父目录。
- 快照只覆盖升级涉及的 SQLite 文件，不含钥匙串、Kristal 原件、照片、外部附件或其他应用状态。请另行保留完整的加密本机备份。

## 维护与验证

主库和队列分别使用 SQLite `application_id` 0x504F5352 和 0x504F5351，`user_version` 为 1。版本 0 是未标记的历史格式。写入端经 `Archive.openRegistry()` 或 `PersonalHostOutbox` 打开，持有共享文件锁。升级取得独占锁及 `BEGIN IMMEDIATE`，从独立只读连接执行 SQLite 在线备份，校验后发布，再在事务内创建表、迁移和设置版本。新格式需要同步更新 Swift 和会话整理脚本的写入版本检查。

受保护表的触发器拒绝缺少当前写入函数的旧客户端。此检查不能约束旧进程对独立 SDK、外部文件或钥匙串的访问，也不防范有意直接改库的程序。

在 macOS 仓库根目录运行 `bash Tests/recovery.sh`。测试使用合成资料、模拟 SDK 回读和内存配对存储，包含子进程中途退出。完整 SDK 集成另见 `Tests/run.sh`。

## Recovering a disconnected local reader

The desktop retries a failed page or dialogue read once with the original cursor, revision and scope. It discards a partial reply and connects to a fresh worker. A timed out request, a broken connection and malformed output are tracked separately. Ordinary application errors, permissions and revision conflicts use their existing handling. Saving, migrating and deleting may have succeeded before a reply was lost. These operations are never replayed by the worker transport. Refresh and verify the original before trying again.

A persistent read failure shows a reload action in the current workspace. It does not discard a draft or reset the selected date. After an unclean app exit the next launch still requires the usual unlock. The app starts from its normal workspace and does not automatically resubmit a pending write. A force quit can also set the unclean exit marker.

Under Settings → About → Local Diagnostics, review the report before choosing a destination in the system share sheet. There is no background upload. The report contains the current build and macOS version, UTC minute, operation category, failure category and recovery outcome. It excludes original data, names, tags, account identifiers, file paths, error messages and worker output. The app keeps up to 20 local events, filters out events older than seven days and removes old entries on the next write. Clear Local Records removes the local event file. Copies already shared remain with the selected recipient.

Run `bash Tests/worker-recovery.sh` to reproduce worker failures using a synthetic subprocess and an isolated home.
