# 从剪藏到个人上下文

## 当前版本

PersonOS 让用户在网页上选定要留下的内容。原文、片段、批注、标签和时间直接交给本机连接器，写入后可以从 Dia 跳回 Mac 原件。浏览器不需要读整个个人库。使用限制见[扩展说明](https://github.com/2049lab/personos-hub/blob/main/connectors/browser/README.md)。

视频有两个独立的时间。时间线用保存片段的本地时间排序，原件用播放器的时间码定位。用户点「视频」后看到的时间点、当时显示的字幕和备注会一起保留。主动标记了一刻，只能证明用户选择了这个片段。不能据此推断他看完了整段视频、赞同其中观点或已经掌握某项知识。

## 哪些能力适合直接复用

| 参考 | 对 PersonOS 的价值 | 接入边界 |
| --- | --- | --- |
| [Karakeep](https://docs.karakeep.com/) | 网页、标注、图片 OCR、RSS 和视频归档的完整产品参考 | 先学习不同媒体的收集方式，保持 PersonOS 无服务端依赖 |
| [CueWoven](https://github.com/eric-chenCS/CueWoven) | 按一句字幕、一个画面或正文片段找回具体位置 | 分开保存网站提供的整份字幕与实际播放期间采到的片段。它的证据备份不包含整个原视频 |
| [ArchiveWeb.page](https://webrecorder.net/archivewebpage/) | 对动态文档做交互式归档，用 WARC 或 WACZ 回放 | 仅适用于用户明确选定的归档会话。注意清除不必要的身份和请求信息 |
| [ArchiveBox](https://github.com/ArchiveBox/ArchiveBox) | 将网页的 HTML、PDF、截图和媒体副本保存在本地 | 适合作为可选的 Mac 归档工具。离线副本和原始出处应当可以互相定位 |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | 为受支持、允许下载的内容获取媒体与字幕 | 在 Mac 端独立处理，用户选择是否下载。没有下载权、受保护或不兼容时只留授权范围内的证据 |

## 优先级建议

1. **原件可用性。** 把「只有位置」「已存片段」「已有完整副本」区分开。页面失效时明确告诉用户还能找回哪些内容。先为文字、PDF、视频时间点做原文检索和重新定位。
2. **本地内容提取。** 对用户选择的附件运行 OCR 或转写，保存页码、字幕起止时间、原文和来源。解析失败保留原始文件。图片上识别出来的文字应能追溯到原图。
3. **按需归档。** 先显示是否支持和预计体积，再由用户发起。大文件交给 Mac 本地任务处理，浏览器只传任务和保存结果。[Chrome 原生消息](https://developer.chrome.com/docs/extensions/develop/concepts/native-messaging)使用 JSON，宿主回复有单条大小限制。
4. **持续观察。** 只在单独授权的来源开启。标签页音视频采集需要用户唤起扩展，[Chrome tabCapture](https://developer.chrome.com/docs/extensions/reference/api/tabCapture) 不能当成全站静默录制入口。不采集密码、登录凭据或隐私窗口，不绕过内容保护。

## 旧版 Context 的取舍

这次沿用了旧版处理过的几条规则。网页对话未完成时先等待，后续只加载到局部历史时保护已有完整记录，带附件的 Codex 会话优先用实际请求生成标题。新代码使用本机消息通道，不接旧账号或云端判断服务。

后续更值得迁移的是稳定消息标识、按来源增量导入、Cursor 多份会话合并和本地加密。迁移旧版站点适配前应逐项核对第三方授权。旧版目录中的 `AIExporter-LICENSE.txt` 标有 PolyForm Noncommercial，本次未移植该依赖。
