# 本地文件夹

在 Mac 的「连接器」中选择「本地文件夹」，添加目录并核对授权路径。确认后，PersonOS 会复制符合条件的已有文件，并持续保存新增和修改的文件。每个目录都能单独暂停、恢复、核对或断开。

一次性导入只处理这次选择的资料。「整理文件夹」生成预览和方案。只有在本地文件夹连接器中确认连接，才会保存持续读取目录所需的书签。

## 读取范围

- 可选个人主目录内的具体子目录，或本地挂载卷下的子目录。不能选择整个主目录、卷根目录、系统目录、PersonOS 自己的资料库或互相包含的目录。
- 支持常用文本和 Markdown、PDF、Office 文档、图片，以及 Swift、Go、Python、TypeScript、JavaScript、Java、Rust、C/C++、Objective-C、Kotlin、CSS 和 HTML 等源码。完整后缀见 [FolderConnectorFiles.swift](https://github.com/2049lab/personos-hub/blob/main/connectors/local-folder/mac/FolderConnectorFiles.swift)。
- 跳过隐藏项、符号链接、硬链接、别名、软件包、跨设备子目录、仅在云端的文件、常见构建产物、依赖目录和名称中含凭证特征的文件。文件名过滤不能识别所有敏感内容。连接前请选定合适的目录范围。
- 每个文件必须非空且不超过 64 MiB。一个目录超过 10,000 个候选文件时停止本轮，需改选较小的目录。扫描针对完整文件，归档保留副本，搜索可用的文字取决于导入器对该格式的支持。

## 更新与保留

首次连接、应用启动、Mac 唤醒、手动核对和恢复权限都会检查目录。应用运行时通过 FSEvents 接收变化通知，合并同一目录的重复请求，每 5 分钟再核对一次。监听不可用时会提示并继续定期检查。应用退出期间停止同步，下次启动补扫。

每次重新枚举已授权目录，比较文件身份、相对路径摘要、大小和精确时间戳。未变化的文件跳过正文读取。变化项通过受限文件描述符读取为临时副本，并核对内容摘要和文件状态后交给本地原件库。临时副本在处理结束后清除。

同一目录内保留文件身份的移动或改名沿用原记录。编辑器在同一路径替换文件时，若旧文件没有移至别处且此前仍在范围内，也沿用原记录。跨目录移动或先删除再新建可能产生独立记录。整个目录改名后，书签能重新定位且目录身份一致时可继续同步，否则需重新选择。

源文件删除或不再符合范围时，本机副本保留，页面显示移出范围的数量。扫描遇到错误时保留未核实项的状态，下次重试。暂停单个目录或关闭文件访问会停止监听并取消未完成的任务。断开移除目录书签和清单，已保存的原件可在 PersonOS 单独管理。

## 隔离测试

以下测试只使用临时目录和合成文件，无需运行 Mac 应用。

```sh
bash Scripts/prepare-hub.sh
scratch="$(mktemp -d)"
xcrun swiftc -swift-version 5 -parse-as-library \
  Hub/connectors/local-folder/mac/FolderConnectorFiles.swift Mac/App/FolderConnector.swift \
  Tests/FolderConnectorCheck.swift -o "$scratch/check"
"$scratch/check"
```
