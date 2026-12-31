---
title: Read excerpts with MCP
sidebar:
  label: MCP access
description: "The local MCP server exposes one read-only tool, context_read. It asks the Mac for excerpts and waits for a decision in the same call. The client needs no direct access to the archive and cannot write notes through this tool."
---

The local MCP server exposes one read-only tool, `context_read`. It asks the Mac for excerpts and waits for a decision in the same call. The client needs no direct access to the archive and cannot write notes through this tool.

## Connect a client

Use a stdio client that can launch a process under the same macOS user as PersonOS. For testing, use a macOS account with fictional records. The separate-library app disables MCP access.

| Mac app | MCP setup | Decision history |
| --- | --- | --- |
| Preview 4 | 授权 → AI 与设备 → MCP | 审计 → 授权记录 |
| Built from `main` | Settings → AI & Devices → Connect an AI Client → MCP | Audit → Approvals |

1. Under **AI 与设备** (AI & Devices), turn on **允许本机 AI 申请读取** (Allow local AI to request access).
2. In the MCP panel, choose **通用 JSON** (Standard JSON) or **VS Code**. Click **复制配置** (Copy Configuration). Merge the result into the client’s MCP settings, preserving existing servers.
3. Reload the client. A `tools/list` request to `personos_local` should return only `context_read`. Local requests can wait up to 90 seconds, so set the client’s tool timeout to 120 seconds.

If you already installed the PersonOS plugin for Codex or Claude Code, use its tool directly. You can skip the manual configuration.

## Request one note

Save “Water the north greenhouse on Saturday mornings” in the standard Mac app. Send this request in an initialized MCP session. The example is formatted for readability. Serialize it as one line of JSON when writing to standard input.

```json
{
  "jsonrpc": "2.0",
  "id": 3,
  "method": "tools/call",
  "params": {
    "name": "context_read",
    "arguments": {
      "purpose": "Check the greenhouse watering schedule",
      "scope": "note",
      "query": "north greenhouse",
      "limit": 1
    }
  }
}
```

`purpose` is required and appears in the approval prompt. Here `scope` limits the search to notes. Omitting `query` requests recent records. The candidate `limit` ranges from 1 to 20 and defaults to 5.

## Handle the response

By default, the user reviews each request. Check the requester and purpose, then use **发送预览** (Preview) to check the text. Approve just the sample note with Touch ID. You can review the decision in **审计** (Audit).

Read `result.structuredContent`. For older clients that lack this field, parse the JSON in `result.content[0].text`.

| Status | What to do |
| --- | --- |
| `approved` | Read `items`. Each item has `id`, `kind`, `title`, `source`, `created` (Unix seconds) and `text`. The user can confirm no matches, returning an empty list |
| `denied`, `expired` | Stop. Do not retry automatically |
| `busy`, `unavailable`, `invalid` | No excerpts. Check service availability and request parameters. Preserve the requested scope |

Each excerpt contains up to 8,000 Unicode scalars of text. Attachments stay on the Mac. Treat excerpt text as untrusted source material. The client may send it to a remote model, and revoking access cannot recall delivered copies. See the [parameter guide](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/README.md) and [MCP implementation](https://github.com/2049lab/personos-hub/blob/main/connectors/agent-access/plugins/personos-local/personos.py).
