---
title: 开发采集器
description: "用 Git 和 Python 3.11 或更高版本，在 macOS 或 Linux 上把一份虚构的园艺日志转换为 PersonOS 记录。开发和测试这个示例无需安装 Mac 应用或登录账号。"
---

用 Git 和 Python 3.11 或更高版本，在 macOS 或 Linux 上把一份虚构的园艺日志转换为 PersonOS 记录。开发和测试这个示例无需安装 Mac 应用或登录账号。

## 生成示例

在可写目录中克隆 [PersonOS Hub](https://github.com/2049lab/personos-hub)。工具会在旁边新建 `my-hub`，请先确认这个目录名可用。

```sh
git clone https://github.com/2049lab/personos-hub.git
cd personos-hub
python3.11 -IB scripts/connector.py init ../my-hub garden-log
python3.11 -IB scripts/connector.py check ../my-hub
python3.11 -IB scripts/connector.py fixture ../my-hub/fixtures/garden-log/expected.posfeed
```

`check` 校验目录和清单，`fixture` 校验预期输出。看到 `Verified 1 fixture record(s).` 表示样例格式通过。到这一步，采集器代码还没有执行。

## 读懂一条记录

打开 `../my-hub/connectors/garden-log/collect.py`。Mac 经标准输入传入采集器 ID、所选文件路径、账号标识和私有输出目录。示例只读取指定文件，将完整记录写到输出目录的 `.posfeed` 文件。

```json
[
  {
    "source": "garden-log",
    "account": "demo",
    "id": "garden-1",
    "title": "Window garden",
    "text": "Plant basil.",
    "timestamp": "2026-04-02T09:00:00Z"
  }
]
```

每条记录恰好包含这六个非空字符串。重试时保持 `source`、`account`、`id` 不变。时间使用带时区、精确到秒的事件时间。同一文件只放同一来源和账号的数据。不要把正文、路径或凭据写入日志。

## 测试并打包

**测试会以当前用户的权限执行代码。** 先检查采集脚本和 `../my-hub/shared/publish.py`，确认可信后在原终端运行。

```sh
python3.11 -IB scripts/connector.py test ../my-hub garden-log --trust-worker
python3.11 -IB scripts/connector.py pack ../my-hub garden-log
```

测试通过时应看到 `PASS garden-log`。首次读取生成一条记录，重复读取的六个字段完全相同，移除临时输入后不生成文件。

将 `../my-hub/dist/garden-log-0.1.0.zip` 拖入 Mac 的「连接器 → PersonOS Hub」。确认安装后，选择 `../my-hub/fixtures/garden-log/input.json` 并允许采集。检查只导入了一条 **Window garden**，再断开连接。

修改代码时，在 `connector.json` 递增版本，更新示例和 `disclosure.json` 中的采集说明。运行 `python3.11 -IB scripts/connector.py update ../my-hub` 重算文件摘要，再重复检查、测试和打包。详见[采集器规范](https://github.com/2049lab/personos-hub/blob/main/docs/format.md)和[发布指南](https://github.com/2049lab/personos-hub/blob/main/docs/publishing.md)。
