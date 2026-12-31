# Google 桌面授权

这份说明供构建 Mac 客户端的维护者使用。用户按[账号连接指南](cloud-connectors.md#google)在系统浏览器授权，无需安装命令行工具或自建 Google 项目。

## 配置发行版

1. 在 Google Cloud 为 PersonOS 创建项目，开发和生产环境分开。启用 Calendar、Tasks、People、Gmail、Drive、Sheets 和 Google Picker API。配置应用品牌、受众、支持邮箱和隐私政策。
2. 创建「桌面应用」类型的 [OAuth 客户端](https://developers.google.com/identity/protocols/oauth2/native-app)，下载带有 `installed` 节点的 JSON。将它放在仓库外，在构建环境中用 `PERSONOS_GOOGLE_DESKTOP_JSON` 指向该文件。构建时从中读取 `client_id` 和可选的 `client_secret`，写入应用的 `PersonOSGoogleClientID` 和 `PersonOSGoogleClientSecret`。未配置有效客户端 ID 的版本隐藏 Google 入口。
3. 将下面的权限与实际启用的功能逐项核对。在 Google Cloud 提交相应的[敏感权限审核](https://developers.google.com/identity/protocols/oauth2/production-readiness/sensitive-scope-verification)及[受限权限审核](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification)，提供权限理由、演示和数据处理说明。外部应用的[测试模式](https://support.google.com/cloud/answer/15549945?hl=en)最多添加 100 名测试用户，这些服务的授权在 7 天后失效。组织管理员仍可限制访问。

桌面应用属于公开客户端，安装包里的字段可以被读取。连接使用随机 `state` 和 PKCE S256。不要将 OAuth 凭据提交到公开仓库，也不要使用其他产品的客户端。[Google OAuth 政策](https://developers.google.com/identity/protocols/oauth2/policies)

## 各服务申请的权限

下表省略 `https://www.googleapis.com/auth/` 前缀。除云端硬盘外，每次只针对一项服务申请业务权限，另用 `openid` 和 `email` 获取已核实的账号标识与邮箱。

| 服务 | 权限 | 用途 |
| --- | --- | --- |
| [日历](https://developers.google.com/workspace/calendar/api/auth) | `calendar.calendarlist.readonly`、`calendar.events.readonly` | 选择日历并读取日程 |
| [Tasks](https://developers.google.com/workspace/tasks/reference/rest/v1/tasks/list) | `tasks.readonly` | 选择清单并读取任务 |
| [通讯录](https://developers.google.com/people/api/rest/v1/people.connections/list) | `contacts.readonly` | 选择并读取联系人 |
| [Gmail](https://developers.google.com/workspace/gmail/api/auth/scopes) | `gmail.metadata` | 读取邮件头与标签，无法读取正文和附件。即使只读邮件头也属于受限权限 |
| [云端硬盘](https://developers.google.com/workspace/drive/picker/guides/desktop-mobile-picker) | `drive.file` | 在独立的 Google Picker 流程中选择至多 10 个文档、表格或幻灯片。授权允许修改相应文件，PersonOS 只执行读取 |

桌面 Picker 要求单独使用 `drive.file`。PersonOS 通过 [Drive about.get](https://developers.google.com/workspace/drive/api/reference/rest/v3/about/get) 获取账号和用户权限 ID，不列举整个硬盘。文档和幻灯片通过 Drive 导出文本，表格通过 Sheets API 读取。

## 回调、刷新与撤销

每次授权只在本机 `127.0.0.1` 的随机端口等待，最长 3 分钟。重新打开浏览器会继续同一请求。回调要匹配地址、路径和本次状态，取消或超时后关闭端口、清除待打开的链接。

客户端直接向 Google 换取令牌，核对实际权限和账号。每个本机资料库、每项服务分别在 Mac 钥匙串保存授权。后台刷新不会打开浏览器。重新授权时只接受同一账号，要更换账号请先断开该项。

「断开连接」只清除当前服务在本机的凭据。要从 Google 撤销访问，在[账号的第三方连接](https://myaccount.google.com/connections)中移除 PersonOS。Google 的[撤销规则](https://developers.google.com/identity/protocols/oauth2/native-app#tokenrevoke)会影响同一账号为该项目授予的其他服务。

## 发布前检查

- 区分授权链路和后续数据使用。桌面端直接登录仍须审核申请的权限。若服务器能够接触受限数据，需按 Google 要求进行年度独立安全评估。核实远程查询、同步和模型处理是否能取得数据或衍生内容，遵守 [Workspace 数据政策](https://developers.google.com/workspace/workspace-api-user-data-developer-policy)及[模型使用限制](https://support.google.com/cloud/answer/13463817?hl=en)。
- 独立测试使用本机回环、模拟 Google 响应和内存凭据库。它覆盖拒绝、超时、回调校验、权限缩减、账号变更、令牌刷新与本机断开。发行前仍需用自己的测试项目检查真实登录、文件选择和撤销。
