# PersonOS 第三方应用直连清单

2026-12-17 · Mac 开源版评估 · [当前实现](cloud-connectors.md) · [目录源文件](../Mac/Resources/CloudApps/catalog.json)

以下统计覆盖第三方目录的 158 项。另有 [Sayver SIT](cloud-connectors.md#sayver-授权) 使用预登记回调，合计 18 个直连入口。

**免预注册的 17 个入口已配置直连。** 可在「连接器 → 应用」的筛选菜单中勾选「仅看可直连」。后续若继续减少对托管平台的依赖，可先注册 Slack、GitHub、Microsoft、Google 四套应用，优先覆盖 Slack、GitHub、Outlook、OneDrive、Google Calendar，同时准备 Gmail 审核。

## 规模和工作量

| 路线 | 入口 | 项目方准备 | 普通用户 |
| --- | ---: | --- | --- |
| 厂商 MCP 支持自动注册 | 17 | 16 个服务已配置授权与只读预览，尚待真实账号验收 | 登录厂商，部分工作区需管理员同意 |
| Google 桌面应用 | 15 | 1 个生产项目起步，按产品启用 API，配置 OAuth 同意页和审核 | 选择账号，确认所需权限 |
| Microsoft 桌面应用 | 14 | 1 个 Entra 应用起步，设置账号类型、回调和委托权限 | 选择个人或组织账号，部分仅限特定租户或许可证 |
| 独立应用注册 | 6 | Slack、GitHub、GitLab、Dropbox、Zoom、Twitch 各注册一次 | 浏览器授权或确认设备码 |
| 优先按服务端方案评估 | 30 | 含 Zoho 系列 26 个入口，先评估后端保管密钥和运维成本 | 可由发行方代管，不要求普通用户提供密钥 |
| 仍需确认 | 76 | 核对公开客户端支持、资料范围、分发资格或客户配置 | 保留现有连接方式 |

**52 个入口有无需在安装包中共享机密的优先直连路径，其中 17 个已配置直连，35 个是新增候选。** 17 个 MCP 入口无需预先在开发者后台申请密钥。其余 35 个按 8 套生产应用注册估算。测试环境、平台政策、组织隔离或多种客户端类型可能需要额外注册。按入口去重，办公套件分别列产品，Jira 和 Confluence 共用一个服务。应用注册数量和开发工作量是两个不同的指标。

## 开源仓库怎么放凭据

| 内容 | 存放位置 |
| --- | --- |
| OAuth 逻辑、权限清单、回调路径、空白配置样例 | 公开仓库 |
| 桌面公开客户端的 client_id | 官方构建时注入，允许从安装包中读取。它标识应用，不能证明调用者身份。遵守厂商的发布规则 |
| client_secret、付费 API Key、签名私钥 | 需要时放在后端密钥管理服务。禁止进入仓库、应用包、日志或共享配置。即使通过 CI 注入再编进客户端，也能被提取 |
| 个人 access_token、refresh_token、用户自行提供的密钥 | 桌面直连时进用户自己的 macOS 钥匙串，按服务与账号隔离。断开时清理本机，另提供撤销授权入口 |
| PKCE 验证值和 OAuth state | 每次登录随机生成，校验回调后作废 |

官方发行版由项目方注册。第三方独立发行者配置自己的应用 ID、回调域名和后端，缺少配置时保留免预注册入口。源码可直接构建，不向用户索要项目方的 secret。客户端用系统浏览器、PKCE S256 和严格匹配的回调，设备码流程按平台规范实现。需要保密凭据的服务应由后端完成换票和必要的刷新，按用户隔离，避免开放任意 API 转发。[原生应用 OAuth 规范](https://www.rfc-editor.org/rfc/rfc8252#section-8.5) · [Google 凭据政策](https://developers.google.com/identity/protocols/oauth2/policies) · [Microsoft 公开客户端](https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-auth-code-flow)

## 先注册哪四个

1. [Slack](https://api.slack.com/apps) 创建 Slack App。在 OAuth & Permissions 开启 [PKCE](https://docs.slack.dev/authentication/using-pkce/)，登记桌面回调，使用用户权限 [channels:read](https://docs.slack.dev/reference/methods/conversations.list/)。首次只列公开频道名。桌面回调不能申请机器人权限。跨工作区需开启分发，公开商用发行前核对 [Marketplace 要求](https://docs.slack.dev/distribution/)。[Slack 官方 MCP](https://docs.slack.dev/ai/slack-mcp-server)另有准入要求，本方案走 Web API。
2. [GitHub](https://github.com/settings/developers) 注册 OAuth App，开启 [Device Flow](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow)，先验证公开仓库。不要默认申请完整 repo 权限。若要逐仓库授权，另评估 GitHub App。
3. [Microsoft Entra](https://entra.microsoft.com/) 注册一个支持所需账号类型的[桌面应用](https://learn.microsoft.com/en-us/entra/identity-platform/scenario-desktop-app-registration)，配置回调。先用 Microsoft Graph 委托权限 Mail.ReadBasic 和 Files.Read。按需请求权限。Power BI、Fabric、Dataverse 各有资源和授权要求，不能拿同一个 Graph 令牌跨服务访问。
4. [Google Cloud](https://console.cloud.google.com/) 配置品牌、受众、隐私政策、测试用户和 [Desktop app 客户端](https://developers.google.com/identity/protocols/oauth2/native-app)。先启用 Calendar API，Gmail 单独准备受限权限审核。按最小权限设计各次授权，Google 桌面授权不支持增量授权，不能假定前次授权自动合并。

**Gmail 的关键成本在审核。** 只看标题也涉及 [gmail.metadata 受限权限](https://developers.google.com/workspace/gmail/api/auth/scopes)。用 [labelIds=INBOX](https://developers.google.com/workspace/gmail/api/reference/rest/v1/users.messages/list) 列 ID，再按需取 Subject。metadata 权限下不能用 q 搜索。面向公众发布需核对[受限权限验证](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification)。若受限资料能经过第三方服务器，还要评估年度安全评估要求。首版让数据只在本机预览。Google Drive 先做用户选择的文件，全盘检索权限单独申请。

## 逐项清单

每项是建议先验证的最小操作。官方文档、授权元数据或待核对的目录资料附在应用名上。通过授权后还要逐项检查读取、刷新、撤销和异常提示。以下清单没有发出注册请求，没有登录真实账号。

### 免预注册的厂商 MCP · 17

读取厂商授权元数据，检查动态注册端点、公开客户端认证方式 none 和 S256。用 PersonOS 随包 SDK 读取线上元数据并在本机模拟注册，已验证可生成授权链接。未验证服务端是否接受 PersonOS 回调。仍需确认服务条款、管理员限制和具体工具。对支持的厂商也可提供一个公开 HTTPS 客户端描述文件，减少对动态注册的依赖。[MCP 授权规范](https://modelcontextprotocol.io/specification/latest/basic/authorization) · [Atlassian](https://developer.atlassian.com/cloud/rovo-mcp/guides/authentication-and-authorization/) · [ClickUp](https://developer.clickup.com/docs/connect-an-ai-assistant-to-clickups-mcp-server) · [monday.com](https://developer.monday.com/api-reference/docs/mcp-dynamic-client-registration)

| 应用与依据 | 注册方式 | 首次验证 |
| --- | --- | --- |
| [Notion](https://mcp.notion.com/.well-known/oauth-authorization-server) | 自动注册 | 已有直连。用测试账号检查最近页面和撤销授权。 |
| [Linear](https://mcp.linear.app/.well-known/oauth-authorization-server) | 自动注册 | 已有直连。保持 read 权限，验收任务标题。 |
| [Todoist](https://todoist.com/.well-known/oauth-authorization-server) | 自动注册 | 先读取项目名称，检验现有回调方式和只读权限。 |
| [ClickUp](https://mcp.clickup.com/.well-known/oauth-authorization-server) | 自动注册 | 先列工作区。支持公开客户端描述文件，可减少动态注册。 |
| [Airtable](https://airtable.com/.well-known/oauth-authorization-server/oauth2/v1) | 自动注册 | 先列可见的库，企业账号可能需要管理员允许。 |
| [Jira](https://mcp.atlassian.com/.well-known/oauth-protected-resource/v1/mcp/authv2) | 自动注册 | 用 Rovo MCP 查询项目，和 Confluence 共用服务，验证站点授权。 |
| [Confluence](https://mcp.atlassian.com/.well-known/oauth-protected-resource/v1/mcp/authv2) | 自动注册 | 用 Rovo MCP 查询空间，复用 Jira 的站点授权。 |
| [Trello](https://mcp.trello.com/.well-known/oauth-protected-resource/v1) | 自动注册 | 使用 Trello 专用端点，仅列看板，不能直接复用 Jira 令牌。 |
| [Attio](https://app.attio.com/.well-known/oauth-authorization-server) | 自动注册 | 列当前工作区中的对象名称，确认用户角色。 |
| [Contentful](https://mcp.contentful.com/.well-known/oauth-authorization-server) | 自动注册 | 先列空间，确认内容环境权限。 |
| [Sentry](https://mcp.sentry.dev/.well-known/oauth-authorization-server) | 自动注册 | 先列项目，核对组织与区域。 |
| [Typeform](https://api.typeform.com/.well-known/oauth-authorization-server) | 自动注册 | 只列问卷标题，避开答卷内容。 |
| [Productboard](https://mcp.productboard.com/.well-known/oauth-authorization-server) | 自动注册 | 读取可见的产品门户。 |
| [Gumroad](https://gumroad.com/.well-known/oauth-authorization-server) | 自动注册 | 通过官方 /muse/v1/mcp 端点读取商品列表，避开销售明细。 |
| [Calendly](https://calendly.com/.well-known/oauth-authorization-server) | 自动注册 | 先确认正式客户端允许的回调地址，再列可预约类型。 |
| [Monday](https://auth.monday.com/.well-known/oauth-authorization-server/mcp) | 自动注册 | 新客户端可能需客户管理员批准回调地址，先列工作区。 |
| [Stripe](https://access.stripe.com/.well-known/oauth-authorization-server/mcp) | 自动注册 | 仅列账号与组织名，排除资金操作。 |

### Google 共享应用注册 · 15

| 应用与依据 | 注册方式 | 首次验证 |
| --- | --- | --- |
| [Google Calendar](https://developers.google.com/workspace/calendar/api/auth) | Google Cloud | 开启 Calendar API，用 calendar.events.readonly 读取日程。 |
| [Google Tasks](https://developers.google.com/workspace/tasks/auth) | Google Cloud | 开启 Tasks API，用 tasks.readonly 读取清单。 |
| [Gmail](https://developers.google.com/workspace/gmail/api/auth/scopes) | Google Cloud | 仅取标题也涉及受限权限 gmail.metadata。用 INBOX 标签过滤，尽早准备审核。 |
| [Google Drive](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) | Google Cloud | 先用 drive.file 处理用户选定的文件。全盘文件名另需受限权限。 |
| [Google Docs](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) | Google Cloud | 先处理用户选定的文档，复用 Drive 的逐文件授权。 |
| [Google Sheets](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) | Google Cloud | 先处理用户选定的表格，复用 Drive 的逐文件授权。 |
| [Google Slides](https://developers.google.com/workspace/drive/api/guides/api-specific-auth) | Google Cloud | 先处理用户选定的演示文稿，复用 Drive 的逐文件授权。 |
| [Google Meet](https://developers.google.com/workspace/meet/api/guides/authenticate-authorize) | Google Cloud | 用 meetings.space.readonly 查看会议信息，核对账号资格。 |
| [Google Classroom](https://developers.google.com/workspace/classroom/guides/auth) | Google Cloud | 用 classroom.courses.readonly 列课程，学校可能限制应用。 |
| [Google Photos](https://developers.google.com/photos/support/updates) | Google Cloud | 用 Picker 让用户选照片，全量相册读取有产品限制。 |
| [YouTube](https://developers.google.com/youtube/v3/guides/auth/installed-apps) | Google Cloud | 开启 YouTube Data API，按需读取本人频道并控制配额。 |
| [Google Analytics](https://developers.google.com/analytics/devguides/config/admin/v1/quickstart) | Google Cloud | 开启 Analytics Admin API，用 analytics.readonly 列可见资源。 |
| [Google Search Console](https://developers.google.com/webmaster-tools/v1/how-tos/authorizing) | Google Cloud | 开启 Search Console API，用 webmasters.readonly 列出站点。 |
| [Google AdSense](https://developers.google.com/adsense/management/reference/rest/v2/accounts/list) | Google Cloud | adsense.readonly，只列用户已有的 AdSense 账号。 |
| [Google BigQuery](https://cloud.google.com/bigquery/docs/reference/rest/v2/datasets/list) | Google Cloud | bigquery.readonly，需指定有数据集查看权限的项目。不执行查询。 |

### Microsoft 共享应用注册 · 14

| 应用与依据 | 注册方式 | 首次验证 |
| --- | --- | --- |
| [Outlook](https://learn.microsoft.com/en-us/graph/api/user-list-messages?view=graph-rest-1.0) | Microsoft Entra | Mail.ReadBasic，只列邮件主题和时间。 |
| [OneDrive](https://learn.microsoft.com/en-us/graph/api/driveitem-list-children?view=graph-rest-1.0) | Microsoft Entra | Files.Read，列用户目录中的文件名。 |
| [Microsoft To Do](https://learn.microsoft.com/en-us/graph/api/todo-list-lists?view=graph-rest-1.0) | Microsoft Entra | Tasks.Read，列待办清单。 |
| [Microsoft OneNote](https://learn.microsoft.com/en-us/graph/api/onenote-list-notebooks?view=graph-rest-1.0) | Microsoft Entra | Notes.Read，列笔记本名称。 |
| [Microsoft Teams](https://learn.microsoft.com/en-us/graph/api/user-list-joinedteams?view=graph-rest-1.0) | Microsoft Entra | Team.ReadBasic.All，先列已加入团队，限组织用户。 |
| [Excel](https://learn.microsoft.com/en-us/graph/api/driveitem-list-children?view=graph-rest-1.0) | Microsoft Entra | Files.Read，先筛选工作簿文件名，单元格另评估。 |
| [Microsoft PowerPoint](https://learn.microsoft.com/en-us/graph/api/driveitem-list-children?view=graph-rest-1.0) | Microsoft Entra | Files.Read，先筛选演示文稿文件名。 |
| [Microsoft Word](https://learn.microsoft.com/en-us/graph/api/driveitem-list-children?view=graph-rest-1.0) | Microsoft Entra | Files.Read，先筛选文档文件名。 |
| [Microsoft Planner](https://learn.microsoft.com/en-us/graph/api/planneruser-list-tasks?view=graph-rest-1.0) | Microsoft Entra | Tasks.Read，限组织账号，列分配给自己的任务。 |
| [SharePoint](https://learn.microsoft.com/en-us/graph/api/site-search?view=graph-rest-1.0) | Microsoft Entra | 搜索站点涉及 Sites.Read.All，需评估组织授权。 |
| [Dynamics 365](https://learn.microsoft.com/en-us/power-apps/developer/data-platform/authenticate-oauth) | Microsoft Entra | Dataverse 按环境申请 user_impersonation。权限较宽，仅限有组织环境时试点。 |
| [Microsoft Bookings](https://learn.microsoft.com/en-us/graph/api/bookingbusiness-list?view=graph-rest-1.0) | Microsoft Entra | Bookings.Read.All，组织账号列预约业务。 |
| [Microsoft Power Bi](https://learn.microsoft.com/en-us/rest/api/power-bi/datasets/get-datasets) | Microsoft Entra | Dataset.Read.All，限具备权限的账号。单独申请 Power BI 资源令牌。 |
| [Microsoft Fabric](https://learn.microsoft.com/en-us/rest/api/fabric/core/workspaces/list-workspaces) | Microsoft Entra | Workspace.Read.All，列工作区。单独申请 Fabric 资源令牌。 |

### 逐家注册公开客户端 · 6

| 应用与依据 | 注册方式 | 首次验证 |
| --- | --- | --- |
| [Slack](https://docs.slack.dev/authentication/using-pkce/) | Slack | 注册 Slack App，开启 PKCE，登记桌面回调。只申请用户 channels:read，无机器人权限。跨工作区需开启分发。 |
| [GitHub](https://docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps) | GitHub | 注册 OAuth App，启用 Device Flow。先读公开仓库，私有仓库权限另评估。 |
| [GitLab](https://docs.gitlab.com/api/oauth2/) | GitLab | 在 GitLab.com 注册非保密应用，用 PKCE 和 read_api。私有实例另注册。 |
| [Dropbox](https://developers.dropbox.com/oauth-guide) | Dropbox | 创建 Scoped App，选择 PKCE，先读取文件元数据。核对上线额度。 |
| [Zoom](https://developers.zoom.us/docs/integrations/PKCE/) | Zoom | 打开 Public Client OAuth，使用公开客户端 ID 和 PKCE。公开分发另核对审核要求。 |
| [Twitch](https://dev.twitch.tv/docs/authentication/getting-tokens-oauth) | Twitch | 注册 Public 客户端，使用设备码授权。验证令牌刷新。 |

### 先评估项目方后端 · 30

这些是当前核实路径的保守设计，其他厂商接口或客户自管部署仍可另评估。特别注意 [Zoho 桌面换令牌](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html)同时要求 code_verifier 和 client_secret。支持 PKCE 本身并不保证可以省掉密钥。

| 应用与依据 | 注册方式 | 首次验证 |
| --- | --- | --- |
| [Zoho](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Analytics](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Bigin](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Billing](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Bookings](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Books](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho BugTracker](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Calendar](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Campaigns](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Cliq](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Creator](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Desk](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Expense](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Forms](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Inventory](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Invoice](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Mail](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Meeting](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho People](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Projects](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Recruit](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho SalesIQ](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Sheet](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Sign](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho WorkDrive](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Zoho Survey](https://www.zoho.com/developer/oauth/mobile-and-desktop-apps/get-access-token.html) | Zoho | 桌面换令牌文档同时要求 PKCE 和 client_secret。先用服务端保管密钥，按产品核对权限和数据中心。 |
| [Slackbot](https://docs.slack.dev/authentication/using-pkce/) | 项目方后端 | 机器人权限不能走 Slack 桌面 PKCE。单独设计服务端授权和机器人令牌保管。 |
| [Asana](https://developers.asana.com/docs/using-asanas-mcp-server) | 项目方后端 | 当前 MCP 授权元数据列出保密客户端认证。先核对应用注册和后端换令牌。 |
| [HubSpot](https://mcp.hubspot.com/.well-known/oauth-authorization-server) | 项目方后端 | 当前 MCP 元数据仅列 client_secret_post。用服务端换令牌，先核对注册流程。 |
| [Canva](https://www.canva.dev/docs/apps/mcp/access/) | 项目方后端 | 独立客户端先申请 Canva MCP 接入，核对回调与保密凭据要求。 |

### 需要进一步核实 · 76

保留这些应用的现有授权入口。标为「尚未定案」的只核实了目录资料，还没有足够的原厂文档支持直连承诺。

| 应用与依据 | 注册方式 | 首次验证 |
| --- | --- | --- |
| [Google Business Profile](https://developers.google.com/my-business/content/prereqs) | 需申请 | 项目需申请 Business Profile API 访问资格，获批后再评估。 |
| [Miro](https://mcp.miro.com/.well-known/oauth-authorization-server) | 逐安装注册 | 有动态注册接口，但授权元数据未声明 none。核实是否接受桌面客户端或每次安装单独签发凭据。 |
| [Figma](https://api.figma.com/.well-known/oauth-authorization-server) | 逐安装注册 | 有动态注册接口，但授权元数据未声明 none。核实是否接受桌面客户端或每次安装单独签发凭据。 |
| [Supabase](https://api.supabase.com/.well-known/oauth-authorization-server) | 逐安装注册 | 有动态注册接口，但授权元数据未声明 none。核实是否接受桌面客户端或每次安装单独签发凭据。 |
| [Hugging Face](https://huggingface.co/.well-known/oauth-authorization-server) | 逐安装注册 | 有动态注册接口，但授权元数据未声明 none。核实是否接受桌面客户端或每次安装单独签发凭据。 |
| [Servicem8](https://go.servicem8.com/.well-known/oauth-protected-resource/mcp) | 专项核对 | SDK 检查时资源地址不匹配。先向服务商确认正式端点。 |
| [Resend](https://resend.com/docs/mcp-server) | 专项核对 | 官方有托管 MCP，这次未获取可核实的注册元数据。 |
| [LinkedIn](https://learn.microsoft.com/en-us/linkedin/shared/authentication/authorization-code-flow-native) | 专项核对 | 原生 PKCE 需联系 LinkedIn 开通，先确认产品权限。 |
| [Zendesk](https://developer.zendesk.com/documentation/authentication/oauth-pkce/) | 专项核对 | 单个客户可用 PKCE。面向多个客户先确认全局 OAuth 应用资格。 |
| [Google Ads](https://developers.google.com/google-ads/api/docs/get-started/dev-token) | 专项核对 | 除 Google 登录外还需要开发者令牌。先确认开发者账号和配额。 |
| [Google Maps](https://developers.google.com/maps/api-security-best-practices) | 专项核对 | 先确定地图功能、计费和适用的密钥限制。 |
| [NotebookLM](https://docs.cloud.google.com/gemini/enterprise/notebooklm-enterprise/docs/api-notebooks) | 专项核对 | 先核对 NotebookLM 企业版和云项目授权。 |
| [Google Super](https://developers.google.com/people/api/rest/v1/people.connections/list) | 专项核对 | 目录聚合项。联系人可单独接 People API，申请 contacts.readonly。 |
| [Microsoft 365](https://learn.microsoft.com/en-us/entra/identity-platform/scenario-desktop-app-registration) | 专项核对 | 目录聚合项，优先复用个人邮件或文件的具体权限。 |
| [Discord](https://docs.composio.dev/toolkits/discord) | 尚未定案 | 先确认 服务器 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Aircall](https://docs.composio.dev/toolkits/aircall) | 尚未定案 | 先确认 团队 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Apaleo](https://docs.composio.dev/toolkits/apaleo) | 尚未定案 | 先确认 酒店 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Basecamp](https://docs.composio.dev/toolkits/basecamp) | 尚未定案 | 先确认 聊天室 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Bitbucket](https://docs.composio.dev/toolkits/bitbucket) | 尚未定案 | 先确认 工作区 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Boldsign](https://docs.composio.dev/toolkits/boldsign) | 尚未定案 | 先确认 文档 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Box](https://docs.composio.dev/toolkits/box) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Cal](https://docs.composio.dev/toolkits/cal) | 尚未定案 | 先确认 日程类型 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Capsule CRM](https://docs.composio.dev/toolkits/capsule_crm) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Crowdin](https://docs.composio.dev/toolkits/crowdin) | 尚未定案 | 先确认 项目 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Dart](https://docs.composio.dev/toolkits/dart) | 尚未定案 | 先确认 任务 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Daytona](https://docs.composio.dev/toolkits/daytona) | 尚未定案 | 先确认 沙箱 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Dialpad](https://docs.composio.dev/toolkits/dialpad) | 尚未定案 | 先确认 受众 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Discord Bot](https://docs.composio.dev/toolkits/discordbot) | 尚未定案 | 先确认 服务器 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Dub](https://docs.composio.dev/toolkits/dub) | 尚未定案 | 先确认 链接 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Eventbrite](https://docs.composio.dev/toolkits/eventbrite) | 尚未定案 | 先确认 组织 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Exist](https://docs.composio.dev/toolkits/exist) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Facebook](https://docs.composio.dev/toolkits/facebook) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Fathom](https://docs.composio.dev/toolkits/fathom) | 尚未定案 | 先确认 会议 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Freeagent](https://docs.composio.dev/toolkits/freeagent) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [FreshBooks](https://docs.composio.dev/toolkits/freshbooks) | 尚未定案 | 先确认 企业 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Gong](https://docs.composio.dev/toolkits/gong) | 尚未定案 | 先确认 工作区 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Gorgias](https://docs.composio.dev/toolkits/gorgias) | 尚未定案 | 先确认 团队 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Greenhouse](https://docs.composio.dev/toolkits/greenhouse) | 尚未定案 | 先确认 职位 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Harvest](https://docs.composio.dev/toolkits/harvest) | 尚未定案 | 先确认 项目 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [HighLevel Location](https://docs.composio.dev/toolkits/highlevel_location) | 尚未定案 | 先确认 日历 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Instagram](https://docs.composio.dev/toolkits/instagram) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Intercom](https://docs.composio.dev/toolkits/intercom) | 尚未定案 | 先确认 常用回复 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Kit](https://docs.composio.dev/toolkits/kit) | 尚未定案 | 先确认 广播 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Linkhut](https://docs.composio.dev/toolkits/linkhut) | 尚未定案 | 先确认 书签 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Mailchimp](https://docs.composio.dev/toolkits/mailchimp) | 尚未定案 | 先确认 邮件列表 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Meta Ads](https://docs.composio.dev/toolkits/metaads) | 尚未定案 | 先确认 广告账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Moneybird](https://docs.composio.dev/toolkits/moneybird) | 尚未定案 | 先确认 账套 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Mural](https://docs.composio.dev/toolkits/mural) | 尚未定案 | 先确认 工作区 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Omnisend](https://docs.composio.dev/toolkits/omnisend) | 尚未定案 | 先确认 营销活动 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [PagerDuty](https://docs.composio.dev/toolkits/pagerduty) | 尚未定案 | 先确认 事件 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Pinterest](https://docs.composio.dev/toolkits/pinterest) | 尚未定案 | 先确认 图板 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Pinterest Ads](https://docs.composio.dev/toolkits/pinterest_ads) | 尚未定案 | 先确认 广告账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Pipedrive](https://docs.composio.dev/toolkits/pipedrive) | 尚未定案 | 先确认 销售流程 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Prisma](https://docs.composio.dev/toolkits/prisma) | 尚未定案 | 先确认 项目 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Pushbullet](https://docs.composio.dev/toolkits/pushbullet) | 尚未定案 | 先确认 会话 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [QuickBooks](https://docs.composio.dev/toolkits/quickbooks) | 尚未定案 | 先确认 公司 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Reddit](https://docs.composio.dev/toolkits/reddit) | 尚未定案 | 先确认 通知 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Reddit Ads](https://docs.composio.dev/toolkits/reddit_ads) | 尚未定案 | 先确认 我的资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Roam](https://docs.composio.dev/toolkits/roam) | 尚未定案 | 先确认 会议 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Salesforce](https://docs.composio.dev/toolkits/salesforce) | 尚未定案 | 先确认 应用 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Shippo](https://docs.composio.dev/toolkits/shippo) | 尚未定案 | 先确认 物流账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Splitwise](https://docs.composio.dev/toolkits/splitwise) | 尚未定案 | 先确认 支出分类 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Square](https://docs.composio.dev/toolkits/square) | 尚未定案 | 先确认 商家 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Stack Exchange](https://docs.composio.dev/toolkits/stack_exchange) | 尚未定案 | 先确认 关联账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Ticketmaster](https://docs.composio.dev/toolkits/ticketmaster) | 尚未定案 | 先确认 活动 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Ticktick](https://docs.composio.dev/toolkits/ticktick) | 尚未定案 | 先确认 项目 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [TikTok Ads](https://docs.composio.dev/toolkits/tiktok_ads) | 尚未定案 | 先确认 广告账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Timely](https://docs.composio.dev/toolkits/timely) | 尚未定案 | 先确认 账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [WakaTime](https://docs.composio.dev/toolkits/wakatime) | 尚未定案 | 先确认 目标 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Webex](https://docs.composio.dev/toolkits/webex) | 尚未定案 | 先确认 团队 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [WhatsApp](https://docs.composio.dev/toolkits/whatsapp) | 尚未定案 | 先确认 商务账号消息模板 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Wrike](https://docs.composio.dev/toolkits/wrike) | 尚未定案 | 先确认 账号 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Yandex](https://docs.composio.dev/toolkits/yandex) | 尚未定案 | 先确认 音乐类型 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [YNAB](https://docs.composio.dev/toolkits/ynab) | 尚未定案 | 先确认 预算名称 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |
| [Zeplin](https://docs.composio.dev/toolkits/zeplin) | 尚未定案 | 先确认 项目 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。可再评估用户自备 API Key。 |
| [Blackbaud](https://docs.composio.dev/toolkits/blackbaud) | 尚未定案 | 先确认 账号资料 对应的官方 API 是否支持公开客户端，以及能否向其他账号分发。 |

## 截图中的额外需求

- [Google Contacts](https://developers.google.com/people/api/rest/v1/people.connections/list) 可以在 Google 项目中启用 People API，单独申请 contacts.readonly。当前目录借 Google Super 提供联系人能力，没有把它再算一个入口。
- [X](https://docs.x.com/fundamentals/authentication/oauth-2-0/authorization-code) 可另申请原生公开客户端并使用 PKCE。先核对 API 成本和可用权限。X 未列入 158 项。
- [Front](https://dev.frontapp.com/docs/mcp-server) 的自定义 MCP 客户端需要 ID 和 secret。建议由后端换令牌。Front 未列入 158 项。
