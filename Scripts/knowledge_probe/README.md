# 本地知识发现实验

这是一组离线对照实验。命令只读显式指定的资料，在内存中构建候选、训练小分类器，用标准输出返回统计。它不调用模型服务，不加入应用构建，也不写入资料库。请把本机真实材料和结果留在项目目录以外。

先利用原稿中的篇章结构、链接和版本，再检验正文缺少这些线索时还能恢复什么。来源对齐、段落作用、检索候选和事实成立是四个不同的判断。候选关系必须能定位到证据，不自动升级为个人经历、决策、画像或正式卡片。

实验分别看管理课的案例混淆、课程的稀有概念、技术笔记的跨目录归类、团队材料的意向与结论、研究路线的主张与依据。课程和目录提供的标签是近似参照。评估只适用于参与测试的材料。

## 复跑

用 Python 3.11 和本目录单独的依赖运行。没有使用 Kristal 运行环境，也不要求启动 App。机器已有相应的 Python 时，可以通过 `--pdf-python` 指定装有 pypdf 的解释器。脚本只读取材料，从不执行教程源码、网页或文档中的脚本。

```sh
python -B -m unittest test_probe
python -B probe.py --management "$COURSE_ROOT"
python -B probe.py --course "$TUTORIAL" --cards "$REFERENCE_JSONL" --forum "$THREAD_EXPORT"
python -B probe.py --ai "$NOTES" --research "$RESEARCH_ROOT"
python -B probe.py --team "$TEAM_LIBRARY"
```

选项可组合。可选的 `--team` 需要已有的团队文档库，目录内应包含当前连接标记和对应账号的同步记录。输出包含课程标题、案例标题、研究方向与汇总指标。团队分支只输出统计，走连接账号已选团队空间，只看当前版本匹配的本机原件。已同步和可分析分开计数。读取期间原有范围和版本有变就终止，未开始时不在清单内的新增文档留到下一次。结果只反映本机缓存。脚本不校验远端权限变化。

## 怎么读结果

- `signals.py` 使用字符 1 至 3 元 TF-IDF、类权重平衡的线性支持向量机和按组五折评估。每折都重新拟合词表。多数类基线从训练折计算。分类用于排序和分流。抽出的句子保留行号，仅作线索。近似副本按预览向量余弦相似度 0.90 连接成组，不据此删除材料。
- `lessons.py` 用结构定义三类段落。模型只能看正文，按整课隔离。另用旧版 HTML 评估，只保留讲授、史例和点评可对应的段落，去掉训练集逐字重复项。邻接规则把同章内紧接预测故事的首个讲授段暂标为点评。加入此规则前看过旧版结果，旧版是开发对照集。两版也可能改写同一故事。没有测试独立编写的历史教材。
- `libraries.py` 按题目和非空正文统计。先选片段再看参考卡名，用同等阅读量对照正文开头和章节窗口，忽略换行，标题始终保留。只核对长度至少为二的卡名字面出现，计数单位为卡名或卡名与条目的组合。文件夹分类剥离开头的元数据、一级标题与常见链接，用现有目录当弱标签，少于 10 个样本的目录仅做检索。按子专题留出时，用顶层目录下的一级子文件夹分组。跨文件夹的近似副本捆绑。检索用已有唯一目标的链接检验前五条近邻，忽略同组目标、无法消歧的目标和外链。原有链接不构成完整的相关性标注。
- `team.py` 排除未选、个人、未同步、旧版和无足够文字的材料。用标题中单一类型线索生成弱标签，从参评正文中移除标题、各级小标题和线索词。未标注的文档不加入分类评分。文字线索规则没有做全量人工标注，否定、建议、撤回、责任人的位置只用于辅助复核。
- `research.py` 从结构化材料读方向和论文的显式关系。另遮掉关系，用题名或问题、贡献、局限对照五个候选方向。保留台账冲突的编号与原始行号。演示文稿比较同序页的规范化七字符片段交集占短稿片段集的比例。只提取文字层。PDF 取首页，达到 80 字符计入可读，未做 OCR。
- 这些都是指定语料的解析器和离线实验。未实现全盘扫描、持续监听、自动建图入库、在线训练或记忆写入。比较时按资料类型分别看结果。不同语料的指标不合成一个总分。

## 跨来源调查预览

[设计和边界](../../docs/design/2026-12-17-investigation.md) · 在 PersonOS 根目录执行。以下测试只用虚构数据，回环服务不运行真实模型。

```sh
bash Scripts/prepare-pico.sh .build/ProbeOnly/Contents
node Tests/Investigation.mjs --pico
```

如需接已在本机提供 OpenAI 兼容工具调用的服务，准备一个只属于当前用户且位于仓库外的私有目录。只把允许共同分析的资料放进 `input.json`。一个目录只运行一个观察进程。端口和模型名由调用者指定。服务本身必须可信，回环地址不能保证服务不转发内容。

```json
{"complete":true,"scope":"demo-1","records":[
  {"id":"talk-4-1","origin":"talk-4","channel":"聊天","title":"活动计划","at":"2026-02-01","role":"user","text":"我准备每周主持一次读书会，练习表达。"},
  {"id":"memo-1","origin":"memo","channel":"团队","title":"活动排期","at":null,"role":"team","text":"读书会已经安排了三次练习。"}
]}
```

```sh
node Scripts/knowledge_probe/observe.mjs "$PRIVATE_DIR" "$LOCAL_PORT" "$LOCAL_MODEL" --watch
```

去掉 `--watch` 只执行一次。持续模式每 5 秒检查快照属性，替换时用同目录原子重命名。相同字节不重跑。删除输入文件不会清理检查点，撤回所有来源要发布完整空记录数组。变更授权边界时更换 scope。只有当前输入文件的 SHA-256 与输出 generation 一致时才能读结果，checking 还未完成。中途有新版本会丢弃迟到结果。工作进程异常时检查点已先过滤无效引用，重启可继续未完成的变化。模型主动暂缓不会无限重试。

由宿主分段并赋予稳定 id，同一会话或同一文档的不同片段共用 origin。每段最多 65,536 个 UTF-16 单元，建议短段并保留原始定位。role 为 user、team、material、assistant 或 unknown。at 是实际日期或带时区时间，未知填 null。complete 表示授权快照已完整，勿把一页变更数据当作完整快照。

同目录 `review.json` 包含私人候选和检查点。state.findings 只供核对，state.pending 需要复查。refs.key 为片段 id 的 SHA-256，offset 和 length 按原文 UTF-16 计数。不同快照可复用时保留稳定的原件编号。不要把输出再次当成来源。这个独立实验没有自动读取聊天、文件夹或线上账号。

## 场景和跨来源调查

[scenes.py](./scenes.py) 和 [chronicle.mjs](./chronicle.mjs) 是另一次离线试验的纯函数。它们接收调用方已经授权、清理、去重的内存数据。它们本身不读数据库或调用模型。给 OpenCode 的可见文本仍由调用方决定，不能把调试文件或上次的结论当证据。项目说明见[从场景到目标](../../docs/design/2026-12-17-scenes-and-goals.md)。

- Python 调用方构造 Event 列表并调用 propose(events)，传当地日期、毫秒起止、录音标识、可见摘要、唯一键。返回一组一组的 Event。单次处理一个人，两个用户的资料绝不能混排。跨日或大空档保留候选边界，后续允许引用多场来串同一件事。
- JavaScript 的记录使用 id、origin、channel、role、at、title、text。id 在同一用户范围内唯一，工具引用格式暂用 S 加九位小写十六进制数，或 E 加正整数。origin 为原件，at 为本地日期或 null，role 可为 user、team、material、event 或 unknown。可附加 group（项目目录）、offset（片内偏移）、revision。真实外部来源标识和版本应由调用方绑定，试验内的顺序号不能跨快照充当永久 ID。
- panorama(rows) 取多样的原件窗口。investigate(rows, {task, overview, context, limit}) 提供只读 probe、inspect，供离线宿主装载。将模型最终文本交给 complete，读取 result() 的 missing、seen 与 refs。未命中完整短语时 partial 是降级匹配。只验证编号可见，不自动提交。
- changePlan(previous, rows, claims) 比对完整的同范围快照，previous 是上次返回的 now，claims 中每项为 id、refs、aliases。丢失或修订证据的旧判断先退出预览；新证据命中别名只要求复查。禁止把分页、截断或读取失败当成完整快照。重复输入无变化应跳过模型。别名命中依赖调用方质量，当前不处理跨语言指代。

在本目录用 Python 3.11 运行 `python -B -m unittest test_scenes test_probe`，项目根目录运行 `node Tests/Chronicle.mjs`。实测使用独立的临时 OpenCode 宿主和受限快照。代码库不保存个人数据、试验账号、模型密钥或个人答案。

## 主线和记忆候选

先用 narrative.mjs 的 narrate(records, {scopeID, asOf, run})。run(stage, task) 为调用方提供的隔离宿主，限制模型、工具、费用和超时。以当前已授权快照为输入，asOf 是本次观察日期。先读分散在各月份与不同会话的样本，再独立检查本人自述和跨期线索。引用编号不可见或缺失时不展示对应稿件。输出是有待复核的文本。没有带日期的当事人或事件材料时跳过。历史回测需在调用前去掉未来增补的标题和未注明日期的文档。

需要结构化调查时另调 review.mjs 的 review(records, {scopeID, asOf, run, evaluate})。evaluate 额外使用两组不同的原件做交叉核对。snapshot 是可导航的调查假设，packets 为按类型独立校验的证据包，narrowed 为未通过的包中能进一步缩小的判断。不同产物不能相互担保。refresh 只处理实体快照的撤回和复查清单，叙事和原始候选需按授权范围重新生成。设计见[记忆页里的对象](../../docs/design/2026-12-17-memory-entities.md)。从项目根运行 node Tests/MemoryEntities.mjs。


## 复查动机和时间

[motive.mjs](./motive.mjs) 只处理当前授权范围内的离线片段。对同一份已清洗快照运行 motiveSeeds(rows, query) 分层选样。query 是用户问题中的短语数组。beforeNaming 选取不含项目名称的背景片段，relationSeeds 从共同出现的词找更名、分工和使用关系。三次检索各自用原件，不把上次的文字结论传入下一次。选样规则是启发式的，命中或高频不意味着归属或动机。group 标记的项目档案不作后两步的初始证据。

对需要复查的编号运行 clockWindows(rows, refs)。可选字段 instant 为有时区的原始时间，at 为统一时区的本地日期，只有精确时间参与分钟窗口。宿主可把不同来源的同日短窗交给 investigate；只交候选证据编号，最终显示用 sourceTimeline 回填来源、时间、角色。evidenceMix 分别统计首轮样本、实际读到和最终引用的覆盖。来源为空时仍要检查关键原件是否漏读。时序本身不证明因果，录音二手摘要不赋予本人身份。此试验不接正式记忆。项目根运行 node Tests/Motive.mjs。
