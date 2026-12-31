---
title: 轻量节点命令行
description: "在一台 Mac 上运行 Node 采集指定来源的会话，另一台运行 Inbox 接收入库。采集进程每轮结束后退出，接收端保持运行。两端都无需配置模型。"
---

在一台 Mac 上运行 Node 采集指定来源的会话，另一台运行 Inbox 接收入库。采集进程每轮结束后退出，接收端保持运行。两端都无需配置模型。

![轻量节点终端面板演示，展示虚构来源、同步状态和队列](../../../../../../docs/images/node-terminal.gif)

## 分别构建两端

准备两台尚未配对的测试 Mac，登录系统并接入同一局域网或可互通的专网。按[源码构建](../build/)准备工具和仓库，接收端另需安装 `uv`。无需先构建桌面应用。以下命令分别从两台 Mac 的仓库根目录开始。

**接收端**保管原件。Inbox 与同一系统用户的桌面应用共用默认原件库。

```sh
Scripts/build-node.sh --inbox
cd .build/Inbox
./personos interfaces
```

记下列表中采集端能访问的私有 IPv4 地址。下文用 `192.168.8.21` 举例，两处都要替换成实际地址。

**采集端**需要保留原始会话日志。构建完成后，两台 Mac 都要保留整个输出目录，登录服务会使用其中的程序和资源。

```sh
Scripts/build-node.sh
cd .build/Node
```

## 只同步新会话

在采集端运行以下命令并保持终端打开。首次配对时，`codex=new` 会跳过已有会话，包括以后对这些会话的续写。只写 `codex` 会包含历史。请避免在桌面应用和 Node 重复开启同一来源。

```sh
./personos pair 192.168.8.21 codex=new
```

在两分钟内切换到接收端，运行以下命令。看到提示后再粘贴私密配对请求，切勿写入命令参数或日志。

```sh
./personos accept --bind 192.168.8.21
```

采集端显示 `Paired for upload only.` 后，先在接收端、再在采集端分别运行 `./personos start`。这会启用登录服务，默认每五分钟检查一次新会话。

## 验证一次传输

在采集端新建一段虚构的 Codex 对话。同步内容包括用户和助手文字、会话 ID、标题与时间。普通文字也可能含敏感信息。

```sh
./personos sync
./personos status --json
```

等待 `sync.lastPass` 更新，再检查 `sync.delivered` 是否增加，`sync.pending` 和 `sync.failures` 是否都为 0。接收端运行 `./personos status`，确认 `Accepted` 增加一条。原样再同步一次，接收数应保持不变。

运行 `./personos` 打开面板，按 `?` 查看快捷键，按 `q` 退出。暂停服务用 `./personos stop`，配对和待发队列会保留。读取资料库、上传文件和转交连接器文字需要[另行授权](https://github.com/2049lab/PersonOS/blob/main/docs/node.md)。[AI 读取审批](../access/)独立生效。
