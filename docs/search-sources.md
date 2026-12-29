# 检索资料快照

桌面、后台整理和经用户授权的 Agent 共用同一份本机原件清单。范围限主归档中 PersonOS 写入的手记、浏览器、文件和 AI 会话。清单没有最近 1,024 条的限制。其他连接器的独立库、未导入的日志和附件二进制内容不在这里读取。

## 读取与撤回

`search_sources.snapshot(support, archive, readings=True)` 读取当前清单。只读查询只取身份、版本、可见范围和权限等必要字段。Kristal 的读取规则决定整条原件是否可见。停用的通道、只保留在本机的手记、禁止恢复的记录及待删除记录都不进入共享检索。提交给 Agent 的内容仍由调用方核对本次授权范围、记录和时效并完成审计。资料快照不能授予 Agent 读取权。

| 字段或方法 | 用途 |
| --- | --- |
| `stamp` | 本次授权、原件清单和会话阅读版本的指纹 |
| `items` | Kristal Item ID 对应的独立输入指纹。与索引逐条比对，缺失时撤回，变化时更新 |
| `raw_items` | 同一批获准原件的原文指纹。仅 L2 变化时原文指纹不变，已读取的原文和已编码的窗口可以复用 |
| `metadata` | Item ID 对应的原件版本 `version`、PersonOS 标识 `id`、通道 `channel`、记录种类 `kind` 和 Kristal 子类型 `subtype` |
| `readings` | Item ID 对应的完整 L2。必须与已授权的会话身份、版本一致。关闭 `readings` 时留空 |
| `documents(ids, include_readings=True)` | 用 Kristal SDK 的批量读取服务取得指定的变更项。传入空集合时跳过正文读取。检索原文时使用 `include_readings=False`，单独从快照取得 L2 |

调用方在对外提供结果前和发布增量索引前都要对比 `search_sources.stamp(support, archive, readings=True)` 和本次快照的 `stamp`。版本变化、权限无法确认、读取不完整或遇到 `RevisionChanged` 时丢弃本批结果，重新取得清单。进程内可复用版本标记。审计、后台心跳等无关写入不会改变输入指纹。

主归档或策略库尚未创建时，清单为空，指纹是空字符串，不会为检索预建归档。兼容没有待删除标记列的旧库。读取清单与归档写入、审计共用既有进程间锁。正文每批最多 32 条，交给调用方前先释放锁。若只有部分发言需要单独授权，保留 SDK 已放行的发言，跳过其余占位符。

## 文本和出处

每份文档包含 `item`、上述元数据、`title`、`source`、`note`、`tags`、以 Unix 秒表示的 `created` 与 `updated`、`chunks` 和对应的 `reading`。没有合格 L2 或关闭 `include_readings` 时 `reading` 为 `None`，原件仍可检索。有 L2 的原件也保留独立的原文匹配。文字检索无需编码器。进程内缓存的原文窗口只供本轮及后续指纹相同的授权快照复用。

每段 `text` 最多 768 个 Unicode 字符，`offset` 是在对应发言或正文中的字符起点。每份原件最多取 64 段，超长时保留首尾。会话使用原生 `role`、`message` 和 ISO 时间 `at`，没有记录的字段留空。不从旧版纯文本推测说话人或时间。忽略被遮蔽的消息和内容块、工具输出、环境注入、网页脚本及附件地址。只读现有 L2，遵循[会话阅读](session-memory.md)的授权与核验，不触发模型请求。
