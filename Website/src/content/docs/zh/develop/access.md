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

## 请求参数

预览版 4 支持以下四个参数。把它们放进 `params.arguments`。

| 字段 | 默认值 | 用法 |
| --- | --- | --- |
| `purpose` | 必填 | 说明为什么要读，用户会看到这句话。单行，1 至 300 字符 |
| `query` | 空字符串 | 搜索词或单个标签，如 `#观鸟/河口`。单行，最多 256 字符。省略时查近期资料 |
| `scope` | `all` | 指定范围。例如只查手记用 `note`，只查已同步的 AI 对话用 `session` |
| `limit` | `5` | 最多列出多少条候选，整数 1 至 20。实际返回数量取决于用户选择 |

`all` 包括手记、网页、文件、录音和 AI 会话。要查整理过的记忆，改用 `memory`。完整选项以客户端的 `tools/list` 为准。

从当前主分支构建时，先在 `tools/list` 确认支持下列字段。按主题查原件时可以用它们缩小范围。此时 `query` 需填写具体主题，不能留空或使用标签。

| 可选字段 | 例子 | 作用 |
| --- | --- | --- |
| `source` | `codex` | 只查指定来源。仍受 `scope` 和用户授权限制 |
| `context_type` | `decision` | 优先找决定及其依据，默认 `auto` |
| `intent` | `review` | 说明这次要回顾已有工作，默认 `auto` |
| `max_chars` | `1200` | 所有摘录正文合计可用的字符数，按 Unicode 标量计。范围 256 至 16000，使用任一扩展字段时默认 4000 |

例如，要从 Codex 对话中找出保留空白备注列的原因，可以把上例的 `arguments` 替换成下面的内容。

```json
{
  "purpose": "核对导出表格时保留空白备注列的原因",
  "query": "空白备注",
  "scope": "session",
  "source": "codex",
  "context_type": "decision",
  "intent": "review",
  "max_chars": 1200,
  "limit": 2
}
```

## 核对返回值

默认逐次审批。核对申请方、用途和「发送预览」中的正文，确认只选中了示例手记，再用触控 ID 批准。之后可在「审计」复查这次决定。

从 `result.structuredContent` 读取结果。旧客户端若没有这个字段，可解析 `result.content[0].text` 中的 JSON。

| 状态 | 客户端处理 |
| --- | --- |
| `approved` | 读取 `items`。每条含 `id`、`kind`、`title`、`source`、`created`（Unix 秒）和 `text`。用户确认无匹配时数组为空 |
| `denied`、`expired` | 未授权或已超时。停止调用，不自动重试 |
| `busy`、`unavailable`、`invalid` | 没有摘录。检查服务和请求参数，保留原有范围限制 |

每条正文最多 8,000 个 Unicode 标量，不含附件。把摘录当作引用材料处理。客户端可能将内容发送给远程模型，撤销授权无法收回已交付的副本。详见[参数与权限](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/README.md)及[工具实现](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/plugins/personos-local/personos.py)。
