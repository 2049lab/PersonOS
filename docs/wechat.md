# WeFlow

在 PersonOS 的「连接器」搜索「微信」，打开 WeFlow。这个连接器由个人贡献，经 PersonOS Hub 审核后随 Mac 客户端提供。点「查看源码」可核对 [Hub 收录的副本](https://github.com/2049lab/personos-hub/tree/main/connectors/weflow)。

## 导入本机记录

在 WeFlow Lite 的「导出消息」选择私聊和群聊，选「JSON 数据」「全部时间」「全部消息」，取消五类附件，可勾选已有语音转写。完成后在 PersonOS 的[导入资料](import-center.md)选「微信」，或从 WeFlow 连接器选「本机导入」。选择**本次导出的文件夹**，核对预览后确认。只读其中的标准 JSON v1，会话可以没有消息。公众号、混合账号和格式错误会阻止本次导入。重导同一账号按会话编号和消息编号更新，不移除本次未导出的旧消息。

在「本机导入 → 查看消息」按会话、发送人或正文查询。此处是离线副本，不使用凭据，不轮询 WeFlow。原始导出仍在所选目录，搜索副本在本机应用支持目录的 `WeChat/Imported/messages.sqlite3`，两者都是明文。导入只保存会话信息、消息编号、时间、方向、发送人、类型与展示文字，不读取附件，不向模型或云端提交。离线副本和自动同步库相互独立，断开自动同步不删除导入记录。

## 自动同步

1. 需要在这台 Mac 上运行 WeFlow Lite。没有安装时，点「查看发布页」前往[项目发布页](https://github.com/hicccc77/WeFlow/releases)。Apple 芯片的 Mac 对应 macOS arm64 版本。只使用你信任且能通过系统验证的版本。将解压后的应用移入「应用程序」，打开并确认能在 WeFlow 里看到自己要同步的微信会话。
2. 在 WeFlow 选中该账号，打开「数据集成中心」，点「开启服务」。回到 PersonOS 后自动检测，也可以点「重新检测」。两边端口要一致，默认 17870。检测不使用凭据，不读取微信内容。
3. 在 PersonOS 选择「自动同步」。在 WeFlow 同一页面点「添加应用」，名称填 PersonOS。保留默认的「授权账号信息」「会话列表」「消息分页」。要补齐历史并持续读取新会话，选「允许此账号的所有会话」，消息起止时间留空。也可以只授权指定会话。选有效期，点「创建授权」和「复制凭据」。凭据只显示一次，直接粘贴到 PersonOS 的「应用凭据」，点「连接」。验证成功后才存入本机钥匙串。这一步只读取账号与目录。
4. 点「会话管理」，按名称查找并设为星标或排除。私聊、群聊、公众号与系统消息可分别开关。默认包含全部类别和以后出现的授权会话。
5. 点「开启同步」。用「查看消息」搜索会话、发送人或正文，或在会话管理里查看单个会话。

## 遇到问题

| 情况 | 处理 |
|---|---|
| macOS 无法验证应用 | 先停止安装，等待发布方提供能通过验证的版本。仅登录微信不能完成接入。 |
| 没有「数据集成中心」或「添加应用」不可用 | 确认使用支持集成的 WeFlow Lite，已选中账号并能在里面阅读会话。 |
| 未检测到服务或端口不匹配 | 保持 WeFlow 运行，确认显示「本机服务运行中」，在 PersonOS 填相同端口再检测。不要粘贴微信密码。 |
| 权限不全、凭据丢失或过期 | 在 WeFlow 创建新授权。若 PersonOS 已连接，先断开再粘贴新凭据，核对会话范围后重新开启同步。可在 WeFlow 撤销不用的旧授权。1.6.0 界面默认 30 天，最长 90 天。 |
| 授权后没有会话或历史不全 | 检查 WeFlow 当前账号、授权会话、消息起止时间，以及 PersonOS 的排除项。WeFlow 锁定时先解锁。 |

PersonOS 依赖 WeFlow 提供的[数据集成中心](https://github.com/hicccc77/WeFlow/blob/v1.6.0/apps/desktop/src/renderer/src/features/integration/IntegrationPage.tsx)。该版本的[桌面客户端](https://github.com/hicccc77/WeFlow/blob/v1.6.0/apps/desktop/src/main/lite-runtime-service.ts)单独启动原生运行组件，[集成层](https://github.com/hicccc77/WeFlow/blob/v1.6.0/apps/desktop/src/main/integration-engine.ts)把消息读取交给 Engine 和 DataHost。PersonOS 未内置这些组件。

## 同步与隐私

- PersonOS 运行时分批补齐历史。常规会话每 5 分钟检查，星标每分钟优先检查。目录较大或首次同步时需要更久。增量回看两分钟，每周复查历史。每页消息和续读位置同事务提交，重试按账号、会话和消息编号去重。
- 排除会话或关闭类别会停止读取，在本机消息页隐藏对应记录，保留已存原文。重新开启后补历史。暂停时可继续阅读，断开时删除钥匙串中的凭据。需要撤销授权时，在 WeFlow 中移除对应应用。
- 只访问 127.0.0.1。使用 [WeFlow 的集成接口](https://github.com/hicccc77/WeFlow/blob/v1.6.0/apps/desktop/src/shared/integration.ts)，通过 GET /v1/capabilities 检查权限，POST /v1/query 仅调用 accounts.list、conversations.list 和 messages.list。切换账号、授权到期或服务锁定会中断读取。
- 消息保留 [接口返回的原始字段](https://github.com/hicccc77/WeFlow/blob/v1.6.0/apps/desktop/src/main/integration-engine.ts)，包括发送时间、方向、发送人标识、类型、正文和已有的语音转写。不下载媒体，不操作微信客户端或发送消息。手机独有、已删除、未同步到 WeFlow 或超出授权的记录无法保证取得。后续撤回或删除不一定会反映在副本中。
- 本机应用支持目录下的 WeChat/<账号摘要>/progress.sqlite3 保存消息、目录和偏好。SQLite 中的消息为明文。不会自动进入时间线、画像或外部模型。

## 独立的本机文件备份

下列备份是可选维护工具，连接器无需运行它，也不读取备份。

`python3 -IB Hub/connectors/weflow/tools/wechat_snapshot.py` 需要 Python 3.11 或更新版本。在微信空闲时运行。它只复制微信 Mac 4.x 本机聊天目录中的 `msg` 和 `db_storage` 下的消息、会话、企业会话、联系人、文件关联数据，包含数据库日志。跳过配置、其他业务库和缓存。复制时核对文件清单、大小、修改时间和 SHA-256，写入中途发生变化时再次核对，连续变化则不发布这次副本。

`~/Library/Application Support/PersonOS/WeChat/source-*/manifest.json` 是文件清单。它能验证文件是否复制完整，无法证明数据库事务一致性或历史消息完整性。数据库保持原有加密状态。部分普通附件本来就能直接打开。副本不包含任何额外的解密工具，也不应覆盖回微信工作目录。

## 验证

用应用的 Python 环境运行 `Hub/connectors/weflow/tests/test_wechat_sync.py` 和 `Hub/connectors/weflow/tests/test_wechat_archive.py`，再运行 `Tests/run.sh`。测试使用模拟本机服务和独立资料库。真机还要确认服务具备相应能力、微信版本兼容、账号切换和服务重启后的读取情况。
