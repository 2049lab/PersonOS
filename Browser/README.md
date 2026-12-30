# PersonOS 浏览器剪藏

Chrome Manifest V3 扩展。工具栏图标打开侧栏，在不支持侧栏的浏览器上尝试打开独立小窗。网页内容只通过 Native Messaging 发送给这台 Mac 的 PersonOS。无需登录。网页正文提取和 Markdown 排版使用随扩展打包的 Defuddle 和 markdown-it。

## 安装

1. 将 PersonOS 拖到「应用程序」并从那里打开。在「连接器」找到浏览器剪藏，点击「准备扩展」。应用会为 Chrome 和 Dia 注册本机连接器，不会自动加载扩展或更改浏览器设置。请勿直接从 DMG 注册。
2. 点击「复制路径」。在 Chrome 或 Dia 的扩展管理页打开开发者模式，选择「加载已解压的扩展程序」。按 ⇧⌘G，粘贴路径，按回车并选择该目录。将 PersonOS 固定到工具栏。
3. 打开普通网页，点击 PersonOS。展开「更多」可查看本机连接状态。更新应用后，在扩展管理页重新加载 PersonOS。若提示「未连接」，检查本机连接器的注册和可执行路径。若为「已暂停」，检查 Mac 应用里的浏览器访问开关。

应用优先使用随包的 `Contents/Resources/Browser`，也支持旧安装脚本复制的 `~/Library/Application Support/PersonOS/Browser`。本机连接器名为 `com.personos.local`，只允许 `chrome-extension://fmiijgjgdlcnhfclofbhpmamhhjegbdn/`。应用会保留匹配的注册文件。若连接器路径或权限有冲突，准备会停止，不覆盖原文件。请检查是否保留了另一份 PersonOS，优先在原安装位置更新。

## 操作

- **网页与对话** 点击扩展图标后直接阅读图文，点底部「剪藏」或按 ⌘ Return 保存。需要补充内容时，点「批注」或「标签」，按 Esc 收起编辑区并保留输入。ChatGPT、Claude 和 Gemini 的可识别会话页会按消息显示。只读当前页面已经加载的文本，长对话中网页未渲染的内容可能缺失。识别失败时提供普通网页预览，自动模式会跳过。对话按页面提供的消息边界交给本机 AgentsView 读取器，保留我和助手的角色与顺序。剪藏时间只表示保存网页的时间。检测到疑似密钥或系统包装时拒绝本次对话保存，避免静默丢失发言。旧版扩展需在扩展管理页重新加载。
- **选区与截图** 默认保存全文。选中文字后打开或刷新侧栏，勾选「仅保存选中内容」，可编辑批注和标签。保存时保留引文和前后文定位信息，浏览器支持时在当前页高亮，刷新后不自动重画。「更多 → 截取可见区域」只截当前网页的可见区域，先预览再保存。请检查屏幕中的敏感内容。
- **视频网页** 普通剪藏会保留可读正文。预览时若能识别已播放的可见视频，自动附上时间点和正在显示的字幕。刷新可更新进度。补充批注和标签后点「剪藏」，即可在历史中按「视频此刻」筛选，或搜索时间点和字幕。保留网页标题与清理后的链接，标准 YouTube 观看页会在正文附上带时间点的分享链接。
- **自动保存** 默认关闭。在「更多 → 自动保存设置」里按站点分别授权，刷新此前已打开的对话页。当前页安静约 2.4 秒后，若已加载的问答以用户提问开始、AI 回答结束，且页面没有可识别的生成中标记，扩展会再次确认内容稳定后再尝试写入。同一网址的自动记录按 ID 更新，手动剪藏仍独立保留当前预览。关闭后停止自动写入，既有记录继续保存在本机。
- **新增书签** 单独授权后，仅在浏览器新增书签时保存标题和网址。不会扫描存量书签，也不会后台打开网页。有正文需求时请在源页面手动剪藏。
- **历史与日志** 搜索最近最多 50 条剪藏的标题、正文摘要、来源、批注和标签。筛选后可查看详情，较长正文及截图请在 Mac 应用中查看。「更多 → 保存日志」只保留最近 40 次操作的时间、类型、AI 来源和结果。连接器未成功确认的记录显示失败，不在浏览器持久缓存待发送原文。

## 文章与图片

手动剪藏普通网页时，侧栏按文章结构预览。保留标题、来源、可识别的作者与发布时间、摘要、图片位置、标题层级、链接、列表、引用、表格和代码。发布时间和剪藏时间分开，原页缺失的字段留空。点图片可放大。选区、截图和自动对话不走文章处理。

预览按原文顺序加载 HTTPS 图片和内嵌图片，可在「更多」中关闭默认开启的「离线保存图片」。手动保存时若启用此项，扩展仅向文章图片所在的 HTTPS 站点请求临时访问，不发送登录凭据或来源页，不跟随重定向。拒绝授权、图片不可读或超出容量时保留可用链接，并提示离线数量。内嵌图片随文章保存，超限会提示。Mac 和历史详情优先读取本地图片。旧的纯文本剪藏保留原样。

正文使用 Markdown，图片数据放在可导出的 Markdown 附件，搜索和普通授权读取不包含图片字节。阅读器不执行网页脚本。更新应用后需在扩展管理中重新加载扩展。

## 权限与限制

- 常驻权限为 activeTab、scripting、nativeMessaging、storage、sidePanel。没有常驻全站访问、浏览历史、Cookie 或剪贴板权限。自动会话开关只申请对应 AI 站点的访问权。新增书签开关使用浏览器提供的 bookmarks 权限，仅监听新增事件。
- 不读取用户账户、登录凭据、私有 API 或网页表单值。网址去除片段和大部分查询参数，只保留部分常见内容标识，因此部分网页链接可能需要重新定位。浏览器系统页、隐私窗口和受限页面不支持剪藏。
- 视频进度仅读取当前标签页主文档中已加载、位于可见区域的 HTML5 视频。优先选取正在播放的视频，其次按可见面积选择。不跨入内嵌网页，不读取媒体流地址，不下载音视频或截取画面。只读取播放器当前显示的标准字幕轨，未开启字幕、画面内嵌字幕或网站自行绘制字幕时仅记录时间点。
- 浏览器重启或扩展更新后，仅在本机已保存开启状态且浏览器仍授予对应权限时恢复自动监听。更新前按 ID 向本机回读原记录。只有新内容在完整消息边界内包含原文，才允许扩展已有记录。虚拟滚动导致历史缺页、修改旧消息、切换分支或原文达到连接器的 780,000 字节回读上限时，保留原记录并在保存日志中提示手动另存。
- 自动模式依赖网页已渲染的文字和可见状态。首次保存前无法核验页面是否包含所有历史。若网站改版、缺少生成标记或用户中止回答，无法保证首次捕获的答复完整。不会在后台抓取历史对话或下载对话图片。
- 单次消息按序列化后小于 12 MB 控制。内容过大时可改选部分文字。所有发送的数据仍受 PersonOS 的浏览器访问开关控制。

## 测试

首次从源码运行前，先在仓库根目录执行 `Scripts/prepare-browser.sh`，按锁文件安装开源依赖并复制浏览器包和许可证。Mac 构建会自动执行。

在仓库根目录运行本机注册测试。它使用临时目录模拟安装位置及两个浏览器，检查随包目录优先、旧版回退、来源限制和已有连接器冲突。

```sh
testdir=$(mktemp -d)
xcrun swiftc -parse-as-library Mac/App/BrowserExtension.swift Tests/BrowserExtensionCheck.swift -o "$testdir/check"
"$testdir/check"
rm "$testdir/check" && rmdir "$testdir"
```

运行单元测试需要 Node.js 22 或更新版本。浏览器测试另需本机 Playwright Core 和 Chrome for Testing。在本目录运行以下命令。

```sh
node --test tests/core.test.mjs
export PLAYWRIGHT_CORE=/absolute/path/to/node_modules/playwright-core
export CHROME_TEST_BIN="/absolute/path/to/Google Chrome for Testing"
node tests/article.mjs
node tests/browser.mjs
export PERSONOS_TEST_BRIDGE=../.build/PersonOS.app/Contents/Helpers/PersonOSBridge
node tests/browser.mjs
python3 tests/startup.py "$PERSONOS_TEST_BRIDGE"
```

在仓库根目录可单独验证 Markdown 附件和批注更新，使用隔离的原件库。

```sh
work=$(mktemp -d)
mkdir -p "$work/Helpers" "$work/Resources"
ln -s "$PWD/.build/PersonOS.app/Contents/Resources/Kristal" "$work/Resources/Kristal"
xcrun swiftc -parse-as-library Mac/Shared/*.swift Link/ContextTags.swift Tests/WebArticleCheck.swift -o "$work/Helpers/check"
PERSONOS_HOME="$work/library" "$work/Helpers/check"
```

浏览器测试使用临时用户目录和合成 HTML，拦截全部 HTTP(S) 请求。测试副本预授予页面和书签权限以模拟浏览器授权，正式 manifest 不含这些预授权。第一轮使用模拟连接器，第二轮使用唯一的临时连接器名和独立 PERSONOS_HOME 调用已编译的本机程序。测试退出时清理临时目录。自动测试覆盖侧栏文档在独立小窗内的工作流程。真实连接器测试还会重启临时 Chrome，验证加载片段、生成中提示和完整对话续写。测试不会触发真实浏览器的授权弹窗、打开 Mac 应用或访问真实 AI 账号。
