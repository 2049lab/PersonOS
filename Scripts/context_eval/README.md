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
