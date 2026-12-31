# Mac 账号连接与管理

默认构建不带账号凭据。[邮件与通讯录](connector-preferences.md#邮件与通讯录)使用 Mac 系统权限。GitHub 和 1Password 由 Mac 客户端提供，刷新 Hub 目录不会开启它们。

## GitHub

仅当 Mac 检测到可信的本机 GitHub CLI（`gh`）及钥匙串中的登录记录时才显示 GitHub。同步使用 CLI 已登录的 GitHub.com 账号，无需向 PersonOS 粘贴令牌。最多选择 8 个仓库，每次检查其中最近更新的至多 100 条与你有关的议题和拉取请求，包括评审请求。保存标题、状态、更新时间和原文链接等信息。

## 1Password

1. 安装官方 1Password 8 桌面应用和 1Password CLI（`op`）。支持 `~/.local/bin/op`、`/usr/local/bin/op` 和 Homebrew 安装。在 1Password 的「设置 → 开发者」中开启[与 1Password CLI 集成](https://www.1password.dev/cli/app-integration)。
2. 在「连接器 → 本地与自动化 → 1Password」打开 PersonOS 官方采集器，或直接搜索「1Password」。选择账号和保险库，勾选登录项目并确认保存。可以从多个保险库添加项目。
3. 在采集器内搜索已保存的标题，点选项目回到 1Password 打开。可手动修改选择或刷新标题，不会后台刷新。

**标题也可能包含敏感信息。** 1Password 按账号授权，字段限制由 PersonOS 执行。只有你主动操作时，采集器才会列出账号、保险库或[所选保险库中的登录项目](https://www.1password.dev/cli/reference/management-commands/item#item-list)。它只解析登录项目的标题和定位标识，丢弃列表中的其他元数据，不请求项目详情，不读取密码、验证码或备注。

所选标题和定位标识只保存在本机钥匙串的独立条目中，不进入通用资料库、AI 或设备同步。偏好设置只记录是否已连接。断开连接只删除本机索引，原项目仍在 1Password 中。

### 1Password 私人链接

「设置 → 隐私 → 1Password 私人链接」与采集器相互独立。在 1Password 中选择「复制私人链接」，回到 PersonOS 填写别名，点「粘贴私人链接」和「添加」。请勿填写密码或粘贴公开分享链接。别名和链接仅存于本机钥匙串，移除链接会保留原项目。

## 管理与撤销

Mac 版已移除 Google 直连。打开资料库时，PersonOS 会清理该库已保存的直连设置及对应的本机授权，保留已同步的记录。此操作不会撤销 Google 账号端的授权。

旧版云账号仅供管理和预览，不能新建。浏览器剪藏通过[本机扩展](local-mac.md#浏览器剪藏)单独启用。

[已移出默认市场的插件](connector-protocol.md#removed-from-the-default-market)仍可在「已安装」中管理或卸载，已有记录仍在本机。自行配置的外部作业需另行停用。

在「连接器」选择「管理云账号」。存在已连接或待授权的账号、已保存的登录信息，或已安装 Sayver 采集器时会显示这一菜单。

- 选择旧账号可以检查授权。支持预览的账号可以查看原有的样本，结果仅在详情页显示，不会自动写入时间线或记忆。
- 移除后，本机停止使用该连接，当前版本没有重新添加入口。移除共享登录的最后一个直连应用后，本机清除相应凭据。
- 「退出 Composio」清除托管登录及其关联，不影响独立直连账号。没有对应连接的残留登录信息也可以单独清除。完全撤回服务端授权还需在服务商或原授权平台操作。
- 旧版本只在进程中记录的待授权请求无法在重启后恢复。升级不会把这些请求视为已授权。

## Sayver 授权

已单独安装 [Sayver 同步工具](sayver-sync.md)的用户，可在「管理云账号 → Sayver 同步设置」调整范围或断开同步。旧版云账号的预览和手机授权彼此独立。需要撤销手机授权时，请在手机端操作。

## 开发和验证

[Hub 中的云服务定义](https://github.com/2049lab/personos-hub/tree/main/connectors/cloud-apps)按服务分别维护。兼容资源由 `providers.py` 生成，覆盖旧账号并包含一条仅供模拟测试的 Sayver 记录。公开发行时会移除测试记录。兼容资源的长度与可用采集器数量无关。

```sh
bash Scripts/prepare-hub.sh
python3 -IB Hub/connectors/cloud-apps/providers.py
bash Tests/run.sh --cloud
bash Tests/run.sh
```

这些检查使用模拟服务和临时资料库，覆盖目录生成、只读限制、历史账号移除、共享凭据清理及采集入口筛选。新增采集器需要单独说明具体记录、范围、触发条件、增量游标、重复处理和撤销行为，并提供可复现的测试。
