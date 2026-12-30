# Kristal 0.2.3 与 TiMem

PersonOS 的原件、连接器、知识卡、主线和离线发布共用 `kristal[timem]==0.2.3`，TiMem Core 固定为 0.6.1。原件库关闭后台生产，各派生库仍独立存储。

## 输入如何分类

沿用 [Kristal 的八种标准输入](https://github.com/2049lab/kristal/blob/aba300cda8446f9b58c2f78c7fa73166d456d4ae/docs/concepts.md#4-数据类型)。只有合并、切段、归属、定位或授权方式不同才拆类型。来源应用、网址、频道和群聊属性随原件保存。输入类型决定如何处理证据，记忆类型决定如何消费证据。

| 输入 | 原件类型 | 处理理由 |
| --- | --- | --- |
| 本人手记 | `document/note` | 正文可核验为本人书写。附件、批注和引文单独处理 |
| 剪藏、可选文档库、已提取文本、知识卡 | `document/doc` | 整篇替换。剪藏按 `x.personos.browser` 筛选并核对通道。知识卡在独立库内按整卡切段 |
| 有发言时间的 AI 会话 | `conversation/agent.session` | 保留用户与助手角色，切段尽量对齐会话轮次。网页导出缺少发言时间时保存文档和原始轮次 |
| 仅有转写的交谈 | `conversation/transcript.ambient` | 按时长和停顿切段，保留说话人及时间。说话人标签本身无法证明是本人 |
| 独立录音、图片、视频 | `media/audio`、`media/image`、`media/video` | 证据可定位到媒体。离线验证分别附带转写、描述、分镜 |
| 未拆解的受支持文档或代码 | `media/file` | 交由文件解析器处理。只需保管的附件留在文档或手记中 |
| 可选聊天库的单聊、群聊 | `conversation/chat.im`（本机扩展） | 按会话和话题分组，按消息 ID 增量合并，段内保留每条消息的角色和定位 |

## IM 与归属

可选聊天连接器入库时通过嵌入式管理服务登记类型，已有定义不覆盖。主线派生库和临时检索库都注册消息清洗和切段策略。只有类型定义时能保存，缺少策略时不会产出段。微信仍使用独立的消息库。

- 官方 Kristal 适配器按角色、说话人和内容选择 TiMem 流。AI 会话与 IM 都可以进入 `chat`。直接调用 `timem-core` 的标准原件入口只接受它列出的八种输入。
- Kristal 0.2.3 的 TiMem 适配器保留 `participant` 和说话人，并传递来源提供的 `observation_id`、`kind`、`subtype`、`origin` 及结束时间。查证时使用 `context(include_segments=True)` 返回的段、消息 ID 和原件版本。聊天中的本人引文还要核对当前账号与原始发送人。命中一段不代表段内每句话都与查询匹配。
- 主线派生库按 `chat.im` 保留时间和角色，对消息 ID 和发送人标识取摘要。跨来源归并使用 TiMem Core 的八类原件入口，只在该入口把 IM 段作为参考材料处理，保留逐条消息的定位。正式离线生产独立读取已授权的文本快照，在切段和归属判断中单独识别 IM。群聊讨论本身不能作为本人的决定、行动或意图。

## 记忆路由

[应用配置](../Mac/Kristal/memory-routing.toml)固定启用 TiMem，允许所有输入类型（`*/*`），单独关闭 TiMem 的 JEV 分档。每个进入记忆生产范围的有效段都可交给 TiMem。人生时间线和社交图谱各自启用 JEV，可以独立跳过同一段。Kristal 0.2.3 未指定类型或组合规则时会查询全部已启用的切面。

本机主线从获准的原件快照生成段。官方 `timem` 提供按需检索，本机 [`timem_stories`](../Mac/Kristal/timem_kristal/production.py) 将跨来源关联写成带授权标签和来源的主线。两者共享来源范围，都直接使用段，主线所需的分组仍由 TiMem 完成。正式离线生产单独把已审核的解释发布到 `timem`，不会再向段写入解释对象。

已有 `TiMem/production/atlas.db` 时，应用只依据该版本和当前权限重建浏览索引。升级不会重跑私人推理。没有发布版本时，使用独立的 0.2.3 派生库构建本机主线。暂停的来源、未授权资料、尚未成段的原件都不会因为通配符自动加入。

## 搜索范围

[时间线搜索](local-mac.md#记录与搜索)直接查找本机原件，按标题、正文、来源或标签返回记录。无需等待主线生成。在「记忆 → 主线」按 ⌘ F 则查找当前的主线内容。两处搜索均无需配置模型。

## 运行环境

开发版所有应用入口使用 `Runtime/kristal-0.2.3`。发行版只内置一份 `Runtime/Archive`，Node 的收件箱使用同一路径。主线适配器随应用发布，原件库与派生库保持独立。

[离线发布环境](../Scripts/prepare-memory-production.sh)单独准备，运行时使用同一个开发版解释器。基础搜索和日常构建不需要此步骤。使用 [TiMem 公开源码](https://github.com/2049lab/timem/tree/a8f74b93bd9bced44ac9edcaf67097f64c19a634/src/timem) 的扩展时，将 `TIMEM_SRC` 指向含有 `timem/production.py` 和 `timem/consolidation.py` 的 `src` 目录。准备脚本只构建新目录并验证模块导入。发布任务仍受原有快照、审批和生产锁约束。

```sh
git clone https://github.com/2049lab/timem.git .build/timem
git -C .build/timem checkout --detach a8f74b93bd9bced44ac9edcaf67097f64c19a634
export TIMEM_SRC="$PWD/.build/timem/src"
```

## 验证

在开发环境运行 `bash Tests/run.sh --timem`。安装 ffmpeg 后会生成临时媒体样本并验证全部八种输入。测试使用虚构数据、真实 Kristal 和 TiMem、本地模拟模型，检查消息归属、跨应用隔离、替换、撤回以及分散关键词查询。媒体测试不评估自动转写或图像识别质量。

设置 `TIMEM_SRC` 后，同一套测试还会验证离线切段、引文和来源覆盖。
