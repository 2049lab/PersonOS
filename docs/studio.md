# 个人主机

[Headless node quickstart](node.md) · macOS 26 预览版

选择一台 Mac 作为个人主机，保管资料库。角色由配对配置决定，任何符合要求的 Mac 都可作为主机。其他 Mac 可以只采集，也可以在 PersonOS 里搜索主机资料、申请摘录。采集端不需要 LLM、公司网络或整库副本。

| 场景 | 安装 | 工作方式 |
| --- | --- | --- |
| 采集会话、选定目录和已有连接的文字 | `personos-node` 和随附的解析器 | 登录后按间隔检查文件，有变化才发送。每轮结束即退出 |
| 接收节点上传 | 个人主机上的 `personos-node serve` 和归档运行时 | 只绑定本机 Tailscale IPv4，写入该用户的 PersonOS / Kristal 原件库。无需触控 ID，FileVault 可选 |
| 浏览和搜索资料、管理设备 | PersonOS 桌面 App | 在「授权 → AI 与设备 → 个人主机」设置。允许同一台设备既采集又浏览 |

独立接收进程和桌面 App 使用同一个用户的默认原件库、不同的配对凭据。独立接收进程默认只接收入库。主机可以为每台设备单独开启只读资料库。手机管理、后台推演和桌面授权独立管理。可以先安装接收进程，随后在个人主机上通过桌面 App 打开同一份资料。每个采集来源只需在一处启用。

主机还可以单独安装 [AI 会话的增量加工](session-memory.md)。它在原件入库后自动更新分日统计和带原文引用的摘要。采集节点无需配置模型。

## 跨设备核对

[各类资料的去向和跨端验收](cross-device.md)列出本机保存、等待上传、主机已收和异机可读的区别。只想浏览或上传剪藏，可用 `personos pair host.example.ts.net`，不选任何 AI 会话。

在采集端运行 `personos doctor --link` 可核对当前配对与主机允许的范围，不传正文。普通 `personos doctor` 只检查本机。主机允许接收不代表已有回执，最近一轮结果用 `personos status` 查看。连接器分页尚未结束时，待发只统计已知需重试的记录。更换地址后新版报告会隐藏旧地址的计数，旧版报告无法识别目标。

## 在任意 Mac 读取资料

在运行独立接收服务的主机执行 `personos devices`，核对设备 ID，再执行 `personos devices read <id> on`。用 `off` 收回。已有配对和新配对都默认关闭。该权限适用于这台设备的登录用户及其可以运行此命令的本地程序，请只授权自己的可信设备。它不改变 AI 插件的审批规则，也不授予模型调用、修改、删除或文件上传权限。

- 在主机或节点运行 `personos library` 打开阅读窗口，或用 `personos library open <id>` 直接打开一篇。
- `personos library search --scope web 关键词` 搜网页。省略范围时搜所有原件。可用 `--limit` 和 `--offset` 翻页，`--json` 供程序使用。
- `personos library get <id> --json` 获取正文、批注、标签、版本和附件信息。正文是可检索文本，导入文件可能只有摘录。
- `personos library save <id> <新文件>` 显式导出归档附件。网页原件为含离线图片的 Markdown。不会覆盖已有文件。
- `personos library verify <id>` 流式校验整份附件，输出字节数和 SHA-256，不落地。

主机通过仅绑定本机的加密连接复用常驻服务的查询表，连接凭据仅存于登录钥匙串，每次启动都会更换。服务停止时主机仍可直接读取本机资料库。节点使用配对的专网连接。搜索只返回当前页可见摘录。原件按 ID 读取，附件按需分块传输，逐次核验授权、来源开关、仅本机标记和原件版本。网络中断时仅有限重试当前块；授权撤销或版本变化立即停止，重新打开可取最新版本。没有整库同步、静默回退到旧库或后台下载。撤权阻止后续访问，无法收回已经读到或主动导出的内容。离线时已有导出仍可打开。独立接收服务与桌面 App 分开运行，锁定 App 不会暂停独立服务。可用设备读取开关撤权，或在主机执行 `personos stop` 暂停独立服务。照片图库、记忆和其他派生视图沿用主机已有的可见摘录边界，不开放任意磁盘路径。

## 把浏览器剪藏送回个人主机

扩展通过本机连接器把手动剪藏先保存到本机。采集节点按配对配置把所选剪藏送到个人主机。两端都要支持剪藏传输，并开启本机浏览器来源。采集端还需安装带归档运行时的 PersonOS 桌面 App 或配置开发运行时。

1. 在主机执行 `personos devices`，核对设备后执行 `personos devices clips <id> on`。
2. 在采集端执行 `personos clips enable`。默认只传此后新建的手动剪藏，涵盖同一资料库下的 Dia 和 Chrome。确需历史剪藏时用 `personos clips enable --include-history`。
3. 等待下一轮同步，或执行 `personos sync`。用 `personos clips status --json` 查看回执和待发数量。在主机使用 `personos library search --scope web 关键词` 核对。

节点离线时保留本机原件，恢复连接后重试。自动访问记录、自动书签、自动对话和微信读书采集不在范围内。节点删除不会删除主机副本，重试不会覆盖主机已编辑或删除的剪藏。采集端用 `personos clips disable` 停发，主机用 `personos devices clips <id> off` 撤权。读取权限单独控制。

## 轻量节点

采集端运行 `Scripts/build-node.sh`，接收端运行 `Scripts/build-node.sh --inbox`。把对应的 `.build/Node` 或 `.build/Inbox` 整个目录放在固定位置，进入目录运行 `./personos`。也可以把目录加入 PATH。升级时一起更新面板、采集器和配套资源。

[![轻量节点终端面板，使用示例数据](images/node-terminal.png)](images/node-terminal.gif)

[查看操作动图](images/node-terminal.gif)

### 首次配对

1. 两台 Mac 登录同一 Tailscale 专网。接收端保持用户已登录和机器唤醒。建议开启 FileVault 保护本机资料。关闭或无法确认 FileVault 状态时，仍可配对、启动和接收。可用 `personos doctor` 查看状态。
2. 采集端运行 `personos`，回车输入接收端的专网 IPv4 或完整 MagicDNS 名称。空格选择来源，按 **t** 分别选择全部历史或仅新会话。设定间隔，确认后生成两分钟有效的请求。
3. 接收端运行 `personos`，按 **a** 粘贴请求。面板在首次配对后启动双方的登录项。批准其他设备时会临时暂停接收服务并恢复原先启用的登录项。

也可以在采集端的 `~/.config/personos/node.json` 只写三项。

```json
{
  "host": "host.example.ts.net",
  "sources": ["codex", "claude"],
  "interval": "5m"
}
```

命令行方式在采集端执行 `personos pair`，接收端执行 `personos accept`，首次配对后两边分别执行 `personos start`。也可在桌面主机批准，仅勾选「同步 AI 会话」。配对只授予上传权限，读取需要主机在配对后单独开启。

配对请求只交给自己的主机，不要放进命令参数、日志或工单。密钥保存在登录钥匙串。首次配对和扩展授权建议在已登录用户的终端操作。SSH 可能无法打开钥匙串。更换签名后，先确认原配对仍可用。

### 面板和快捷键

概览顶部是同步状态，下方分为连接信息和已启用来源。小窗口会合并概览信息。

来源页和设备页的高亮框是可操作的列表，旁边的框显示当前选中项的详情。窄窗口改为上下排列。回车打开独立的操作菜单，变更前在确认框核对目标和范围。设置 `NO_COLOR=1` 可关闭颜色和动效。

用 **左右键** 切页，**上下键** 移动，**回车** 打开选项。Esc 返回，**?** 展开当前页面的快捷键，**q** 退出。数字键仍可直接跳到对应页面。

| 页面 | 用法 |
| --- | --- |
| 1 概览 | 查看结果、待发数量、目标主机、最近扫描、间隔和来源。回车进入来源页 |
| 2 来源 | 选中来源后回车，管理启停、历史范围、目录或筛选。变更前需再次确认 |
| 3 同步 | 手动扫描、调整间隔、启停登录项、运行诊断，查看会话请求大小 |
| 4 活动 | 查看最近 48 轮的趋势和扫描统计，以及本次打开面板后的事件 |
| 5 设置 | 修改本机显示名和已配对主机的地址 |
| 接收端 | 在设备页选中节点，回车管理文件和连接器许可，或接受新的配对请求。活动页按小时显示写入量 |

通过 SSH 使用时运行 `ssh -t my-mac '~/.local/share/personos/personos'`，路径按安装位置调整。

面板通常每 10 秒读一次本机状态，检测到采集任务运行时每 2 秒刷新。动效只使用本地状态。打开或刷新面板不会触发采集、读取钥匙串或探测主机。退出后面板不驻留。

### 到底传什么

| 来源 | 发到接收端 | 限制 |
| --- | --- | --- |
| 手动网页剪藏 | 标题、网址、内容、批注和归档附件等 | 编码后每条最多 8 MiB，每轮最多 32 条、合计 32 MiB |
| 代码会话 | 本地解析的用户和助手文字、会话标识、标题和时间等。已确认前缀匹配时只传新增发言 | 每轮最多 256 份，合计最多 32 MiB 会话 JSON。单份完整会话最多 8 MiB 文字、50,000 条发言 |
| 选定文件夹 | 支持格式的新增或修改文件，按 2 MiB 分块传完整原件 | 单文件最多 64 MiB。全部目录每轮合计最多 256 个文件、128 MiB 原件 |
| 已有本地连接 | 微信等已有连接中获准并已同步到本机的文字记录，按文档入库 | 单条正文最多 512 KiB。每个连接每轮最多 4 页、8 MiB 请求正文 |

四类额度分别计算。大批历史会分轮处理，没有整个资料库的累计流量上限。`personos status --json` 中的 `sync.sentBytes` 只计本轮尝试发送的会话 JSON，不含回执、握手、文件或连接器。面板中的候选文件数也不等于会话数。

**会话。** 支持 Codex、Claude Code、DeepSeek Harness、Hermes、OpenClaw、OpenCode、Gemini CLI、Kimi CLI，对应 `codex`、`claude`、`dsh`、`hermes`、`openclaw`、`opencode`、`gemini`、`kimi`。Gemini CLI 读取 `~/.gemini/tmp` 各项目的会话文件。Kimi CLI 仅从 `~/.kimi/sessions` 与 `~/.kimi-code/sessions` 读取主会话日志。Hermes 和 OpenCode 分别读取默认路径 `~/.hermes/state.db` 和 `~/.local/share/opencode/opencode.db`。全部历史包括已归档的 Codex 会话。仅新会话会记住当时已有的会话，以后续写旧会话也跳过，已入队的内容仍保留。暂停来源同时暂停该来源的重试。

```sh
personos history hermes new
personos source enable hermes
personos preview
personos source disable hermes
```

先设范围再启用。用 `personos history hermes all` 可补历史。也可在首次配对时执行 `personos pair host.example.ts.net codex claude hermes=new`。直接改 JSON 不能越过已保存的授权范围。

**文件和连接器。** 这两类接收权限按设备分别授权，默认关闭。在接收端用 `personos devices` 查设备 ID，再按需执行 `personos devices files <id> on` 或 `personos devices connections <id> on`。改成 `off` 可撤销。然后在采集端选择目录或连接。

```sh
personos folder add "$HOME/Documents/Notes" --exclude '*.log' --exclude Archive
personos folder list
personos connection enable wechat
```

- 目录沿用桌面端筛选规则，跳过隐藏项、链接、应用包、构建产物、常见凭证文件。单目录最多 10,000 个候选文件。确认前请核对位置、大小与目的地，原件本身仍可能含敏感信息。
- `personos folder disable <id>` 暂停，换用 `enable` 恢复或 `remove` 移除。目录被替换、路径或排除规则改变时需重新确认。离线时下轮从源文件重试，收到回执前请保留原件。
- 例如，用 `personos connection enable wechat` 审核已有的本机微信连接，`personos connection disable wechat` 停止同步。节点不代登录，不上传账号凭据或数据库。账号或授权范围变化后停止发送，需重新确认。
- 上述来源均为单向入库。停用、移除或在采集端删除内容，不会删除接收端已保存的副本。

### 常用命令

| 命令 | 效果 |
| --- | --- |
| `personos status --json` | 查看上次扫描、已确认、待发、错误和会话传输量。接收端按归档的不同会话分支计数 |
| `personos memory status` · `personos memory search` | 在主机查看 [L1 特征工程和 L2 阅读](session-memory.md)进度，或通过 TiMem 检索会话和出处 |
| `personos doctor` · `personos preview` | 检查本地安装和配置，或预览候选数量 |
| `personos every 30m` | 修改计划，支持 5 分钟到 24 小时的整数分钟或小时。重载登录项可能触发一轮检查 |
| `personos sync` | 已加载时请求登录项执行，查看最近扫描时间确认结果。需要等待结果可在已登录的本机终端用 `personos-node sync` |
| `personos start` · `personos stop` | 启动或暂停，保留配对与队列。手动编辑间隔后重新执行 `start` |
| `personos forget` | 删除独立服务配对，旧队列将无法解密。接收端会撤销全部独立节点。请先确认待发为零 |

### 换主机或切换角色

确认待发为零后运行 `personos stop`，将整个 `~/Library/Application Support/PersonOS/Node` 目录和已有的 `~/.config/personos/node.json` 移到仅自己可访问的备份目录。保留原件库。在空配置下运行 `personos new-profile`，再与新主机配对。新配置用独立的钥匙串条目，`identity` 文件只保存随机标识，需与队列一起保留。旧版没有这个文件，继续使用原条目。

回退时先停止服务，另存新配置与队列，原位恢复旧配置后执行 `personos start`。不要合并两套队列或跨设备复制配对。换主机不会自动搬走旧主机的原件，停用旧库前要单独核对历史。

## 使用桌面 App

1. 主机选择「使用这台 Mac 托管」。跨网时优先选择「仅 Tailscale」。选择「所有接口」时会监听所有网络接口，仍要求独立设备凭据。默认锁定暂停，可明确允许系统锁屏后继续服务和整理记忆。手动锁定 PersonOS 总会暂停桌面托管。独立接收服务由自己的登录项控制。
2. 新 Mac 选择「连接已有主机 → 查找专网设备」，或输入私有 IPv4、完整 MagicDNS 名称或局域网 `.local` 名称。生成请求后在已解锁的主机粘贴并勾选权限。若主机打开 iPhone 管理，已配对的手机可选择「批准新 Mac 接入」扫码确认浏览与同步。
3. 在新 Mac 选择希望同步的来源并保存。已有本机资料保留，其他来源继续按原设置处理。桌面端的 AI 会话上传不包含网页、相册或微信。插件已启用时，桌面采集可在一轮对话完成后额外检查。独立节点不安装插件。
4. 有浏览权限时，在侧栏点「个人主机」，选择原件或记忆分类，按 ⌘ F 输入关键词，回车查询主机上的可见摘录。点「本机资料」返回。设备离线时远端查询不可用。主机上的摘录经本机 AI 读取仍需原有审批。

## 边界和一致性

- [Tailscale](https://tailscale.com/docs/features/magicdns) 只提供网络路径。桌面查找设备时读取本机 `tailscale status --json`。不改 ACL、系统代理、Serve、Funnel 或路由。仅专网模式不会回退到其他接口。若启用了端口策略，需允许双方使用配对时的临时高端口和每台设备独立的后续 TCP 端口。重新加入专网导致 IP 改变时，需更新主机绑定和连接地址。
- 每台设备一把独立密钥。节点发起出站 TLS 连接。会话断线后用加密队列补发，主机回执确认后移除待发包。仅采集会话时，无变化且无待发就不请求主机。文件时间、路径哈希和回执是本机同步元数据，队列正文单独加密。源应用持有的原始日志仍由源应用管理。
- 采集用户与助手的文字，跳过识别出的子会话、工具输出和疑似密钥块。图片只保留文字标记和数量。过滤不能保证去除所有敏感内容。单份会话限制 8 MiB 文字和 50,000 条发言。被拒绝的内容保留在原处。
- 同一 Agent 与源会话标识对应同一历史。能验证前缀时只传新增发言。旧前缀不回滚长历史，分叉保留独立原件。源文件删除不会传播。主机移除原件后不会被同一历史重发恢复。传入的会话与主机早年单独在本机导入的副本未做合并。
- 主机仅有一套原件库。本机和受信设备可以读取的范围不同，配对码、设备授权和第三方 AI 读取审批各自独立。
