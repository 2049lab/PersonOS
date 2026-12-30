# 本地原件检索评测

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

引擎由产品自动选择，查看 `runtime.engine`。安装可选扩展的 `PassageMemory` 和公开环境的 `LiteralMemory` 即使包版本相同，中文能力也可能不同。只在运行时和题库指纹一致时比较改动。这里没有编码器，也没有 L2 阅读。未覆盖照片识别、语音转写、真实消息导入、桌面最终排序、自动关系推理、答案生成、实际引用和 Agent 交付。

## Agent 消费侧

在 Apple Silicon Mac 上使用 macOS 26 和对应 Swift SDK，运行以下定向检查。用临时目录编译一次小型 Swift 宿主，限制 `-j 2`。不构建整包，不启动已安装的应用。

```sh
"$PY" -IB Scripts/context_eval/consumer.py --json
```

`native.py` 从当前工作树取完整的 Swift 方法和类型，排除界面、写入、远程主机等依赖。找不到源码边界时直接失败。宿主使用真实的归档投影、`LocalStore.hybridCandidates`、`AgentReference`、`AccessHistory.record` 和回执复查、`AgentSocket`。当前仓库的本机插件在独立 stdio 进程调用 `context_read`。只连接临时 `PERSONOS_HOME` 下的 Unix 套接字。两个读者使用同一份临时归档。

测试宿主代替人在合成资料上选择全部、仅首条或拒绝。它不测 Touch ID、正式应用中的 `LocalAccess` 决策流程、长期授权或安装版。每条交付都要求回执可复现，并核验 MCP 两种响应、来源、标题、时间和原件正文。`retrieval` 统计桌面原件检索，`delivered` 只用客户端实际收到的文字评估证据，`first_only` 单列多证据题只批准首条的情况。完整证据表示有据可查，不能算作回答正确。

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
