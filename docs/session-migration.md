# 会话整理迁移演练

本工具检查独立任务的派生库能否由应用原样接续。默认只读。切换和回滚只作用于新建的隔离演练目录。工具没有正式切换、启动服务、解除暂停或发送模型请求的入口。

## 准备脱网副本

使用与目标应用同一版本的源码和 Python 3.11 运行时。不要执行旧安装目录里的代码。下文的 `$SOURCE` 指**隔离的旧版副本**，`$SANDBOX` 指另一个不存在的绝对路径，两者不能嵌套。为两个队列副本预留空间。派生库内仍含私人摘录，应在本机受保护的目录演练，不上传备份、诊断结果或授权描述文件。

副本保持以下相对位置。

| 路径 | 内容 |
| --- | --- |
| `Runtime/session-memory/current` | 指向同一父目录下 `release.*` 的相对符号链接。重新建立副本内的链接，不能指回原安装 |
| `Runtime/session-memory/release.*/Scripts/session_memory/route.json` | 只含实际模型名 `model` 和小写十六进制地址摘要 `endpoint` |
| `PersonOS.sqlite3` | 只读核对 `policy` 中会话绑定和总开关。若核对原件，还需保留原授权范围内的 `restore:*`、`local-journal:*` 策略及 `studio_origins` 设备映射 |
| `TiMem/sessions/reading.sqlite3` | 用 SQLite 在线备份接口生成的一致快照。不能只复制活动数据库的主文件 |
| `TiMem/sessions/worker.lock` | 私有普通文件，沿用旧任务的非阻塞独占锁 |
| `TiMem/sessions/timeline.enabled`、`l3.enabled` | 按旧版实际启用情况保留私有空文件，不自行补开 |

会话目录使用 0700，数据库、锁、标记及路由文件使用 0600。不要将旧模型配置、钥匙串、执行文件、登录项、原件库和离线页面放入演练目录。普通只读 SQLite 连接仍可能更新共享内存的读标记，因此工具只接受静止副本。WAL 可以不存在或为空。非空 WAL、未完成的回滚日志、锁冲突或文件权限异常都会阻止演练。收到 `active_wal` 时请重新取一致备份，不能删除 WAL 来跳过检查。

## 先核对队列

在 PersonOS 源码根目录执行。将 `$PYTHON` 指向已准备的运行时。

```bash
"$PYTHON" -IB Scripts/session_memory/migration.py --support "$SOURCE"
```

输出为一行 JSON。只报告固定状态、计数、逐表整体指纹及异常代码，不输出会话名、原话、模型地址、单条标识或密钥。预检只用只读连接，获取已有锁，不建表、不修复、不调用会写库的队列规划函数。

| 状态 | 可做的事 |
| --- | --- |
| `compatible` | 队列结构与当前规则相容。核对目标配置、原件副本及新增原件后再判断能否交付 |
| `ready` | 目标路由、范围、队列和原件元数据已通过检查，可做暂停演练 |
| `quarantined` | 仅允许暂停演练，存在旧版本结果或无法核验的历史证据，不能发布或自动重算 |
| `refused` | 退出码 2。按 `issues` 处理后重新制作副本。不得清空旧队列来通过检查 |
| `paused`、`rolled_back` | 隔离目录中的指针已经分别切向托管副本或旧版备份 |

`checks.deliverable` 只表示已核对目标、原件及授权元数据，且派生队列无冲突、遗漏或隔离项。它不授予原件访问或外发权限。

- `counts.l2` 的 `complete`、`pending`、`empty` 按会话统计。其余任务按分片计，包括合并节点。`due` 需要依赖全部完成，`backoff` 尚在等待，`blocked` 已停止重试。`reused` 为接续的历史结果。
- 每份会话比对实际路由与当前 L2 配方，复核历史结果的模型、版本指纹、原件绑定与分片个数。旧库缺少 `has_text` 时，交叉核对空输入版本、引文数和分片是否存在。重复原件、重复分片指纹、合并树或依赖不一致均拒绝。
- 早期接续按全部原始发言计算版本。即便新过滤器没有保留正文，单片接续仍可能有独立的历史证据。此类结果单列为 `reused_empty`。沿会话、消息指针、角色、时间和证据键核对历史引文，不能证明的计入 `unverified` 并隔离。预检只验证库内记录是否自洽，无法证明原件仍获授权或引文内容仍与原件一致。
- `changes`、`paths`、`structure`、`assignments` 按各自提取规则重算每条输入指纹。核对原件版本、时间线输入、完整 L2 和上游项目经过，兼容旧版路径标识修复。四层计数不能相加。每层应满足 `total = matched + stale + mismatch`。`done` 为原队列完成数，`matched_done` 只计当前版本且指纹吻合的完成项。同版本指纹不符、未来版本、缺失上游依赖均拒绝。
- 仅当旧 L3 版本严格小于当前会话版本才计入 `stale`。`counts.quarantined_sessions` 对 L2 的 `unverified` 和各层 `stale` 跨层去重。原行及其证据保留在暂停副本，旧版本不计入匹配结果。遇到隔离项时，保持暂停，另行核查原件、授权及版本，明确决定是否允许新版本重新分析。工具不会将旧记录改成新版、清除结果或替用户放行。
- SQLite 完整性、外键及全部已知业务表均需通过。按主键顺序对每张表的完整行计算摘要，覆盖答案、证据、进度、校验失败次数、下次尝试时间、合并依赖和 L3 状态。跨时刻 `due` 或 `backoff` 可能自然变化，核对持久化内容时比较 `fingerprints`。

## 核对原件版本

显式传入 `--archive "$ARCHIVE"` 才核对独立静止副本 `$ARCHIVE/kristal.db`。工具只允许查询原件标识、归属、类别、版本、可见性、更新时间、删除标记和权限摘要所需的列。SQLite 读取授权器拒绝读取 `payload`、`metadata` 和其他表的内容。原件副本不参与演练库的创建。省略该参数时，仍可验证派生队列和回滚路径，`checks.archive` 和 `checks.deliverable` 均为假。

沿用应用的授权摘要和设备映射。原件权限与队列记录不符时，`checks.authority` 为假，所有尚未确认的会话都隔离。`app` 可见会话逐条核对，`domain` 可见会话还须全库快照一致。核对结果见 `counts.archive`。

| 字段 | 含义 |
| --- | --- |
| `matched` | 原件身份、版本、权限及设备均匹配的会话数 |
| `newer`、`older` | 原件版本分别高于、低于派生库 |
| `deleted`、`tombstoned` | 原件在当前作用域内缺失或已标记删除，其中标记删除的数量单独列出 |
| `revoked`、`devices`、`identity` | 条目禁用或不可见、设备集合变化、类型或外部标识不符 |
| `added` | 当前会话清单中尚未进入派生库的原件 |

原因可重叠。`quarantined_sessions` 对原件差异、历史证据异常和过期 L3 跨层去重。工具不会追赶版本、删除原行或重发请求。演练报告保留原件检查结果，回滚只核对两份隔离库，无需原件副本。

## 明确核对目标和范围

由目标应用的已选配置**独立产生**一行无密钥的目标描述。不要直接把旧路由当作目标。下例为占位值，`route` 使用模型名、斜杠和完整 HTTPS Chat Completions 请求地址原始 UTF-8 字节的 SHA-256 小写十六进制摘要。模型名、路径、端口等变化都会使比对失败。旧路由没有提供商标识，所以还要人工核对目标提供商。工具不读取、不测试凭据。

```json
{"modelID":"example/fixture","route":"fixture/0000000000000000000000000000000000000000000000000000000000000000","history":true,"l3":true}
```

旧独立队列没有新建会话起算点。只有明确同意保留历史范围且 L3 选择与原标记一致，才能模拟接续。没有历史授权、希望仅处理新会话或要更换模型时，停留在只读检查。确认范围后从私有文件 `$TARGET` 通过标准输入提供这四项，不能包含密钥或额外字段。

```bash
"$PYTHON" -IB Scripts/session_memory/migration.py preflight \
  --support "$SOURCE" --archive "$ARCHIVE" --target-stdin < "$TARGET"
"$PYTHON" -IB Scripts/session_memory/migration.py simulate \
  --support "$SOURCE" --archive "$ARCHIVE" --sandbox "$SANDBOX" \
  --target-stdin --confirm-simulation < "$TARGET"
```

演练先持有旧写锁，以 SQLite 备份接口生成 `legacy`，重新读库核对所有表指纹。随后从已验证的备份生成 `managed`，复查相同指纹、两份写锁及暂停状态。最后原子替换演练目录内的 `current` 链接。没有安装或停用任何后台服务。

两个副本的策略库均为临时合成数据，未复制实际授权、审计或账户资料。托管副本使用新代次，`session_memory_paused=on` 和 `chat=off`，审计为空。不要把模拟策略库与真实原件库连接。更改总开关会改变权限指纹，可能触发本机撤权清理。正式切换仍须用户明确授权、核对实际模型和原件权限，并确保旧任务及应用不会并发写入。

## 故障和回滚

```bash
"$PYTHON" -IB Scripts/session_memory/migration.py rollback --sandbox "$SANDBOX"
```

只有目录身份、备份、候选库、暂停策略及零外发审计仍匹配，且两个写锁都可获取时，才切回 `legacy`。两份数据均保留。若初次切换在备份验证之后失败，链接仍指向旧版。若失败发生在备份完成之前，保留原始副本，使用另一空目录重新演练。若反馈 `busy`、`backup`、`copy_changed`、`authorization_changed` 或 `selection`，停止操作并核对差异，不能覆盖已变化的工作进度。

用以下合成用例验证正常切换、同总量但输入版本变化、零重复规划、写锁冲突、损坏备份和最终指针切换失败。

```bash
"$PYTHON" -IB -m unittest discover -s Tests -p test_session_migration.py
```
