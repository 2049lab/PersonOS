# 云端应用

公开版提供 158 个应用，其中 17 个支持直连。下文的 Sayver 测试连接器仅在开发者显式设置可信的 `PERSONOS_SAYVER_HOST` 后参与构建。发行包不包含该入口。

在「连接器 → 应用」搜索应用，或在筛选菜单中勾选「仅看可直连」。点「连接」，按浏览器提示授权。回到 PersonOS，点「预览」。用 Gmail 能看收件箱邮件标题，用 Slack 能看公开频道名。预览只在详情页显示，不自动同步到时间线、写入记忆或发给聊天模型。

| 连接方式 | 用户要做什么 | 授权与数据经过哪里 |
| --- | --- | --- |
| Sayver（SIT） | 用已登录测试环境的 Sayver 扫码，核对确认码并允许读取 | 直连 Sayver MCP，事件和待办只读 |
| 其他 17 个直连应用 | 直接登录服务商并授权。用户无需自备 API Key | 厂商 MCP 服务及其授权平台。Jira 和 Confluence 共用 Atlassian 登录，分别开启 |
| Gmail、Slack 等 | 首次登录 Composio，再授权所选应用。可能复用此前已授权的账号 | [Composio Connect](https://docs.composio.dev/docs/composio-connect) 处理授权、连接检查和预览请求。用户使用自己的账号，服务条款、额度和可用性由平台决定 |

## 聊天中使用

在侧栏「连接器 → 应用」管理已连接的应用。选择模型供应商（由内置 OpenCode 驱动）后，可以直接在聊天里询问可用的应用和查询范围。已连接的账号无需重新配置。本机 Agent 继续使用各自的工具。测试模型连接时不提供应用列表。

| 提问 | 聊天能做什么 |
| --- | --- |
| 你能访问我的 Gmail 了吗？ | 查看本机最近确认的连接状态和当前可用功能，不读取邮件。实际查询时才校验远端连接。 |
| 查收件箱最近 3 封未读邮件，总结第一封 | 搜索 Gmail，返回标题、发件人、时间和可用摘要。每次最多 10 封。需要正文时，只能按本轮搜索命中的邮件 ID 取单封文本，最多 6000 字符，不返回附件。 |
| 昨天 Sayver 里的方案会还有什么没做完？ | 按上海日期搜索已发布的录音事件，按需读取本轮命中的事件摘要和关联待办。也可以按未完成、已完成或全部查询录音待办。 |
| 列出 Slack 公开频道、Jira 项目 | 按当前连接方式运行应用详情中列出的只读查询。遇到多个站点或账号时可继续指定。 |

每轮向当前模型提供应用名称和可查询范围。首次读取某个应用时，Mac 会显示接收结果的供应商和模型。可拒绝、仅允许本轮，或允许本次聊天后续读取。在「设置 → 模型与回复 → 回复偏好」选择「下次读取云端应用前重新询问」可随时撤销。结束本次问答、锁定应用、切换模型或更改连接都会使之前的读取许可失效。已连接但没有预览的应用只提供状态。聊天不能发信、修改、删除或自行授权。

允许后，查询结果会进入模型上下文，可能随本次问答继续使用。收起已完成的问答或变更连接后，下次提问不会续用原会话。移除连接无法撤回已经发给模型的内容。在「审计 → 访问记录」中搜索应用名，可查看读取请求。此处不保存邮件正文和搜索词。在「授权 → 访问权限」关闭「外部资料分析」可暂停聊天读取云端应用。

### Sayver 授权

在「连接器 → 应用 → Sayver」点「连接」。浏览器显示五分钟有效的二维码，用 iPhone 相机扫码，在已登录 SIT 的 Sayver 中确认。**这次 SIT 联调的手机授权页和授权记录显示「Codex」。** 只有在你刚从 PersonOS 发起连接、两端核对码相同且权限限于事件和待办时，才点「允许读取」。返回 Mac 查看结果。授权随原登录会话失效，最长 7 天。移除本机连接会清除 Mac 上的令牌。在 Sayver 的「设置 → 账号 → 外部助手授权」中可撤销服务端授权。

- 详情页只预览前 10 条未完成待办。连接和检查只核对可用工具，不查询个人内容。
- 聊天可按日期和关键词搜索事件，每次最多 31 天、20 条。读取详情仅接受本轮搜索返回的引用，最多 6000 字摘要和 20 条关联待办。单独查待办按状态返回至多 30 条，没有日期筛选。结果有截断时保留标记。无法访问音频、逐字稿或执行写入。
- SIT 通过固定的回环地址识别应用。当前使用已登记的 `http://127.0.0.1:51892/callback`，注册请求仍声明 PersonOS，服务端返回的名称须匹配目录的 `consentName`。PersonOS 独立注册、扫码和保存令牌，不读取 Codex 的凭据。不要与 Codex 同时发起登录。
- 切换独立回调时，在 `PC_MCP_OAUTH_CLIENTS` 增加 `"personos":{"name":"PersonOS","redirect_uri":"http://127.0.0.1:9011/callback"}`，保留其他客户端。把目录的 `callbackPort` 改为 9011 并移除 `consentName`，重新构建，清除旧登录并重新扫码。仅首次扫码时监听此端口。MCP 路径为 `/v1/mcp`，只申请 `events:read` 和 `todos:read`。

## 直连应用

| 应用 | 点击预览后读取 | 额外说明 |
| --- | --- | --- |
| Sayver（SIT） | 未完成的录音待办 | 用已登录同一环境的 Sayver 扫码 |
| Notion、Linear | 最近查看的页面、任务 | Linear 只请求 read |
| Todoist、ClickUp、Trello | 项目、空间、看板 | Todoist 官方服务声明 data:read_write，客户端只执行读取操作 |
| Jira、Confluence | 项目、空间 | 可访问多个站点时先选择站点，再预览。仅移除一个连接时保留另一个的登录 |
| Airtable、Attio、Contentful | 数据库、对象类型、空间 | 范围由用户在厂商处的权限决定 |
| Calendly、Typeform | 可预约的会议类型、表单标题 | 先确认当前 Calendly 用户或 Typeform 账号，多账号可选 |
| monday.com、Productboard | 工作区、产品门户 | monday.com 管理员可能需要先批准新客户端 |
| Sentry、Stripe、Gumroad | 组织、账户与组织、商品 | Stripe 不查询余额，不执行交易 |

已有的 Composio 连接会继续使用原授权。详情页点「改用直连」，成功后切换。失败或取消时保留原连接。新的直连请求失败时不会自动转交给托管服务。切换不会撤销上游原有的 Composio 授权。

**授权前请检查权限。** PersonOS 只调用目录中预先选好的查询。服务商可能返回比界面显示更多的资料，托管平台也可能留存请求。[Gmail](https://docs.composio.dev/toolkits/gmail) 授权可能包括完整邮箱访问权。[Google Super](https://docs.composio.dev/toolkits/googlesuper) 的联系人预览只请求姓名，但授权可能涉及邮箱、云盘和日历。[Slack](https://docs.composio.dev/toolkits/managed-auth#slack-managed-apps) 有工作区审批和调用频率限制。

「已连接」记录最近确认过的状态，点「检查连接」可以刷新。移除托管应用会清除本机关联，退出 Composio 会删除本机托管登录。移除同一服务的最后一个直连应用会清除该服务的本机令牌。如需彻底撤销授权，请同时在授权平台和来源应用的账号设置中解除绑定。

## 覆盖与验证

[随包目录](../Mac/Resources/CloudApps/catalog.json) 收录 159 个授权入口。Sayver 直连 SIT，其余 158 个来自 [Composio 托管 OAuth 清单](https://docs.composio.dev/toolkits/managed-auth)，其中 17 项默认使用厂商直连。按工具包区分，Slack 和 Slack Bot 各占一个入口。目录可离线搜索。155 项配置了只读预览，Blackbaud、Google Maps、Google Slides 和 Zoho Survey 仅检查授权。预览需要有相应数据和权限，部分服务限企业账号。[X](https://docs.composio.dev/toolkits/twitter) 需要自有开发者应用。[Front](https://dev.frontapp.com/docs/mcp-server) 可以在 ChatGPT 目录内授权，第三方客户端还得自备 OAuth 应用和密钥。这两项暂未收录。

已读取 17 个直连服务和 Composio 的公开授权配置。用模拟服务验证了目录、请求参数传递、回调、令牌复用、结果提取和移除。真实账号授权及服务端返回仍需逐项验收。工具包支持托管 OAuth 也不保证共享 MCP 服务向每个账号提供同等权限。

## 为什么这样接

开放源码的客户端可以共用一套 MCP 授权逻辑。厂商支持动态注册时直连，其他应用借托管平台免去开发者配置。客户无需自己注册 Slack App、创建 Google Cloud 项目或复制 API 密钥。托管服务独立运营，开源仓库不包含其服务端。所有本机功能都能独立使用。

[Slack 官方 MCP](https://docs.slack.dev/ai/slack-mcp-server) 需要预注册应用。想把 Slack 和 Gmail 也做成只登录原厂的体验，需要项目方持有并维护相应的应用注册。客户端源码和安装包都不应包含可复用的开发者密钥。

| 项目 | 具体做法 | 适合复用的部分 |
| --- | --- | --- |
| [Orca](https://github.com/stablyai/orca/blob/main/docs/site/content/docs/bots/connectors.mdx) | Slack、GitHub 等通过 Orca Cloud，Google 从桌面直连，更多应用接 [Composio](https://github.com/stablyai/orca/blob/main/src/main/composio/composio-api.ts) | 让常用应用保留专门入口，其余共用授权平台 |
| [T3 Code](https://github.com/pingdotgg/t3code/blob/main/apps/web/src/components/settings/McpServerDialog.tsx) | 可接本地命令或远程 MCP，支持动态注册和手动配置客户端，也能[发现已有配置](https://github.com/pingdotgg/t3code/blob/main/apps/server/src/mcp/AgentMcpServers.ts) | 让客户端处理 OAuth，用户只操作授权页 |
| [Hermes](https://github.com/NousResearch/hermes-agent/blob/main/apps/docs/content/en/user-guide/skills/google-workspace.md) | Google Workspace 可以通过 Portal 登录，也可自备凭据运行 gws | 把托管和自管方式放进[同一连接器目录](https://github.com/NousResearch/hermes-agent/blob/main/apps/desktop/src/app/capabilities/connectors/data/join.ts) |
| [OpenClaw](https://docs.openclaw.ai/tools) | [Slack 渠道](https://docs.openclaw.ai/channels/slack/setup) 需要 Slack App，[Gmail 通知](https://docs.openclaw.ai/cli/webhooks) 需要额外配置，[ClawHub](https://docs.openclaw.ai/clawhub/quickstart) 也展示了 Composio 插件 | 区分消息渠道、第三方工具和技能，分别统计 |
| [OpenCode](https://opencode.ai/docs/mcp-servers)、[Goose](https://block.github.io/goose/index.html)、[LibreChat](https://www.librechat.ai/docs/features/mcp) | 以 MCP 扩充工具。OpenCode 和 LibreChat 可在需要时发起 OAuth | 共用一个协议客户端，减少每个应用单独适配的工作 |
| [Activepieces](https://github.com/activepieces/activepieces/tree/main/packages/pieces/community)、[Onyx](https://github.com/onyx-dot-app/onyx/tree/main/backend/onyx/connectors) | 前者封装动作和触发器，后者侧重资料读取与索引 | 将来需要自管单个应用时，先核对对应目录的[许可范围](https://github.com/activepieces/activepieces/blob/main/LICENSE)和[依赖](https://github.com/onyx-dot-app/onyx/blob/main/LICENSE) |

[ChatGPT 应用](https://help.openai.com/en/articles/11487775-connectors-in-chatgpt)、[MCP 注册表](https://github.com/modelcontextprotocol/registry/blob/main/docs/modelcontextprotocol-io/about.mdx)、[Composio 工具包](https://docs.composio.dev/toolkits)的计数口径各异。判断接入效果时分别记录可授权、可完成具体查询、真实账号通过三项。

[Orca](https://github.com/stablyai/orca/blob/main/LICENSE)、[T3 Code](https://github.com/pingdotgg/t3code/blob/main/LICENSE)、[Hermes](https://github.com/NousResearch/hermes-agent/blob/main/LICENSE) 和 [OpenClaw](https://github.com/openclaw/openclaw/blob/main/LICENSE) 的主仓库均采用 MIT 许可证。复制实质代码时保留版权和许可声明，另行核对依赖、第三方插件和在线服务条款。使用这些项目的代码仍需解决各平台的授权。

[Pipedream Connect](https://pipedream.com/docs/connect/managed-auth/connect-link) 也支持托管授权链接和[应用配置覆盖](https://pipedream.com/docs/connect/managed-auth/app-overrides)。选用前需核对[服务可用性](https://pipedream.com/docs/service-restoration)和[组件仓库的商用限制](https://github.com/PipedreamHQ/pipedream/blob/master/LICENSE)。本项目没有复制第三方应用的实现。

## 维护

[Mac 端](../Mac/App/CloudConnections.swift) 按服务分开保存钥匙串凭据。独立的 [MCP 进程](../Mac/Pico/cloud.mjs) 使用随包 Node 和 [TypeScript SDK](https://github.com/modelcontextprotocol/typescript-sdk) 做动态注册、PKCE、回调和令牌刷新。凭据只通过管道传递。托管连接使用固定的应用标识，预览工具和参数来自随包目录，远端搜索结果不能选择执行动作。

[ChatConnectors](../Mac/Insights/ChatConnectors.swift) 每轮从已连接应用生成受限的 [OpenCode MCP 工具](https://opencode.ai/docs/mcp-servers/)。[本机桥接](../Mac/Pico/bridge.mjs) 等待 Mac 核验参数与权限，收到筛选后的结果再交给模型。凭据只在 Mac 和独立的连接器进程之间传递。通用读取仅使用随包目录预设的预览请求，[Gmail](../Mac/Pico/gmail.mjs) 另有搜索和单封读取。[Sayver](../Mac/Pico/sayver.mjs) 限定三个只读工具，[本轮引用](../Mac/Insights/SayverRead.swift)将事件和录音标识留在本机。云端内容仅作资料，读取后本轮不能再发起本机操作。

新增托管应用时，先查公开的授权方式和工具参数，在目录填入 slug、名称、预览说明、工具和最小参数。直连服务需另外核对 MCP 主机、完整路径、授权主机、权限和回调。平台提供的工具列表只能确认预设查询是否可用。工具分页、站点与账号选择在 [direct.mjs](../Mac/Pico/direct.mjs) 处理。

### 连接器图标

[云端图标](../Mac/Resources/CloudApps/Icons)随应用打包，文件名与 `catalog.json` 的 slug 一致。浏览目录时不请求网络。普通构建会运行 `python3 Scripts/prepare-cloud-icons.py --check`，缺图时列出对应的 slug。

新增应用后，安装 librsvg 并运行 `python3 Scripts/prepare-cloud-icons.py`。脚本只补缺失或损坏的 PNG。检查小尺寸下的辨识度后，将图标和目录一起纳入版本管理。更新已有图标时，先移走相应文件再运行。

- Sayver 使用 iOS 项目随附的 SayverIcon 图标，随包提供。
- 默认按 slug 从 [Composio](https://docs.composio.dev/toolkits/gmail) 取图，例如 [Gmail](https://logos.composio.dev/api/gmail)。脚本在本机把 SVG 渲染为最长边 96 像素的 PNG。
- 多个产品共用母品牌标志、图中带整行文字或有大块底色时，在[维护脚本](../Scripts/prepare-cloud-icons.py)中指定 [SVG Logos](https://github.com/gilbarbara/logos) 或厂商的独立图标，例如 [Zoho Meeting](https://www.zohowebstatic.com/sites/zweb/images/producticon/meeting.svg)。
- 本机 Agent 和 ChatGPT 从 [AgentIcons](../Mac/Resources/AgentIcons) 读取。ChatGPT 使用 [Lobe Icons 1.97.0 的 OpenAI 标志](https://unpkg.com/@lobehub/icons-static-svg@1.97.0/icons/openai.svg)，[许可声明](../Mac/Resources/AgentIcons/LobeIcons-LICENSE)随应用分发。品牌标志用于标识对应服务。

### 验证

```sh
Tests/run.sh --cloud
Tests/run.sh --pico
Tests/run.sh
Tests/run.sh --tabs
```

签名构建完成后，可选运行 `.build/PersonOS.app/Contents/Helpers/pico-node --use-system-ca Tests/CloudDiscovery.mjs`。此检查只向厂商发起公开授权元数据 GET，在本机模拟客户端注册并拦截浏览器跳转。

真实账号验收时，使用空白测试账号，从未连接开始，分别检查同意、取消、重启、预览、撤销、重新授权。确认 Gmail 只显示标题，Slack 不展示私聊或私密频道，移除后不能直接预览。不要将真实凭据或返回内容提交到仓库。
