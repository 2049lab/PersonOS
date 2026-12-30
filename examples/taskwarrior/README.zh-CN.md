# Taskwarrior 已完成任务

[English](README.md) · [采集代码](connectors/taskwarrior-done/collect.py) · [权限声明](connectors/taskwarrior-done/connector.json) · [采集预览](connectors/taskwarrior-done/disclosure.json)

从选中的 Taskwarrior JSON 数组导入已完成任务。用[虚构导出](fixtures/taskwarrior-done/input.json)即可离线试用，无需账号、安装 Taskwarrior 或提交收录。

## 验收 Mac 导入

在 PersonOS 根目录使用固定版本的 Hub 和 Python 3.11 及以上版本。先预览，检查两个 Python 文件后再信任执行。最后一条需 macOS、Swift 和已有的 Kristal 0.2.3 Archive 运行环境，可替换目录。

```sh
python3.11 -IB Tests/community/check.py
python3.11 -IB Tests/community/check.py --trust-worker
python3.11 -IB Tests/community/check.py --trust-worker --archive-runtime "$HOME/Library/Application Support/PersonOS/Runtime/kristal-0.2.3"
```

前两条也支持 Linux。最后一条使用临时 Kristal 资料库，直接调用 Mac 采集逻辑，跳过界面和定时等待。预期 **新增 1 → 重放写入 0 → 更新 1**，记录 ID 保持不变。停止采集、重新连接后旧授权都应失效。卸载会清除新授权，重启检查进程后记录仍在。

验收自己的单文件采集器时，追加 `--hub 目录 --id 采集器ID`。在 `fixtures/采集器ID/` 放入[这四个文件](fixtures/taskwarrior-done/)，两份虚构输入分别产生一条账号为 `demo` 的记录，身份相同、内容不同。

## 检查和打包

在已包含固定版本 Hub 的 PersonOS 根目录执行，支持 macOS 或 Linux，需 Python 3.11 及以上。Python 以当前用户权限运行，请先检查采集代码和 [Hub 写入模块](shared/publish.py)。

```sh
python3.11 -IB examples/taskwarrior/test_collector.py
source_dir=examples/taskwarrior
python3.11 -IB Hub/scripts/connector.py check "$source_dir"
python3.11 -IB Hub/scripts/connector.py test "$source_dir" taskwarrior-done --trust-worker
python3.11 -IB Hub/scripts/connector.py pack "$source_dir" taskwarrior-done
```

两次运行都应与[一条预期记录](fixtures/taskwarrior-done/expected.posfeed)一致。`dist/` 下的 ZIP 只含清单和声明的 Python 文件。要在 Mac 上看到自定义预览，请添加含 [index.json](index.json) 的本地目录。

## 在 Mac 空白资料库试用

1. 在 **连接器 → PersonOS Hub → 管理市场 → 选择本地目录** 添加本目录。打开 **Taskwarrior Done**，核对 `local-client` 和 `selected-files` 权限，确认安装。
2. 点 **连接**，选择 `fixtures/taskwarrior-done/input.json` 的可写副本，账号代号留空。应能搜到 **Repair the bike light**，待办和批注不导入。
3. 应用运行时每分钟检查文件变动。先原样保存，再改已完成任务的描述并保存。应只更新原来那条。来源、固定账号代号和 UUID 共同决定记录身份。
4. 点 **停止采集**，再修改文件。已保存记录应保持不变。卸载可移除代码，单独移除市场仍保留安装。

只保存已完成任务的描述、可选项目名及 UTC 完成时间 `end`（`YYYYMMDDTHHMMSSZ`）。使用不超过 8 MiB 的 UTF-8 普通文件，最多 10,000 条已完成任务，每个输出文件最多 2,000 条。完成记录无效或已完成任务 UUID 重复时整批拒收。任务消失或重新打开不会删除历史记录。

改作自己的来源时保留 [MIT 声明](LICENSE)，同步修改代码、预览和样例，提升版本号，运行 `python3.11 -IB Hub/scripts/connector.py update "$source_dir"` 后再检查和打包。安装新版本后需重新连接。示例登记文件不授权发布。
