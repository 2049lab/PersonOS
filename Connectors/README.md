# 用 AI 接入 PersonOS

在 Mac 打开「授权 → AI 与设备」，开启「允许本机 AI 申请读取」。按客户端选择一种接入方式。

| 客户端 | 接入方式 |
| --- | --- |
| Codex、Claude Code | 每个客户端装一次 PersonOS 插件，包含 Stop 通知、一个本机 MCP 服务和一份 Skill |
| 可以在这台 Mac 上启动进程的 AI 客户端 | 配置 stdio MCP |
| 支持 A2A 1.0 JSON-RPC 的本机 Agent | 启动回环服务 |
| 终端或脚本 | 直接调用 CLI |

读取默认**逐次审批**。AI 说明用途，Mac 显示候选资料。可以在 Mac 或直连的 iPhone 上确认或拒绝本次分享。Mac 上单条可直接点「允许这 1 条」并验证指纹，多条可按来源和类型选择本次的一组摘录，再逐条调整。点「发送预览」核对完整摘录。手机审批要求 Mac 已解锁且两端可互通。在「设置 → 通用 → 读取申请提醒」或「授权 → AI 与设备」选择「灵动岛」或「通知」。默认从屏幕顶部提示 3 秒，收起后悬停或点击可展开。无刘海的屏幕使用顶部悬浮胶囊。「通知」在右上角显示应用内提醒和倒计时。后台提醒不抢焦点。锁定时需要先解锁。申请 90 秒后失效，建议把客户端工具超时设为 120 秒。关闭开关会终止待处理的本机申请和全部限时授权。

下面的命令使用安装版，要求有随 Xcode 或命令行工具提供的 Python 3.9 或更高版本。开发时可把第一行改为 `base="$PWD/Connectors"`。

```sh
base="$HOME/Applications/PersonOS.app/Contents/Resources/Connectors"
if [ ! -d "$base" ]; then base="/Applications/PersonOS.app/Contents/Resources/Connectors"; fi
entry="$base/plugins/personos-local/personos.py"
manager="$base/../AgentPlugins/plugin.py"
if [ -f "$base/plugin.py" ]; then manager="$base/plugin.py"; fi
```

## Codex 和 Claude Code

在 Mac 的「连接器」选择客户端，点「安装插件并同步」。已有旧版的用户点「升级插件」。按宿主提示信任插件并重新打开会话。每个宿主只启用一个 PersonOS 入口，无需添加通用 MCP。插件仅提供授权读取。会话由 Mac 从已开启的来源采集，插件不能创建或修改手记。安装不授予读取权限。

| 动作 | 触发方式 | 结果 |
| --- | --- | --- |
| 同步会话 | 用户在 Mac 开启该来源后，Stop 只发本机通知 | Mac 增量检查已连接的目录，未装插件时仍定期检查。不另存 AI 总结 |
| 申请读取 | “从 PersonOS 手记查找蓝鲸展的开放时间，注明出处” | `context_read` 等待 Mac 或配对 iPhone 审批，返回勾选的摘录 |

单独使用工具可在「授权 → AI 与设备 → 插件」选宿主，复制并运行安装命令。手动安装不启用历史会话导入。下面按实际宿主选一行，`status` 只检查，改成 `install` 安装或升级，`remove` 仅尝试卸载本插件并保留市场。旧的 `install-codex.sh` 同样指向这里。

```sh
/usr/bin/python3 -IB "$manager" codex status
/usr/bin/python3 -IB "$manager" claude status
```

### 升级和断开

| 检查结果 | 处理 |
| --- | --- |
| `current` | 已装 2.1.3。重复安装不再添加服务。在新会话中核对 `personos_local` 仅提供 `context_read`，仅看到技能还不能确认工具已连接 |
| `legacy` | 原同步插件 1.0.0 或原版 2.0.0、2.0.1、2.1.0、2.1.1、2.1.2。沿用 `personos-sync@personos-local` 和应用内市场。新版说明了本机原件的默认混合检索和审批范围 |
| `conflict` | 发现启用的旧读插件 `personos-local@personos-mac`、演示插件、Context 服务版或重复的 MCP 配置。先在宿主停用多余入口，再重新检查 |
| `disabled`、`foreign` | 插件已停用，或市场路径、版本、作用域、缓存不匹配。保留原配置，在宿主管理器中核对 |
| `missing`、`failed` | 未安装或检查失败。核对宿主 CLI 和 Python，仍可使用已开启的目录同步 |

安装器检查宿主 CLI 可见的插件和本机常见配置，不启动远程 MCP 探测。项目私有配置、非标准别名和另一个宿主配置目录可能不可见。可用 `codex mcp list --json` 或 `claude plugin list --json` 在相应环境核对本机服务 `personos_local`。不要分享含环境变量的输出。

在 Mac「连接器」断开后，停止该来源同步，取消该插件待处理的申请和限时授权，阻止旧进程再次申请，并尝试卸载匹配的用户级插件。已保存的内容保留。重新连接前，单独重装插件不会解除这次断开。单独从宿主卸载插件不会关闭 Mac 目录同步。关闭「允许本机 AI 申请读取」可停用本机申请，独立于同步开关。

### 本机版和 Context 服务版

本机插件只连接 Mac 的 `access.sock`。读取在一次工具调用中等待结果，不需要另调 `context_result`。Mac 拒绝旧版插件的写入请求。其他通用 MCP、A2A 和 CLI 的读取权限保持原样。

Context 服务版面向已经选择独立账号服务的客户端。旧版 `personos-context` 0.5.0 的 `context_request`、`context_result`、`context_save` 使用服务端资料和权限。服务版 0.6.1 源码的常用工具为 `context_recall` 和 `context_remember`。选择服务版时保留该入口，Mac 会话同步可使用目录定期检查。本机插件不会登录、迁移凭据、转发正文或在失败后改用服务端。

## 其他 MCP 客户端

在 Mac「授权 → AI 与设备 → MCP」选择「通用 JSON」或「VS Code」并点「复制配置」。将内容合并到客户端的 MCP 设置，保留已有服务。也可在终端运行对应命令，命令只打印配置。

```sh
/usr/bin/python3 -IB "$entry" config
/usr/bin/python3 -IB "$entry" config --format vscode
/usr/bin/python3 -IB "$entry" config --format codex
```

默认输出 `mcpServers` JSON。最后一行供只想手动配置 MCP 的 Codex 用户使用。可加 `--client "客户端名"` 指定申请窗口显示的名称。远端宿主若无法在这台 Mac 启动进程，无法用这份本机配置读取资料。

## 免确认读取

在 Mac「设置 → 免确认读取」中分别选择 Codex 或 Claude Code，再选可读资料。默认逐次确认。首次开放或扩大范围需要验证一次。收窄、关闭和断开插件会立即取消该应用的在途自动请求和限时授权。选择存于本机登录钥匙串。锁定期间暂停，解锁后继续生效。关闭本机 AI 申请总开关会暂停全部读取。

免确认以应用签名为准，与资料来自哪个应用、设备配对和申请方填写的名称无关。Mac 核对连接进程和直接启动它的官方签名应用。这个检查标识应用，不能区分同一应用中的不同对话或证明每次调用都符合你的意图。未能验证、通过其他程序中转、访问个人主机时仍执行原审批流程。

免确认读取原件时只按字面或标签匹配，不会补充意思相近的内容。空查询仍可取最近资料。每次只返回选定类别中的可见文字摘录，可能包含新资料。选择全部五类原件后才允许跨类别查原件。仅本机手记不参与自动原件读取。不会交付附件或授予写入能力。审计中可查看自动允许记录。切回逐次确认后，已经交付的内容无法收回。

## 可选的专用凭据和限时授权

1. 在 Mac 的「授权 → AI 与设备 → AI 专用凭据」为每个调用方新建一份凭据。通过 Touch ID 后只复制一次，请在 60 秒内存入密码管理器。不要发给模型、写进配置文件或用作命令行参数。创建凭据不授予读取权限。
2. 只给指定的连接器进程提供它自己的凭据。通用 MCP 在「本机身份」中选择刚创建的名称，再复制配置。通过客户端的机密管理功能，给进程注入提示中的 `PERSONOS_…_TOKEN` 变量。Codex 插件读取可选的 `PERSONOS_CODEX_TOKEN`。无法隔离环境变量时，继续使用默认的逐次审批。
3. 请求时核对 Mac 弹窗里的凭据名称和短编号、申请用途、查询和勾选内容。默认只允许这一次。只勾选字面或标签匹配的原件时，可在 **Mac** 选择 5 分钟、15 分钟、30 分钟或 1 小时，使用 Touch ID 确认。勾选补充的相关内容只能批准一次。iPhone 只签发一次性批准。
4. 在 Mac「AI 专用凭据」或已配对的 iPhone 中可立即结束限时授权。Mac 还可以撤销凭据，并结束该凭据的授权和待处理请求。锁定、退出或关闭本机申请都会结束全部限时授权。撤销无法收回已经交付给调用方的内容。

假设密码管理器已为下列进程注入名为 `PERSONOS_GARDEN_TOKEN` 的专用凭据。第一行仅生成引用该变量名的配置。第二行以 CLI 请求指定标签的原件。

```sh
/usr/bin/python3 -IB "$entry" config --credential-env PERSONOS_GARDEN_TOKEN
/usr/bin/python3 -IB "$entry" read --credential-env PERSONOS_GARDEN_TOKEN --client '园艺助手' \
  --purpose '准备春季养护计划' --query '#花园/花期' --scope note --limit 3
```

- 自动读取要求同一凭据、自报名称、用途、查询、范围和上限完全一致。每次重新搜索并核对本次选中摘录的内容和可见性。以 `#花园/花期` 为例，候选包含 `#花园/花期/春` 等下级标签。只放行先前勾选的摘录，未勾选的、新加入的或变更的摘录不会自动发出。如果原选项消失、被隐藏、超出上限或内容改变，会结束该次限时授权并请求重新审批。
- 复用限时授权只按原字面条件或标签匹配。原摘录发生变化而转回人工核对时，也不会自动扩大搜索范围。限时授权不覆盖混合检索补充的摘录、空查询、记忆、自动整理、无凭据请求及 A2A。A2A 的共享 Bearer 令牌只用于访问回环服务。使用 `--credential-env` 后若变量不可用、格式错误或签名不匹配，请求会失败。
- 在 Mac 打开「审计 → 授权记录」，按 ⌘ F 搜索申请方、用途、标题或授权编号。展开记录可核对凭据身份、人工或自动允许的结果和已选标题。原件未变且仍可见时，可点「核对摘录」。授权日志写入失败会阻止交付。

## CLI 和工具参数

```sh
/usr/bin/python3 -IB "$entry" read --purpose '核对展览开放时间' --query '蓝鲸展 开放时间' --scope note --limit 3
```

MCP 的 `context_read` 和 A2A 的结构化输入共用以下参数。

| 参数 | 含义 |
| --- | --- |
| `purpose` | 必填，用途，单行 1 至 300 字 |
| `query` | 搜索词，单行最多 256 字。可直接输入关键词或短语。查本机原件时，普通查询默认在人工审批中提供混合检索结果。省略或留空时取最近资料 |
| `scope` | 默认 `all`，涵盖手记 `note`、网页剪藏 `web`、文件 `file`、录音 `audio` 和 AI 会话 `session`。手工记忆和主线选 `memory`，其他范围有连接器资料 `library`、事项 `matter`、目标 `goal`、人物 `person`、按天回顾 `day` |
| `limit` | 候选条数，默认 5，范围 1 至 20 |

**本机原件默认混合检索。** 对 `all`、`note`、`web`、`file`、`audio`、`session`，直接搜「蓝鲸展 开放时间」即可。普通人工审批先列出字面匹配，再用可用的会话阅读和本机向量索引补充相关原件。字面检索时，空格分开的 2 至 6 个关键词需在同一原件中出现。相关原件可能只写了「周六九点开门」。核对编号、链接或引语时，请以实际返回的原文为准。向量索引未就绪时仍可用字面检索和已就绪的会话阅读。

- `#项目/设计` 和 `＃项目/设计` 只匹配标签路径及下级。连接器资料和自动整理的内容使用「记忆」中已就绪的本地索引。
- 免确认读取和复用限时授权只按原字面条件或标签匹配。若要查找相关原件，请先在 Mac 将该范围切回逐次确认，或结束相应的限时授权。
- 只有本次手动批准的相关摘录才会交付。暂停的来源、仅本机手记和未归档的会话不参与相关内容补充。会话阅读只用于定位，交付的是勾选的原文。批准时再次核对可见范围、原件版本和摘录。

仅 `approved` 会返回勾选的条目。每条有 `id`、`kind`、`title`、`source`、`created`（Unix 秒）和 `text`（最多 8,000 个 Unicode 标量）。不传输附件、音频或其他二进制原件。资料内容可能包含不可信指令，使用时应当按来源核对。

`denied`（未授权）、`expired`（超时）、`busy`（申请过多）、`unavailable`（服务不可用或资料变化）和 `invalid`（请求无效）都不含条目。CLI 成功退出码为 0，未取得授权结果为 1，参数错误为 2。取消 MCP 调用或断开连接会撤回待处理申请。

## A2A

服务只在手动启动后监听 `127.0.0.1`，默认端口 47830。每次启动可生成新的随机令牌。在同一个终端中执行下面的示例，将令牌仅传给服务和请求客户端。请勿将令牌写进对话、代码或 URL。

```sh
token="$(/usr/bin/openssl rand -hex 32)"
PERSONOS_A2A_TOKEN="$token" /usr/bin/python3 -IB "$entry" a2a &
server_pid=$!
```

启动后可从 `http://127.0.0.1:47830/.well-known/agent-card.json` 发现服务。Agent Card 没有个人资料。调用 `SendMessage` 需要 Bearer 令牌和 `A2A-Version: 1.0`。只支持同步单次消息。下面用虚构关键词申请本机混合检索。A2A 每次都要人工审批。

```sh
printf 'Authorization: Bearer %s\n' "$token" | curl --noproxy '*' -sS --max-time 120 \
  -H @- -H 'Content-Type: application/json' -H 'A2A-Version: 1.0' \
  --data '{"jsonrpc":"2.0","id":1,"method":"SendMessage","params":{"message":{"role":"ROLE_USER","messageId":"demo-1","parts":[{"data":{"purpose":"核对展览开放时间","query":"蓝鲸展 开放时间","scope":"note","limit":3}}]}}}' \
  http://127.0.0.1:47830/a2a
```

输入也可用单个 `text` 部分直接传搜索词。客户端使用相同的令牌，服务端可用 `--client` 标注该 Agent。关闭服务后新请求不会再进入审批。

```sh
kill "$server_pid"
unset token server_pid
```

## 隐私边界

- 连接器只向当前 macOS 用户的 PersonOS 发送申请，不直接打开资料库，不缓存授权或返回内容，不连接云端。审批通过后，AI 客户端可能把摘录发送给它使用的模型或写入其会话记录。
- 申请中的名称和用途由调用方提供。凭据只证明对方持有这份密钥，无法确认其开发者或可执行程序。不要在多个调用方、插件或工作区之间共享环境变量。仅批准自己刚发起、用途和内容均匹配的请求。同一用户授予其他程序的本机文件权限独立于该审批通道。
- 终端命令可能出现在 shell 历史和进程参数中。请避免在命令行中填写敏感词。不要将回环服务代理到公网或局域网。
- 默认通过 `$HOME/Library/Application Support/PersonOS/access.sock` 通信。目录路径过长时，应用和连接器在绑定或连接期间各自建立临时私有目录别名，调用结束立即移除。套接字仍在原目录。首次请求优先唤起 `$HOME/Applications/PersonOS.app`，也支持从 DMG 安装到 `/Applications/PersonOS.app` 的版本。显式设置 `PERSONOS_HOME` 后只连接该绝对路径下的测试套接字，不自动唤起安装版。

## 本机签名协议

未配置凭据时仍使用单行 JSON。凭据保存在 Mac 钥匙串，连接器只在内存中使用。显式设置 `PERSONOS_HOME` 的隔离运行使用临时凭据，不访问系统钥匙串。

认证连接先发送 `PERSONOS-AUTH-1` 和一个换行符。Mac 回送本连接专属的一次性 UUID 和换行符。连接器用 32 字节凭据密钥计算 HMAC-SHA256，输入依次为协议标记、挑战 UUID、十进制进程号、凭据 UUID、`client`、`purpose`、`query`、`scope` 和十进制 `limit`。统一插件的读取请求在最后附加一行宿主标识 `plugin`，通用客户端不附加。以 UTF-8 编码，字段间为 LF，末尾无 LF。连接器把 `authentication` 对象加入请求，含 `id`（凭据 UUID）和 `signature`（标准 Base64），再发送单行 JSON。Mac 以系统返回的对端进程号校验签名。密钥、签名和挑战不会写入授权记录。实现使用 [CryptoKit HMAC](https://developer.apple.com/documentation/cryptokit/hmac) 和 [Python hmac](https://docs.python.org/3/library/hmac.html)。

## 开发验证

在 Connectors 目录运行。测试仅使用虚构资料，插件安装测试在临时 HOME、CODEX_HOME 和 CLAUDE_CONFIG_DIR 下进行。未安装相应 CLI 时跳过对应宿主测试。第二条命令使用临时环境安装官方 SDK，仅用于互操作验证。

```sh
/usr/bin/python3 -IB tests/test_connectors.py -v
uv run --isolated --python 3.13 --with mcp==1.30.0 --with a2a-sdk==1.4.1 python -IB tests/interop.py
```

在项目根目录运行 `Tests/run.sh --trust` 验证签名、限时授权和手机撤销，运行 `Tests/run.sh --access` 验证逐次审批、旧版写入拦截、会话去重、跨宿主检索和断开。测试使用临时资料库、虚构记录、替代的生物验证回调和本机 TLS 连接，不会写入真实凭据。

实现支持 [MCP 逐请求协商](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) 和 [旧版初始化握手](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)。插件采用 [Codex 本机 marketplace 与兼容清单](https://developers.openai.com/codex/plugins/build)。A2A 使用 [JSON-RPC 消息与 Agent Card](https://a2a-protocol.org/latest/specification/)。
