# 本机语义搜索

文字搜索不依赖向量模型。没有组件、模型暂不可用或索引尚未完成时，仍能查找已获准的原文和可用的会话阅读。模型只处理文字。图库和视频使用说明、识别文字或字幕，不生成图像向量。

## 安装

在 Apple 芯片 Mac 上，可在首次引导的模型页点击「本机语义搜索」旁的下载图标，或在「设置 → 会话整理」中安装。两个文件合计约 657 MB。引导显示当前下载的文件和已接收大小，切换设置页后可从顶部下载图标返回。可随时取消，锁定或关闭引导也会停止未完成的安装。查看状态和刷新进度不会下载文件、启动模型或扫描原件。

- 选择「下载组件」并确认后，从 GitHub 获取 llama.cpp b13800 的 macOS arm64 运行组件，从 Hugging Face 获取 Qwen3 Embedding 0.6B Q8_0。这两次请求仅获取公开构件。安装器不发送原件、搜索词、凭据或索引。
- 选择「离线导入」时，选择同时包含下表两个文件的目录。文件名必须匹配。缺件、摘要不符或不支持的平台都会停止，不会切换到联网下载。
- 「检测可用性」校验文件并短暂启动本机服务，检查健康状态后退出。它不读取个人资料，也不执行示例查询。
- 校验失败时，「离线修复」可利用保留的原始压缩包和模型重建运行组件。原始文件本身损坏或缺失时，请重新离线导入或确认下载。

| 文件 | 固定来源 | SHA-256 |
| --- | --- | --- |
| `llama.tar.gz` | [llama.cpp b13800](https://github.com/ggml-org/llama.cpp/releases/download/b13800/llama-b13800-bin-macos-arm64.tar.gz) | `e161a1fbccdbb485384f97a6fde84aeff79f9de22802e675d36a60fc8f32c971` |
| `model.gguf` | [Qwen3 Embedding 0.6B Q8_0](https://huggingface.co/Qwen/Qwen3-Embedding-0.6B-GGUF/resolve/370f27d7550e0def9b39c1f16d3fbaa13aa67728/Qwen3-Embedding-0.6B-Q8_0.gguf) | `06507c7b42688469c4e7298b0a1e16deff06caf291cf0a5b278c308249c3e439` |

核准版本见 [安装器](../Mac/Kristal/embedding_install.py)。安装器不会接受用户提供的地址、校验清单或可执行文件。只将通过摘要校验的压缩包中所需的服务端和动态库写入新目录，拒绝越界路径和外部链接。启动前重新比对档案、运行文件和模型。运行时只监听私有 Unix 套接字，使用离线模式，不会修改 App 签名、关闭系统验证或添加登录任务。

安装使用当前用户的 `Runtime/qwen3-embedding-0.6b-q8-b13800` 目录。安装期间持有独占锁。候选版本通过健康检查后原子替换 `active.json`，失败或取消不会覆盖原先选中的版本。旧版顶层组件保留原目录，继续检查固定模型摘要、文件所属用户及旧版安装时写入的 `SHA256SUMS`。旧版清单只能检查与原安装记录的一致性，缺少原始压缩包时无法独立证明旧运行文件的来源。可用离线导入改用带固定压缩包的版本。

## 状态与进度

「已安装」只说明文件存在。「最近检测可用」表示本次校验和服务健康检查通过。首次搜索时按当前可见范围准备索引。新增或修改原件后继续增量更新。可选的独立定时任务单独安装，详见[共享检索](shared-retrieval.md)。

`KristalRetrieval/progress.json` 只记录 TiMem 最近一次成功提交后报告的已处理和计划条目数。原文与 L2 可各占一个条目，无可编码内容的条目也计入已处理数。这个比例不是原件覆盖率，也不能证明资料自上次更新以来没有变化。旧版索引尚无记录时只显示索引存在。授权、版本和撤回仍由[检索资料快照](search-sources.md)和检索时的复核决定。

## 开发和验证

在源码目录使用已有 Python 3.11 运行环境。以下命令按需独立执行。无参数运行安装脚本等同于主动选择下载。若设置了 `PERSONOS_ARTIFACT_CACHE`，无参数运行会严格使用指定目录离线导入。

```sh
bash Scripts/install-embeddings.sh --status
bash Scripts/install-embeddings.sh --import /path/to/offline-folder
bash Scripts/install-embeddings.sh --check
bash Scripts/install-embeddings.sh --repair
bash Scripts/install-embeddings.sh --download
```

[合成测试](../Tests/test_embedding_install.py)使用临时目录、虚构文件和模拟服务，无需模型或网络。编码器在单次调用内按完整文本去重，再恢复每个窗口原来的位置。不同请求之间不缓存文本。排队的交互查询在下一组最多 16 个输入的边界优先执行。真实耗时取决于硬件、窗口长度和重复比例。
