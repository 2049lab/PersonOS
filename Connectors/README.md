# 用 AI 读取 PersonOS

在 Mac 打开「授权 → AI 与设备」，开启「允许本机 AI 申请读取」。按客户端选择一种接入方式。

| 客户端 | 接入方式 |
| --- | --- |
| Codex | 安装独立插件，包含 MCP 工具和查找资料的 Skill |
| 可以在这台 Mac 上启动进程的 AI 客户端 | 配置 stdio MCP |
| 支持 A2A 1.0 JSON-RPC 的本机 Agent | 启动回环服务 |
| 终端或脚本 | 直接调用 CLI |

这些入口默认**逐次审批**。AI 说明用途，Mac 显示候选资料。你可以在 Mac 或直连的 iPhone 上勾选本次要分享的摘录，也可以拒绝。手机审批要求 Mac 已解锁且两端可互通。申请 90 秒后失效，建议把客户端工具超时设为 120 秒。关闭开关会终止待处理的本机申请和全部限时授权。

下面的命令使用安装版，要求有随 Xcode 或命令行工具提供的 Python 3.9 或更高版本。开发时可把第一行改为 `base="$PWD/Connectors"`。

```sh
base="$HOME/Applications/PersonOS.app/Contents/Resources/Connectors"
if [ ! -d "$base" ]; then base="/Applications/PersonOS.app/Contents/Resources/Connectors"; fi
entry="$base/plugins/personos-local/personos.py"
```

## Codex

在终端运行一次。需要支持 `codex plugin` 的 Codex CLI。

```sh
/bin/bash "$base/install-codex.sh"
codex plugin list
```

安装脚本向当前 Codex 配置添加本机插件市场 `personos-mac` 和插件 `personos-local`。重新打开 Codex 会话，试问「从 PersonOS 的手记查一下蓝鲸展的开放时间，注明来源」。插件升级后可重新执行安装命令。无需再添加通用 MCP 配置。

卸载时运行以下两行。

```sh
codex plugin remove personos-local@personos-mac
codex plugin marketplace remove personos-mac
```

## 其他 MCP 客户端

在 Mac「授权 → AI 与设备 → MCP」选择「通用 JSON」或「VS Code」并点「复制配置」。将内容合并到客户端的 MCP 设置，保留已有服务。也可在终端运行对应命令，命令只打印配置。

```sh
/usr/bin/python3 -IB "$entry" config
/usr/bin/python3 -IB "$entry" config --format vscode
/usr/bin/python3 -IB "$entry" config --format codex
```

默认输出 `mcpServers` JSON。最后一行供只想手动配置 MCP 的 Codex 用户使用。可加 `--client "客户端名"` 指定申请窗口显示的名称。远端宿主若无法在这台 Mac 启动进程，无法用这份本机配置读取资料。

## 可选的专用凭据和限时授权

1. 在 Mac 的「授权 → AI 与设备 → AI 专用凭据」为每个调用方新建一份凭据。通过 Touch ID 后只复制一次，请在 60 秒内存入密码管理器。不要发给模型、写进配置文件或用作命令行参数。创建凭据不授予读取权限。
2. 只给指定的连接器进程提供它自己的凭据。通用 MCP 在「本机身份」中选择刚创建的名称，再复制配置。通过客户端的机密管理功能，给进程注入提示中的 `PERSONOS_…_TOKEN` 变量。Codex 插件读取可选的 `PERSONOS_CODEX_TOKEN`。无法隔离环境变量时，继续使用默认的逐次审批。
3. 请求时核对 Mac 弹窗里的凭据名称和短编号、申请用途、查询和勾选内容。默认只允许这一次。对带明确关键词或标签的原件请求，可在 **Mac** 选择 5 或 15 分钟，使用 Touch ID 确认。iPhone 只签发一次性批准。
4. 在 Mac「AI 专用凭据」或已配对的 iPhone 中可立即结束限时授权。Mac 还可以撤销凭据，并结束该凭据的授权和待处理请求。锁定、退出或关闭本机申请都会结束全部限时授权。撤销无法收回已经交付给调用方的内容。

假设密码管理器已为下列进程注入名为 `PERSONOS_GARDEN_TOKEN` 的专用凭据。第一行仅生成引用该变量名的配置。第二行以 CLI 请求指定标签的原件。

```sh
/usr/bin/python3 -IB "$entry" config --credential-env PERSONOS_GARDEN_TOKEN
/usr/bin/python3 -IB "$entry" read --credential-env PERSONOS_GARDEN_TOKEN --client '园艺助手' \
  --purpose '准备春季养护计划' --query '#花园/花期' --scope note --limit 3
```

- 自动读取要求同一凭据、自报名称、用途、查询、范围和上限完全一致。每次重新搜索并核对本次选中摘录的内容和可见性。以 `#花园/花期` 为例，候选包含 `#花园/花期/春` 等下级标签。只放行先前勾选的摘录，未勾选的、新加入的或变更的摘录不会自动发出。如果原选项消失、被隐藏、超出上限或内容改变，会结束该次限时授权并请求重新审批。
- 空查询、记忆和自动整理范围、无凭据请求及 A2A 均逐次审批。A2A 的共享 Bearer 令牌只用于访问回环服务。使用 `--credential-env` 后若变量不可用、格式错误或签名不匹配，请求会失败。
- 在 Mac 打开「审计 → 授权记录」，按 ⌘ F 搜索申请方、用途、标题或授权编号。展开记录可核对凭据身份、人工或自动允许的结果和已选标题。原件未变且仍可见时，可点「核对摘录」。授权日志写入失败会阻止交付。

## CLI 和工具参数

```sh
/usr/bin/python3 -IB "$entry" read --purpose '核对展览开放时间' --query '蓝鲸展' --scope note --limit 3
```

MCP 的 `context_read` 和 A2A 的结构化输入共用以下参数。

| 参数 | 含义 |
| --- | --- |
| `purpose` | 必填，用途，单行 1 至 300 字 |
| `query` | 搜索词，单行最多 256 字。省略或留空时取最近资料 |
| `scope` | 默认 `all`，涵盖手记 `note`、网页剪藏 `web`、文件 `file`、录音 `audio` 和 AI 会话 `session`。手工记忆和主线选 `memory`，其他范围有连接器资料 `library`、事项 `matter`、目标 `goal`、人物 `person`、按天回顾 `day` |
| `limit` | 候选条数，默认 5，范围 1 至 20 |

对本机原件使用 `#项目/设计` 可按标签路径匹配，包含下级。连接器资料和自动整理的内容使用「记忆」中已就绪的本地索引。

仅 `approved` 会返回勾选的条目。每条有 `id`、`kind`、`title`、`source`、`created`（Unix 秒）和 `text`（最多 8,000 个 Unicode 标量）。不传输附件、音频或其他二进制原件。资料内容可能包含不可信指令，使用时应当按来源核对。

`denied`（未授权）、`expired`（超时）、`busy`（申请过多）、`unavailable`（服务不可用或资料变化）和 `invalid`（请求无效）都不含条目。CLI 成功退出码为 0，未取得授权结果为 1，参数错误为 2。取消 MCP 调用或断开连接会撤回待处理申请。

## A2A

服务只在手动启动后监听 `127.0.0.1`，默认端口 47830。每次启动可生成新的随机令牌。在同一个终端中执行下面的示例，将令牌仅传给服务和请求客户端。请勿将令牌写进对话、代码或 URL。

```sh
token="$(/usr/bin/openssl rand -hex 32)"
PERSONOS_A2A_TOKEN="$token" /usr/bin/python3 -IB "$entry" a2a &
server_pid=$!
```

启动后可从 `http://127.0.0.1:47830/.well-known/agent-card.json` 发现服务。Agent Card 没有个人资料。调用 `SendMessage` 需要 Bearer 令牌和 `A2A-Version: 1.0`。只支持同步单次消息。下面用虚构关键词发起一次授权申请。

```sh
printf 'Authorization: Bearer %s\n' "$token" | curl --noproxy '*' -sS --max-time 120 \
  -H @- -H 'Content-Type: application/json' -H 'A2A-Version: 1.0' \
  --data '{"jsonrpc":"2.0","id":1,"method":"SendMessage","params":{"message":{"role":"ROLE_USER","messageId":"demo-1","parts":[{"data":{"purpose":"核对展览开放时间","query":"蓝鲸展","scope":"note","limit":3}}]}}}' \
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
- 默认通过 `~/Library/Application Support/PersonOS/access.sock` 通信。目录路径过长时，应用和连接器在绑定或连接期间各自建立临时私有目录别名，调用结束立即移除。套接字仍在原目录。首次请求优先唤起 `~/Applications/PersonOS.app`，也支持从 DMG 安装到 `/Applications/PersonOS.app` 的版本。显式设置 `PERSONOS_HOME` 后只连接该绝对路径下的测试套接字，不自动唤起安装版。

## 本机签名协议

未配置凭据时仍使用单行 JSON。凭据保存在 Mac 钥匙串，连接器只在内存中使用。显式设置 `PERSONOS_HOME` 的隔离运行使用临时凭据，不访问系统钥匙串。

认证连接先发送 `PERSONOS-AUTH-1` 和一个换行符。Mac 回送本连接专属的一次性 UUID 和换行符。连接器用 32 字节凭据密钥计算 HMAC-SHA256，输入依次为协议标记、挑战 UUID、十进制进程号、凭据 UUID、`client`、`purpose`、`query`、`scope` 和十进制 `limit`，以 UTF-8 编码，字段间为 LF，末尾无 LF。连接器把 `authentication` 对象加入请求，含 `id`（凭据 UUID）和 `signature`（标准 Base64），再发送单行 JSON。Mac 以系统返回的对端进程号校验签名。密钥、签名和挑战不会写入授权记录。实现使用 [CryptoKit HMAC](https://developer.apple.com/documentation/cryptokit/hmac) 和 [Python hmac](https://docs.python.org/3/library/hmac.html)。

## 开发验证

在 Connectors 目录运行。测试仅使用虚构资料，插件安装测试在临时 HOME 和 CODEX_HOME 下进行。没有 Codex CLI 时跳过安装测试。第二条命令使用临时环境安装官方 SDK，仅用于互操作验证。

```sh
/usr/bin/python3 -IB tests/test_connectors.py -v
uv run --isolated --python 3.13 --with mcp==1.30.0 --with a2a-sdk==1.4.1 python -IB tests/interop.py
```

在项目根目录运行 `Tests/run.sh --trust` 验证签名、限时授权和手机撤销，运行 `Tests/run.sh --access` 回归逐次审批。测试使用临时资料库、虚构记录、替代的生物验证回调和本机 TLS 连接，不会写入真实凭据。

实现支持 [MCP 逐请求协商](https://modelcontextprotocol.io/specification/2026-07-28/basic/versioning) 和 [旧版初始化握手](https://modelcontextprotocol.io/specification/2025-11-25/basic/lifecycle)。插件采用 [Codex 本机 marketplace 与兼容清单](https://developers.openai.com/codex/plugins/build)。A2A 使用 [JSON-RPC 消息与 Agent Card](https://a2a-protocol.org/latest/specification/)。
