# 检索调试与评测

Mac 端打开「设置 → 高级」。默认不需要模型、账号、个人归档或后台服务。在「检索配置」把候选上限改成 1，先别点应用。进入「调试」，选择基础集 Q13，打开默认对比并跟踪。原先日期和改期原因来自两份原件，可以看到哪一项被上限截掉。进入「评测」跑 58 道固定中文问题，查看多证据齐全数，再点「调试这道题」回到检索过程。

## 同题对比

在「调试」页选择「试用方案」，输入同一个问题，比较返回的原文、次序和正文字符数。选择内置方案时，对照组是当前草稿。选择当前草稿时，对照组是默认配置。两边使用相同的合成原件、问题和来源范围。试用不会修改正式设置。把方案复制成草稿后，可继续微调并运行混合题库，检查专用方案对其他问题的影响。

返回字符数按实际检索摘录中的 Unicode 码点累计，不含标题、来源、发言人和协议开销。多轮素材只展示 TiMem 指向的原文范围。发言人后的数字是对话中原始的发言序号，跳号表示中间的发言未被选中。详情中的候选摘录可能来自预算裁剪前的检索阶段。这里使用纯文本合成资料，不代表向量检索质量、真实库延迟或最终 Agent 交付大小。

在命令行中，`--compare` 使用默认配置作为对照，也可以用 `--compare-with` 指定另一份配置。两者互斥。以下命令对比同一主题在两种任务中的表现。

```sh
PY="$PWD/.build/context-eval/bin/python"
"$PY" -IB Scripts/context_eval/lab.py trace --question '栖帆灯会' \
    --options-file Scripts/context_eval/profiles/resume-session.json \
    --compare-with Scripts/context_eval/profiles/review-recent.json
```

### 体验多轮讨论

从合成资料选择「多轮讨论」，先试「灯塔夜航」。同一份小型合成库包含两段不同助手参与的工作对话、后来的重复追问、会议纪要、现场照片转写和修订文件。分别试「继续上次会话」「回顾近期内容」和「核实原件」。还可以保留当前草稿，直接输入「继续上次灯塔夜航的讨论」观察 TiMem 如何识别意图。该演示独立于 58 道固定评测题，只用于本地检索跟踪，不生成问答请求。

## 开发环境

已有开发运行时可直接用下方的 `PY`。从干净的仓库开始，只跑 Python 评测可用这个独立环境。首次安装依赖需要联网，之后检索与评分均可离线运行。

```sh
python3.11 -m venv .build/context-eval
PY="$PWD/.build/context-eval/bin/python"
"$PY" -m pip install -r Mac/Kristal/requirements.txt
"$PY" -IB Scripts/context_eval/lab.py trace --compare --options '{"topK":1}' --question '栖帆灯会试灯原先定在哪天，又为什么要改期？'
"$PY" -IB Scripts/context_eval/lab.py evaluate --compare --options '{"topK":1}' > .build/compare.json
"$PY" -IB Scripts/context_eval/test_lab.py
"$PY" -IB Scripts/context_eval/test_facets.py
```

命令行和应用使用同一份 [lab.py](lab.py)。应用只打包明确列出的脚本和合成题库，见 [prepare-retrieval-lab.sh](../prepare-retrieval-lab.sh)。完整 Xcode、macOS 26 和已检出的 Hub 子模块可额外运行 `"$PY" -IB Scripts/context_eval/test_settings.py --preview`。它在临时目录用 `-j 2` 编译设置页面和原生通信代码，使用实际打包资源验证配置、追踪、题库、输入摘要和评分。手写回答只测评测器。可选预览图留在本目录的 `.build/preview/`。

## 配置和影响范围

「管理配置」导出草稿，在另一台 Mac 导入时仍为草稿。点「应用配置」才写入本机偏好。可恢复默认值或撤销未应用的改动。有效的完整 v1 文件如下。

```json
{"version":1,"mode":"auto","revision":"auto","topK":0,"rerank":true,"deduplicate":true,"readings":true}
```

| 字段 | 行为 |
| --- | --- |
| `mode` | `auto` 允许本机可用的向量参与查询，`text` 只做文本查询。不会下载模型或变更后台索引任务。 |
| `topK` | 0 遵循调用方限制，实验默认 5。1–20 进一步限制共享上下文结果。直接搜索、标签和最终合并的结果数另由调用方决定。 |
| `revision` | `auto` 识别问句，`current` 偏向现行记录，`history` 追溯历史。强制偏好可能漏掉前后变化。 |
| `rerank` | 多项证据、不同来源和版本的覆盖重排。关闭后按匹配强度和优先级排序，仍检查问题范围。 |
| `deduplicate` | 合并跨原件副本和可核对的转发。一份原件仍只出现一次。 |
| `readings` | 仅在调用方本来允许时纳入已完成的会话阅读。 |
| `contextType`、`intent` | 类型和使用意图分开配置。显式请求优先，未指定的维度交给 TiMem 识别。 |
| `maxChars` | 0 跟随请求，256–16000 可收紧正文预算。标题单独命中时只显示原件标题和来源信息，不计入正文。 |
| `ranking` | `default` 保留任务排序，`fusion` 采用融合顺序，`recent` 按相关原件时间倒序。 |

配置不接受路径、权限或版本白名单。每次查询仍检查当前授权、版本和排除项。扩展字段同时更新 [Swift 配置](../../Mac/App/RetrievalOptions.swift)、[共享检索器](../../Mac/Kristal/original_search.py)中的 `RetrievalOptions` 以及对应测试。跨版本保留未配置时的默认行为。向量维数、窗口和重叠长度属于索引格式，变更前需设计重建策略。

## 复现与调试

- `lab.py catalog` 列出所有问题。`trace` 可选 `--suite baseline`、`--suite blind` 或 `--suite discussions`，`evaluate` 默认依次创建两份相互隔离的合成归档。使用 `--options-file personos-retrieval-v1.json` 复用应用导出的配置。也可以通过 `--options` 只覆盖少数字段。
- `--source all|chat|file|photo|meeting` 限制合成资料来源。对比使用同一可见范围，两边分别使用所选配置，未指定上限时最多返回 5 条。来源过滤和 `--budget` 只用于实验。按排名截取文本时，预算以 Unicode 码位计，0 保留全部。只有 `rows[].excerpts` 里的正文交给答题模型。题目标签始终留在评分端。
- `trace.candidates` 包含候选原件、摘录、来源、版本判断和去留原因。`strength` 是文本匹配强度，`priority` 是标题和修订加权，都不是概率。耗时包含首次准备，默认对照会复用已加载的临时库，不能直接当性能基准。记录只保留在本次界面，主动导出的跟踪文件包含手写问题。
- `summary` 统计检索，`delivered` 统计摘录截取后的证据，`baseline` 为对照组，`comparison` 记录对照组的完整配置。界面实验不经过 Agent 授权传输。用 `consumer.py --options-file personos-retrieval-v1.json --json` 独立核验 Agent 真实交付，调用方固定最多 5 条。配置只注入测试宿主的进程内偏好。
- `lab.py evaluate --prompts` 导出仅含 `instructions` 和 `prompt` 的输入映射。模型接入方保留输入摘要作键，将每题原始 JSON 回答作为**字符串**作值，即可在界面导入或用 `lab.py evaluate --replay replies.json` 打分。精简摘录模式加 `--compact`。题库、来源、配置、预算和回答要求应保持一致。摘要只绑定模型实际收到的输入，缺失回答不计分。
- 「用分析模型作答」需已有供应商模型、允许外部资料分析且逐次确认整批请求。仅固定合成题可调用，无工具、无 Agent 会话。运行中可停止，保留页面内的部分回复并支持同模型继续。请求可能产生费用。自定义问题只在本机调试。导出评测报告会包含模型回答，分享前自行核对。

## 自定义题库

将两个 JSON 文件放入同一目录，以下例子无需修改仓库内置数据。使用唯一编号及带时区的不同时间，来源可选聊天、文件、照片转写、会议。每个正例用 `need` 指向必须在原件正文出现的证据片段。缺证题使用空 `need` 和 `why`。

```sh
sample=$(mktemp -d)
cat > "$sample/originals.json" <<'JSON'
{"X1":{"source":"文件","title":"装箱单","project":"绿篱","text":"背包放在石阶旁。","at":"2025-10-25T00:00:00+08:00"}}
JSON
cat > "$sample/questions.json" <<'JSON'
[{"id":"T1","question":"背包放在哪儿？","group":"物件","need":{"X1":"放在石阶旁"}}]
JSON
echo '{"放在石阶旁":[["石阶旁"]]}' > "$sample/facets.json"
"$PY" -IB Scripts/context_eval/lab.py evaluate --fixtures "$sample"
```

`--fixtures` 仅供本地命令行使用，模型自动调用资格始终关闭。可选的 `gaps.json` 按缺证题编号和原件编号标出明确未定的原话。[facets.json](facets.json) 用原证据片段作键，外层数组列出必须覆盖的事实，内层数组列出同一个事实可接受的原文写法。空数组表示辅助来源，缺引会单列。未标注的事实仍按原始短语匹配。新增规则要补相似编号、错误人物、过时提议、重复引文和错误单位等反例。

## 回答评分 v2

原有严格评分继续要求完整短语。新增的 [事实评分](facets.py)允许短答案和同一原件分条回答，不接受仅在长引句中出现正确内容、回答实际指向其他事实的情形。它核对显式标注和逐字引用，无法判断任意自由改写。可复用旧的完整 DeepSeek 交付和回答离线评分，不需要密钥，也不会联网。

```sh
"$PY" -IB Scripts/context_eval/deepseek_eval.py "$out/consumer.json" --replay "$out/live/replies.json"
```

| 指标 | 核对内容 |
| --- | --- |
| `facts.correct` | 基于实际摘录作答或在证据不足时拒答 |
| `facts.end_to_end` | 题库有答案但摘录漏证时，即使合理拒答也算端到端失败 |
| `facts.bad_citations` | 错源、伪引、引句不支持回答、重复或错误事实等，逐条原因见 `grade.facts.citations` |
| `facts.incomplete_sources` | 作答时遗漏了标注的来源，独立于事实覆盖 |
| `strict.negative_abstained` | 在已评的原始缺证题中正确拒答的数量 |

固定题已公开，适合做回归和诊断。使用评测发现的问题调整规则后，应另取未参与调优的题目验证泛化能力。

## 原始 40 题基线

40 个固定中文问题、30 份虚构原件。只用仓库已有的 Python 3.11 和 [Kristal 依赖](../../Mac/Kristal/requirements.txt)。不需要账号、模型、运行中的应用或用户归档。已有开发运行时的 Mac 可在仓库根目录执行以下命令，其他环境将 `PY` 指向已具备同一套依赖的解释器。

```sh
PY="$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3/bin/python"
"$PY" -IB Scripts/context_eval/run.py
"$PY" -IB Scripts/context_eval/run.py --json
"$PY" -IB Scripts/context_eval/run.py --keywords
```

默认原样提交问句，按引擎顺序打印前五和原文。加 `--json` 可保存完整结果，包含运行时、题库指纹、每题的目标引文、命中名次、缺项、返回摘录、来源、版本、原生定位信息（如有）及授权前后记录。`--keywords` 单独提交预先人工写好的搜索词，只用于定位问法差异，不能合并到自然问句得分。两种模式都不会用目标答案改写查询。

## 测了什么

- 运行独立进程，在临时 HOME 中用 `archive.request` 写入合成原件并读回。通过同一个 `original_search.DesktopSearch.call` 查询真实授权快照。没有替换 SDK、排序器或检索结果。正式题目不向引擎提供标注、项目、身份或期望来源。
- [原件](originals.json)中的聊天是结构化会话的用户发言，文件和照片转写是导入的文本，会议是手记形式的纪要。稳定编号可回查正文。真实资料和外部路径没有输入接口。
- [问题](questions.json)分原件、变更与重复、人物与项目、授权与缺证四组。每个 `need` 键对应一份必需证据，值为该证据必须包含的原句片段。源文相同或转发的记录用 `copy` 明确归组，可替代该事实，不能充当第二份独立证据。
- 分母为 36 道有依据的问题。ID 命中只看目标组，证据命中还要求返回摘录可在对应正文逐字定位且包含目标片段。齐全要求所有必需证据都满足。4 道缺证题只记有无候选，不能推断模型会不会拒答。
- 所有前五候选都纳入风险计数。同组从第二条起计重复。仅在标有 `stale` 的问题中计旧版，追溯历史时旧版可以是正例。`namesake` 只统计问明身份却混入另一位同名者的候选，`other_project` 只在指定单个项目时统计异项目。各类可重叠，首位和涉及题数分列。候选混入不能直接证明生成答案引用错了。
- Q33–Q36 使用不变的调用方允许清单复查文件通道停用和 Kristal 原件级拒绝，再恢复权限。每题额外用一个原文短语做阳性对照，撤回期间用独立原件 L07 检查检索仍可用。前后对照和复查不进入主分。命中被撤回项、恢复失败或阳性对照失效均以非零退出。自然问句原先没召回时标记 `uncovered`。低命中率本身不使进程失败。

## 比较限制

桌面和 Agent 使用随包的 Kristal 适配器与独立安装的 TiMem，版本见 `runtime`。只在运行时和题库指纹一致时比较改动。这里没有编码器，也没有 L2 阅读。未覆盖照片识别、语音转写、真实消息导入、桌面最终排序、自动关系推理、答案生成、实际引用和 Agent 交付。

## Agent 消费侧

在 Apple Silicon Mac 上使用 macOS 26 和对应 Swift SDK，运行以下定向检查。用临时目录编译一次小型 Swift 宿主，限制 `-j 2`。不构建整包，不启动已安装的应用。

```sh
"$PY" -IB Scripts/context_eval/consumer.py --json
```

`native.py` 从当前工作树取完整的 Swift 方法和类型，排除界面、写入、远程主机等依赖。找不到源码边界时直接失败。宿主使用真实的归档投影、`LocalStore.hybridCandidates`、`AgentReference`、`AccessHistory.record` 和回执复查、`AgentSocket`。当前仓库的本机插件在独立 stdio 进程调用 `context_read`。只连接临时 `PERSONOS_HOME` 下的 Unix 套接字。两个读者使用同一份临时归档。

测试宿主代替人在合成资料上选择全部、仅首条或拒绝。每组另用同一片段做两次带类型、意图和 256 字预算的 MCP 请求，验证指定已授权来源可以返回原文，指定无记录的来源返回空。两次检查不计入题目得分。它不测 Touch ID、正式应用中的 `LocalAccess` 决策流程、长期授权或安装版。每条交付都要求回执可复现，并核验 MCP 两种响应、来源、标题、时间和原件正文。`retrieval` 统计桌面原件检索，`delivered` 只用客户端实际收到的文字评估证据，`first_only` 单列多证据题只批准首条的情况。完整证据表示有据可查，不能算作回答正确。

默认 `--suite both` 将原 40 题和 [18 道留出题](blind/questions.json) 分开运行，也可传 `--suite baseline` 或 `--suite blind`。留出题使用另一份 17 条合成资料的归档，没有给引擎提供答案或关键词。这组题在首次评测时未参与当前引擎调优，公开后应当视为固定回归集。

`support` 将证据分为齐全、部分、遗漏、原文明确说明尚未确定、没有足够依据。最后两项对应缺证题，只有实际收到 [标注的未定措辞](gaps.json) 才算 `explicit_gap`。有候选或能找到“暂拟”均不能证明最终票价。输出中星号表示返回文字支持一个目标事实。风险标签来自题目和原件的独立标注。

## 最终回答与误引

```sh
"$PY" -IB Scripts/context_eval/test_consumer.py -v
"$PY" -IB Scripts/context_eval/consumer.py --generate --json
```

`--generate` 在另一临时目录使用 Apple Foundation Models 默认本机模型。每次只传问句和 MCP 返回的条目，使用独立会话、温度 0、最多 800 个输出 token。只有支持简体中文且可用时才生成。缺少模型时 `output` 记录未覆盖题数，`summary` 为 null。默认不生成。此步骤评估本机模型基于工具结果进行摘录式问答的效果，未测任意外部 Agent 的自由改写。

对其他已在本机运行的推理程序，可分两步导出和回放。两次使用相同的代码、运行时和题集。

```sh
out=$(mktemp -d)
"$PY" -IB Scripts/context_eval/consumer.py --suite blind --prompts > "$out/prompts.json"
# 使用本机模型依次读取每个 instructions 和 prompt，按相同键将回答写入 $out/replies.json。
"$PY" -IB Scripts/context_eval/consumer.py --suite blind --replay "$out/replies.json" --json
```

输入是按提示内容 SHA-256 索引的 JSON 对象，相同输入合并一次。回放文件保留相同的键，值为模型原始响应字符串或解析后的回答对象。只接受与本次实际交付内容匹配的键，缺失的键记作未覆盖。回放单列为 `offline_replay`，来源无法验证。测试中手写的错误示例只验证计分逻辑。

- 回答约定为 `{"status":"answer","claims":[{"id":"…","quote":"…","answer":"…"}]}`。每个回答短语必须逐字出现在引句中，引句要能从交付文字复查，所引原件及回答短语还须支持该题的目标事实。无关材料、旧提议、同名者或错项目均记错。重复材料不补齐另一项事实。
- 只要本次交付不足以回答全题，预期 `{"status":"insufficient","claims":[]}`。缺证强答和有据不答分别统计。只批准首条的题另算，不能从全部候选中补取材料。
- `output.all` 和 `output.first_only` 分列可支持题正确数、应说明不足题正确数、原始缺证题正确数、坏引文数及逐项原因。格式非法计错误，模型不可用、调用失败或未回放不计正确也不计错误。该严格评分只核对标注事实和逐字证据，可能漏计正确意译，不能替代开放式语义审查。

## DeepSeek MaaS 实测

`deepseek_eval.py` 仅用于已有 DeepSeek 私有路由的环境。使用项目现有的模型配置校验和 httpx，不写入用户归档。以下第一组命令只做本机取证、测试和发送前检查。

```sh
out=$(mktemp -d)
"$PY" -IB Scripts/context_eval/test_deepseek_eval.py -v
"$PY" -IB Scripts/context_eval/consumer.py --suite both --json > "$out/consumer.json"
"$PY" -IB Scripts/context_eval/deepseek_eval.py "$out/consumer.json"
```

明确授权调用云端后才使用 `--send`。它对原 40 题和独立 18 题的全部获准候选各发一次，共 58 个请求。每次只发送固定问答指令、问题和最多 5 条合成 MCP 摘录，无历史会话、标签答案和额外的首条对照。发送前检查整套语料指纹，逐项核对原件、时间、来源和正文。禁用重定向和代理，核对返回模型，失败不换模型。用新的输出目录，防止把旧回答混入本次结果。

```sh
"$PY" -IB Scripts/context_eval/deepseek_eval.py "$out/consumer.json" --send "$out/live"
```

`requests.ndjson` 保存成功响应、输入摘要和用量，`replies.json` 可供 `consumer.py --replay` 离线评分。`scores.json` 保留原评分器严格分数及独立的 `citation_audit`。严格评分要求回答本身逐字包含标注短语，`bad_citations` 也计入回答过短的情况。审查实际误引时应分开看引句无法核验、引用错源、回答脱离引句、事实只在引句出现和遗漏所需来源。多条错误可重叠。
