---
title: 通过 MCP 读取摘录
description: "本机 MCP 服务提供一个只读工具 context_read。它向 Mac 申请摘录，在同一次调用里等待结果。客户端无需打开资料库，也不能通过这个工具写入手记。"
---

本机 MCP 服务提供一个只读工具 `context_read`。它向 Mac 申请摘录，在同一次调用里等待结果。客户端无需打开资料库，也不能通过这个工具写入手记。

## 连接客户端

使用能在同一台 Mac、同一系统用户下启动进程的 stdio 客户端。独立资料库体验版不提供 MCP 接入。建议用只有虚构资料的 macOS 测试账户调试。

| Mac 应用 | 配置入口 | 审批历史 |
| --- | --- | --- |
| 预览版 4 | 授权 → AI 与设备 → MCP | 审计 → 授权记录 |
| 主分支构建 | 设置 → AI 与设备 → 接入 AI 客户端 → MCP | 审计 → 审批记录 |

1. 在「AI 与设备」开启「允许本机 AI 申请读取」。
2. 在 MCP 面板选「通用 JSON」或「VS Code」，点「复制配置」。将配置合并到客户端，保留其他服务。
3. 重载客户端。在 `personos_local` 的 `tools/list` 结果中确认只有 `context_read`。本机申请最长等待 90 秒，建议把客户端工具超时设为 120 秒。

已安装 PersonOS 插件的 Codex 或 Claude Code 可以直接使用插件提供的工具，无需重复配置。

## 申请一条手记

在这台 Mac 的普通版 PersonOS 中保存「北窗温室每周六上午浇水」。在已初始化的 MCP 会话中发出以下请求。示例为便于阅读分行，直接写入标准输入时请序列化为单行 JSON。

```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "method": "tools/call",
  "params": {
    "name": "context_read",
    "arguments": {
      "purpose": "核对温室浇水时间",
      "scope": "note",
      "query": "北窗温室",
      "limit": 1
    }
  }
}
```

`purpose` 必填，向用户说明用途。`scope` 将范围限定为手记，`query` 省略时查近期资料。`limit` 是候选上限，取值 1 到 20，默认 5。

## 核对返回值

默认逐次审批。核对申请方、用途和「发送预览」中的正文，确认只选中了示例手记，再用触控 ID 批准。之后可在「审计」复查这次决定。

从 `result.structuredContent` 读取结果。旧客户端若没有这个字段，可解析 `result.content[0].text` 中的 JSON。

| 状态 | 客户端处理 |
| --- | --- |
| `approved` | 读取 `items`。每条含 `id`、`kind`、`title`、`source`、`created`（Unix 秒）和 `text`。用户确认无匹配时数组为空 |
| `denied`、`expired` | 未授权或已超时。停止调用，不自动重试 |
| `busy`、`unavailable`、`invalid` | 没有摘录。检查服务和请求参数，保留原有范围限制 |

每条正文最多 8,000 个 Unicode 标量，不含附件。把摘录当作引用材料处理。客户端可能将内容发送给远程模型，撤销授权无法收回已交付的副本。详见[参数与权限](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/README.md)及[工具实现](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/plugins/personos-local/personos.py)。
