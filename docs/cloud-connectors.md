# 云账号和定时同步

在「连接器」打开 [PersonOS Hub](local-mac.md#插件市场)，搜索「账号直连」找到可定时同步的采集器。安装后点「连接」，按[服务指南](https://github.com/2049lab/personos-hub/blob/main/README.zh-CN.md#账号直连)选择账号和范围。部分服务需要自己创建访问令牌或 OAuth 应用。安装插件不会自动授权。

旧版云账号只提供管理和预览，不能新建，也不计入可用采集器。新采集器的触发方式和保存范围见[采集规范](connector-protocol.md)。

## 账号授权

只有点「连接」才开始登录。服务方确认授权后，PersonOS 核验账号。首次同步成功才能确认具体资料可读。服务方的授权范围可能大于插件实际保存的内容。

| 插件 | 登录方式 | 采集范围与限制 |
| --- | --- | --- |
| Trello | 在浏览器登录 Atlassian 并授权 [Trello MCP](https://support.atlassian.com/trello/docs/connect-trello-to-ai-assistants-with-trello-mcp/) | 从已授权工作区查询本人参与的未归档卡片，最多 100 张。核对成员、活动和卡片详情，仅保留面板列出的字段。手动连接仍使用 API Key 和只读令牌。 |
| Lichess | 在浏览器同意读取训练记录 | 申请 puzzle:read，仅保存最近 50 次解题的摘要。 |
| Mastodon.social | 在浏览器确认本人账号 | 申请 profile 核验账号，读取公开原创帖时不附带令牌。只支持 mastodon.social。 |
| Microsoft 365 | 选择范围后在浏览器输入设备码 | 需要支持公共客户端流的 Entra 应用。客户端持有续期令牌，插件使用短期访问令牌。 |
| Google Workspace | 优先使用已配置的 Google Workspace CLI，必要时点「登录 Google」 | 重新登录会更改本机 CLI 的账号及授权范围，可能需要重新授权其他连接。核对主邮箱后，仍需为指定文件、空间或课程授予读取权限。 |
| Joplin | 在本机 Web Clipper 确认，也可以粘贴令牌 | 需启用端口 41184。令牌本身可能允许写入，插件只读指定笔记本。 |

浏览器登录的回调只在本机等待。若等待超时，回到面板重试。Trello、Lichess 和 Mastodon.social 在点击「允许采集」后才将凭据存入本机钥匙串。Google 登录由 CLI 管理。若已在浏览器批准后又取消采集，可在服务方的应用设置中撤销授权。

## 已授权工具与定时任务

普通程序可以直接写入 [`.posfeed` 文件](https://github.com/2049lab/personos-hub/tree/main/connectors/task-feed#中文指南)，由 Mac 上的「定时任务」采集器定期导入。脚本或应用自行完成上游账号的登录和授权，无需 Agent SDK。旧版云账号不会自动转换成后台采集权限。

[Gmail 与 Google 日历示例](https://github.com/2049lab/personos-hub/blob/main/connectors/task-feed/google.md)使用已登录的命令行客户端。邮件仅包含主题、发件人和收件时间。日历仅包含主日历近期日程的标题与开始时间。各来源分别授权，用户自行设置外部任务的频率。

## 管理与撤销

在「连接器」选择「管理云账号」。存在已连接或待授权的账号、已保存的登录信息，或已安装 Sayver 采集器时会显示这一菜单。

- 选择旧账号可以检查授权。支持预览的账号可以查看原有的样本，结果仅在详情页显示，不会自动写入时间线或记忆。
- 移除后，本机停止使用该连接，当前版本没有重新添加入口。移除共享登录的最后一个直连应用后，本机清除相应凭据。
- 「退出 Composio」清除托管登录及其关联，不影响独立直连账号。没有对应连接的残留登录信息也可以单独清除。完全撤回服务端授权还需在服务商或原授权平台操作。
- 旧版本只在进程中记录的待授权请求无法在重启后恢复。升级不会把这些请求视为已授权。

## Sayver 授权

[Sayver 持续同步](sayver-sync.md)使用独立的手机授权。安装采集器后，点「管理云账号 → Sayver 同步设置」选择同步范围。已有云账号的预览不会启动后台同步。撤销旧版云账号时，如需同时停止本机同步，请在同步设置中断开连接，并在手机端撤销对应授权。

## 开发和验证

[Hub 中的云服务定义](https://github.com/2049lab/personos-hub/tree/main/connectors/cloud-apps)按服务分别维护。兼容资源由 `providers.py` 生成，覆盖旧账号并包含一条仅供模拟测试的 Sayver 记录。公开发行时会移除测试记录。兼容资源的长度与可用采集器数量无关。

```sh
bash Scripts/prepare-hub.sh
python3 -IB Hub/connectors/cloud-apps/providers.py
bash Tests/run.sh --cloud
bash Tests/run.sh
```

这些检查使用模拟服务和临时资料库，覆盖目录生成、只读限制、历史账号移除、共享凭据清理及采集入口筛选。新增采集器需要单独说明具体记录、范围、触发条件、增量游标、重复处理和撤销行为，并提供可复现的测试。
